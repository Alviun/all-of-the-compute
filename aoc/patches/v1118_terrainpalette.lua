--[[
   V-1118 The ground takes its season colours in whole frames (gate v1118_fix, default on; kill switch
   mods.aoc.v1118_fix=false; client-local, so no MP gate).

   SeasonsRenderService (seasons_render_service.lua:24-55) applies the season's terrain colours through
   _radiant.renderer.set_terrain_color_map(map, true). With `true` the engine (stonehearthd 0x181853ca0 ->
   0x180bd6250) queues every terrain tile, and its per-frame update (0x180bd8b60) takes ONE tile off the queue a
   frame and meshes that tile's whole layer again: as many frames as the world has tiles with a layer meshed in each
   (1.0 ms a frame on Sumter and 1.6 ms on Ottoman for minutes, fprof 2026-11-13), and the ground takes the colours
   piece by piece. With `false` (0x180bd7650) every tile and layer is marked at once and the next frame meshes each
   of them once (about 0.2 s on Sumter). The service does this at its first trace callback after every load, and at
   every step of a season transition: the server moves the transition on every 3h15m for three days
   (constants.seasons), 22 steps, and a pass takes longer than the gap between two steps, so the re-meshing runs
   through the whole transition.

   Fix, two parts:
   1. Every application by the stock service is passed on with `false`: the first one after a load, and each step
      of a transition.
   2. A transition takes STEPS colour steps instead of 22 (mods.aoc.v1118_steps, default 10: Alviun 2026-11-13): the
      service's own _interpolate_palette (:70-89) gets its `t` rounded up to the next 1/STEPS, and the service's
      "same palette" check drops the calls in between. With v1118_steps=0 the game's own steps and its progressive
      way for them stay, and only the first application after a load (within LOAD_WINDOW_S of
      radiant:client:server_ready) is passed on with `false`.
]]

local V1118 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1118'))
local _installed = false
local _c = { immediate = 0, step_immediate = 0, progressive = 0, late = 0, early = 0, other = 0, quantized = 0,
             frame_ms = -1, delivered = 0 }
V1118.counters = _c

V1118.LOAD_WINDOW_S = 120
V1118.STEPS = 10
local PIN = { 'stonehearth/services/client/seasons_render/seasons_render_service.lua', 24, 55, '6227018e:2300' }
local PIN_LERP = { 'stonehearth/services/client/seasons_render/seasons_render_service.lua', 70, 89, 'cf47e968:1028' }
V1118.PIN, V1118.PIN_LERP = PIN, PIN_LERP

local _first = true
local _ready_at = nil
local _watch = nil
local _steps = 0

V1118._deps = {
   now = function() return radiant.get_realtime() end,
   micros = function() return require('lib.clock_us').now_us() end,   -- V-1197
   frame_trace = function() return _radiant.client.trace_render_frame() end,
}

-- the length of the frame that does the meshing: from the call to the second frame start after it
local function _measure()
   local ok = pcall(function()
      local t0 = V1118._deps.micros()
      local n = 0
      _watch = V1118._deps.frame_trace():on_frame_start('aoc v1118 first palette', function()
         n = n + 1
         if n < 2 then return end
         local w = _watch
         _watch = nil
         pcall(function() _c.frame_ms = math.floor((V1118._deps.micros() - t0) / 1000 + 0.5) end)
         if w then pcall(function() w:destroy() end) end
         if _c.delivered == 0 then
            _c.delivered = 1
            pcall(function()
               log:always('V1118 DELIVERED #1 the season colours of the ground were applied in one frame after the load (%d ms) instead of one piece a frame', _c.frame_ms)
            end)
         end
      end)
   end)
   if not ok then _watch = nil end
end

-- true exactly once: for the first progressive call when it falls inside the load window
function V1118._take_first()
   if not _first then return false end
   _first = false
   if _ready_at == nil then
      _c.early = _c.early + 1
      return false
   end
   local ok, now = pcall(V1118._deps.now)
   if not ok or type(now) ~= 'number' or now - _ready_at > V1118.LOAD_WINDOW_S or now < _ready_at then
      _c.late = _c.late + 1
      return false
   end
   return true
end

function V1118._wrap(stock)
   return function(map, progressive, ...)
      if progressive ~= true or select('#', ...) > 0 then
         _c.other = _c.other + 1
         return stock(map, progressive, ...)
      end
      if V1118._take_first() then
         _c.immediate = _c.immediate + 1
         local r = stock(map, false)
         _measure()
         return r
      end
      if _steps > 0 then
         _c.step_immediate = _c.step_immediate + 1
         return stock(map, false)
      end
      _c.progressive = _c.progressive + 1
      return stock(map, true)
   end
end

