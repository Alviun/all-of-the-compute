--[[
   Two open findings closed by narrow guards outside pinned bodies (2026-12-11), each with its own kill switch
   (default on); server, MPGate first. Every other call reaches the body unchanged; a pin that does not match leaves
   that body alone (SKIPPED with the reason).

   V-1541 v1541_fix  stock JobComponent:reset_to_default_combat_stance (job_component.lua:518-527) retries every 20 ms
          of real time while the job JSON is not loaded, without a limit. An animal or NPC with a job component and no
          job file that the town owned when it was killed reaches it through _on_kill_event -> demote (:550-554, ACE
          :386-397), and once the figure is destroyed the file never comes: 20 retries a second for the rest of the
          session, the closure holding the component. A call without a job JSON for a figure that no longer exists now
          returns without a new timer (there is no stance to set); a living figure keeps the body's retry. The retry
          calls the method through the class, so a loop already running stops at its next turn.
   V-1372 v1372_fix  ACE's PickupItemTypeFromBackpack:run (ace_pickup_item_type_from_backpack_action.lua:9-36): with
          ignore_missing, an item chosen in thinking that left the backpack before the run makes the action return
          empty-handed (:28-31); ACE's fill_storage_from_backpack then walks to the storage, drops nothing and still
          sends stonehearth_ace:restocked_item, which ACE counts as a restock. The copy below is ACE's body with that
          branch changed: the next item in the real backpack that passes the filter is taken and carried instead; with
          none left the action aborts as ACE's own branch without ignore_missing does (no empty walk, no receipt).
]]

local MPGate = require 'lib.mp_gate'

local G = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1541'))

local _installed = false
local _c = { stance_stopped = 0,
             pickup_next = 0, pickup_abort = 0, pickup_runs = 0, mp = 0, faults = 0,
             delivered_1541 = 0, delivered_1372 = 0 }
G.counters = _c
G._cell_active = false

G.PIN = {
   v1541 = { 'stonehearth/components/job/job_component.lua', 518, 527, 'f032e4f7:537' },
   v1372 = { 'stonehearth_ace/monkey_patches/ace_pickup_item_type_from_backpack_action.lua', 9, 36, '60d2da65:1205' },
}

G._deps = {
   body_hash = function(fn) return require('patches.thought_icon_guard').body_hash(fn) end,
}

