--[[
   V-698 (gate v698_fix, default on; kill switch mods.aoc.v698_fix=false; server; SP and MP-host through MPGate).
   The four permanent place/build TYPE tasks are fed to every worker (task_feeder.lua:10-22). Each time a worker's
   frame re-thinks, its TaskAction starts the task's child frame one game loop later (task_action.lua:168-177, :54-122);
   while the town's request table for that leaf is exactly empty the leaf gives no think output, only re-reads the
   empty table, which leaves its type cursor at nil, and waits for the town's changed event (ACE
   place_item_type_on_structure_2.lua:118-204 and its three siblings; V-450 has already disarmed the empty restart
   poll). The census (v698_census) measured these empty child starts and stops: 5 502 in 628 s in Sumter (0.30 ms/s
   for the starts alone) and ready_on_empty = 0 in every run.
   Fix: at that deferred start, for exactly these four activities, a TaskAction whose table is empty does not start
   its child frame; it listens to the same town event the leaf listens to (registered at the same moment the leaf's
   listener would be, so wake order across workers is unchanged) and, when it fires, runs the composed
   _start_stop_thinking again, which starts the child exactly as stock does once the table holds an entry. The leaf's
   cursor is reset at its next start_thinking as the skipped empty runs would have reset it. Any other activity, an
   unknown tag, a missing town, a thinking or stopping action, V-450 not active, a drifted body, or MP goes the
   composed chain unchanged. Installed after V-160/V-172/V-533 and before the V-698 census.
]]

local MPGate = require 'lib.mp_gate'

local V698F = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v698'))
local _installed = false
local _c = { rests = 0, wakes = 0, wake_started = 0, wake_still_empty = 0, stale = 0, left = 0, destroyed = 0,
             cursor_resets = 0, mp = 0, faults = 0, delivered = 0 }
V698F.counters = _c
V698F._cell_active = false
local KEY = '_aoc_v698_rest'
local NO_TAG = '__NO_PLACEMENT_TAG__'   -- ace_town.lua:13

-- activity -> the leaf's table, tag and changed event (ace_town.lua:1072-1096); pins as in v698_census.lua
local ACTS = {
   ['stonehearth:place_item_type_on_structure_2'] = { ledger = '_placement_tasks', tagged = false,
      event = 'stonehearth:town:place_item_types_changed', mod = 'stonehearth.ai.actions.place_item_type_on_structure_2',
      start = { 'place_item_type_on_structure_2.lua', 193, 204, 'aaff6ad6:694' } },
   ['stonehearth_ace:place_item_type_tag_on_structure'] = { ledger = '_placement_tasks', tagged = true,
      event = 'stonehearth:town:place_item_types_changed', mod = 'stonehearth_ace.ai.actions.place_item_type_tag_on_structure',
      start = { 'place_item_type_tag_on_structure.lua', 199, 211, '36f969bd:783' } },
   ['stonehearth_ace:build_item_type_on_structure'] = { ledger = '_build_placement_tasks', tagged = false,
      event = 'stonehearth_ace:town:build_item_types_changed', mod = 'stonehearth_ace.ai.actions.build_item_type_on_structure',
      start = { 'build_item_type_on_structure.lua', 192, 203, '805ee891:698' } },
   ['stonehearth_ace:build_item_type_tag_on_structure'] = { ledger = '_build_placement_tasks', tagged = true,
      event = 'stonehearth_ace:town:build_item_types_changed', mod = 'stonehearth_ace.ai.actions.build_item_type_tag_on_structure',
      start = { 'build_item_type_tag_on_structure.lua', 197, 209, 'ce047934:787' } },
}
local TOWN_PINS = {
   get_requested_placement_tasks = { 'ace_town.lua', 1072, 1074, '8d7673d0:218' },
   get_requested_build_placement_tasks = { 'ace_town.lua', 1076, 1078, '39442643:248' },
   request_placement_task = { 'ace_town.lua', 1080, 1085, 'f1ab8ad1:571' },
   request_build_placement_task = { 'ace_town.lua', 1091, 1096, '5c45965b:581' },
   _request_placement_task = { 'ace_town.lua', 1102, 1134, '213a0c21:1631' },
}
-- the composed TaskAction._start_stop_thinking owners this rest may sit on (v698_census.lua OWNERS.sst)
local SST_OWNERS = {
   { 'task_action.lua', 54, 122, '65897150:3419' }, { 'v160_wins.lua', 101, 143, 'a7b8592b:1993' },
   { 'v172_fix.lua', 296, 314, 'b2f8a4d8:859' }, { 'v533_finitewake.lua', 198, 207, '39deb30e:578' },
}