-- a transition's progress rounded up to the next of `steps` equal steps; anything else is passed on as it is
function V1118._quantize(t, steps)
   if type(t) ~= 'number' or type(steps) ~= 'number' or steps < 1 or t ~= t or t <= 0 then return t end
   if t >= 1 then return 1 end
   return math.ceil(t * steps - 1e-9) / steps
end

function V1118._on_ready()
   if _ready_at ~= nil then return end
   local ok, now = pcall(V1118._deps.now)
   if ok and type(now) == 'number' then _ready_at = now end
end

local function _pinned(fn, pin, body_hash, what)
   assert(type(fn) == 'function', what .. ' missing')
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   assert(src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3],
      what .. ' drifted: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h = body_hash and body_hash(fn)
   assert(h == pin[4], what .. ' body differs: ' .. tostring(h) .. ' pinned ' .. pin[4])
end

-- steps: the colour steps of a transition (0 = the game's own)
function V1118._install(SRS, renderer, body_hash, steps)
   assert(type(SRS) == 'table', 'SeasonsRenderService missing')
   _pinned(rawget(SRS, '_trace_seasons_service'), PIN, body_hash, '_trace_seasons_service')
   assert(type(renderer) == 'table', '_radiant.renderer is not a plain table')
   local stock = renderer.set_terrain_color_map
   assert(type(stock) == 'function', 'set_terrain_color_map missing')
   assert(rawget(V1118, '_stock') == nil, 'already patched')
   steps = math.floor(tonumber(steps) or 0)
   if steps < 0 then steps = 0 end
   if steps > 100 then steps = 100 end
   -- the step count needs the service's own interpolation; a shape this module does not know keeps the game's steps
   local lerp_ok = false
   if steps > 0 then
      local lerp = rawget(SRS, '_interpolate_palette')
      lerp_ok = pcall(_pinned, lerp, PIN_LERP, body_hash, '_interpolate_palette')
      if lerp_ok then
         assert(rawget(SRS, '_aoc_v1118') == nil, 'already patched')
         rawset(SRS, '_aoc_v1118', true)
         rawset(SRS, '_interpolate_palette', function(self, a, b, t)
            local q = V1118._quantize(t, _steps)
            if q ~= t then _c.quantized = _c.quantized + 1 end
            return lerp(self, a, b, q)
         end)
      end
   end
   local wrapped = V1118._wrap(stock)
   renderer.set_terrain_color_map = wrapped
   assert(renderer.set_terrain_color_map == wrapped, 'set_terrain_color_map assignment did not stick')
   V1118._stock = stock
   _steps = lerp_ok and steps or 0
   return _steps
end

-- harness: the counters and the state of the gate
function V1118.state()
   return { immediate = _c.immediate, step_immediate = _c.step_immediate, progressive = _c.progressive, late = _c.late,
            early = _c.early, other = _c.other, quantized = _c.quantized, frame_ms = _c.frame_ms, delivered = _c.delivered,
            first_left = _first and 1 or 0, ready = _ready_at and 1 or 0, steps = _steps,
            on = rawget(V1118, '_stock') and 1 or 0 }
end

function V1118._reset()
   _first, _ready_at, _watch, _steps = true, nil, nil, 0
   V1118._stock = nil
   for k in pairs(_c) do _c[k] = 0 end
   _c.frame_ms = -1
end

function V1118.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('v1118_fix', true) == false then
      log:always('PATCH v1118_fix SKIPPED (kill switch mods.aoc.v1118_fix=false)')
      -- harness control leg: count stock's own calls by their flag, passed on untouched
      if radiant.util.get_config('v1118_census', false) == true then
         pcall(function()
            local renderer = _radiant.renderer
            local stock = renderer.set_terrain_color_map
            renderer.set_terrain_color_map = function(map, progressive, ...)
               if progressive == true then _c.progressive = _c.progressive + 1 else _c.other = _c.other + 1 end
               return stock(map, progressive, ...)
            end
         end)
      end
      return
   end
   local steps = 0
   local ok, err = pcall(function()
      steps = V1118._install(radiant.mods.require('stonehearth.services.client.seasons_render.seasons_render_service'),
         _radiant.renderer, require('patches.thought_icon_guard').body_hash, radiant.util.get_config('v1118_steps', V1118.STEPS))
      radiant.events.listen_once(radiant, 'radiant:client:server_ready', function() V1118._on_ready() end)
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1118', _c) end) end
   log:always('PATCH v1118_fix %s', ok and string.format('INSTALLED (the ground takes its season colours in whole frames; a change of season in %s steps)',
      steps > 0 and tostring(steps) or "the game's own") or ('SKIPPED err=' .. tostring(err)))
end

return V1118
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 4e6aa07c
