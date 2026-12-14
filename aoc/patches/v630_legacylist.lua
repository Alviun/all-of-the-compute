--[[
   V-630 legacy list repair (P13; G-1023 2026-10-04 scope: the bounded legacy-list repair only; gate v630_legacy_fix,
   default on since its fix/control cells (C720), kill switch false; v630_fix stays reserved for fresh spacing).

   ACE's Firstbloom EggHunt (services/server/game_master/controllers/encounters/firstbloom/egg_hunt_encounter.lua)
   builds _sv.eggs with a count-down `table.insert(self._sv.eggs, amount, egg)` (:59). In Lua 5.1 that list ends
   sparse (8/12/14/16 eggs at highest keys 11/15/19/23), and saves made during a hunt carry it (whether the native
   serializer keeps the holes is not established; a dense list is left alone). Its only consumer of single entries,
   _resolve_interaction (:73-99), finds the egg with pairs (:78) and then edits the list with the border-based
   table.remove/table.insert (:81-82, :85). On a sparse list the border is not the highest key:
     - a collection whose key lies above the border is a no-op remove, so the collected egg stays listed;
     - a reveal at or below the border removes (shifting the tail down) and re-inserts at a re-measured border; when
       that border falls below the key, the form overwrites the egg shifted into the slot: that egg leaves the list,
       its later collection scores nothing (no full score, no top tier) and _end_hunt (:176-180) never destroys it.

   Fix: at entry of _resolve_interaction, and only when the call is a real consumption (options.entity equals a
   listed value under the shipped `==`, compared in the shipped pairs order up to the first match), a list with
   positive integral keys whose highest key exceeds its entry count is rewritten densely: the same references in
   ascending key order, nothing dropped (dead entries stay), no entity moved, created or destroyed, score, _info and
   the duration timer untouched. mark_changed runs BEFORE the field is replaced (a throwing mark leaves the original
   field and propagates), the field identity is re-checked, and only _sv.eggs is written. Dense lists, foreign keys,
   missing lists and non-matching calls are neither rewritten nor dirtied. The shipped body then runs unchanged; on a
   dense list its remove/insert keep the list dense, so later calls find nothing to repair.

   Not changed: start_hunt (:52-71) and _create_egg (:101-164). The fresh producer still builds the sparse list, so the
   authored 15-unit spacing scan (:147-152, ipairs) stays as inert as shipped and no new placement constraint, cap or
   fallback exists. A repaired list can never reach that scan: start_hunt is its only caller and registers the
   listener (:64) after its loop. The install refuses a class whose start_hunt drifted or where any other method
   names _create_egg (string.dump constant scan), so a future mid-hunt producer cannot be fed a repaired list.

   MPGate.latched() is the first branch and delegates to the captured original. Install after V628Fix: V-628 pins the
   live _resolve_interaction span and re-binds the restored hunt's listener, which dispatches through this wrapper.
   Receipt: one bounded `V630 DELIVERED #1` at the first real (non-cell) repair; it names the call kind, the stock
   border and what stock would have done at that key. A hunt handled while V630L._cell_active is set, or carrying
   the saved marker _sv._aoc_v630_cell, books cell counters only.
]]

local MPGate = require 'lib.mp_gate'

local V630L = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v630'))
local _installed = false
local _c = { calls = 0, no_entity = 0, no_list = 0, foreign = 0, no_match = 0, already_dense = 0, no_store = 0,
             repair_attempts = 0, identity_changed = 0, repaired = 0, cell_repaired = 0, stale_avoided = 0,
             reinsert_avoided = 0, delivered = 0, delegated_mp = 0 }
V630L.counters = _c
V630L._cell_active = false

local MODULE = 'stonehearth_ace.services.server.game_master.controllers.encounters.firstbloom.egg_hunt_encounter'
local SRC = 'egg_hunt_encounter.lua'
local MARK = '_aoc_v630_legacy'
-- ACE 0.9.6.22 egg_hunt_encounter.lua (SHA256 AD5290E0...B648C1BE): span and string.dump body hash.
local PINS = {
   start_hunt = { 52, 71, 'a99e7649:1223' },            -- the only _create_egg caller; listens after its loop
   _resolve_interaction = { 73, 99, '061a9538:1236' },  -- wrapped consumer
   _end_hunt = { 166, 188, '7672541b:1119' },           -- pairs consumer of the same list
}
V630L.PINS = PINS

