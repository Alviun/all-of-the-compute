--[[
   V-1334 (Codex G-1348 PER-CANDIDATE-DISTANCE-AND-MERCHANT-PICK; kill switch v1334_fix, default on; server).
   Distances that only rank or test a range are compared squared through the engine's own distance_to_squared. For
   two values of one native point class it subtracts per axis and sums the squares in the same order as
   (a - b):length_squared() (research/server_recurring_20261125/point_distance.py: the int and double bodies of the
   shipped x64 DLL), so the value is the same without the temporary difference point. The game's Lua names the double
   point Point3 (mob:get_world_location) and the int point Point3i (mob:get_world_grid_location). Only a pair of
   values of one class that V.distance_forms() verified at install (native userdata, one shared metatable per class,
   both forms equal on probe values) takes that path; every other pair keeps the subtraction.

   This module: a pinned replica of ACE's Work:_get_close_citizen (ai/actions/merchant/work_action.lua 73-105). The
   first two close citizens are kept in two locals and the current one is number 3, where ACE builds a table per
   search; the same rng:get_int(1, 3) call and the same choice, and the nearest citizen when fewer than three are
   close. A location that is not a verified class runs ACE's body. MPGate.latched_for first.
   The other V-1334 parts use V.distance_forms(): V-1254's pet friends (v1254_petfriends.lua) and quick_wins' Q2
   conversation range.
   One bounded `V1334 DELIVERED #1` outside a cell.
]]
local MPGate = require 'lib.mp_gate'
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1334'))

