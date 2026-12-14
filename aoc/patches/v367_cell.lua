--[[
   V-367 native release cell (route aoc:drive_v367 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only). G-961: the owned release must be bound to the REAL ref/stack outcome of ACE's
   buffs component without taking another owner's reference. A disposable citizen carries the real ACE weather debuff
   stonehearth_ace:buffs:weather:chilly (single stack, renew_duration); the adds and removes go through the real Radiant
   helper and the real AceBuffsComponent; the module's own _record_apply/_cleanup do the owning and the release (the
   quarantine gate v367_fix stays off -- nothing of the live weather is taken over). The game is paused for the
   drive so the 40-minute buff cannot expire under the readings.
     real_setup       pause; one disposable citizen
     real_ace_control POSITIVE CONTROL: two references, ACE's own non-final remove_buff(uri, false) -> the count and
                      the instance do not move (ace_buffs_component.lua:506-511, ace_buff.lua:206-216); then removed
     real_shared      foreign 1 + weather 1: the owned release -> count 1, the same instance, the foreign reference kept;
                      then the foreign owner's own release removes the buff
     real_all_ours    weather 2: every live reference is ours -> one final removal, the instance gone, count 0
     real_cleanup     remove what is left, destroy the citizen, resume
   Provenance: V367._in_cell (cell_removed), never the receipt.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v367_cell'))
local Point3 = _radiant.csg.Point3
local URI = 'stonehearth_ace:buffs:weather:chilly'

local fx = {}

local function _module()
   local V = require 'patches.v367_weatherstop'
   assert(type(V) == 'table' and type(V._record_apply) == 'function' and type(V._cleanup) == 'function', 'v367 module missing')
   return V
end

local function _origin()
   local o
   pcall(function()
      local t = stonehearth.town:get_town('player_1')
      o = t and t:get_landing_location()
   end)
   assert(o, 'no landing location')
   return o
end

local function _read(out, prefix)
   local c = fx.citizen
   local bc = c:get_component('stonehearth:buffs')
   local inst = bc and bc._sv.buffs[URI] or nil
   out[prefix .. 'refs'] = (bc and bc._sv.ref_counts[URI]) or 0
   out[prefix .. 'inst_n'] = inst and 1 or 0
   local ok, id = pcall(function() return inst.__saved_variables:get_id() end)
   out[prefix .. 'inst_id'] = (ok and id) and tostring(id) or ''
   out[prefix .. 'has_n'] = radiant.entities.has_buff(c, URI) and 1 or 0
   return inst
end

local function _counters(out)
   local V = _module()
   for _, k in ipairs({ 'cell_removed', 'removed_owned', 'release_ineffective', 'count_written', 'replaced', 'delivered', 'err' }) do
      out['d_' .. k] = (V.counters[k] or 0) - ((fx.c0 and fx.c0[k]) or 0)
   end
end

local function _weather_state()
   -- only the release is under test here: a state whose own list names the URI (G-957 allow-list), no persistence
   return { _sv = { unsheltered_debuff = { URI } }, __saved_variables = { mark_changed = function() end } }
end

local function _guard(fn)
   local out = { ok_n = 0 }
   local ok, err = pcall(function() fn(out); out.ok_n = 1 end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.real_setup(arg)
   return _guard(function(out)
      assert(fx.citizen == nil, 'carrier already armed; real_cleanup first')
      local V = _module()
      fx.c0 = {}
      for k, v in pairs(V.counters) do fx.c0[k] = v end
      fx.speed_before = stonehearth.game_speed:get_game_speed()
      stonehearth.game_speed:set_game_speed(0, true)
      local o = _origin()
      local c = stonehearth.population:get_population('player_1'):create_new_citizen()
      radiant.terrain.place_entity(c, radiant.terrain.get_point_on_terrain(Point3(o.x + 6, 0, o.z - 10)) or o)
      fx.citizen = c
      out.citizen = c:get_id()
      out.speed_now = stonehearth.game_speed:get_game_speed()
      out.helper_arity_ok_n = (type(radiant.entities.remove_buff) == 'function') and 1 or 0
      _read(out, 'a_')
   end)
end

function CELL.real_ace_control(arg)
   return _guard(function(out)
      local c = fx.citizen
      assert(c and c:is_valid(), 'no carrier')
      radiant.entities.add_buff(c, URI)
      radiant.entities.add_buff(c, URI)
      local inst0 = _read(out, 'b_')
      radiant.entities.remove_buff(c, URI, false)   -- ACE's own non-final branch, no AOC in between
      local inst1 = _read(out, 'c_')
      out.same_instance_n = rawequal(inst0, inst1) and 1 or 0
      radiant.entities.remove_buff(c, URI, true)
      _read(out, 'd_')
   end)
end

function CELL.real_shared(arg)
   return _guard(function(out)
      local V = _module()
      local c = fx.citizen
      assert(c and c:is_valid(), 'no carrier')
      radiant.entities.add_buff(c, URI)   -- the foreign producer's reference
      local state = _weather_state()
      V._record_apply(state, function() radiant.entities.add_buff(c, URI) end)
      local e = state._sperf_v367_owned and state._sperf_v367_owned[c:get_id()]
      out.owned = (e and e.uris and e.uris[URI] and e.uris[URI].count) or 0
      local inst0 = _read(out, 'b_')
      V._in_cell = true
      local okc, errc = pcall(V._cleanup, state)
      V._in_cell = false
      out.cleanup_ok_n = okc and 1 or 0
      out.cleanup_err = okc and '' or tostring(errc)
      local inst1 = _read(out, 'c_')
      out.same_instance_n = rawequal(inst0, inst1) and 1 or 0
      out.ledger_left_n = (state._sv._aoc_v367_owned ~= nil) and 1 or 0
      _counters(out)
      -- the foreign owner's own release (the real helper + ACE body): the last reference reaches the removal branch
      radiant.entities.remove_buff(c, URI, false)
      _read(out, 'd_')
   end)
end

function CELL.real_all_ours(arg)
   return _guard(function(out)
      local V = _module()
      local c = fx.citizen
      assert(c and c:is_valid(), 'no carrier')
      local state = _weather_state()
      V._record_apply(state, function() radiant.entities.add_buff(c, URI); radiant.entities.add_buff(c, URI) end)
      local e = state._sperf_v367_owned and state._sperf_v367_owned[c:get_id()]
      out.owned = (e and e.uris and e.uris[URI] and e.uris[URI].count) or 0
      _read(out, 'b_')
      local c0 = _module().counters.cell_removed
      V._in_cell = true
      local okc, errc = pcall(V._cleanup, state)
      V._in_cell = false
      out.cleanup_ok_n = okc and 1 or 0
      out.cleanup_err = okc and '' or tostring(errc)
      out.removed_here = _module().counters.cell_removed - c0
      _read(out, 'c_')
      out.ledger_left_n = (state._sv._aoc_v367_owned ~= nil) and 1 or 0
      _counters(out)
   end)
end

function CELL.real_cleanup(arg)
   local out = { ok_n = 0, destroyed_n = 0 }
   local ok, err = pcall(function()
      local V = _module()
      V._in_cell = false
      local c = fx.citizen
      if c and c:is_valid() then
         if radiant.entities.has_buff(c, URI) then radiant.entities.remove_buff(c, URI, true) end
         radiant.entities.destroy_entity(c)
         if not c:is_valid() then out.destroyed_n = 1 end
      end
      stonehearth.game_speed:set_game_speed(fx.speed_before or 1, true)
      out.speed_now = stonehearth.game_speed:get_game_speed()
      _counters(out)
   end)
   fx = {}
   if not ok then out.err = tostring(err) end
   out.ok_n = ok and 1 or 0
   return out
end

-- ---- delivery (G-962) ------------------------------------------------------------------------------------------------
-- The normal weather path: the live weather is switched to ACE's sunny chilly through the weather service's own
-- dynamically_change_weather (the entry ACE's dynamic weather uses); its start applies the unsheltered debuffs to the
-- town through the wrapped _apply_buffs, and the stop comes from the service's own 04:30 switch alarm (the harness'
-- weather override is cleared first through set_weather_override(nil), or the alarm keeps the weather). No cell flag and
-- nothing wrapped here: the first real release books the product receipt. Observation is read-only.
local DWEATHER = 'stonehearth_ace:weather:sunny:chilly'
local DBUFF = 'stonehearth_ace:buffs:weather:chilly'
local dw = {}

local function _dw_state(out)
   local V = _module()
   for _, k in ipairs({ 'applies', 'owned', 'stops', 'removed_owned', 'cell_removed', 'delivered', 'count_written', 'release_ineffective', 'release_uncertain', 'uncertain', 'err' }) do
      out['d_' .. k] = (V.counters[k] or 0) - ((dw.c0 and dw.c0[k]) or 0)
   end
   out.in_cell_n = V._in_cell and 1 or 0
   local cur = stonehearth.weather._sv.current_weather_state
   out.weather_now = cur and tostring(cur:get_uri()) or 'none'
   out.stopped_n = (dw.state ~= nil and not rawequal(cur, dw.state)) and 1 or 0
   local n = 0
   pcall(function()
      for _, c in stonehearth.population:get_population('player_1'):get_citizens():each() do
         if radiant.entities.has_buff(c, DBUFF) then n = n + 1 end
      end
   end)
   out.chilly_n = n
   local okt, t = pcall(function() return stonehearth.calendar:get_time_and_date() end)
   out.clock = okt and t and string.format('%02d:%02d', tonumber(t.hour) or -1, tonumber(t.minute) or -1) or '?'
   out.speed = stonehearth.game_speed:get_game_speed()
end

function CELL.deliver_setup(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(dw.c0 == nil, 'delivery already armed')
      local V = _module()
      assert(V._in_cell == false, 'the cell flag must be down for the delivery')
      local WS = radiant.mods.require('stonehearth.services.server.weather.weather_state')
      out.fix_wrapped_n = rawget(WS, '_sperf_v367f') and 1 or 0
      dw.c0 = {}
      for k, v in pairs(V.counters) do dw.c0[k] = v end
      local before = stonehearth.weather._sv.current_weather_state
      out.weather_before = before and tostring(before:get_uri()) or 'none'
      -- the harness world pins its weather with an override, and the 04:30 alarm never switches an overridden weather
      -- (weather_service.lua:32-36; batch277 v277a: 04:54 and the chilly state still current): the service's own
      -- set_weather_override(nil) restores normal daily switching before the chilly start
      out.override_before = tostring(stonehearth.weather._sv.weather_override)
      if stonehearth.weather._sv.weather_override ~= nil then stonehearth.weather:set_weather_override(nil) end
      out.override_now = tostring(stonehearth.weather._sv.weather_override)
      stonehearth.weather:dynamically_change_weather(DWEATHER)
      dw.state = stonehearth.weather._sv.current_weather_state
      _dw_state(out)
      out.stopped_n = 0
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.deliver_state(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(dw.c0, 'delivery not armed')
      _dw_state(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v367_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c0b23134