-- Hash of string.dump without the chunkname (same form as V-489/V-630 fresh): code, constants, line info, protos.
local _body_dump   -- V-1391: resolved on the first pin, not on every one
function V630L.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil, 'no dump' end
   _body_dump = _body_dump or require('lib.body_dump')
   local ok, d = pcall(_body_dump.dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil, 'dump failed' end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil, 'unexpected size_t ' .. tostring(sizet) end
   local len = 0
   for k = sizet, 1, -1 do len = len * 256 + d:byte(12 + k) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil, 'empty body' end
   local h = 5381
   for k = 1, #body do
      h = (h * 33 + body:byte(k)) % 4294967296
   end
   return string.format('%08x:%d', h, #body)
end

local function _basename(short_src)
   local s = tostring(short_src):gsub('\\', '/')
   return (s:match('([^/]+)%.lua$') or s) .. '.lua'
end

local function _pin(fn, name)
   local p = PINS[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(_basename(d.short_src) == SRC and d.linedefined == p[1] and d.lastlinedefined == p[2],
      name .. ' drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = V630L.body_hash(fn)
   assert(h == p[3], name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. p[3])
end

-- No raw Lua method other than start_hunt/_create_egg may name _create_egg (its dump carries the constant).
local function _assert_single_producer(C)
   for k, v in pairs(C) do
      if type(v) == 'function' and k ~= 'start_hunt' and k ~= '_create_egg' and debug.getinfo(v, 'S').what ~= 'C' then
         _body_dump = _body_dump or require('lib.body_dump')
         local ok, d = pcall(_body_dump.dump, v)
         assert(ok and type(d) == 'string', 'method ' .. tostring(k) .. ' cannot be inspected')
         assert(not d:find('_create_egg', 1, true), 'method ' .. tostring(k) .. ' calls _create_egg')
      end
   end
end

local function _is_cell(sv)
   if V630L._cell_active then return true end
   return sv._aoc_v630_cell == true
end

-- Repairs a sparse list before a real consumption; returns what it found.
function V630L._repair(self, options)
   _c.calls = _c.calls + 1
   if type(options) ~= 'table' or options.entity == nil then
      _c.no_entity = _c.no_entity + 1
      return 'no_entity'
   end
   local sv = self._sv
   if type(sv) ~= 'table' or type(sv.eggs) ~= 'table' then
      _c.no_list = _c.no_list + 1
      return 'no_list'
   end
   local list = sv.eggs
   local entity = options.entity
   local count, maxk, pos = 0, 0, nil
   for k, v in pairs(list) do
      if type(k) ~= 'number' or k < 1 or k % 1 ~= 0 then
         _c.foreign = _c.foreign + 1
         return 'foreign'
      end
      count = count + 1
      if k > maxk then maxk = k end
      -- the shipped comparison, in the shipped pairs order, stopping at the first match like :78-79
      if pos == nil and v == entity then pos = k end
   end
   if pos == nil then
      _c.no_match = _c.no_match + 1
      return 'no_match'
   end
   if maxk == count then
      _c.already_dense = _c.already_dense + 1
      return 'dense'
   end
   local store = self.__saved_variables
   if store == nil then
      _c.no_store = _c.no_store + 1
      return 'no_store'
   end
   -- What the shipped remove/insert would do at this key on the sparse list (recorded, not acted on).
   local border = #list
   local kind = options.transformed_form and 'reveal' or 'collection'
   local stock
   if pos > border then
      stock = (kind == 'collection') and 'no-op remove, egg stays listed' or 'in-place replace'
   else
      stock = (kind == 'collection') and 'shifting remove' or 'shift and re-insert at a re-measured border'
   end
   local keys = {}
   for k in pairs(list) do keys[#keys + 1] = k end
   table.sort(keys)
   local dense = {}
   for i = 1, #keys do dense[i] = list[keys[i]] end
   _c.repair_attempts = _c.repair_attempts + 1
   -- Preflight: a throwing mark propagates while the original field is still in place.
   store:mark_changed()
   if not (rawequal(self._sv, sv) and rawequal(sv.eggs, list)) then
      _c.identity_changed = _c.identity_changed + 1
      return 'identity_changed'
   end
   sv.eggs = dense
   if pos > border and kind == 'collection' then
      _c.stale_avoided = _c.stale_avoided + 1
   elseif pos <= border and kind == 'reveal' then
      _c.reinsert_avoided = _c.reinsert_avoided + 1
   end
   if _is_cell(sv) then
      _c.cell_repaired = _c.cell_repaired + 1
   else
      _c.repaired = _c.repaired + 1
      if _c.delivered == 0 then
         _c.delivered = 1
         log:always('V630 DELIVERED #1 a legacy sparse Firstbloom egg list was made dense before a real %s (key %d, stock border %d: %s; %d eggs, highest key %d; same references, positions and deadline)',
            kind, pos, border, stock, count, maxk)
      end
   end
   return 'repaired'
end

function V630L._wrap(C)
   assert(type(C) == 'table', 'EggHunt missing')
   assert(rawget(C, MARK) == nil, 'already patched')
   -- Every guard runs before the first write: no partial install.
   _pin(rawget(C, 'start_hunt'), 'start_hunt')
   _pin(rawget(C, '_resolve_interaction'), '_resolve_interaction')
   _pin(rawget(C, '_end_hunt'), '_end_hunt')
   assert(type(rawget(C, '_create_egg')) == 'function', '_create_egg missing')
   _assert_single_producer(C)
   local old_resolve = rawget(C, '_resolve_interaction')
   C[MARK] = true
   C._resolve_interaction = function(self, options)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old_resolve(self, options)
      end
      V630L._repair(self, options)
      return old_resolve(self, options)
   end
end

local function _install()
   local C = radiant.mods.require(MODULE)
   assert(type(C) == 'table', 'EggHunt class missing')
   V630L._wrap(C)
end

function V630L.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v630_legacy_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   local gate = radiant.util.get_config('v630_legacy_fix', nil)
   if gate == false then
      log:always('PATCH v630_legacy_fix SKIPPED (kill switch mods.aoc.v630_legacy_fix=false)')
      return
   end
   -- default on since its fix/control cells (C720): only the explicit kill switch above skips
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v630_legacy_fix SKIPPED (ACE not present)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v630_legacy_fix %s', ok and 'INSTALLED (a sparse Firstbloom egg list is made dense before a real collection or reveal; same references, positions, count and deadline; producer unchanged; MP delegates to stock)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v630_legacy', _c) end)
   end
end

return V630L
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 923fa372
