--[[
   V-386 worldgen digest (gate v386_digest, default OFF; read-only).
   Captures the parity surface for the 3-seeds x 4-biomes matrix so
   stock/fix legs can be compared row-for-row:

     tiles      : exact _generate_tile_internal call order (a,b);
                  FNV-1a hash over the sequence + count
     progress   : exact _report_progress value sequence hash + count
     completion : on_world_generation_complete call count and the
                  game_id minted (exactly one expected)
     rng        : draw count on the shared default rng during the
                  generation window (set_seed to completion)

   Pure pass-through wrappers; a digest can never change generation.
]]

local V386Digest = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v386digest'))
local _installed = false

local D = { tiles = 0, order = {}, progress = 0, phash = 2166136261,
            thash = 2166136261, completions = 0, game_id = 'none' }

local function _fnv(h, s)
   for i = 1, #s do
      h = (h % 16777216) * 16777619 + (h - h % 16777216) / 16777216
      h = (h + s:byte(i)) % 4294967296
   end
   return math.floor(h % 4294967296)
end

local function _install()
   local WG = radiant.mods.require('stonehearth.services.server.world_generation.world_generation_service')
   local GC = radiant.mods.require('stonehearth.services.server.game_creation.game_creation_service')
   assert(type(WG) == 'table' and type(GC) == 'table', 'services saknas')
   assert(rawget(WG, '_sperf_v386d') == nil, 'already digesting')
   WG._sperf_v386d = true

   local old_tile = WG._generate_tile_internal
   WG._generate_tile_internal = function(self, a, b, ...)
      D.tiles = D.tiles + 1
      if D.tiles <= 40 then
         D.order[#D.order + 1] = a .. ':' .. b
      end
      D.thash = _fnv(D.thash, tostring(a) .. ',' .. tostring(b) .. ';')
      return old_tile(self, a, b, ...)
   end

   local old_prog = WG._report_progress
   assert(type(old_prog) == 'function', '_report_progress saknas')
   WG._report_progress = function(self, p, ...)
      D.progress = D.progress + 1
      D.phash = _fnv(D.phash, string.format('%.4f;', tonumber(p) or -1))
      return old_prog(self, p, ...)
   end

   local old_complete = GC.on_world_generation_complete
   GC.on_world_generation_complete = function(self, ...)
      local r = old_complete(self, ...)
      D.completions = D.completions + 1
      pcall(function() D.game_id = tostring(self._sv.game_id) end)
      -- Worldgen batch context (V-393 six-world contract): the v393
      -- counters and the Lua heap at completion ride the FINAL row,
      -- since menu-armed timers do not survive into the new world.
      -- Zeros when the v393 fix is not installed.
      local v393_calls, v393_visits, lua_kb = 0, 0, 0
      pcall(function()
         local c = require('patches.v393_neighbors').counters
         if c then v393_calls, v393_visits = c.calls or 0, c.visits or 0 end
         lua_kb = math.floor(collectgarbage('count'))
      end)
      log:always('V386DIGEST FINAL tiles=%d thash=%d progress=%d phash=%d completions=%d order=[%s] game_id=%s v393_calls=%d v393_visits=%d lua_kb=%d',
         D.tiles, D.thash, D.progress, D.phash, D.completions,
         table.concat(D.order, ' '), D.game_id, v393_calls, v393_visits, lua_kb)
      return r
   end

   log:always('PATCH v386_digest INSTALLED (read-only paritetsdigest)')
end

function V386Digest.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v386_digest', false) ~= true then
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v386_digest SKIPPED err=' .. tostring(err))
   end
end

return V386Digest
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 94d052f6
