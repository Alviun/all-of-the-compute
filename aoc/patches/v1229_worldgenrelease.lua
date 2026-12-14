--[[
   V-1229 World generation's buffers released when the world is done (gate v1229_fix, default on; kill switch
   mods.aoc.v1229_fix=false; server; MP runs stock via lib.mp_gate).

   After on_world_generation_complete, WorldGenerationService keeps the whole blueprint (micro, elevation, feature and
   habitat maps of every tile including the margin), the terrain generator with its 288x288 buffer and the detailer's
   edge map, the height map renderer, the micro map generator and the landscaper's noise buffers. Nothing reads them
   again: tiles are only generated before the game starts (stock's own TODO), and after a load none of them exist.

   Fix: at the end of the game-loop tick in which stonehearth:world_generation_complete fired, those references are
   dropped (the overview map and the landscaper stay: other code may ask for them). With mods.aoc.v1229_measure=true
   (cells) a full collection before and after gives the freed size in the receipt row.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1229'))

V.FIELDS = { '_blueprint', '_terrain_generator', '_height_map_renderer', '_micro_map_generator' }
V.LANDSCAPER_FIELDS = { '_noise_map_buffer', '_density_map_buffer' }

local _installed, _armed = false, false
local _c = { releases = 0, fields = 0, freed_kb = -1, mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

function V.release(wgs, measure)
   if MPGate.latched() then _c.mp = _c.mp + 1; return 0 end
   if type(wgs) ~= 'table' then return 0 end
   local before = measure and (collectgarbage('collect') or true) and collectgarbage('count') or nil
   local n = 0
   for _, k in ipairs(V.FIELDS) do
      if rawget(wgs, k) ~= nil then rawset(wgs, k, nil); n = n + 1 end
   end
   local land = rawget(wgs, '_landscaper')
   if type(land) == 'table' then
      for _, k in ipairs(V.LANDSCAPER_FIELDS) do
         if rawget(land, k) ~= nil then rawset(land, k, nil); n = n + 1 end
      end
   end
   _c.releases = _c.releases + 1
   _c.fields = _c.fields + n
   if before then
      collectgarbage('collect')
      _c.freed_kb = math.floor(before - collectgarbage('count'))
   end
   if n > 0 and _c.delivered == 0 and not V._cell_active then
      _c.delivered = 1
      pcall(function()
         log:always('V1229 DELIVERED #1 world generation released %d finished buffers%s', n,
            _c.freed_kb >= 0 and string.format(' (%d KB freed)', _c.freed_kb) or '')
      end)
   end
   return n
end

function V.state()
   local out = { armed = _armed and 1 or 0 }
   for k, v in pairs(_c) do out[k] = v end
   return out
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1229_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1229_fix', true) == false then
      log:always('PATCH v1229_fix SKIPPED (kill switch mods.aoc.v1229_fix=false)')
      return
   end
   local measure = radiant.util.get_config('v1229_measure', false) == true
   local ok, err = pcall(function()
      local gcs = stonehearth.game_creation
      assert(gcs, 'game creation service missing')
      radiant.events.listen(gcs, 'stonehearth:world_generation_complete', function()
         radiant.events.listen_once(radiant, 'radiant:gameloop:end', function()
            local okr, errr = pcall(V.release, stonehearth.world_generation, measure)
            if not okr then pcall(function() log:always('V1229 release fault %s', tostring(errr)) end) end
         end)
      end)
   end)
   _armed = ok
   if not ok then
      log:always('PATCH v1229_fix SKIPPED err=%s', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v1229', _c) end)
   log:always('PATCH v1229_fix INSTALLED (world generation drops its finished blueprint and generators when the world is done; MP runs stock)')
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b1e182b7