local V = {}
local _installed = false
local _c = { scans = 0, points_saved = 0, picks_of_three = 0, stock_shape = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V.on = false

V.CLASS = 'stonehearth_ace.ai.actions.merchant.work_action'
V.PIN = { 'stonehearth_ace/ai/actions/merchant/work_action.lua', 73, 105, 'c5dd3d53:1341' }

-- probe pairs: whole numbers and the range boundary 3-4-5 for both classes; fractions and large magnitudes for the
-- double class
local PROBES = {
   Point3i = { { 1, -2, 3, -4, 5, 7 }, { 0, 0, 0, 0, 0, 0 }, { 1000, -64, 2048, -3, 77, -900 }, { 3, 4, 0, 0, 0, 0 } },
   Point3 = { { 1, -2, 3, -4, 5, 7 }, { 0, 0, 0, 0, 0, 0 }, { 1000, -64, 2048, -3, 77, -900 }, { 3, 4, 0, 0, 0, 0 },
              { 0.1, 0.2, 0.3, 0.7, -1.3, 2.9 }, { 1e-3, 12345.678, -0.5, 3.25, -7.125, 9.0625 },
              { 1 / 3, 2 / 3, 5 / 7, -1 / 7, 0.1, 1e6 }, { 0.5, 0, 0.5, 0.5, 0, 0.5 } },
}
local _forms, _forms_why

-- { [metatable] = distance_to_squared } for the classes whose two forms agree (nil when none does), and the reasons a
-- class was left out
function V.distance_forms()
   if _forms ~= nil or _forms_why ~= nil then return _forms, _forms_why end
   local forms, why, n = {}, {}, 0
   for _, cls in ipairs({ 'Point3', 'Point3i' }) do
      local ok, err = pcall(function()
         local function need(cond, msg) if not cond then error(msg, 0) end end
         local ctor = _radiant.csg[cls]
         need(ctor ~= nil, 'missing')
         local a, b = ctor(1, -2, 3), ctor(-4, 5, 7)
         need(type(a) == 'userdata', 'not native: ' .. type(a))
         local mt = getmetatable(a)
         need(type(mt) == 'table' and rawequal(getmetatable(b), mt), 'metatable not shared')
         need(forms[mt] == nil, 'metatable shared with another class')
         local dist = a.distance_to_squared
         need(dist ~= nil, 'distance_to_squared missing')
         for _, p in ipairs(PROBES[cls]) do
            local x, y = ctor(p[1], p[2], p[3]), ctor(p[4], p[5], p[6])
            local d = x - y
            need(rawequal(getmetatable(d), mt), 'the difference is another class')
            local s, q = d:length_squared(), dist(x, y)
            need(type(q) == 'number' and s == q, string.format('forms differ: %.17g ~= %s', s, tostring(q)))
         end
         forms[mt] = dist
      end)
      if ok then n = n + 1 else why[#why + 1] = cls .. ' ' .. tostring(err) end
   end
   _forms = n > 0 and forms or nil
   _forms_why = #why > 0 and table.concat(why, '; ') or nil
   return _forms, _forms_why
end
function V._reset_forms() _forms, _forms_why = nil, nil end

local function _receipt()
   if V._cell_active or _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function() log:always('V1334 DELIVERED #1 merchant: a merchant picked a citizen to face without a candidate table or difference points') end)
end

-- ACE work_action.lua 73-105 with the first two close citizens in locals (V-1334); distances squared as above
function V._make(orig, forms, rng)
   return function(self, player_id, location, min_range_squared)
      if MPGate.latched_for('v1334_fix') then
         return orig(self, player_id, location, min_range_squared)
      end
      local mt = getmetatable(location)
      local dist = mt and forms[mt]
      if not dist then
         _c.stock_shape = _c.stock_shape + 1
         return orig(self, player_id, location, min_range_squared)
      end
      _c.scans = _c.scans + 1
      if _c.delivered == 0 then _receipt() end
      local closest_citizen, closest_distance
      local first, second
      local pop = stonehearth.population:get_population(player_id)
      local citizens = pop:get_citizens()
      for id, citizen in citizens:each() do
         -- make sure the citizen is not suspended (away or disconnected)
         if not radiant.entities.is_entity_suspended(citizen) then
            if citizen:is_valid() then
               local pass = true

               local citizen_location = citizen:add_component('mob'):get_world_location()
               if citizen_location then
                  local distance_squared
                  if rawequal(getmetatable(citizen_location), mt) then
                     distance_squared = dist(location, citizen_location)
                     _c.points_saved = _c.points_saved + 1
                  else
                     distance_squared = (location - citizen_location):length_squared()
                  end
                  if not closest_distance or distance_squared < closest_distance then
                     closest_citizen = citizen
                     closest_distance = distance_squared
                  end

                  if distance_squared <= min_range_squared then
                     if not first then
                        first = citizen
                     elseif not second then
                        second = citizen
                     else
                        -- if we've found three, go ahead and just return one of them
                        _c.picks_of_three = _c.picks_of_three + 1
                        local k = rng:get_int(1, 3)
                        if k == 1 then return first elseif k == 2 then return second elseif k == 3 then return citizen end
                        return nil
                     end
                  end
               end
            end
         end
      end

      return closest_citizen
   end
end

local function _pinned(fn)
   local p = V.PIN
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   if src:sub(-#p[1]) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3] and h == p[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

function V.install_on(C, forms, rng)
   assert(type(C) == 'table', 'merchant work action missing')
   assert(rawget(C, '_aoc_v1334') == nil, 'already installed')
   local f = rawget(C, '_get_close_citizen')
   local ok, why = _pinned(f)
   assert(ok, '_get_close_citizen is not the pinned ACE body: ' .. tostring(why))
   assert(type(forms) == 'table' and next(forms) ~= nil, 'no verified point class')
   assert(rng ~= nil, 'default rng missing')
   V.orig = f
   rawset(C, '_aoc_v1334', true)
   rawset(C, '_get_close_citizen', V._make(f, forms, rng))
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1334_merchant SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1334_fix', true) == false then
      log:always('PATCH v1334_merchant SKIPPED (kill switch mods.aoc.v1334_fix=false)')
      return
   end
   local ok, err = pcall(function()
      local forms, why = V.distance_forms()
      assert(forms, 'no verified point class: ' .. tostring(why))
      V.install_on(radiant.mods.require(V.CLASS), forms, _radiant.math.get_default_rng())
   end)
   if not ok then
      log:always('PATCH v1334_merchant SKIPPED err=%s', tostring(err))
      return
   end
   V.on = true
   pcall(function() require('lib.perf_counters').register('v1334', _c) end)
   log:always('PATCH v1334_merchant INSTALLED (a merchant picks the citizen to face without a candidate table, distances squared by the engine; same picks and random calls)')
end

function V.state()
   local o = { on = V.on and 1 or 0 }
   for k, v in pairs(_c) do o[k] = v end
   return o
end

function V._reset()
   _installed, V.on = false, false
   for k in pairs(_c) do _c[k] = 0 end
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7ce2524e
