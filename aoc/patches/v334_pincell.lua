--[[
   V-334/V-353 pin experiment (gate v334_pin_cell, default OFF; read-only for
   the game world). Decides the ownership design before it is built: which
   holders pin a filter closure once every Lua-side reference is dropped?
   stonehearthd.dll exports create_spatial_cache but NO destroy_spatial_cache,
   so if the native SpatialCache keeps the closure alive, no Lua-side owner
   can ever release it and the retained families are engine-bound.

   Arms (each closure created in a helper frame, all AOC refs dropped, two
   full collections, survival read from a weak-key ledger):
     A  untouched closure                              -> must be collected (control)
     B  _radiant.sim.create_spatial_cache(fn, key)     -> ? (native pin question)
     C  _radiant.sim.FilterResultCache + consider      -> ? (FRC object dropped)
     D  ACE storage entry created then removed by key  -> must be collected
     E  stonehearth.ai:create_spatial_cache (stock)    -> survives (SPATIAL_CACHES, control)
     F  stonehearth.ai:fast_call_filter_fn (stock)     -> survives (FAST_CALL_CACHES, control)
]]

local V334PIN = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v334pin'))
local _installed = false

local function _collect()
   collectgarbage('collect'); collectgarbage('collect'); collectgarbage('collect')
end

local function _run_cell()
   local ledger = setmetatable({}, { __mode = 'k' })
   local fails, notes = {}, {}
   local function check(cond, name) if not cond then fails[#fails + 1] = name end end
   local function alive(tag)
      for fn, t in pairs(ledger) do if t == tag then return true end end
      return false
   end
   local sim = _radiant.sim
   local FRC = sim.FilterResultCache
   local entity = nil
   -- Each arm's closure is born and used inside this helper's frame, so no
   -- live register keeps it alive once the helper returns.
   local function arm(tag, use)
      local fn = function(e) return true end
      ledger[fn] = tag
      if use then use(fn) end
   end
   local ok, err = pcall(function()
      local pop = stonehearth.population:get_population('player_1')
      local citizens = pop and pop:get_citizens()
      if citizens then
         for _, c in citizens:each() do entity = c; break end
      end
      local SC = require 'stonehearth.components.storage.storage_component'
      local fake = { _storage_filter_cache = {}, _num_storage_filter_caches = 0, _sv = { items = {} } }
      -- A: control, nothing touches the closure.
      arm('A')
      -- B: native spatial cache only, no Lua holder.
      arm('B', function(fn) sim.create_spatial_cache(fn, tostring(fn), 'aoc v334 pin cell B') end)
      -- C: native FilterResultCache, evaluated once, then the FRC reference dropped.
      arm('C', function(fn)
         local rc = FRC(FRC.INVALIDATE_ON_MOVE + FRC.INVALIDATE_ON_PLAYER_ID_CHANGED)
         rc:set_filter_fn('aoc v334 pin cell C ' .. tostring(fn), fn)
         if entity then rc:consider_entity(entity) end
      end)
      -- D: ACE per-storage entry created through the class body, then removed by key.
      arm('D', function(fn)
         SC._get_filter_cache(fake, fn)
         fake._storage_filter_cache[fn] = nil
      end)
      -- E: stock spatial registration (SPATIAL_CACHES strong) -> expected survivor.
      arm('E', function(fn) stonehearth.ai:create_spatial_cache(fn, tostring(fn), 'aoc v334 pin cell E') end)
      -- F: stock fast call (FAST_CALL_CACHES strong) -> expected survivor.
      if entity then
         arm('F', function(fn) stonehearth.ai:fast_call_filter_fn(fn, entity) end)
      end
      _collect()
      local a, b, c, d, e, f = alive('A'), alive('B'), alive('C'), alive('D'), alive('E'), alive('F')
      notes[#notes + 1] = string.format('A_untouched=%s B_native_spatial=%s C_native_frc=%s D_storage_entry_removed=%s E_stock_spatial=%s F_stock_fastcall=%s entity=%s',
         tostring(a), tostring(b), tostring(c), tostring(d), tostring(e), tostring(f), tostring(entity ~= nil))
      check(a == false, 'A: untouched closure collected')
      check(d == false, 'D: storage entry removed by key -> collected')
      check(e == true, 'E: stock create_spatial_cache pins (control)')
      if entity then check(f == true, 'F: stock fast_call pins (control)') end
      -- B and C are the questions, not assertions: their answers decide the design.
      notes[#notes + 1] = 'native_spatial_pins=' .. tostring(b) .. ' native_frc_pins=' .. tostring(c)
      notes[#notes + 1] = 'has_destroy_spatial_cache=' .. tostring(type(sim.destroy_spatial_cache) == 'function')
   end)
   if not ok then fails[#fails + 1] = 'kast: ' .. tostring(err) end
   log:always('V334PIN %s arms=6 %s%s', #fails == 0 and 'PASS' or 'FAIL', table.concat(notes, ' '),
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V334PIN.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   local want = radiant.util.get_config('v334_pin_cell', false)
   if want ~= true and want ~= 'true' then return end
   log:always('PATCH v334_pin_cell ARMED (read-only pin experiment at world-ready)')
   local fired = false
   local function arm()
      if fired then return end
      fired = true
      local okc, errc = pcall(_run_cell)
      if not okc then log:always('V334PIN FAIL arms=6 kast=%s', tostring(errc)) end
   end
   radiant.events.listen_once(radiant, 'aoc:benchmark:world_ready', arm)
   radiant.events.listen_once(radiant, 'radiant:new_game', arm)
   radiant.events.listen_once(radiant, 'radiant:game_loaded', arm)
end

return V334PIN
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e23e121c
