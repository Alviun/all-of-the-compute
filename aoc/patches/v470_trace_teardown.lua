--[[
   V-470 / V-471 / V-472 component trace teardown (kill switches
   mods.aoc.v470_fix, v471_fix, v472_fix; default ON, single-player only via
   lib.mp_gate -- green C/C/D, dossier
   research/GAMEPLAY_RECURRING_COMPONENT_LIFECYCLE_SWEEP_2026-09-01.md).

   Three components keep a native trace handle that their destroy() never
   destroys, so a surviving callback can run against a torn-down component:
     V-470 ACE HerbalistPlanter: `_added_to_world_listener` (mob parent
           trace) and `_player_id_trace` (sync player-id trace) from
           _create_listeners (herbalist_planter_component.lua:107-126);
           destroy() (:99-105) stops timers/effects/tasks only.
     V-471 stock Firepit: `_parent_trace` from activate() (:20-32);
           destroy() (:40-50) runs _shutdown; ACE's live destroy wrapper
           (ace_firepit_component.lua:33-37) sets __destroying and delegates.
     V-472 stock TownBonusGranter: `_player_id_trace` from activate()
           (:10-23); destroy() (:25-29) ungrants only, so a late owner
           change could re-grant after destroy.

   Form: wrap ONLY the live destroy slot (unclasslib's __user_destroy when
   present): destroy the exact owned handle(s), identity-clear the field
   ONLY after the release is confirmed, then delegate to the previous
   destroy exactly once -- even when a native handle destroy throws. A
   throwing release keeps the field (the handle's only owner) and registers
   the instance as the retry owner; later destroys and T.retry_pending()
   re-attempt it (G-796 STOPP 1). Nothing else in the components changes.
   Every live body is source-suffix + line locked (stock or the ACE wrapper);
   any other owner or drift skips that ID alone. Kill switch per ID.
]]

local T = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v470'))
local _installed = false
local _c = {}
T.counters = _c

-- Handles whose destroy threw (G-796 STOPP 1, G-799): this module owns each
-- failing handle STRONGLY until exactly that handle's release is confirmed --
-- independent of the component instance being collected or its field being
-- replaced. The identity check governs only the field clearing: after a
-- confirmed release the field is nil'ed only if it still holds that handle.
-- Every later wrapped destroy and T.retry_pending() re-attempt the release.
local _pending = {}   -- array of { c = counters, inst = component, f = field, h = handle }
local MPG = require 'lib.mp_gate'

-- V-773 (kill switch mods.aoc.v773_fix=false, default on; G-1211): one debt per exact handle. Without it every later
-- destroy of the owner retried the pending handle, attempted the field again and appended the same handle once more,
-- so ten failing destroys of one handle left ten entries and fifty-five release attempts. Now a handle already owed
-- gains the owner/field (each kept once) and is not attempted again by that destroy; a drain works on a snapshot,
-- runs once at a time (a nested retry during a release returns at once) and keeps debt added meanwhile. A confirmed
-- release clears every recorded owner field that still holds exactly that handle.
local DEDUPE = true
local _by_h = {}      -- handle -> its single debt entry { c, h, owners = { { inst, f } } }
local _draining = false
local _v773 = { deduped = 0, nested_skipped = 0 }
T.v773_counters = _v773

local function _release(c, self, f, h)
   if pcall(function() h:destroy() end) then
      c.handles_destroyed = c.handles_destroyed + 1
      -- Identity-clear only after the confirmed release, never on a throw,
      -- and never a replacement the component made meanwhile.
      if self ~= nil and self[f] == h then self[f] = nil end
      return true
   end
   return false
end

local function _add_owner(e, inst, f)
   for _, o in ipairs(e.owners) do
      if o.inst == inst and o.f == f then return end
   end
   e.owners[#e.owners + 1] = { inst = inst, f = f }
end

local function _owe(c, inst, f, h)
   if not DEDUPE then
      _pending[#_pending + 1] = { c = c, inst = inst, f = f, h = h }
      return
   end
   local e = _by_h[h]
   if e then
      _add_owner(e, inst, f)
      _v773.deduped = _v773.deduped + 1
      return
   end
   e = { c = c, h = h, owners = { { inst = inst, f = f } } }
   _by_h[h] = e
   _pending[#_pending + 1] = e
end

local function _retry_entry(e)
   if not DEDUPE then return _release(e.c, e.inst, e.f, e.h) end
   if pcall(function() e.h:destroy() end) then
      e.c.handles_destroyed = e.c.handles_destroyed + 1
      for _, o in ipairs(e.owners) do
         if o.inst ~= nil and o.inst[o.f] == e.h then o.inst[o.f] = nil end
      end
      _by_h[e.h] = nil
      return true
   end
   return false
end

function T.retry_pending()
   if DEDUPE and _draining then
      _v773.nested_skipped = _v773.nested_skipped + 1
      return 0, #_pending
   end
   _draining = true
   local snap = _pending
   _pending = {}
   local retried, still = 0, 0
   local keep = {}
   for _, e in ipairs(snap) do
      if _retry_entry(e) then
         e.c.retried_ok = e.c.retried_ok + 1
         retried = retried + 1
      else
         e.c.retry_failed = e.c.retry_failed + 1
         still = still + 1
         keep[#keep + 1] = e
      end
   end
   -- debt added while draining stays owed after the snapshot's survivors
   for _, e in ipairs(_pending) do keep[#keep + 1] = e end
   _pending = keep
   _draining = false
   return retried, still
end

function T.pending_count()
   return #_pending
end

local SPECS = {
   { id = 'v470', gate = 'v470_fix', tag = 'HerbalistPlanter',
     path = 'stonehearth_ace.components.herbalist_planter.herbalist_planter_component',
     fields = { '_added_to_world_listener', '_player_id_trace' },
     accept = { { suffix = 'components/herbalist_planter/herbalist_planter_component.lua', span = { 99, 105 } } } },
   { id = 'v471', gate = 'v471_fix', tag = 'Firepit',
     path = 'stonehearth.components.firepit.firepit_component',
     fields = { '_parent_trace' },
     accept = { { suffix = 'monkey_patches/ace_firepit_component.lua', span = { 34, 37 } },
                { suffix = 'components/firepit/firepit_component.lua', span = { 40, 50 } } } },
   { id = 'v472', gate = 'v472_fix', tag = 'TownBonusGranter',
     path = 'stonehearth.components.town_bonus_granter.town_bonus_granter_component',
     fields = { '_player_id_trace' },
     accept = { { suffix = 'components/town_bonus_granter/town_bonus_granter_component.lua', span = { 25, 29 } } } },
}

local function _body(fn, accept)
   if type(fn) ~= 'function' then return false, 'not a function' end
   local d = debug.getinfo(fn, 'S')
   if type(d) ~= 'table' then return false, 'no debug info' end
   local src = tostring(d.source or ''):gsub('\\', '/')
   for _, a in ipairs(accept) do
      if src:sub(-#a.suffix) == a.suffix then
         if d.linedefined == a.span[1] and d.lastlinedefined == a.span[2] then return true end
         return false, string.format('body moved (lines %s-%s, expected %d-%d)',
            tostring(d.linedefined), tostring(d.lastlinedefined), a.span[1], a.span[2])
      end
   end
   return false, 'live body is not a known owner (' .. src .. ')'
end

local function _install_one(spec)
   if radiant.util.get_config(spec.gate, true) ~= true then
      log:always('PATCH %s SKIPPED (kill switch mods.aoc.%s=false)', spec.gate, spec.gate)
      return nil
   end
   local c = { destroys = 0, handles_destroyed = 0, handle_destroy_failed = 0, retried_ok = 0, retry_failed = 0 }
   _c[spec.id] = c
   local ok, err = pcall(function()
      local C = radiant.mods.require(spec.path)
      assert(type(C) == 'table', spec.tag .. ' class is missing')
      assert(rawget(C, '_aoc_' .. spec.id) == nil, 'already patched')
      local slot = rawget(C, '__user_destroy') ~= nil and '__user_destroy' or 'destroy'
      local live = rawget(C, slot)
      local okb, why = _body(live, spec.accept)
      if not okb then error(slot .. ': ' .. why) end
      local fields = spec.fields
      C[slot] = function(self, ...)
         if MPG.latched() then return live(self, ...) end   -- SP-only
         c.destroys = c.destroys + 1
         -- Earlier failed releases (any instance) get their retry first.
         if next(_pending) ~= nil then T.retry_pending() end
         for _, f in ipairs(fields) do
            local h = self[f]
            if h and DEDUPE and _by_h[h] then
               -- still owed: this destroy's retry above already attempted it
               _add_owner(_by_h[h], self, f)
               _v773.deduped = _v773.deduped + 1
            elseif h then
               if _release(c, self, f, h) then
                  -- One bounded receipt per VM and spec at the first real delivery.
                  if c.handles_destroyed == 1 then
                     log:always('%s DELIVERED #1 owned trace handle retired before the stock destroy (%s)', spec.id:upper(), tostring(f))
                  end
               else
                  -- The field keeps the handle and this module owns it strongly
                  -- (instance + field + handle) until its release is confirmed.
                  c.handle_destroy_failed = c.handle_destroy_failed + 1
                  _owe(c, self, f, h)
               end
            end
         end
         -- Stock (or the ACE wrapper) still runs exactly once per destroy call.
         return live(self, ...)
      end
      C['_aoc_' .. spec.id] = true
      C['_aoc_' .. spec.id .. '_orig'] = { slot = slot, destroy = live }
   end)
   if ok then
      log:always('PATCH %s INSTALLED (%s destroy retires %s before delegating once)', spec.gate, spec.tag, table.concat(spec.fields, '+'))
   else
      log:always('PATCH %s SKIPPED err=%s', spec.gate, tostring(err))
   end
   return ok
end

function T.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   DEDUPE = radiant.util.get_config('v773_fix', true) ~= false
   local any = false
   for _, spec in ipairs(SPECS) do
      if _install_one(spec) then any = true end
   end
   if not DEDUPE then
      log:always('PATCH v773_fix SKIPPED (kill switch mods.aoc.v773_fix=false)')
   elseif any then
      log:always('PATCH v773_fix INSTALLED (one retry debt per exact failing handle; drains on a snapshot, never nested)')
   else
      log:always('PATCH v773_fix SKIPPED (no V-470/V-471/V-472 teardown installed)')
   end
end

function T.report()
   for _, spec in ipairs(SPECS) do
      local c = _c[spec.id]
      if c then
         log:always('%s counters destroys=%d handles_destroyed=%d handle_destroy_failed=%d',
            spec.id:upper(), c.destroys, c.handles_destroyed, c.handle_destroy_failed)
      end
   end
end

return T
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e806f7b9