local _hash
local function _matches(fn, pin)
   if type(fn) ~= 'function' then return false end
   local d = debug.getinfo(fn, 'S')
   local base = (tostring(d.short_src):gsub('\\', '/'):match('([^/]+)%.lua$') or '') .. '.lua'
   return base == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and _hash(fn) == pin[4]
end

-- leaf flags: a rest skipped at least one empty run of this worker's leaf, so its next start resets the cursor
local _skipped = {}
local function _flag_key(entity_id, activity, tag) return entity_id .. '|' .. activity .. '|' .. (tag or '') end

-- the table the leaf reads, exactly empty: returns town, event, flag key; nil for every other state
function V698F.empty_table(self, A)
   local args = rawget(self, '_args')
   local tag = nil
   if A.tagged then
      tag = type(args) == 'table' and args.placement_tag or nil
      if type(tag) ~= 'string' then return nil end
   end
   local entity = rawget(self, '_entity')
   if entity == nil or not entity:is_valid() then return nil end
   local pid = radiant.entities.get_work_player_id(entity)
   local town = pid ~= nil and stonehearth.town:get_town(pid) or nil
   if not town then return nil end
   local tasks = rawget(town, A.ledger)
   if type(tasks) ~= 'table' then return nil end
   local b = tasks[tag or NO_TAG]
   if b ~= nil and next(b) ~= nil then return nil end
   return town, A.event .. (tag and (':' .. tag) or ''), _flag_key(entity:get_id(), rawget(self, '_activity'), tag)
end

local function _leave(self, rec)
   rawset(self, KEY, nil)
   local ok = pcall(function() rec.listener:destroy() end)
   if not ok then _c.faults = _c.faults + 1 end
end

local function _receipt()
   if V698F._cell_active or _c.delivered > 0 then return end
   _c.delivered = 1
   log:always('V698 DELIVERED #1 a place/build type task rested while its request table was empty (%d child starts skipped) and its town request woke it', _c.rests)
end

-- An event that leaves the table empty keeps the rest on the same listener, as the stock leaf only re-reads the empty
-- table then; no listener is added during the event's own dispatch.
local function _wake(self, rec)
   if rawget(self, KEY) ~= rec then
      _c.stale = _c.stale + 1
      return
   end
   local A = ACTS[rawget(self, '_activity')]
   if A and V698F.empty_table(self, A) ~= nil then
      _c.wake_still_empty = _c.wake_still_empty + 1
      return
   end
   _leave(self, rec)
   _c.wakes = _c.wakes + 1
   if rawget(self, '_entity') == nil then return end   -- destroyed meanwhile
   self:_start_stop_thinking()
   if rawget(self, '_thinking') then
      _c.wake_started = _c.wake_started + 1
      _receipt()
   end
end

-- true when this call rests instead of starting the child frame
local function _rest(self)
   if not rawget(self, '_should_think') or rawget(self, '_thinking') then return false end
   local A = ACTS[rawget(self, '_activity')]
   if not (A and A.ok) then return false end
   local task = rawget(self, '_task')
   if not task or not task:__action_can_start_thinking(self) then return false end
   local town, event, fkey = V698F.empty_table(self, A)
   if not town then return false end
   local rec = {}
   rec.listener = radiant.events.listen(town, event, function() _wake(self, rec) end)
   rawset(self, KEY, rec)
   _skipped[fkey] = true
   _c.rests = _c.rests + 1
   return true
