--[[
   V-1221 cell on demand (route aoc:drive_v1221 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only). The real save path, the installed module and the page's own traces:
     pick      the human player's job infos that hold a recipe list and up to `arg` command components of valid
               player_1 entities with at least three commands; their datastores go back to the page, which traces
               them the way the crafting window and the unit frame do. Registers the cell's radiant:save listener
               (after the module's, so it runs on the shortened tables).
     mark      arg 'on'/'off': inside every later save the listener marks the picked datastores changed, as a
               player's call in the same message batch would
     census    arg 'arm': the listener records the census at the next save; no arg: the census now (load leg)
     set       arg 'on'/'off': the module's switch (A/B saves in one start)
     hold      positive control without a save: the module strips, the picked datastores are marked and the
               values stay out across client updates until `release`
     release   puts the values back and marks the picked datastores again
     state     the module's counters
   Census: recipe lists and recipes per human player's jobs, and per command the four fields a load keeps
   (enabled, locked_value, previous_value, event_data present) as an order-free digest with totals.
]]

local CELL = {}
local fx = { jobs = {}, comps = {}, mark = false, census_arm = false, listening = false, saves = 0, marked = 0 }

local function _module()
   local ok, M = pcall(function()
      local m = require('patches.v1221_savestrip')
      return m
   end)
   return ok and M or nil
end

local function _job_infos(pid)
   local out = {}
   local jsv = rawget(stonehearth.job, '_sv')
   for player_id, pjc in pairs(jsv.players or {}) do
      if pid == nil or player_id == pid then
         local psv = type(pjc) == 'table' and rawget(pjc, '_sv')
         for alias, ji in pairs(type(psv) == 'table' and psv.jobs or {}) do
            if type(ji) == 'table' and type(rawget(ji, '_sv')) == 'table' then
               out[#out + 1] = { player = player_id, alias = alias, ji = ji }
            end
         end
      end
   end
   return out
end

local function _hash(s)
   local h = 2166136261
   for i = 1, #s do h = (h * 31 + s:byte(i)) % 4294967296 end
   return h
end

local function _census()
   local out = { lists = 0, recipes = 0, comps = 0, commands = 0, disabled = 0, locked = 0, prev = 0, evdata = 0, digest = 0 }
   for _, j in ipairs(_job_infos(nil)) do
      local list = j.ji._sv.recipe_list   -- the module leaves recipe trees in the save; the page checks they stay whole
      if type(list) == 'table' then
         out.lists = out.lists + 1
         for _, cat in pairs(list) do
            if type(cat) == 'table' and type(cat.recipes) == 'table' then
               for _ in pairs(cat.recipes) do out.recipes = out.recipes + 1 end
            end
         end
      end
   end
   local seen = {}
   for _, e in pairs(_radiant.sim.get_all_entities and _radiant.sim.get_all_entities() or {}) do seen[#seen + 1] = e end
   local M = _module()
   local comps = {}
   if #seen > 0 then
      for _, e in ipairs(seen) do
         local c = e:is_valid() and e:get_component('stonehearth:commands')
         if c then comps[#comps + 1] = { c = c, id = e:get_id() } end
      end
   end
   out.source = #seen > 0 and 'entities' or 'none'
   for _, r in ipairs(comps) do
      local sv = rawget(r.c, '_sv')
      local cmds = type(sv) == 'table' and rawget(sv, 'commands')
      if type(cmds) == 'table' then
         out.comps = out.comps + 1
         for uri, t in pairs(cmds) do
            if type(t) == 'table' then
               local en, lk, pv, ev = rawget(t, 'enabled'), rawget(t, 'locked_value'), rawget(t, 'previous_value'), rawget(t, 'event_data')
               out.commands = out.commands + 1
               if en == false then out.disabled = out.disabled + 1 end
               if lk ~= nil then out.locked = out.locked + 1 end
               if pv ~= nil then out.prev = out.prev + 1 end
               if ev ~= nil then out.evdata = out.evdata + 1 end
               local key = string.format('%d|%s|%s|%s|%s|%s', r.id, tostring(uri), tostring(en), tostring(lk), tostring(pv), type(ev))
               out.digest = (out.digest + _hash(key)) % 4294967296
            end
         end
      end
   end
   out.module_n = M and 1 or 0
   return out
end

local function _mark_all()
   local n = 0
   for _, ji in ipairs(fx.jobs) do
      if ji.__saved_variables then ji.__saved_variables:mark_changed(); n = n + 1 end
   end
   for _, c in ipairs(fx.comps) do
      if c.__saved_variables then c.__saved_variables:mark_changed(); n = n + 1 end
   end
   fx.marked = fx.marked + n
   return n
end

local function _on_save()
   fx.saves = fx.saves + 1
   if fx.mark then _mark_all() end
   if fx.census_arm then
      fx.census_arm = false
      fx.census_at_save = _census()
   end
end

function CELL.pick(arg)
   local want = tonumber(arg) or 4
   fx.jobs, fx.comps = {}, {}
   local jobs = {}
   for _, j in ipairs(_job_infos('player_1')) do
      if type(j.ji._sv.recipe_list) == 'table' then
         fx.jobs[#fx.jobs + 1] = j.ji
         jobs[j.alias] = j.ji.__saved_variables
      end
   end
   local comps = {}
   local all = _radiant.sim.get_all_entities and _radiant.sim.get_all_entities() or {}
   for id, e in pairs(all) do
      if #fx.comps >= want then break end
      if e:is_valid() and radiant.entities.get_player_id(e) == 'player_1' then
         local c = e:get_component('stonehearth:commands')
         local cmds = c and rawget(c, '_sv') and rawget(rawget(c, '_sv'), 'commands')
         local n = 0
         for _ in pairs(type(cmds) == 'table' and cmds or {}) do n = n + 1 end
         if n >= 3 then
            fx.comps[#fx.comps + 1] = c
            comps['e' .. tostring(e:get_id())] = c.__saved_variables
         end
      end
   end
   if not fx.listening then
      fx.listening = true
      radiant.events.listen(radiant, 'radiant:save', function() pcall(_on_save) end)
   end
   local M = _module()
   if M then M._cell_active = true end
   return { jobs = jobs, comps = comps, count_jobs = #fx.jobs, count_comps = #fx.comps, module_n = M and 1 or 0 }
end

function CELL.mark(arg)
   fx.mark = arg == 'on'
   return { mark_n = fx.mark and 1 or 0 }
end

function CELL.census(arg)
   if arg == 'arm' then
      fx.census_arm = true
      return { armed_n = 1 }
   end
   local out = { now = _census() }
   if fx.census_at_save then out.at_save = fx.census_at_save end
   return out
end

function CELL.set(arg)
   local M = _module()
   assert(M, 'module missing')
   M._cell_active = true
   M.set(arg == 'on')
   return M.state()
end

function CELL.hold()
   local M = _module()
   assert(M, 'module missing')
   M._cell_active = true
   M._hold = true
   local moved = M.strip()
   local marked = _mark_all()
   local out = M.state()
   out.moved = moved
   out.marked_now = marked
   return out
end

function CELL.release()
   local M = _module()
   assert(M, 'module missing')
   M._hold = false
   local n = M.restore()
   local marked = _mark_all()
   local out = M.state()
   out.put_back = n
   out.marked_now = marked
   return out
end

function CELL.state()
   local M = _module()
   local out = M and M.state() or { module_n = 0 }
   out.saves_seen = fx.saves
   out.marked = fx.marked
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[cmd]
   assert(type(f) == 'function' and cmd ~= 'drive', 'unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ada8a214
