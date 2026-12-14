--[[
   V-1228 Embark terrain generation without repeated pure work (gate v1228_fix, default on, and one switch per part:
   v1228_quantize, v1228_normals, v1228_noise; server; MP runs stock via lib.mp_gate). Every part gives the
   bit-identical tile.

   quantize  TerrainGenerator:generate_tile (terrain_generator.lua:36-47) fills the 288x288 oversize map with one
             micro-map value per 32x32 block (:60-72) and then quantizes all 82 944 cells one by one (:74-83). The
             replica quantizes each micro value once and fills the block with the result; quantize is a pure
             function of the value, so every cell holds what stock computes. Only when the micro map covers the whole
             buffer; otherwise stock runs.
   normals   TerrainDetailer:_get_edge_normals (terrain_detailer.lua:108-147) makes a new table for each of the 65 536
             cells of a tile, also the cells without an edge (most of them); the replica returns one shared empty
             table for those. Every reader only counts or iterates the list (detail, _get_normal_permutes), none
             writes into it.
   noise     During TerrainDetailer:detail the detail functions call SimplexNoise.proportional_simplex_noise for every
             edge cell with coordinates already rounded to a coarse grid, so neighbours repeat the same call. For the
             duration of one detail call the function answers a repeated argument list from a table; the noise is a
             pure function of its arguments (the native simplex_noise_2d), so the answers are the same. The table is
             dropped when detail returns. Extra Map Options replaces _initialize_detailer; the memo keys on the full
             argument list, not on how a detail function rounds, so it holds for any detail function.
]]

local MPGate = require 'lib.mp_gate'
local TIG = require 'patches.thought_icon_guard'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1228'))

local TG_CLASS = 'stonehearth.services.server.world_generation.terrain_generator'
local TD_CLASS = 'stonehearth.services.server.world_generation.terrain_detailer'
local SN_MODULE = 'stonehearth.lib.math.simplex_noise'
local TG_SRC = 'stonehearth/services/server/world_generation/terrain_generator.lua'
local TD_SRC = 'stonehearth/services/server/world_generation/terrain_detailer.lua'
V.PINS = {
   generate_tile = { TG_SRC, 36, 47, 'db7bce8c:514' },
   _create_oversize_map_from_micro_map = { TG_SRC, 60, 72, 'd89255a2:776' },
   _quantize_height_map = { TG_SRC, 74, 83, '9c242339:441' },
   _get_edge_normals = { TD_SRC, 108, 147, '566bef2d:1131' },
   detail = { TD_SRC, 150, 180, 'c0625eaa:1506' },
}

