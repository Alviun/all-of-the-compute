--[[
   V-388 host cell (throwaway worlds only; RPC aoc:drive_v388 through the
   generic cell dispatcher, gated by mods.aoc.drive_rpc): a REAL wooden
   cistern (stonehearth_ace:gizmos:wooden_cistern) placed in the world, its
   REAL tap (stonehearth_ace:toggle_enabled) and REAL weather switches
   (stonehearth.weather:set_weather_override). Every arm reports the sponge's
   flow flags next to two oracles:
     expected_fix   = is_rain and not tap_open   (the contract: an open tap never collects)
     expected_stock = is_rain                    (ACE never wires the toggle listener)
   The driver judges the fix leg against expected_fix and the control leg
   against expected_stock, and requires the defect to be visible in control
   (tap open in rain -> flow still on). Save/F5 and 2P are outside this cell.
   V-368 (tools/cells/v368host.ps1): roof {on} builds or removes a 5x1x5 terrain slab over the cistern through
   radiant.terrain during unchanged weather; every state reports sheltered (ACE's is_sheltered at the shelter probe,
   height_offset above the cistern) and the output rate.
   Commands: setup | weather {uri} | tap {open} | tap_repeat | refresh | roof {on} | read | teardown
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v388cell'))

local CISTERN = 'stonehearth_ace:gizmos:wooden_cistern'
local TOWN = 'player_1'
local _fx = { entity = nil, sponge = nil, toggle = nil, override_before = nil, had_override = false, arms = 0 }

local function _P3(x, y, z) return _radiant.csg.Point3(x, y, z) end

local function _anchor(player_id)
   local cube = _radiant.csg.Cube3(_P3(-256, -64, -256), _P3(256, 128, 256))
   for _, e in pairs(radiant.terrain.get_entities_in_cube(cube)) do
      if e and e:is_valid() and radiant.entities.get_player_id(e) == player_id and e:get_component('stonehearth:job') then
         return radiant.entities.get_world_grid_location(e)
      end
   end
   return nil
end

local function _weather()
   local ok, w = pcall(function() return stonehearth.weather:get_current_weather() end)
   if not ok or not w then return nil end
   return w
end

local function _is_rain()
   local w = _weather()
   local ok, r = pcall(function() return w:is_rain() == true end)
   return ok and r == true
end

local function _weather_uri()
   local w = _weather()
   local ok, uri = pcall(function() return w._sv.uri end)
   return ok and tostring(uri) or 'unknown'
end

-- V-368's roof: ACE's ceiling ray reaches 15 blocks above the probe (height_offset 4), the slab sits 9 above the base
local ROOF_UP = 9

local function _probe()
   local loc = radiant.entities.get_world_grid_location(_fx.entity)
   return loc and _P3(loc.x, loc.y + (_fx.sponge._json.height_offset or 0), loc.z)
end

local function _roof_tag()
   local bt = radiant.terrain.get_block_types() or {}
   return bt.rock_layer_1 or bt.dirt or 200
end

local function _state(arm)
   assert(_fx.entity and _fx.entity:is_valid(), 'fixture entity missing (setup first)')
   local sp, tg = _fx.sponge, _fx.toggle
   local open = tg:get_enabled() == true
   local rain = _is_rain()
   local input, output = sp._sv.input_enabled == true, sp._sv.output_enabled == true
   _fx.arms = _fx.arms + 1
   local out = {
      arm = arm, weather = _weather_uri(), rain = rain, tap_open = open,
      input_enabled = input, output_enabled = output, flow = input and output,
      expected_fix = (rain and not open), expected_stock = rain,
      opted_in = sp._sperf_v388_optin == true, listener = sp._enabled_listener ~= nil,
      output_rate = tonumber(sp:get_output_rate()) or -1,
      roof = _fx.roof ~= nil,
   }
   local okS, sh = pcall(function() return stonehearth.terrain:is_sheltered(_probe()) == true end)
   out.sheltered = okS and sh or false
   out.ok_fix = (input == out.expected_fix) and (output == out.expected_fix)
   out.ok_stock = (input == out.expected_stock) and (output == out.expected_stock)
   log:always('V388HOSTCELL %s weather=%s rain=%s tap_open=%s input=%s output=%s expected_fix=%s expected_stock=%s opted_in=%s listener=%s',
      arm, out.weather, tostring(rain), tostring(open), tostring(input), tostring(output),
      tostring(out.expected_fix), tostring(out.expected_stock), tostring(out.opted_in), tostring(out.listener))
   return out
end

function CELL.setup()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
   assert(_fx.entity == nil, 'fixture already live')
   local anchor = _anchor(TOWN)
   assert(anchor, 'no citizen anchor')
   local ws = stonehearth.weather
   _fx.override_before = ws._sv and ws._sv.weather_override or nil
   _fx.had_override = _fx.override_before ~= nil
   local e = radiant.entities.create_entity(CISTERN, { owner = TOWN })
   local p = radiant.terrain.get_point_on_terrain(_P3(anchor.x + 10, anchor.y, anchor.z + 10))
   -- the root form itself at the point (place_entity left the cistern without a world location, so ACE's shelter check
   -- in _update_weather never ran: chain I, 2026-10-29)
   radiant.terrain.place_entity_at_exact_location(e, p, { force_iconic = false })
   _fx.entity = e
   _fx.sponge = assert(e:get_component('stonehearth_ace:water_sponge'), 'sponge component missing')
   _fx.toggle = assert(e:get_component('stonehearth_ace:toggle_enabled'), 'toggle component missing')
   local st = _state('setup')
   st.entity_id = e:get_id()
   st.location = tostring(p)
   local wl = radiant.entities.get_world_grid_location(e)
   st.located = wl ~= nil
   st.world_location = tostring(wl)
   return st
end

function CELL.weather(arg)
   local uri = type(arg) == 'table' and arg.uri or arg
   assert(type(uri) == 'string' and uri ~= '', 'weather uri required')
   -- ACE's set_weather_override switches synchronously and the new state's
   -- start triggers stonehearth_ace:weather_state_started, which the sponge's
   -- weather listener turns into _update_weather.
   stonehearth.weather:set_weather_override(uri)
   return _state('weather:' .. uri)
end

function CELL.tap(arg)
   local open = type(arg) == 'table' and arg.open or arg
   open = (open == true or open == 'true')
   -- The real producer: toggle_enabled_component set_enabled -> _set_enabled ->
   -- trigger 'stonehearth_ace:enabled_changed' (synchronous).
   _fx.toggle:set_enabled(open)
   return _state('tap:' .. (open and 'open' or 'closed'))
end

function CELL.tap_repeat()
   -- Same value again through the private setter: a repeated open alert.
   _fx.toggle:_set_enabled(_fx.toggle:get_enabled())
   return _state('tap_repeat')
end

function CELL.refresh()
   -- What a weather/startup/V-368 refresh does to the sponge.
   _fx.sponge:_update_weather()
   return _state('refresh')
end

function CELL.read()
   return _state('read')
end

-- the roof a player would build: terrain added and removed during unchanged weather
function CELL.roof(arg)
   local on = type(arg) == 'table' and arg.on or arg
   on = (on == true or on == 'true')
   local loc = assert(radiant.entities.get_world_grid_location(_fx.entity), 'the cistern has no world location')
   if on and not _fx.roof then
      _fx.roof = _radiant.csg.Cube3(_P3(loc.x - 2, loc.y + ROOF_UP, loc.z - 2), _P3(loc.x + 3, loc.y + ROOF_UP + 1, loc.z + 3), _roof_tag())
      radiant.terrain.add_cube(_fx.roof)
   elseif not on and _fx.roof then
      radiant.terrain.subtract_cube(_fx.roof)
      _fx.roof = nil
   end
   return _state(on and 'roof:on' or 'roof:off')
end

function CELL.teardown()
   local out = { arms = _fx.arms, destroyed = false, weather_restored = false, err = '' }
   -- a roof slab stays in the disposable world: subtracting it over a cistern in rain set off stock/ACE hydrology
   -- asserts (chain J, 2026-10-29)
   out.roof_left = _fx.roof ~= nil
   _fx.roof = nil
   local ok, err = pcall(function()
      stonehearth.weather:set_weather_override(_fx.override_before)   -- nil clears the override
      out.weather_restored = true
   end)
   if not ok then out.err = tostring(err) end
   if _fx.entity then
      local okd = pcall(function() radiant.entities.destroy_entity(_fx.entity) end)
      out.destroyed = okd and (not _fx.entity:is_valid())
   end
   _fx.entity, _fx.sponge, _fx.toggle = nil, nil, nil
   log:always('V388HOSTCELL TEARDOWN arms=%d destroyed=%s weather_restored=%s err=%s', out.arms, tostring(out.destroyed), tostring(out.weather_restored), out.err)
   return out
end

function CELL.drive(cmd, arg)
   local fn = ({ setup = CELL.setup, weather = CELL.weather, tap = CELL.tap, tap_repeat = CELL.tap_repeat,
                 refresh = CELL.refresh, roof = CELL.roof, read = CELL.read, teardown = CELL.teardown })[tostring(cmd)]
   assert(fn, 'unknown command ' .. tostring(cmd))
   return fn(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7476f0b0