local function _pinned(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = G._deps.body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end
G._pinned = _pinned

local function _delivered(n, text, ...)
   if G._cell_active or _c['delivered_' .. n] ~= 0 then return end
   _c['delivered_' .. n] = 1
   local args = { ... }
   pcall(function() log:always('V' .. n .. ' DELIVERED #1 ' .. text, unpack(args)) end)
end

local function _mp()
   if MPGate.latched() then
      _c.mp = _c.mp + 1
      return true
   end
   return false
end

------------------------------------------------------------------------------------------------------------ V-1541
local function _gone(entity)
   if entity == nil then return true end
   local ok, valid = pcall(function() return entity:is_valid() end)
   return ok and not valid
end

function G.wrap_stance(orig)
   return function(self, ...)
      if not self._job_json and not _mp() and _gone(self._entity) then
         _c.stance_stopped = _c.stance_stopped + 1
         _delivered(1541, 'a destroyed figure without a job file stopped retrying its combat stance (the body retried every 20 ms for the rest of the session)')
         return
      end
      return orig(self, ...)
   end
end

function G.install_stance(C)
   assert(type(C) == 'table' and rawget(C, '_aoc_v1541') == nil, 'JobComponent missing or already patched')
   local fn = rawget(C, 'reset_to_default_combat_stance')
   local ok, why = _pinned(fn, G.PIN.v1541)
   assert(ok, 'reset_to_default_combat_stance is not the pinned body: ' .. tostring(why))
   rawset(C, '_aoc_v1541', true)
   C.reset_to_default_combat_stance = G.wrap_stance(fn)
end

------------------------------------------------------------------------------------------------------------ V-1372
-- ACE's run (ace_pickup_item_type_from_backpack_action.lua:9-36) with the ignore_missing branch changed
local function pickup_run(self, ai, entity, args)
   -- first check if we actually have the item in our storage; if not, ignore the action
   -- because apparently we can't interact with ai.CURRENT once the action is already running!
   if not self._item:is_valid() then
      ai:abort('item in backpack destroyed')
   end

   local owner_player_id = args.owner_player_id
   if args.keep_item_player_id then
      owner_player_id = self._item:get_player_id()
   end

   if stonehearth.ai:prepare_to_pickup_item(ai, entity, self._item, owner_player_id) then
      return
   end
   assert(not radiant.entities.get_carrying(entity))

   local storage_component = entity:get_component('stonehearth:storage')
   local item = storage_component:remove_item(self._item:get_id(), nil, owner_player_id)
   if not item then
      if args.ignore_missing then
         -- V-1372: the chosen item left the backpack; carry the next one the filter accepts, or stop without a receipt
         local filter_fn = args.filter_fn
         for id, other in pairs(storage_component:get_items()) do
            if other and other:is_valid() and (not filter_fn or filter_fn(other)) then
               local got = storage_component:remove_item(id, nil, owner_player_id)
               if got then
                  _c.pickup_next = _c.pickup_next + 1
                  _delivered(1372, 'a restock whose chosen item left the backpack carried the next matching item instead of an empty trip and a false receipt')
                  stonehearth.ai:pickup_item(ai, entity, got, nil, owner_player_id)
                  return
               end
            end
         end
         _c.pickup_abort = _c.pickup_abort + 1
         _delivered(1372, 'a restock whose chosen item left the backpack stopped without an empty trip and a false receipt')
         ai:abort('no item left in backpack for this restock')
         return
      else
         ai:abort('failed to pull item out of backpack')
      end
   end
   stonehearth.ai:pickup_item(ai, entity, self._item, nil, owner_player_id)
end
G._pickup_run = pickup_run

function G.wrap_pickup(orig)
   return function(self, ai, entity, args, ...)
      if _mp() then return orig(self, ai, entity, args, ...) end
      _c.pickup_runs = _c.pickup_runs + 1
      return pickup_run(self, ai, entity, args)
   end
end

function G.install_pickup(C)
   assert(type(C) == 'table' and rawget(C, '_aoc_v1372') == nil, 'PickupItemTypeFromBackpack missing or already patched')
   local fn = rawget(C, 'run')
   local ok, why = _pinned(fn, G.PIN.v1372)
   assert(ok, 'run is not ACE\'s pinned body: ' .. tostring(why))
   rawset(C, '_aoc_v1372', true)
   C.run = G.wrap_pickup(fn)
end

---------------------------------------------------------------------------------------------------------- install
local KEYS = { 'v1541_fix', 'v1372_fix' }

local function _one(key, what, fn)
   if radiant.util.get_config(key, true) == false then
      log:always('PATCH %s SKIPPED (kill switch mods.aoc.%s=false)', key, key)
      return
   end
   local ok, err = pcall(fn)
   if ok then
      log:always('PATCH %s INSTALLED (%s%s)', key, what, err and ('; ' .. tostring(err)) or '')
   else
      log:always('PATCH %s SKIPPED err=%s', key, tostring(err))
   end
end

local function _req(path) return radiant.mods.require(path) end

function G.state()
   local s = {}
   for k, v in pairs(_c) do s[k] = v end
   return s
end

function G._reset()
   _installed = false
   for k in pairs(_c) do _c[k] = 0 end
end

function G.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      for _, key in ipairs(KEYS) do log:always('PATCH %s SKIPPED (patches disabled -- baseline mode)', key) end
      return
   end
   _one('v1541_fix', 'a destroyed figure without a job file stops retrying its combat stance', function()
      G.install_stance(_req('stonehearth.components.job.job_component'))
   end)
   if radiant.util.get_config('v1372_fix', true) ~= false and rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v1372_fix SKIPPED (ACE not present)')   -- the game's own pickup has no ignore_missing
   else
      _one('v1372_fix', 'a restock whose chosen item left the backpack carries the next matching item or stops without a false receipt', function()
         G.install_pickup(_req('stonehearth.ai.actions.pickup_item_type_from_backpack_action'))
      end)
   end
   pcall(function() require('lib.perf_counters').register('v1541', _c) end)
end

return G
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b104567a
