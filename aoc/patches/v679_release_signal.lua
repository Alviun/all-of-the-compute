--[[
   V-679 (gate v679_fix, default OFF until the fix/control cells and Codex's verdict; kill switch
   mods.aoc.v679_fix=false; blue contract 2026-09-11): ACE's Building:unregister_material_to_be_banked
   (monkey_patches/ace_building.lua:171-178) clears a worker's material reservation silently, while
   register_material_to_be_banked (:151-169) ends with an async 'stonehearth:build2:costs_changed'.
   CollectBuildingMaterial (ai/actions/fabrication/collect_building_material.lua:22-54) re-checks only on that
   event and on building_resumed, and get_remaining_resource_cost (:123-149) subtracts OTHER workers'
   reservations: when worker A's reservation covers the last demand every other collector's think goes unready,
   and when A's drop-off stops before banking (register_building_material_drop_off.lua:31-36 unregisters on every
   stop, abort included) nothing wakes them until an unrelated costs_changed arrives.

   Fix: a wrapper on the live Building class's unregister_material_to_be_banked (MPGate.latched() first ->
   shipped). Before the original it reads the effective material key and whether a positive reservation exists
   for that worker; the original runs exactly once and its errors propagate (nothing is sent). Afterwards, only
   when a reservation was actually removed, both maps are clear, the building is alive (unclasslib __destroyed,
   valid entity), currently_building, not inside ACE's _on_plan_complete (a transient per-instance depth around
   the pinned body, restored on error too) and the remaining demand for that material is still positive, it sends
   the same async costs_changed once. No-op and double releases, unknown materials, delivered demand and
   paused/finished/destroyed buildings send nothing. Other workers' reservations, the self-exclusion in
   get_remaining_resource_cost and the bank counts are untouched. A failed async enqueue after the committed
   release is reported (errors counter, one error row), never retried, never receipted.

   Every wrapped and relied-upon body is pinned by span AND body hash (string.dump minus the chunkname, the V-489
   form); a drifted body keeps the shipped behaviour with one SKIPPED row that prints the read hash.

   One bounded `V679 DELIVERED #1` the first time a natural release sends the signal; cell provenance goes to
   cell_signals through V679._cell_active.
]]

local MPGate = require 'lib.mp_gate'

local V679 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v679'))
local _installed = false
local _c = { releases = 0, signals = 0, cell_signals = 0, noop = 0, not_cleared = 0, completing = 0, dead = 0,
   no_demand = 0, enqueue_errors = 0, delivered = 0, delegated_mp = 0, completions = 0 }
V679.counters = _c
V679._cell_active = false

local FILE = 'ace_building.lua'
local EVENT = 'stonehearth:build2:costs_changed'
-- span + body hash of every ACE body the wrapper replaces or relies on (ACE 0.9.6.22)
local PINS = {
   unregister_material_to_be_banked = { 171, 178, '85b00069:326' },
   register_material_to_be_banked = { 151, 169, '63a45726:815' },
   _on_plan_complete = { 347, 359, '7779ef72:439' },
   get_remaining_resource_cost = { 123, 149, 'a8d00380:939' },
   currently_building = { 84, 86, 'a7f7f432:326' },
}

