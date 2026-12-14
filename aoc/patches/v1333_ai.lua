--[[
   AI-side recurring work, Codex G-1348 (CR-619). Four behaviour-identical fixes, each with its own kill switch,
   INSTALLED/SKIPPED row, MPGate.latched_for first and one bounded receipt (never in a cell). The V-1336, V-1337 and
   V-1340 replicas are the reference bodies with the one edit named here (generated from the files and lines in each
   PIN); offline, tools/tests/v1333_ai.test.lua runs every installed method against the real body.
   V-1333 (v1333_fix) ItemSearch:__init (item_search.lua 9-31) and IpfSearch:__init (ipf_search.lua 7-33) read the
     start location into a local only a comment uses. The real constructors still run (ipf_search.lua's NEXT_ID and
     both files' loggers are file locals a replica cannot share): they are handed NO_START, whose get_start_location
     does nothing, and the real handle is written to the same field before the wrapper returns. Only a native handle
     (userdata) takes this path; any other handle keeps the original call. BfsSearch logs its start and is untouched.
   V-1336 (v1336_fix) RunPickupEffect:run (run_pickup_effect_action.lua 19-32) and RunPutdownEffect:run
     (run_putdown_effect_action.lua 23-36): the height difference is taken from the two y values instead of a temporary
     Point3 when both points carry the Point3 metatable; any other pair keeps the subtraction.
   V-1337 (v1337_fix) AIComponent:_on_backpack_changed (ai_component.lua 722-730) looks the storage component up once.
     AIComponent:start (stock, or V-943's replica) hands self._on_backpack_changed to its two storage listeners when an
     AI starts, so the class method is replaced at install; an AI started earlier keeps stock's callback.
   V-1340 (v1340_fix) PostureComponent:_sort_postures (posture_component.lua 33-37) leaves a list of zero or one entries
     alone; from two entries it sorts as stock (Lua's sort is not stable, so the call itself is kept there).
]]
local MPGate = require 'lib.mp_gate'
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1333'))

local V = {}
local _installed = false
local _c = { item_inits = 0, ipf_inits = 0, start_reads_saved = 0, foreign_handles = 0,
             pickups = 0, putdowns = 0, subs_saved = 0, other_points = 0,
             backpack_calls = 0, storage_reads_saved = 0, posture_sorts = 0, sorts_saved = 0,
             delivered_v1333 = 0, delivered_v1336 = 0, delivered_v1337 = 0, delivered_v1340 = 0 }
V.counters = _c
V._cell_active = false
V.on = {}
local ORIG = {}
V.orig = ORIG

local latched_for = MPGate.latched_for
local getmetatable = getmetatable
local P3MT = nil   -- the Point3 metatable, read at install

local DKEY = { v1333 = 'delivered_v1333', v1336 = 'delivered_v1336', v1337 = 'delivered_v1337', v1340 = 'delivered_v1340' }
local function _receipt(key, msg)
   local d = DKEY[key]
   if V._cell_active or _c[d] ~= 0 then return end
   _c[d] = 1
   pcall(function() log:always('%s DELIVERED #1 %s', key:upper(), msg) end)
end
local function _pin(fn, file, first, last)
   local info = type(fn) == 'function' and debug.getinfo(fn, 'S') or nil
   if not info then return false, 'not a function' end
   local src = tostring(info.short_src or ''):lower():gsub('\\', '/')
   if not src:find(file, 1, true) or info.linedefined ~= first or info.lastlinedefined ~= last then
      return false, src .. ':' .. tostring(info.linedefined) .. '-' .. tostring(info.lastlinedefined)
   end
   return true
end

-- V-1333: item_search.lua 9-31 and ipf_search.lua 7-33 run unchanged, handed NO_START in place of the native handle
local NO_START = {}
function NO_START.get_start_location() end

local function F1333_item(self, entity, item_finder, description, filter_key, ignore_leases, owner_player_id, dtor)
   if latched_for('v1333_fix') then
      return ORIG.v1333_item(self, entity, item_finder, description, filter_key, ignore_leases, owner_player_id, dtor)
   end
   if type(item_finder) ~= 'userdata' then
      _c.foreign_handles = _c.foreign_handles + 1
      return ORIG.v1333_item(self, entity, item_finder, description, filter_key, ignore_leases, owner_player_id, dtor)
   end
   ORIG.v1333_item(self, entity, NO_START, description, filter_key, ignore_leases, owner_player_id, dtor)
   self._item_finder = item_finder
   _c.item_inits = _c.item_inits + 1
   _c.start_reads_saved = _c.start_reads_saved + 1
   if _c.delivered_v1333 == 0 then _receipt('v1333', 'a new search was built without reading a start location nothing used') end
end

local function F1333_ipf(self, entity, pathfinder, description, filter_key, ignore_leases, owner_player_id, on_destroy_cb, exhausted_callback)
   if latched_for('v1333_fix') then
      return ORIG.v1333_ipf(self, entity, pathfinder, description, filter_key, ignore_leases, owner_player_id, on_destroy_cb, exhausted_callback)
   end
   if type(pathfinder) ~= 'userdata' then
      _c.foreign_handles = _c.foreign_handles + 1
      return ORIG.v1333_ipf(self, entity, pathfinder, description, filter_key, ignore_leases, owner_player_id, on_destroy_cb, exhausted_callback)
   end
   ORIG.v1333_ipf(self, entity, NO_START, description, filter_key, ignore_leases, owner_player_id, on_destroy_cb, exhausted_callback)
   self._pathfinder = pathfinder
   _c.ipf_inits = _c.ipf_inits + 1
   _c.start_reads_saved = _c.start_reads_saved + 1
   if _c.delivered_v1333 == 0 then _receipt('v1333', 'a new search was built without reading a start location nothing used') end
end

-- V-1336: run_pickup_effect_action.lua 19-32 (and its effect table), the height from the two y values
local pickup_effect_names = {
   [0] = 'carry_pickup',
   [1] = 'carry_pickup_mid',
   [2] = 'carry_pickup_high',
   default = 'carry_pickup',
}
local function F1336_pickup(self, ai, entity, args)
   if latched_for('v1336_fix') then return ORIG.v1336_pickup(self, ai, entity, args) end
   _c.pickups = _c.pickups + 1
   local entity_location = radiant.entities.get_world_grid_location(entity)
   if not entity_location then
      return
   end

   -- V-1336: the same height difference without a temporary Point3 (any other point type keeps the subtraction)
   local location = args.location
   local dy
   if getmetatable(location) == P3MT and getmetatable(entity_location) == P3MT then
      dy = location.y - entity_location.y
      _c.subs_saved = _c.subs_saved + 1
      if _c.delivered_v1336 == 0 then _receipt('v1336', 'a pickup or putdown took its height difference without a temporary Point3') end
   else
      dy = (location - entity_location).y
      _c.other_points = _c.other_points + 1
   end
   local effect_name = pickup_effect_names[dy] or pickup_effect_names.default
   if not effect_name then
      ai:abort(string.format('%s at %s cannot reach %s', tostring(entity), tostring(entity_location), tostring(args.location)))
   end

   ai:execute('stonehearth:run_effect', { effect = effect_name })
end

-- V-1336: run_putdown_effect_action.lua 23-36 (and its effect table), the height from the two y values
local putdown_effect_names = {
   [0] = 'carry_putdown',
   [1] = 'carry_putdown_mid',
   [2] = 'carry_putdown_high',
   default = 'carry_putdown'
}
local function F1336_putdown(self, ai, entity, args)
   if latched_for('v1336_fix') then return ORIG.v1336_putdown(self, ai, entity, args) end
   _c.putdowns = _c.putdowns + 1
   local entity_location = radiant.entities.get_world_grid_location(entity)
   if not entity_location then
      return
   end

   -- V-1336: the same height difference without a temporary Point3 (any other point type keeps the subtraction)
   local location = args.location
   local dy
   if getmetatable(location) == P3MT and getmetatable(entity_location) == P3MT then
      dy = location.y - entity_location.y
      _c.subs_saved = _c.subs_saved + 1
      if _c.delivered_v1336 == 0 then _receipt('v1336', 'a pickup or putdown took its height difference without a temporary Point3') end
   else
      dy = (location - entity_location).y
      _c.other_points = _c.other_points + 1
   end
   local effect_name = args.effect_name or putdown_effect_names[dy] or putdown_effect_names.default
   if not effect_name then
      ai:abort(string.format('%s at %s cannot reach %s', tostring(entity), tostring(entity_location), tostring(args.location)))
   end

   ai:execute('stonehearth:run_effect', { effect = effect_name })
end

-- V-1337: ai_component.lua 722-730, the storage component looked up once
local function F1337(self)
   if latched_for('v1337_fix') then return ORIG.v1337(self) end
   _c.backpack_calls = _c.backpack_calls + 1
   -- V-1337: one lookup (stock looked the component up a second time to ask is_full)
   local storage = self._entity:get_component('stonehearth:storage')
   local is_full = storage and storage:is_full()
   if storage then
      _c.storage_reads_saved = _c.storage_reads_saved + 1
      if _c.delivered_v1337 == 0 then _receipt('v1337', 'a backpack change looked its storage component up once') end
   end

   if is_full ~= self._backpack_full then
      self._log:detail('backpack changed!  (is full? %s)', is_full)
      self:set_entity_state_is_stale(true)
      self._backpack_full = is_full
   end
end

-- V-1340: posture_component.lua 33-37, no sort below two entries
local function F1340(self)
   if latched_for('v1340_fix') then return ORIG.v1340(self) end
   _c.posture_sorts = _c.posture_sorts + 1
   -- V-1340: table.sort compares and moves nothing below two entries (a non-table still reaches stock's error)
   local postures = self._requested_postures
   if type(postures) == 'table' and #postures < 2 then
      _c.sorts_saved = _c.sorts_saved + 1
      if _c.delivered_v1340 == 0 then _receipt('v1340', 'a posture list of one entry was not sorted') end
      return
   end
   table.sort(self._requested_postures, function(a, b)
      return self:_get_posture_priority(a) < self:_get_posture_priority(b)
   end)
end

V.F = { item_init = F1333_item, ipf_init = F1333_ipf, pickup = F1336_pickup, putdown = F1336_putdown, backpack = F1337, posture = F1340 }
V.PINS = {
   v1333_item = { 'stonehearth.components.item_finder.item_search', '__init', 'item_finder/item_search.lua', 9, 31 },
   v1333_ipf = { 'stonehearth.components.pathfinder.ipf_search', '__init', 'pathfinder/ipf_search.lua', 7, 33 },
   v1336_pickup = { 'stonehearth.ai.actions.run_pickup_effect_action', 'run', 'actions/run_pickup_effect_action.lua', 19, 32 },
   v1336_putdown = { 'stonehearth.ai.actions.run_putdown_effect_action', 'run', 'actions/run_putdown_effect_action.lua', 23, 36 },
   v1337 = { 'stonehearth.components.ai.ai_component', '_on_backpack_changed', 'components/ai/ai_component.lua', 722, 730 },
   v1340 = { 'stonehearth.components.posture.posture_component', '_sort_postures', 'posture/posture_component.lua', 33, 37 },
}
local ORDER = { 'v1333_item', 'v1333_ipf', 'v1336_pickup', 'v1336_putdown', 'v1337', 'v1340' }
local INSTALL = { v1333_item = F1333_item, v1333_ipf = F1333_ipf, v1336_pickup = F1336_pickup, v1336_putdown = F1336_putdown, v1337 = F1337, v1340 = F1340 }
local SWITCH = { v1333_item = 'v1333_fix', v1333_ipf = 'v1333_fix', v1336_pickup = 'v1336_fix', v1336_putdown = 'v1336_fix', v1337 = 'v1337_fix', v1340 = 'v1340_fix' }
local TEXT = {
   v1333_fix = 'a new item search or item path search no longer reads a start location only a comment uses; same searches',
   v1336_fix = 'a pickup or putdown takes its height difference from two numbers, not a temporary Point3; same effects',
   v1337_fix = 'a backpack change looks the storage component up once, not twice; same state and notices',
   v1340_fix = 'a posture list of zero or one entries is not sorted; same order and events',
}

-- the Point3 metatable: shared by two Point3 values and not by a Point3f, else an error
local function _point3_mt()
   local P3 = _radiant.csg.Point3
   local a, b = P3(0, 0, 0), P3(1, 2, 3)
   local mt = getmetatable(a)
   assert(type(mt) == 'table' and rawequal(getmetatable(b), mt), 'Point3 values do not share one metatable')
   local P3f = _radiant.csg.Point3f
   if P3f ~= nil then
      local okf, q = pcall(P3f, 0.5, 0, 0)
      assert(not (okf and rawequal(getmetatable(q), mt)), 'Point3f shares the Point3 metatable')
   end
   return mt
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   local keys = { 'v1333_fix', 'v1336_fix', 'v1337_fix', 'v1340_fix' }
   if radiant.util.get_config('patches_enabled', true) == false then
      for _, k in ipairs(keys) do log:always('PATCH %s SKIPPED (patches disabled -- baseline mode)', k) end
      return
   end
   local want, err = {}, {}
   for _, k in ipairs(keys) do want[k] = radiant.util.get_config(k, true) ~= false end
   if want.v1336_fix then
      local ok, mt = pcall(_point3_mt)
      if ok then P3MT = mt else err.v1336_fix = tostring(mt) end
   end
   -- all parts of one switch or none (V-1333 and V-1336 have two bodies each)
   local plan = {}
   for _, id in ipairs(ORDER) do
      local k = SWITCH[id]
      if want[k] and not err[k] then
         local ok, why = pcall(function()
            local P = V.PINS[id]
            local C = radiant.mods.require(P[1])
            assert(type(C) == 'table', 'class missing')
            local f = rawget(C, P[2])
            local okp, got = _pin(f, P[3], P[4], P[5])
            assert(okp, P[2] .. ' is not the pinned body ' .. P[3] .. ':' .. P[4] .. '-' .. P[5] .. ' (read ' .. tostring(got) .. ')')
            plan[#plan + 1] = { id = id, C = C, name = P[2], f = f }
         end)
         if not ok then err[k] = tostring(why) end
      end
   end
   for _, p in ipairs(plan) do
      local k = SWITCH[p.id]
      if not err[k] then
         ORIG[p.id] = p.f
         p.C[p.name] = INSTALL[p.id]
         V.on[k] = true
      end
   end
   for _, k in ipairs(keys) do
      if not want[k] then
         log:always('PATCH %s SKIPPED (kill switch mods.aoc.%s=false)', k, k)
      elseif err[k] then
         log:always('PATCH %s SKIPPED err=%s', k, err[k])
      else
         log:always('PATCH %s INSTALLED (%s)', k, TEXT[k])
      end
   end
   pcall(function() require('lib.perf_counters').register('v1333', _c) end)
end

function V.state()
   local o = {}
   for k, v in pairs(_c) do o[k] = v end
   for k, v in pairs(V.on) do o['on_' .. k] = v and 1 or 0 end
   return o
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 6314c516
