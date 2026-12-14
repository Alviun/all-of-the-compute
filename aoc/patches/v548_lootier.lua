--[[
   V-548 (gate v548_fix, default on; kill switch mods.aoc.v548_fix=false; SP only via lib.mp_gate; Alviun 2026-10-29
   approved the gameplay change). A tiered loot chest in a game-master camp (Rayya's Children zombie chest camp, which
   inherits the stock tiers at net worth 0 / 2000 / 8000) picks its loot with
   camp_piece_tiered_chest.lua:24-30: the FIRST entry in pairs order whose threshold the town's net worth reaches,
   then break. pairs order is not the authored order, so a rich town can get a lower tier's loot (at 8000-10000 the
   2000 tier was taken although the 8000 tier qualified).

   Fix: a pass-through on TieredChest:create_piece (pinned span and body hash). It reads the same net worth the body
   reads (:12-18), finds the qualifying entry with the highest threshold (the first in pairs order on a tie) and, only
   when that differs from what the body would take, runs the original with a shallow copy of info whose loot_chests
   holds just that entry; the body then creates, places, turns and registers the chest exactly as before. No JSON is
   sorted or changed; a non-number threshold or no qualifying entry runs the original unchanged.
]]

local MPGate = require 'lib.mp_gate'

local V548 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v548'))
local _installed = false
local _c = { calls = 0, same = 0, raised = 0, stock = 0, mp = 0, delivered = 0 }
V548.counters = _c
V548._cell_active = false

local CLASS = 'stonehearth.services.server.game_master.controllers.camp_pieces.camp_piece_tiered_chest'
local SRC = 'controllers/camp_pieces/camp_piece_tiered_chest.lua'
-- stonehearth release-949 camp_piece_tiered_chest.lua: span and string.dump body hash (V-630's body_hash form)
local PIN = { 7, 55, '3b8320cf:2415' }

-- the net worth create_piece reads (:12-18)
local function _net_worth(ctx)
   local score_data = stonehearth.score:get_scores_for_player(ctx.player_id):get_score_data()
   if not score_data or not score_data.total_scores:contains('net_worth') then return 0 end
   return score_data.total_scores:get('net_worth') or 0
end

-- (key of what the body takes, key of the highest qualifying threshold) or nil when the choice is not plain
function V548.choose(chests, net_worth)
   local first, best, best_t
   for key, chest in pairs(chests) do
      local t = type(chest) == 'table' and chest.net_worth_threshold
      if type(t) ~= 'number' or t ~= t then return nil end
      if net_worth >= t then
         if first == nil then first = key end
         if best_t == nil or t > best_t then best, best_t = key, t end
      end
   end
   if first == nil then return nil end
   return first, best
end

function V548._wrap(orig)
   return function(self, piece, ctx, info, piece_name)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, piece, ctx, info, piece_name)
      end
      _c.calls = _c.calls + 1
      local first, best
      local ok = pcall(function()
         if type(info) == 'table' and type(info.loot_chests) == 'table' and type(ctx) == 'table' then
            first, best = V548.choose(info.loot_chests, _net_worth(ctx))
         end
      end)
      if not ok or first == nil then
         _c.stock = _c.stock + 1
         return orig(self, piece, ctx, info, piece_name)
      end
      if first == best then
         _c.same = _c.same + 1
         return orig(self, piece, ctx, info, piece_name)
      end
      _c.raised = _c.raised + 1
      if _c.delivered == 0 and not V548._cell_active then
         _c.delivered = 1
         pcall(function() log:always('V548 DELIVERED #1 a tiered loot chest took tier %s instead of %s', tostring(best), tostring(first)) end)
      end
      local copy = {}
      for k, v in pairs(info) do copy[k] = v end
      copy.loot_chests = { [best] = info.loot_chests[best] }
      return orig(self, piece, ctx, copy, piece_name)
   end
end

local function _install()
   local C = radiant.mods.require(CLASS)
   assert(type(C) == 'table', 'TieredChest missing')
   assert(rawget(C, '_aoc_v548') == nil, 'already patched')
   local orig = rawget(C, 'create_piece')
   assert(type(orig) == 'function', 'create_piece missing')
   local d = debug.getinfo(orig, 'S')
   local src = tostring(d.source):gsub('\\', '/')
   assert(src:sub(-#SRC) == SRC and d.linedefined == PIN[1] and d.lastlinedefined == PIN[2],
      'create_piece drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = require('patches.v630_legacylist').body_hash(orig)
   assert(h == PIN[3], 'create_piece body differs: read ' .. tostring(h or why) .. ' pinned ' .. PIN[3])
   rawset(C, '_aoc_v548', true)
   rawset(C, 'create_piece', V548._wrap(orig))
end

function V548.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v548_fix', true) == false then
      log:always('PATCH v548_fix SKIPPED (kill switch mods.aoc.v548_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v548_fix SKIPPED (fault: %s)', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v548', _c) end)
   log:always('PATCH v548_fix INSTALLED (a tiered loot chest takes the highest tier the town qualifies for; MP keeps stock)')
end

return V548
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2793c178
