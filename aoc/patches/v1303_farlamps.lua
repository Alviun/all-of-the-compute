--[[
   V-1303 the opt-in option perf_far_lamps (Alviun 2026-11-23, graphics choice "off by default"; kill switch for the
   module v1303_fix, the option itself default off; single player only, a multiplayer session keeps stock).
   A lit lamp runs its light_effect with radiant.effects.run_effect (lamp_component.lua:110, ACE
   ace_lamp_component.lua:234-252): the effect's flame particles and light are drawn by every client in every frame.
   The engine already skips particle emitters outside the camera's view (FUN_181234260), so only lamps in view cost a
   frame: at night in a town with 474 lit lamps their light effects were 3.3-3.8 ms of a 12 ms frame (cell v1303lab,
   2026-11-23). With the option on, only the KEEP lit lamps nearest the camera (V-1112's report from the client) run
   their light effect: the server stops the effect of the others the way the lamp's own light_off stops it, and starts
   it again when the lamp is among the nearest. Nothing else of the lamp changes: it stays lit (is_lit, the warmth
   buff, the lamp_on model, its events). A held lamp shows neither its flame nor its light. The game draws only the
   max_lights lights that light most of the view (50 by default), so past that number most held lamps gave no light.
   Inside radiant:save every held lamp gets its effect back before the native serializer runs, and is held again at the
   next poll, so a save holds exactly what stock would. A lamp turned off, destroyed or relit by its own code while held
   is simply dropped from the held set. Without a fresh camera report (STALE_S), with the option off or in multiplayer
   every lamp has its effect.
   2026-11-26: a lamp that Faster lamps (V-1309, v1309_lampparts.lua V.claims) draws is left to it and released if
   held. With both options on, this module stopped such a lamp's effect when it was far, V-1309 dropped it, this module
   ran the lamp's own effect when it came near and V-1309 swapped it again: about ten lamps a second with the camera
   moving, each a rebuilt mesh on every client (night camera, both options on: 2 906 such drops in 285 polls).
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1303'))
V.KEEP = 50          -- the lamps nearest the camera that keep their effect (the game's default light limit is 50)
V.MARGIN = 10        -- held only past KEEP + MARGIN, so the boundary does not flicker
V.POLL_MS = 1000
-- V-1112's client reports a camera that stands still every 10 s (KEEP_S) unless a figure module asks for fast
-- reports, so an older report still means the camera has not moved; only past this the client is taken as gone
V.STALE_S = 30
V._cell_active = false

local _installed = false
local _on = false
local _lamps = {}    -- id -> entity carrying stonehearth:lamp
local _held = {}     -- id -> { e = entity, lamp = component }
local _c = { lamps = 0, held = 0, holds = 0, releases = 0, dropped = 0, saves = 0, stale = 0, mp = 0, polls = 0, faults = 0,
             delivered = 0, left = 0 }
V.counters = _c

V._deps = {
   option = function() return radiant.util.get_global_config('mods.aoc.perf_far_lamps', false) == true end,
   is_mp = function() return MPGate.is_mp_now() end,
   all = function() return _radiant.sim.get_all_entities() end,
   interval = function(name, ms, fn) return radiant.set_realtime_interval(name, ms, fn) end,
   realtime = function() return radiant.get_realtime() end,
   location = function(e) return radiant.entities.get_world_grid_location(e) end,
   run_effect = function(e, alias) return radiant.effects.run_effect(e, alias) end,
   -- V-646 gives a lamp whose light effect does not load an empty stand-in (v646_lampfx.lua NO_EFFECT): such a lamp
   -- is never held, as starting its effect again would raise the error V-646 prevents
   placeholder = function(eff)
      local ok, m = pcall(function()
         local mod = require 'patches.v646_lampfx'   -- not a tail call: env.lua resolves the mod from this frame
         return mod
      end)
      return ok and type(m) == 'table' and m.NO_EFFECT ~= nil and eff == m.NO_EFFECT
   end,
   view = function()
      local V1112 = require 'patches.v1112_algaesway'   -- not a tail call: env.lua resolves the mod from this frame
      return V1112
   end,
   -- V-1309 (Faster lamps) draws this lamp: it is left to V-1309 (v1309_lampparts.lua V.claims)
   claimed = function(id, e, lamp)
      local ok, res = pcall(function()
         local M = require 'patches.v1309_lampparts'   -- not a tail call: env.lua resolves the mod from this frame
         return type(M.claims) == 'function' and M.claims(id, e, lamp) == true
      end)
      return ok and res == true
   end,
}

local function _lamp_of(e)
   if not (e and e:is_valid()) then return nil end
   local ok, lamp = pcall(function() return e:get_component('stonehearth:lamp') end)
   return ok and lamp or nil
end

local function _consider(e)
   local lamp = _lamp_of(e)
   if lamp then
      local id = e:get_id()
      if not _lamps[id] then
         _lamps[id] = e
         _c.lamps = _c.lamps + 1
      end
   end
end

local function _receipt()
   if V._cell_active or _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function() log:always('V1303 DELIVERED #1 a lit lamp far from the camera ran without its light effect') end)
end

-- the lamp's own light_off without changing is_lit (lamp_component.lua:122-125)
function V._hold(id, e, lamp)
   local eff = lamp._running_effect
   if eff == nil then return end
   eff:stop()
   lamp._running_effect = nil
   _held[id] = { e = e, lamp = lamp }
   _c.held = _c.held + 1
   _c.holds = _c.holds + 1
   _receipt()
end

-- the lamp's own light_on for the effect alone (lamp_component.lua:110-111); its current alias, so ACE's wind swap
-- (set_wind_light_effect) while held is kept
function V._release(id)
   local r = _held[id]
   if not r then return end
   _held[id] = nil
   _c.held = _c.held - 1
   local e, lamp = r.e, r.lamp
   if not (e and e:is_valid()) then _c.dropped = _c.dropped + 1 return end
   local ok, lit = pcall(function() return lamp:is_lit() end)
   if not (ok and lit == true) or lamp._running_effect ~= nil then
      _c.dropped = _c.dropped + 1   -- turned off, or relit by its own code while held
      return
   end
   local alias = lamp._sv and lamp._sv.light_effect
   if alias then
      local okr, eff = pcall(V._deps.run_effect, e, alias)
      if okr then
         lamp._running_effect = eff
         _c.releases = _c.releases + 1
      else
         _c.faults = _c.faults + 1   -- the lamp stays lit without its effect until its own code runs it again
      end
   end
end

function V.release_all()
   local ids = {}
   for id in pairs(_held) do ids[#ids + 1] = id end
   for _, id in ipairs(ids) do
      local ok = pcall(V._release, id)
      if not ok then
         _c.faults = _c.faults + 1
         if _held[id] then _held[id] = nil; _c.held = _c.held - 1 end
      end
   end
end

local function _camera()
   local view = V._deps.view()
   local cam = view and view.camera()
   if not cam or V._deps.realtime() - cam.at > V.STALE_S then return nil end
   return cam
end

-- The lit lamps with a light effect (running or held) are ranked by distance from the camera: the KEEP nearest have
-- their effect, those past KEEP + MARGIN are held, and those in between keep what they have, so a lamp at the boundary
-- does not flicker as the camera moves. Ranking rather than a fixed distance: a camera over a large town stands more
-- than 200 blocks from every lamp it sees (cell v1303lab, 2026-11-23), and a distance would darken them all.
function V.judge(cam)
   local list = {}
   for id, e in pairs(_lamps) do
      if not e:is_valid() then
         _lamps[id] = nil
         _c.lamps = _c.lamps - 1
         if _held[id] then _held[id] = nil; _c.held = _c.held - 1; _c.dropped = _c.dropped + 1 end
      else
         local lamp = _lamp_of(e)
         local held = _held[id]
         if held and (not lamp or lamp._running_effect ~= nil or lamp:is_lit() ~= true) then
            _held[id] = nil
            _c.held = _c.held - 1
            _c.dropped = _c.dropped + 1
            held = nil
         end
         local p = lamp and V._deps.location(e)
         if not p then
            if held then V._release(id) end
         elseif V._deps.claimed(id, e, lamp) then
            -- Faster lamps draws it cheaply near and far; holding it made the two options swap it back and forth
            _c.left = _c.left + 1
            if held then V._release(id) end
         elseif held or (lamp._running_effect ~= nil and lamp:is_lit() == true and not V._deps.placeholder(lamp._running_effect)) then
            local dx, dy, dz = p.x - cam.x, p.y - cam.y, p.z - cam.z
            list[#list + 1] = { id = id, e = e, lamp = lamp, d2 = dx * dx + dy * dy + dz * dz }
         end
      end
   end
   table.sort(list, function(a, b) return a.d2 < b.d2 end)
   for i, r in ipairs(list) do
      if i <= V.KEEP then
         if _held[r.id] then V._release(r.id) end
      elseif i > V.KEEP + V.MARGIN and not _held[r.id] then
         V._hold(r.id, r.e, r.lamp)
      end
   end
end

function V.set(on)
   on = on == true
   if on == _on then return end
   _on = on
   if on then
      for _, e in pairs(V._deps.all()) do pcall(_consider, e) end
      log:always('V1303 option perf_far_lamps on: %d lamps known', _c.lamps)
   else
      V.release_all()
   end
end

-- MP first: with mods.aoc.mp_all_fixes (default on) MP never latches, so the open session is asked as well; the camera
-- is whichever client reported last (G-1570)
function V.poll()
   _c.polls = _c.polls + 1
   if MPGate.latched() or V._deps.is_mp() then
      if _on then _c.mp = _c.mp + 1 end
      V.set(false)
      return
   end
   local opt = V._override   -- harness only (aoc/patches/v1960_cell.lua CELL.v1303_override); nil in play
   if opt == nil then opt = V._deps.option() end
   V.set(opt)
   if not _on then return end
   local cam = _camera()
   if not cam then
      if _c.held > 0 then _c.stale = _c.stale + 1 end
      V.release_all()
      return
   end
   V.judge(cam)
end

-- inside radiant:save: every lamp has its effect for the serializer; the next poll holds them again
function V.on_save()
   if _c.held == 0 then return end
   _c.saves = _c.saves + 1
   V.release_all()
end

function V.on_post_create(ev)
   if _on then pcall(_consider, ev and ev.entity) end
end

function V.on_game_loaded()
   if _on then
      for _, e in pairs(V._deps.all()) do pcall(_consider, e) end
   end
end

function V.state()
   return { on = _on and 1 or 0, lamps = _c.lamps, held = _c.held, holds = _c.holds, releases = _c.releases,
            dropped = _c.dropped, saves = _c.saves, stale = _c.stale, mp = _c.mp, polls = _c.polls, faults = _c.faults,
            delivered = _c.delivered, keep = V.KEEP, margin = V.MARGIN, left = _c.left }
end

function V._installed_for_cell() return _installed end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1303_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1303_fix', true) == false then
      log:always('PATCH v1303_fix SKIPPED (kill switch mods.aoc.v1303_fix=false)')
      return
   end
   local view = V._deps.view()
   if type(view) ~= 'table' or type(view.camera) ~= 'function' or type(view.want_camera) ~= 'function' then
      log:always('PATCH v1303_fix SKIPPED (V-1112 camera reports missing)')
      return
   end
   _installed = true
   view.want_camera('v1303', function() return _on end)
   pcall(function() MPGate.subscribe('v1303', function() pcall(V.set, false) end) end)
   require('lib.post_create').add('v1303', function(ev) pcall(V.on_post_create, ev) end)
   radiant.events.listen(radiant, 'radiant:save', function() pcall(V.on_save) end)
   radiant.events.listen(radiant, 'radiant:game_loaded', function() pcall(V.on_game_loaded) end)
   V._deps.interval('aoc v1303 poll', V.POLL_MS, function()
      local ok = pcall(V.poll)
      if not ok then _c.faults = _c.faults + 1 end
   end)
   log:always('PATCH v1303_fix INSTALLED (option perf_far_lamps, default off: only the %d lit lamps nearest the camera run their light effect)', V.KEEP)
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 6af34820
