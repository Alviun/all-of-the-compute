--[[
   V-210/V-066 UI-integration fixture (route aoc:drive_v210 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only, the world is never saved). The same two job changes run in the fix leg
   (v210_fix: the recipe trees live in the transient store and the client overlay) and in the stock leg, so the UI
   consumers of App.jobController's data can be compared across the legs:
     promote   a new citizen promoted to a crafter job nobody holds yet (num_members / highest_level change)
     unlock    the job info's own manually_unlock_recipe for the first still-locked manual-unlock recipe of a held job
               (under the fix this is one of V-210's pinned readers of the transient tree)
     cleanup   the fixture citizen promoted back to worker (never destroyed as a crafter: G-963)
     state     the fixture's job and the unlocked key
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v210_cell'))
local PLAYER = 'player_1'

local fx = {}

local function _citizens()
   local list = {}
   for _, c in stonehearth.population:get_population(PLAYER):get_citizens():each() do
      if c and c:is_valid() then list[#list + 1] = c end
   end
   return list
end

local function _members(alias)
   local ji = stonehearth.job:get_job_info(PLAYER, alias)
   return ji and ji._sv and tonumber(ji._sv.num_members) or -1
end

function CELL.promote(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.citizen == nil, 'already promoted')
      local alias = (type(arg) == 'table' and arg.job) or 'stonehearth:jobs:blacksmith'
      out.job = alias
      out.members_before = _members(alias)
      local cits = _citizens()
      assert(#cits > 0, 'no citizens')
      local loc = radiant.entities.get_world_grid_location(cits[1])
      assert(loc, 'first citizen has no world location')
      local c = stonehearth.population:get_population(PLAYER):create_new_citizen()
      radiant.terrain.place_entity(c, radiant.terrain.get_point_on_terrain(_radiant.csg.Point3(loc.x + 4, loc.y, loc.z - 4)))
      fx.citizen = c
      c:add_component('stonehearth:job'):promote_to(alias)
      out.citizen_id = c:get_id()
      out.members_after = _members(alias)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V210UI promote ok=%d job=%s members %s->%s err=%s', out.ok_n, tostring(out.job), tostring(out.members_before), tostring(out.members_after), tostring(out.err))
   return out
end

function CELL.unlock(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      local aliases = { (type(arg) == 'table' and arg.job) or 'stonehearth:jobs:carpenter' }
      for _, extra in ipairs({ 'stonehearth:jobs:mason', 'stonehearth:jobs:weaver', 'stonehearth:jobs:blacksmith', 'stonehearth:jobs:cook' }) do aliases[#aliases + 1] = extra end
      for _, alias in ipairs(aliases) do
         local ji = stonehearth.job:get_job_info(PLAYER, alias)
         local list = ji and ji:get_recipe_list()
         local unlocked = ji and ji._sv and ji._sv.manually_unlocked or {}
         local keys = {}
         if type(list) == 'table' then
            for _, category in pairs(list) do
               for key, info in pairs(category.recipes or {}) do
                  -- manually_unlocked is keyed by recipe.recipe_key (job_info_controller.lua:156,226)
                  local r = info and info.recipe
                  local rk = r and (r.recipe_key or key)
                  if r and r.manual_unlock and not unlocked[rk] then keys[#keys + 1] = rk end
               end
            end
         end
         table.sort(keys)
         if #keys > 0 then
            out.job = alias
            out.recipe_key = keys[1]
            out.candidates = #keys
            out.result = tostring(ji:manually_unlock_recipe(keys[1]))
            out.unlocked_now_n = (ji._sv.manually_unlocked and ji._sv.manually_unlocked[keys[1]]) and 1 or 0
            fx.unlocked = { job = alias, key = keys[1] }
            break
         end
      end
      assert(out.recipe_key, 'no still-locked manual-unlock recipe in the checked jobs')
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V210UI unlock ok=%d job=%s key=%s result=%s err=%s', out.ok_n, tostring(out.job), tostring(out.recipe_key), tostring(out.result), tostring(out.err))
   return out
end

function CELL.cleanup()
   local out = { ok_n = 0, demoted_n = 0 }
   local ok, err = pcall(function()
      local c = fx.citizen
      fx.citizen = nil
      if c and c:is_valid() then
         c:get_component('stonehearth:job'):promote_to('stonehearth:jobs:worker')
         out.demoted_n = 1
      end
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V210UI cleanup ok=%d demoted=%d err=%s', out.ok_n, out.demoted_n, tostring(out.err))
   return out
end

function CELL.state()
   return { ok_n = 1, job = fx.unlocked and fx.unlocked.job or '', recipe_key = fx.unlocked and fx.unlocked.key or '', citizen_n = fx.citizen and 1 or 0 }
end

-- G-1007: the UI comparison needs fixed inputs; a running village levels crafters (carpenter l3->l4 inside one leg) and
-- moves inventory. pause stores the current speed and sets 0 (RPCs still run); resume puts the stored speed back.
function CELL.pause()
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      if fx.speed0 == nil then fx.speed0 = stonehearth.game_speed:get_game_speed() end
      stonehearth.game_speed:set_game_speed(0, true)
      out.speed0 = fx.speed0
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.resume()
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      stonehearth.game_speed:set_game_speed(fx.speed0 or 1, true)
      out.speed = fx.speed0 or 1
      fx.speed0 = nil
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.drive(cmd, arg)
   if cmd == 'pause' then return CELL.pause() end
   if cmd == 'resume' then return CELL.resume() end
   if cmd == 'promote' then return CELL.promote(arg) end
   if cmd == 'unlock' then return CELL.unlock(arg) end
   if cmd == 'cleanup' then return CELL.cleanup() end
   if cmd == 'state' then return CELL.state() end
   error('unknown V-210 command ' .. tostring(cmd))
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 59da47da