-- Lua 5.1 dump layout: 12-byte header, then the top-level prototype whose first field is the source string
-- (size_t length + bytes); nested protos carry an empty source. Skipping that string makes the checksum
-- independent of the load path while it still covers code, constants, line info and nested closures.
function V679.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil, 'no dump' end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil, 'dump failed' end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil, 'unexpected size_t ' .. tostring(sizet) end
   local len = 0
   for i = sizet, 1, -1 do len = len * 256 + d:byte(12 + i) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil, 'empty body' end
   local h = 5381
   for i = 1, #body do
      h = (h * 33 + body:byte(i)) % 4294967296
   end
   return string.format('%08x:%d', h, #body)
end

local function _basename(short_src)
   local s = tostring(short_src):gsub('\\', '/')
   return s:match('([^/]+)%.lua$') or s
end

local function _pin(fn, name)
   local p = PINS[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(_basename(d.short_src) .. '.lua' == FILE and d.linedefined == p[1] and d.lastlinedefined == p[2],
      name .. ' drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = V679.body_hash(fn)
   assert(h == p[3], name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. p[3])
   return fn
end

-- The post-release decision, exposed for the offline test. Returns the reason nothing was sent, or nil when
-- the signal was sent.
function V679._after_release(self, key, entity_id)
   local per = self._registered_materials_to_be_banked and self._registered_materials_to_be_banked[key]
   local by_entity = self._registered_materials_by_entity
   if (per and per[entity_id] ~= nil) or (by_entity and by_entity[entity_id] ~= nil) then
      _c.not_cleared = _c.not_cleared + 1
      return 'not_cleared'
   end
   if (self._aoc_v679_completing or 0) > 0 then
      _c.completing = _c.completing + 1
      return 'completing'
   end
   local e = self._entity
   if self.__destroyed or not e or not e:is_valid() or not self:currently_building() then
      _c.dead = _c.dead + 1
      return 'dead_or_not_building'
   end
   local remaining = self._sv and self._sv.resource_cost
   local demand = remaining and remaining[key]
   if type(demand) ~= 'number' or demand <= 0 then
      _c.no_demand = _c.no_demand + 1
      return 'no_demand'
   end
   local ok, err = pcall(radiant.events.trigger_async, e, EVENT)
   if not ok then
      -- the release is committed; report, never re-run it, never receipt it
      _c.enqueue_errors = _c.enqueue_errors + 1
      log:error('v679: costs_changed enqueue failed after a committed release on %s: %s', tostring(e), tostring(err))
      return 'enqueue_error'
   end
   if V679._cell_active then
      _c.cell_signals = _c.cell_signals + 1
   else
      _c.signals = _c.signals + 1
      if _c.delivered == 0 then
         _c.delivered = 1
         log:always('V679 DELIVERED #1 a released %s reservation (worker %s) re-signalled costs_changed on %s so waiting collectors re-check (the shipped body cleared it silently)',
            tostring(key), tostring(entity_id), tostring(e))
      end
   end
   return nil
end

-- Wraps the live Building class; exposed for the offline test.
function V679._wrap(B)
   assert(type(B) == 'table', 'Building class missing')
   assert(rawget(B, '_aoc_v679') == nil, 'already patched')
   local old_unreg = _pin(B.unregister_material_to_be_banked, 'unregister_material_to_be_banked')
   local old_complete = _pin(B._on_plan_complete, '_on_plan_complete')
   -- the composition the decision relies on, in the shapes it was written against
   _pin(B.register_material_to_be_banked, 'register_material_to_be_banked')
   _pin(B.get_remaining_resource_cost, 'get_remaining_resource_cost')
   _pin(B.currently_building, 'currently_building')
   assert(type(B.in_progress) == 'function', 'in_progress missing')
   assert(type(radiant.events.trigger_async) == 'function', 'trigger_async missing')
   B._aoc_v679 = true
   -- ACE's completion tears the collection tasks down before stock sets FINISHED; releases under that stack
   -- must not signal. The depth is a transient instance field (never in _sv) and is restored on error too.
   B._on_plan_complete = function(self)
      if MPGate.latched() then
         return old_complete(self)
      end
      _c.completions = _c.completions + 1
      self._aoc_v679_completing = (self._aoc_v679_completing or 0) + 1
      local ok, err = pcall(old_complete, self)
      self._aoc_v679_completing = self._aoc_v679_completing - 1
      if not ok then
         error(err, 0)
      end
   end
   B.unregister_material_to_be_banked = function(self, entity_id, material)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old_unreg(self, entity_id, material)
      end
      local by_entity = self._registered_materials_by_entity
      local key = material or (by_entity and by_entity[entity_id])
      local per = key and self._registered_materials_to_be_banked and self._registered_materials_to_be_banked[key]
      local had = per ~= nil and type(per[entity_id]) == 'number' and per[entity_id] > 0
      local r1, r2 = old_unreg(self, entity_id, material)   -- exactly once; its errors propagate, nothing is sent
      _c.releases = _c.releases + 1
      if not had then
         _c.noop = _c.noop + 1
         return r1, r2
      end
      V679._after_release(self, key, entity_id)
      return r1, r2
   end
end

local function _install()
   local B = radiant.mods.require('stonehearth.components.building2.building')
   V679._wrap(B)
end

function V679.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   -- default ON since 2026-09-18 (C-720 point 1: batch234 fix cell 10/10 + control cell 10/10 on the G942 consumer
   -- gate, pinned ACE bodies, this kill switch); mods.aoc.v679_fix=false disables
   if radiant.util.get_config('v679_fix', true) == false then
      log:always('PATCH v679_fix SKIPPED (kill switch mods.aoc.v679_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v679_fix %s', ok and 'INSTALLED (released material reservation re-signals costs_changed once after the shipped silent clear; MP delegates to stock)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v679', _c) end)
   end
end

return V679
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 61a993ac