local _installed = false
local _parts = { quantize = false, normals = false, noise = false }
local _c = { tiles = 0, tiles_stock = 0, quantize_calls = 0, cells_filled = 0, normals_cells = 0, normals_shared = 0,
             details = 0, noise_calls = 0, noise_hits = 0, noise_unkeyed = 0, mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

local function _deliver()
   if _c.delivered == 0 and not V._cell_active then
      _c.delivered = 1
      pcall(function() log:always('V1228 DELIVERED #1 an embark tile was generated without repeating the same quantization, tables and noise') end)
   end
end

-- quantize ---------------------------------------------------------------------------------------------------------
function V._wrap_generate_tile(orig)
   return function(self, i, j, micro_map)
      local over = self._oversize_map_buffer
      local mbs = self._macro_block_size
      if MPGate.latched() then _c.mp = _c.mp + 1; return orig(self, i, j, micro_map) end
      if type(over) ~= 'table' or type(mbs) ~= 'number' or micro_map.width * mbs ~= over.width or micro_map.height * mbs ~= over.height then
         _c.tiles_stock = _c.tiles_stock + 1
         return orig(self, i, j, micro_map)
      end
      local quantizer = self._biome:get_quantizer()
      local width = over.width
      for mj = 1, micro_map.height do
         for mi = 1, micro_map.width do
            local value = quantizer:quantize(micro_map:get(mi, mj))
            _c.quantize_calls = _c.quantize_calls + 1
            local offset = ((mj - 1) * mbs) * width + (mi - 1) * mbs
            for _ = 1, mbs do
               for k = 1, mbs do over[offset + k] = value end
               offset = offset + width
            end
         end
      end
      _c.cells_filled = _c.cells_filled + over.width * over.height
      _c.tiles = _c.tiles + 1
      local tile_map = self:_extract_tile_map(over)
      self:_add_additional_details(i, j, tile_map, micro_map)
      _deliver()
      return tile_map
   end
end

-- normals ----------------------------------------------------------------------------------------------------------
local NO_NORMALS = {}
V.NO_NORMALS = NO_NORMALS
V._orig = {}   -- the stock slots, for the new-game census's parity check

function V._get_edge_normals(self, tile_map, x, y)
   local offset = tile_map:get_offset(x, y)
   local altitude = tile_map[offset]
   local terrain_type = self._biome:get_terrain_type(altitude)
   local max_delta = self._terrain_info[terrain_type].step_size
   local width = tile_map.width
   local height = tile_map.height
   local normals = nil
   _c.normals_cells = _c.normals_cells + 1
   if x > 1 and altitude - tile_map[offset - 1] >= max_delta then
      normals = normals or {}; normals[#normals + 1] = { x = -1, y = 0 }
   end
   if x < width and altitude - tile_map[offset + 1] >= max_delta then
      normals = normals or {}; normals[#normals + 1] = { x = 1, y = 0 }
   end
   if y > 1 and altitude - tile_map[offset - width] >= max_delta then
      normals = normals or {}; normals[#normals + 1] = { x = 0, y = -1 }
   end
   if y < height and altitude - tile_map[offset + width] >= max_delta then
      normals = normals or {}; normals[#normals + 1] = { x = 0, y = 1 }
   end
   if normals then return normals end
   _c.normals_shared = _c.normals_shared + 1
   return NO_NORMALS
end

function V._wrap_normals(orig)
   return function(self, tile_map, x, y)
      if MPGate.latched() then return orig(self, tile_map, x, y) end
      return V._get_edge_normals(self, tile_map, x, y)
   end
end

-- noise ------------------------------------------------------------------------------------------------------------
local function _sub(t, k)
   local n = t[k]
   if n == nil then n = {}; t[k] = n end
   return n
end

-- a value that can be a table key: not nil and not NaN
local function _keyable(x)
   return x ~= nil and x == x
end

local function _memo_noise(stock)
   local memo = {}
   return function(octaves, persistence_ratio, bandlimit, mean, range, vertical_scaling, seed, i, j)
      _c.noise_calls = _c.noise_calls + 1
      -- A nil or NaN argument cannot index the memo ("table index is NaN" ended world generation for a player whose
      -- biome gave such a noise parameter, diagnostics 2026-11-20): that call is the game's own, unmemoized.
      if not (_keyable(octaves) and _keyable(persistence_ratio) and _keyable(bandlimit) and _keyable(mean) and _keyable(range)
              and _keyable(vertical_scaling) and _keyable(seed) and _keyable(i) and _keyable(j)) then
         _c.noise_unkeyed = _c.noise_unkeyed + 1
         return stock(octaves, persistence_ratio, bandlimit, mean, range, vertical_scaling, seed, i, j)
      end
      local t = _sub(_sub(_sub(_sub(_sub(_sub(_sub(_sub(memo, octaves), persistence_ratio), bandlimit), mean), range), vertical_scaling), seed), i)
      local v = t[j]
      if v == nil then
         v = stock(octaves, persistence_ratio, bandlimit, mean, range, vertical_scaling, seed, i, j)
         t[j] = v
      else
         _c.noise_hits = _c.noise_hits + 1
      end
      return v
   end
end

V._memo_noise = _memo_noise   -- the offline test drives the memo directly

function V._wrap_detail(orig, SN)
   return function(self, ...)
      if MPGate.latched() then return orig(self, ...) end
      local stock = SN.proportional_simplex_noise
      local memo = _memo_noise(stock)
      SN.proportional_simplex_noise = memo
      _c.details = _c.details + 1
      local ok, err = pcall(orig, self, ...)
      if SN.proportional_simplex_noise == memo then SN.proportional_simplex_noise = stock end
      if not ok then error(err, 0) end
   end
end

-- install ----------------------------------------------------------------------------------------------------------
local function _pin(C, name)
   local ok, why = TIG._matches(rawget(C, name), V.PINS[name])
   assert(ok, name .. ' is not the pinned stock body: ' .. tostring(why))
end

function V._install_quantize(TG)
   assert(rawget(TG, '_aoc_v1228q') == nil, 'already patched')
   _pin(TG, 'generate_tile'); _pin(TG, '_create_oversize_map_from_micro_map'); _pin(TG, '_quantize_height_map')
   TG._aoc_v1228q = true
   V._orig.generate_tile = rawget(TG, 'generate_tile')
   TG.generate_tile = V._wrap_generate_tile(rawget(TG, 'generate_tile'))
end

function V._install_normals(TD)
   assert(rawget(TD, '_aoc_v1228n') == nil, 'already patched')
   _pin(TD, '_get_edge_normals')
   TD._aoc_v1228n = true
   V._orig._get_edge_normals = rawget(TD, '_get_edge_normals')
   TD._get_edge_normals = V._wrap_normals(rawget(TD, '_get_edge_normals'))
end

function V._install_noise(TD, SN)
   assert(rawget(TD, '_aoc_v1228s') == nil, 'already patched')
   _pin(TD, 'detail')
   assert(type(SN) == 'table' and type(SN.proportional_simplex_noise) == 'function', 'simplex noise module missing')
   TD._aoc_v1228s = true
   V._orig.detail = rawget(TD, 'detail')
   TD.detail = V._wrap_detail(rawget(TD, 'detail'), SN)
end

function V.state()
   local out = { quantize = _parts.quantize and 1 or 0, normals = _parts.normals and 1 or 0, noise = _parts.noise and 1 or 0 }
   for k, v in pairs(_c) do out[k] = v end
   return out
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1228_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1228_fix', true) == false then
      log:always('PATCH v1228_fix SKIPPED (kill switch mods.aoc.v1228_fix=false)')
      return
   end
   local done = {}
   local function part(name, fn)
      if radiant.util.get_config('v1228_' .. name, true) == false then
         done[#done + 1] = name .. '=off'
         return
      end
      local ok, err = pcall(fn)
      _parts[name] = ok
      done[#done + 1] = name .. '=' .. (ok and 'on' or ('skipped ' .. tostring(err)))
   end
   part('quantize', function() V._install_quantize(radiant.mods.require(TG_CLASS)) end)
   part('normals', function() V._install_normals(radiant.mods.require(TD_CLASS)) end)
   part('noise', function() V._install_noise(radiant.mods.require(TD_CLASS), radiant.mods.require(SN_MODULE)) end)
   pcall(function() require('lib.perf_counters').register('v1228', _c) end)
   if _parts.quantize or _parts.normals or _parts.noise then
      log:always('PATCH v1228_fix INSTALLED (embark terrain without repeated quantization, tables and noise: %s; MP runs stock)', table.concat(done, ', '))
   else
      log:always('PATCH v1228_fix SKIPPED (%s)', table.concat(done, ', '))
   end
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 0b057e7d