end

local function _install()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
   local V450 = require 'patches.v450_fix'   -- not a tail call: env.lua resolves the requiring module from this frame
   assert(type(V450) == 'table' and V450.active == true, 'V-450 not active (its disarmed empty poll is part of the equivalence)')
   local V785 = require 'patches.v785_catalog'
   assert(type(V785) == 'table' and type(V785.body_hash) == 'function', 'V785 body hash missing')
   _hash = V785.body_hash
   local Town = radiant.mods.require('stonehearth.services.server.town.town')
   assert(type(Town) == 'table', 'Town missing')
   for name, pin in pairs(TOWN_PINS) do
      assert(_matches(rawget(Town, name), pin), 'Town.' .. name .. ' drifted from ACE 0.9.6.22')
   end
   local TA = radiant.mods.require('stonehearth.services.server.tasks.task_action')
   assert(type(TA) == 'table', 'TaskAction missing')
   assert(rawget(TA, '_aoc_v698f') == nil, 'already patched')
   local prev_sst = rawget(TA, '_start_stop_thinking')
   local owned = false
   for _, pin in ipairs(SST_OWNERS) do
      if _matches(prev_sst, pin) then owned = true end
   end
   assert(owned, '_start_stop_thinking is not the known composition')
   local dname = type(rawget(TA, '__user_destroy')) == 'function' and '__user_destroy' or 'destroy'
   local prev_destroy = TA[dname]
   assert(type(prev_destroy) == 'function', 'destroy slot missing')
   -- leaves: stock start_thinking bodies; their start is wrapped to apply the skipped empty runs' cursor reset
   local leaves = {}
   for activity, A in pairs(ACTS) do
      local f = radiant.mods.require(A.mod)
      local C = type(f) == 'table' and (rawget(f, '_base_action') or f) or nil
      if type(C) == 'table' and _matches(rawget(C, 'start_thinking'), A.start) then
         leaves[activity] = C
      end
   end
   assert(next(leaves) ~= nil, 'no leaf at its pinned shape')
   TA._aoc_v698f = true
   for activity, C in pairs(leaves) do
      local A = ACTS[activity]
      A.ok = true
      local orig = C.start_thinking
      C.start_thinking = function(self, ai, entity, args)
         local ok = pcall(function()
            local tag = A.tagged and type(args) == 'table' and args.placement_tag or nil
            local k = _flag_key(entity:get_id(), activity, tag)
            if _skipped[k] then
               _skipped[k] = nil
               self._item_type_cursor = nil
               _c.cursor_resets = _c.cursor_resets + 1
            end
         end)
         if not ok then _c.faults = _c.faults + 1 end
         return orig(self, ai, entity, args)
      end
   end
   TA._start_stop_thinking = function(self, ...)
      local rec = rawget(self, KEY)
      if rec then
         _leave(self, rec)
         _c.left = _c.left + 1
      end
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return prev_sst(self, ...)
      end
      local ok, rested = pcall(_rest, self)
      if not ok then
         _c.faults = _c.faults + 1
         log:error('V698 rest fault: %s', tostring(rested))
      elseif rested then
         return
      end
      return prev_sst(self, ...)
   end
   TA[dname] = function(self, ...)
      local rec = rawget(self, KEY)
      if rec then
         _leave(self, rec)
         _c.destroyed = _c.destroyed + 1
      end
      return prev_destroy(self, ...)
   end
   local n = 0
   for _ in pairs(leaves) do n = n + 1 end
   return n
end

function V698F.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v698_fix', true) == false then
      log:always('PATCH v698_fix SKIPPED (kill switch mods.aoc.v698_fix=false)')
      return
   end
   local ok, n = pcall(_install)
   if not ok then
      log:always('PATCH v698_fix SKIPPED err=%s', tostring(n))
      return
   end
   pcall(function() require('lib.perf_counters').register('v698', _c) end)
   log:always('PATCH v698_fix INSTALLED (%d place/build type leaves rest while their request table is empty)', n)
end

return V698F
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a6f31b20
