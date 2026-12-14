--[[
   V-858 research cell, client half (route aoc:drive_v1858, CLIENT endpoint, gated by mods.aoc.drive_rpc; harness only).
   Hides or shows the render entities of the given ids through their visibility override handles (the same handles the
   subterranean view and building vision use), so a sampler can tell whether hidden render entities still pay the
   per-frame "update animation". The picture changes while they are hidden; a disposable test session only.
     hide   { ids = 'a,b,...' } -> handles taken and set invisible; returns counts
     show   every handle taken by hide set visible again and released
     option_on / option_off / option_state   the real V-858 option (patches/v858_offscreen.lua) and its counters
     zoom   dist -> the camera moved along its view ray to dist blocks from the point the screen centre looks at
]]

local CELL = {}
local _handles = {}

function CELL.hide(arg)
   local out = { ok_n = 1, asked = 0, no_entity = 0, no_render = 0, hidden = 0, err = 0 }
   for s in tostring(arg and arg.ids or ''):gmatch('[^,]+') do
      out.asked = out.asked + 1
      local id = tonumber(s)
      local e = id and radiant.entities.get_entity(id)
      if not e then
         out.no_entity = out.no_entity + 1
      else
         local re = _radiant.client.get_render_entity(e)
         if not re then
            out.no_render = out.no_render + 1
         elseif not _handles[id] then
            local ok = pcall(function()
               local h = re:get_visibility_override_handle()
               h:set_visible(false)
               _handles[id] = h
            end)
            if ok then out.hidden = out.hidden + 1 else out.err = out.err + 1 end
         end
      end
   end
   return out
end

function CELL.show()
   local out = { ok_n = 1, shown = 0, err = 0 }
   for id, h in pairs(_handles) do
      local ok = pcall(function()
         h:set_visible(true)
         if h.destroy then h:destroy() end
      end)
      if ok then out.shown = out.shown + 1 else out.err = out.err + 1 end
      _handles[id] = nil
   end
   return out
end

-- the real option (patches/v858_offscreen.lua) on or off, as Apply in the settings would; returns its counters
local function _option(on)
   local V = require 'patches.v858_offscreen'   -- not a tail call: env.lua resolves the mod from this frame
   V.set(on)
   local c = V.counters
   return { ok_n = 1, on_n = on and 1 or 0, hidden = c.hidden, hides = c.hides, shows = c.shows, checks = c.checks,
            ticks = c.ticks, fetches = c.fetches, fetch_err = c.fetch_err, faults = c.faults }
end
function CELL.option_on() return _option(true) end
function CELL.option_off() return _option(false) end
-- a zoomed-in view: the camera keeps its orientation and moves along its view ray to dist blocks from the point the
-- screen centre looks at (stock's orbit target, player_camera_controller.lua:148-151)
function CELL.zoom(dist)
   dist = tonumber(dist) or 40
   local cam = stonehearth.camera
   local p = cam:get_position()
   local fwd = cam:get_forward()
   local r = _radiant.renderer.scene.cast_ray(p, fwd:scaled(10000))
   if r:get_result_count() == 0 then return { ok_n = 0 } end
   local t = r:get_result(0).intersection
   fwd:normalize()
   local before = p:distance_to(t)
   cam:set_position(t + fwd:scaled(-dist))
   local q = cam:get_position()
   return { ok_n = 1, before = before, after = q:distance_to(t), tx = t.x, ty = t.y, tz = t.z }
end

-- the other two parts of Max optimization, written straight to the engine the way V-805 writes them (no setting is
-- read or written): the pipeline's Fog stage, and the sky lights' shadow split count/lambda (2/0.995 or stock 3/0.95)
function CELL.fog(on)
   local want = on ~= false and on ~= 'false' and on ~= 0
   _radiant.renderer.set_pipeline_stage_enabled('Fog', want)
   -- the stage stays as set here: V-1256 stops writing its stage set until its next run()
   pcall(function() require('patches.v1256_lod0').lab_stages() end)
   return { ok_n = 1, fog_n = want and 1 or 0 }
end

function CELL.splits(n)
   n = tonumber(n) == 2 and 2 or 3
   local lambda = n == 2 and 0.995 or 0.95
   local lights = 0
   for _, c in pairs(stonehearth.sky_renderer and stonehearth.sky_renderer._celestials or {}) do
      if c.node then
         c.node:set_shadow_map_count(n)
         c.node:set_shadow_split_lambda(lambda)
         lights = lights + 1
      end
   end
   return { ok_n = 1, splits = n, lights = lights }
end

-- figures checked per tick (V858C.SLICE): the 0.94 stutter question compares the shipped 400 with a smaller slice
function CELL.slice(n)
   local V = require 'patches.v858_offscreen'
   local old = V.SLICE
   V.SLICE = math.max(1, math.floor(tonumber(n) or old))
   return { ok_n = 1, old = old, slice = V.SLICE }
end

-- V-860: what the Graphics performance preset resolves to for each option (V805._option, read as the modules read it)
function CELL.preset_state()
   local V805 = require 'patches.v805_perfrender'
   local function n(key) return V805._option(key) and 1 or 0 end
   return { ok_n = 1, preset = tostring(radiant.util.get_global_config('mods.aoc.perf_preset', 'custom')),
            shadows_n = n('perf_shadows'), no_fog_n = n('perf_no_distance_fog'), figures_n = n('perf_offscreen_figures') }
end

function CELL.option_state()
   local V = require 'patches.v858_offscreen'
   local c = V.counters
   return { ok_n = 1, hidden = c.hidden, hides = c.hides, shows = c.shows, checks = c.checks, ticks = c.ticks, fetches = c.fetches,
            fetch_err = c.fetch_err, faults = c.faults }
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v1858_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 6742d712
