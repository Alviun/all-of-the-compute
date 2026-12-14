--[[
   V-1475 Player toggle block_mining_golems, "Block mining golems" (Codex G-1389, 2026-11-29; default OFF on Alviun's
   word the same day: the player alone turns the blocking on, until then mining is ACE's; kill switch v1475_fix; server,
   ACE; MPGate first).

   ACE's mining service rolls a mined block's loot table (monkey_patches/ace_mining_service.lua:11-25,
   AceMiningService:roll_loot) and returns its items and a list of spawns; the mining zone hands both to output_items
   (ace_mining_zone_component.lua:339, ace_dig_adjacent_action.lua:61-73), which places each spawn after its own chance
   roll and opens the warning (ace_entities.lua:539-541, 559-). ACE's mining tables (services/server/mining/
   mining_loot_tables.json, since 0.9.6.22; two coal golems more since 0.9.6.23) spawn nine little golems, every one
   hostile with a warning. A remote mine gets no warning in time:
   the golem already stands at the worker. With the toggle on the wrapper leaves exactly those golem spawns out of the
   roll. The items are not rolled again; other mods' spawns, raids, golems that split and enemies already out are not
   touched, and a hostile find outside mining (a tree's loot, an encounter) is not a mining roll. Off is ACE's behaviour
   (biome, depth, difficulty, warning; peaceful stays peaceful).
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1475'))
local _installed = false
local _c = { rolls = 0, dropped = 0, kept = 0, on = 0, mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

-- every spawn in ACE's mining tables: seven since 0.9.6.22 and the two little coal golems of 0.9.6.23 (0.9.6.21b has
-- none). The big coal golem of the raids is no mining spawn and is not listed.
V.GOLEMS = {
   ['stonehearth:monsters:forest:little_stone_golem'] = true,
   ['stonehearth_ace:monsters:forest:little_mud_golem'] = true,
   ['stonehearth_ace:monsters:forest:little_copper_golem'] = true,
   ['stonehearth_ace:monsters:forest:little_tin_golem'] = true,
   ['stonehearth_ace:monsters:forest:little_iron_golem'] = true,
   ['stonehearth_ace:monsters:forest:little_silver_golem'] = true,
   ['stonehearth_ace:monsters:forest:little_gold_golem'] = true,
   ['stonehearth_ace:monsters:forest:little_brown_coal_golem'] = true,
   ['stonehearth_ace:monsters:forest:little_coal_golem'] = true,
}

-- true only when the player turned the blocking on; the default (off) is ACE's mining enemies
V.blocking = function() return radiant.util.get_global_config('mods.aoc.block_mining_golems', false) == true end

local function _is_golem(s)
   return type(s) == 'table' and V.GOLEMS[s.uri] == true and type(s.options) == 'table' and s.options.hostile == true
end

-- the spawns without ACE's mining golems; the same table when there is none
function V._filter(spawns)
   local n = 0
   for _, s in ipairs(spawns) do if _is_golem(s) then n = n + 1 end end
   if n == 0 then return spawns, 0 end
   local kept = {}
   for _, s in ipairs(spawns) do if not _is_golem(s) then kept[#kept + 1] = s end end
   return kept, n
end

function V._wrap(old)
   return function(self, block_kind)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return old(self, block_kind)
      end
      local uris, spawns = old(self, block_kind)
      if type(spawns) ~= 'table' or next(spawns) == nil then return uris, spawns end
      _c.rolls = _c.rolls + 1
      if not V.blocking() then
         _c.on = _c.on + 1
         return uris, spawns
      end
      local kept, n = V._filter(spawns)
      _c.dropped = _c.dropped + n
      _c.kept = _c.kept + #kept
      if n > 0 and _c.delivered == 0 and not V._cell_active then
         _c.delivered = 1
         pcall(function() log:always('V1475 DELIVERED #1 a mined %s block\'s golem was left out (block_mining_golems on)', tostring(block_kind)) end)
      end
      return uris, kept
   end
end

-- exposed for the offline test
function V._install(MS)
   assert(type(MS) == 'table' and type(MS.roll_loot) == 'function', 'MiningService.roll_loot missing')
   assert(rawget(MS, '_aoc_v1475_installed') == nil, 'already patched')
   -- ACE's body, or V-1402's wrapper that runs it unchanged (it only blanks log text)
   local src = tostring(debug.getinfo(MS.roll_loot, 'S').source or ''):gsub('\\', '/'):lower()
   assert(src:find('ace_mining_service', 1, true) or src:find('v1402_lootlog', 1, true), 'roll_loot is not ACE\'s: ' .. src)
   rawset(MS, '_aoc_v1475_installed', true)
   MS.roll_loot = V._wrap(MS.roll_loot)
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1475_fix', true) == false then
      log:always('PATCH v1475_fix SKIPPED (kill switch mods.aoc.v1475_fix=false)')
      return
   end
   local ok, err = pcall(function()
      assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
      V._install(radiant.mods.require('stonehearth.services.server.mining.mining_service'))
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1475', _c) end) end
   log:always('PATCH v1475_fix %s', ok and ('INSTALLED (block_mining_golems=' .. tostring(V.blocking()) .. ': mining rolls ' ..
      (V.blocking() and 'leave out' or 'keep') .. ' ACE\'s golems)') or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2d8fc382
