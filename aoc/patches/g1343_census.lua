--[[
   G-1343 census (2026-11-25, Alviun's order through Codex; research, off by default: mods.aoc.g1343_census=true):
   what two client paths cost before anything is built for them. Every wrapper calls the function that was there and
   changes nothing; they sit on the live classes (radiant.mods.require of the stock modules) only while the census is
   on, and the census reports whether the live service and renderer instances reach them.
   #3 the fixture widgets' owner lookups: stock FixtureWidget:preview_data and :update_data look an existing owner up
      twice (the check at fixture_widget.lua:136 and :198, then _get_owner :78-84), and every
      BuildingService:get_widget (building_client_service.lua:494) asks each building for its building component until
      one holds the widget. Counted: every get_widget call and its time, and the calls made inside _get_owner (the
      second lookup) apart from those under from_blueprint (no check before them, nothing to reuse there).
   #4 the visible paths: stock PathfinderRenderer:_update_shape (pathfinder_renderer.lua:96-117) clears and redraws a
      hearthling's whole path line on every move. Counted per call: whether the path and the colour are the ones of
      the renderer's last draw and the call came from a move (no event argument: the grid-location and path traces;
      the visibility listener passes its event), so that only the first segment, from the hearthling to the path,
      changed and the rest could be kept; the points drawn and the time.
]]
local G = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('g1343'))
local _c = { gw_calls = 0, gw_us = 0, gw_found = 0, gw_second = 0, gw_second_us = 0, gw_from_blueprint = 0,
             owner_calls = 0, owner_root = 0,
             ps_calls = 0, ps_us = 0, ps_moves_same = 0, ps_path_changed = 0, ps_event = 0, ps_no_path = 0,
             ps_points = 0, ps_points_moves_same = 0, ps_us_moves_same = 0, faults = 0 }
G.counters = _c
local _installed = false
local _wrapped = {}
local _in_owner, _in_fb = 0, 0
local _last = setmetatable({}, { __mode = 'k' })   -- renderer -> { path, color }

local function _us()
   local h = rawget(_G, '_host')
   return h and h:get_realtime_us() or 0
end

local function _get_widget(orig)
   return function(self, bid, sub_bid)
      local t0 = _us()
      local w = orig(self, bid, sub_bid)
      local dt = _us() - t0
      _c.gw_calls = _c.gw_calls + 1
      _c.gw_us = _c.gw_us + dt
      if w ~= nil then _c.gw_found = _c.gw_found + 1 end
      if _in_owner > 0 then
         if _in_fb > 0 then
            _c.gw_from_blueprint = _c.gw_from_blueprint + 1
         else
            _c.gw_second = _c.gw_second + 1
            _c.gw_second_us = _c.gw_second_us + dt
         end
      end
      return w
   end
end

-- the scope counters are kept balanced when the stock body raises: its error goes on unchanged
local function _scoped(orig, which)
   return function(self, data, ...)
      if which == 'owner' then
         _c.owner_calls = _c.owner_calls + 1
         local okb, bid = pcall(data.get_owner_bid, data)
         if okb and bid == -1 then _c.owner_root = _c.owner_root + 1 end
         _in_owner = _in_owner + 1
      else
         _in_fb = _in_fb + 1
      end
      local ok, a, b = pcall(orig, self, data, ...)
      if which == 'owner' then _in_owner = _in_owner - 1 else _in_fb = _in_fb - 1 end
      if not ok then error(a, 0) end
      return a, b
   end
end

local function _update_shape(orig)
   return function(self, ...)
      local path, color = self._current_path, self._color
      local event = select('#', ...) > 0
      local t0 = _us()
      orig(self, ...)
      local dt = _us() - t0
      _c.ps_calls = _c.ps_calls + 1
      _c.ps_us = _c.ps_us + dt
      local n = type(path) == 'table' and #path or 0
      _c.ps_points = _c.ps_points + n
      local last = _last[self]
      if path == nil then
         _c.ps_no_path = _c.ps_no_path + 1
      elseif event then
         _c.ps_event = _c.ps_event + 1
      elseif last and last.path == path and last.color == color then
         _c.ps_moves_same = _c.ps_moves_same + 1
         _c.ps_points_moves_same = _c.ps_points_moves_same + n
         _c.ps_us_moves_same = _c.ps_us_moves_same + dt
      else
         _c.ps_path_changed = _c.ps_path_changed + 1
      end
      _last[self] = { path = path, color = color }
   end
end

local function _wrap(cls, field, make, tag)
   local orig = rawget(cls, field)
   assert(type(orig) == 'function', tag .. '.' .. field .. ' missing')
   local w = make(orig)
   cls[field] = w
   _wrapped[tag .. '.' .. field] = w
end

function G.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('g1343_census', false) ~= true then
      log:always('PATCH g1343_census SKIPPED (research census, off by default: mods.aoc.g1343_census=true)')
      return
   end
   local ok, err = pcall(function()
      local BS = radiant.mods.require('stonehearth.services.client.building.building_client_service')
      local FW = radiant.mods.require('stonehearth.services.client.widget.fixture_widget')
      local PR = radiant.mods.require('stonehearth.renderers.pathfinder.pathfinder_renderer')
      _wrap(BS, 'get_widget', _get_widget, 'BuildingService')
      _wrap(FW, '_get_owner', function(o) return _scoped(o, 'owner') end, 'FixtureWidget')
      _wrap(FW, 'from_blueprint', function(o) return _scoped(o, 'fb') end, 'FixtureWidget')
      _wrap(PR, '_update_shape', _update_shape, 'PathfinderRenderer')
   end)
   log:always('PATCH g1343_census %s', ok and 'INSTALLED (counts and times the fixture owner lookups and the path redraws; changes nothing)'
      or ('SKIPPED err=' .. tostring(err)))
end

-- counters, and whether the live building service reaches the wrapped lookup
function G.state()
   local out = { installed = _installed and 1 or 0, wrapped = 0 }
   for _ in pairs(_wrapped) do out.wrapped = out.wrapped + 1 end
   for k, v in pairs(_c) do out[k] = v end
   local okl, live = pcall(function() return stonehearth.building and stonehearth.building.get_widget end)
   out.gw_live = (okl and live ~= nil and live == _wrapped['BuildingService.get_widget']) and 1 or 0
   return out
end

return G
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1039de4f
