--[[
   AOC lifecycle carriers for V-471 (Firepit parent trace) and V-472
   (TownBonusGranter player-id trace). Both findings are green: the source
   shows destroy() leaves the trace handle, and the open question is whether
   the engine auto-releases such traces or whether a destroyed component can
   be called back (resurrection). These tests answer exactly that:

     component destroyed via entity:remove_component -> entity kept alive ->
     the traced property changes -> does the dead component's callback run?

   Counters are wrap-local on the live class methods (restored afterwards).
   The verdict rows are carriers: resurrection > 0 confirms the finding live,
   0 points at native auto-release (BOM direction). Source-fact assertions
   (the trace field exists after activate) fail loudly on drift.
]]

local Point3 = _radiant.csg.Point3
local log = radiant.log.create_logger('aoc_autotest')

local tests = {}

local function verdict(autotest, name, ok, reason)
   log:always('AOCAUTOTEST TEST %s %s %s', name, ok and 'PASS' or 'FAIL', tostring(reason or ''))
   if ok then autotest:success() else autotest:fail('%s', tostring(reason)) end
end

-- Wrap class methods with counters; returns a restore function.
local function wrap_counters(cls, names)
   local counts, originals = {}, {}
   for _, n in ipairs(names) do
      counts[n] = 0
      originals[n] = cls[n]
      if type(originals[n]) == 'function' then
         local orig = originals[n]
         cls[n] = function(self, ...)
            counts[n] = counts[n] + 1
            return orig(self, ...)
         end
      end
   end
   return counts, function()
      for _, n in ipairs(names) do cls[n] = originals[n] end
   end
end

local function place(uri, x, z, owner)
   local entity = radiant.entities.create_entity(uri, owner and { owner = owner } or nil)
   if owner then radiant.entities.set_player_id(entity, owner) end
   radiant.terrain.place_entity(entity, Point3(x, 1, z), { force_iconic = false })
   return entity
end

-- V-471: firepit component removed, entity re-parented afterwards.
function tests.lifecycle_v471_firepit_trace_after_component_remove(autotest)
   local FC = radiant.mods.require('stonehearth.components.firepit.firepit_component')
   if type(FC) ~= 'table' then return verdict(autotest, 'V471', false, 'firepit class missing') end
   local counts, restore = wrap_counters(FC, { '_startup', '_shutdown' })
   local ok, err = pcall(function()
      local entity = place('stonehearth:decoration:firepit', 0, 0, 'player_1')
      autotest:sleep(2000)
      local fp = entity:get_component('stonehearth:firepit')
      if not fp then error('no firepit component on the placed root form') end
      if fp._parent_trace == nil then error('source drift: _parent_trace not set after activate') end
      local startups_before_remove = counts._startup
      -- Component destroyed while the entity lives (contract: component-remove path).
      entity:remove_component('stonehearth:firepit')
      autotest:sleep(500)
      local base_startup, base_shutdown = counts._startup, counts._shutdown
      -- Re-parent the living entity: out of the world and back in.
      radiant.terrain.remove_entity(entity)
      autotest:sleep(500)
      radiant.terrain.place_entity(entity, Point3(2, 1, 2), { force_iconic = false })
      autotest:sleep(1500)
      local res_startup = counts._startup - base_startup
      local res_shutdown = counts._shutdown - base_shutdown
      local trace_field_after = fp._parent_trace ~= nil
      log:always('V471 CARRIER startups_live=%d resurrection_startup=%d resurrection_shutdown=%d trace_field_after_destroy=%s alarms_after=%s/%s',
         startups_before_remove, res_startup, res_shutdown, tostring(trace_field_after),
         tostring(fp._sunrise_alarm ~= nil), tostring(fp._sunset_alarm ~= nil))
      -- Clean up whatever a resurrected callback may have created.
      pcall(function() if fp._sunrise_alarm then fp._sunrise_alarm:destroy() end end)
      pcall(function() if fp._sunset_alarm then fp._sunset_alarm:destroy() end end)
      pcall(function() if fp._parent_trace then fp._parent_trace:destroy() end end)
      radiant.entities.destroy_entity(entity)
      autotest._v471 = { res = res_startup + res_shutdown, live = startups_before_remove }
   end)
   restore()
   if not ok then return verdict(autotest, 'V471', false, tostring(err)) end
   verdict(autotest, 'V471', true, string.format('carrier resurrection=%d live_startups=%d', autotest._v471.res, autotest._v471.live))
end

-- V-472: bonus granter component removed, owner assigned afterwards.
function tests.lifecycle_v472_bonus_regrant_after_component_remove(autotest)
   local TB = radiant.mods.require('stonehearth.components.town_bonus_granter.town_bonus_granter_component')
   if type(TB) ~= 'table' then return verdict(autotest, 'V472', false, 'town bonus granter class missing') end
   local counts, restore = wrap_counters(TB, { '_grant_to', '_ungrant_from' })
   local ok, err = pcall(function()
      -- No owner at creation: activate arms the trace without granting.
      -- stock manifest alias for town_banner_guardian_token.json (manifest.json:548)
      local entity = place('stonehearth:banner:cunning:token', 4, 4, nil)
      autotest:sleep(500)
      local tb = entity:get_component('stonehearth:town_bonus_granter')
      if not tb then error('no town_bonus_granter component on the token') end
      if tb._player_id_trace == nil then error('source drift: _player_id_trace not set after activate') end
      local grants_live = counts._grant_to
      entity:remove_component('stonehearth:town_bonus_granter')
      autotest:sleep(500)
      local base_grant = counts._grant_to
      -- Owner assigned to the living entity after the component is gone.
      radiant.entities.set_player_id(entity, 'player_1')
      autotest:sleep(1000)
      local res_grant = counts._grant_to - base_grant
      local town = stonehearth.town:get_town('player_1')
      local uri = tb._town_bonus_uri
      local has_bonus = false
      pcall(function() has_bonus = town ~= nil and town:get_town_bonus(uri) ~= nil end)
      log:always('V472 CARRIER grants_live=%d resurrection_grants=%d bonus_present_after=%s trace_field_after_destroy=%s',
         grants_live, res_grant, tostring(has_bonus), tostring(tb._player_id_trace ~= nil))
      -- Undo a resurrected grant so later tests see a clean town.
      pcall(function() if has_bonus and town then town:remove_town_bonus(uri) end end)
      pcall(function() if tb._player_id_trace then tb._player_id_trace:destroy() end end)
      radiant.entities.destroy_entity(entity)
      autotest._v472 = { res = res_grant, live = grants_live }
   end)
   restore()
   if not ok then return verdict(autotest, 'V472', false, tostring(err)) end
   verdict(autotest, 'V472', true, string.format('carrier resurrection=%d live_grants=%d', autotest._v472.res, autotest._v472.live))
end

return tests
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2a4f827b
