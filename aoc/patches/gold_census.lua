--[[
   Gold census (2026-11-25, Alviun's "ja" to measuring V-1085/V-1086 before building; research, off by default:
   mods.aoc.gold_census=true; server). Counts and times, changing nothing (every wrapper calls the function that was
   there; the wrappers sit on the live Inventory class, stonehearth.services.server.inventory.inventory, after ACE has
   copied its functions in):
   V-1085  Inventory:get_gold_count (inventory.lua:828-844): every call, its time and the gold piles it walked. Every
           gold trace's filter calls it on every change of the base inventory tracker (trace_gold :948-962).
   V-1086  ACE's Inventory:_update_score_for_item (ace_inventory.lua:43-79): every call from the global
           radiant:item:stacks_changed listener (stacks_changed = true), once per inventory per gold stack change, and
           its time; the stack change events themselves are counted once (by the event payload).
]]
local G = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('goldcensus'))
local Clock = require 'lib.clock_us'
local _c = { gold_calls = 0, gold_us = 0, gold_piles = 0, score_calls = 0, score_stacks = 0, score_us = 0, events = 0 }
G.counters = _c
local _installed = false
local _last_event = nil

local function _gold(orig)
   return function(self, ...)
      local t0 = Clock.now_us()
      local total = orig(self, ...)
      _c.gold_us = _c.gold_us + (Clock.now_us() - t0)
      _c.gold_calls = _c.gold_calls + 1
      local ok, items = pcall(function() local t = self:get_items_of_type('stonehearth:loot:gold'); return t and t.items end)
      if ok and type(items) == 'table' then
         for _ in pairs(items) do _c.gold_piles = _c.gold_piles + 1 end
      end
      return total
   end
end

local function _score(orig)
   return function(self, item, stacks_changed, ...)
      local t0 = Clock.now_us()
      local a, b = orig(self, item, stacks_changed, ...)
      local dt = Clock.now_us() - t0
      _c.score_calls = _c.score_calls + 1
      if stacks_changed then
         _c.score_stacks = _c.score_stacks + 1
         _c.score_us = _c.score_us + dt
         if item ~= _last_event then
            _last_event = item
            _c.events = _c.events + 1
         end
      end
      return a, b
   end
end

function G.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('gold_census', false) ~= true then
      log:always('PATCH gold_census SKIPPED (research census, off by default: mods.aoc.gold_census=true)')
      return
   end
   local ok, err = pcall(function()
      local Inv = radiant.mods.require('stonehearth.services.server.inventory.inventory')
      assert(type(Inv) == 'table', 'Inventory class missing')
      local g = rawget(Inv, 'get_gold_count')
      local s = rawget(Inv, '_update_score_for_item')
      assert(type(g) == 'function', 'get_gold_count missing')
      Inv.get_gold_count = _gold(g)
      if type(s) == 'function' then Inv._update_score_for_item = _score(s) end
   end)
   log:always('PATCH gold_census %s', ok and 'INSTALLED (counts and times the gold totals and the score updates of gold stack changes; changes nothing)'
      or ('SKIPPED err=' .. tostring(err)))
end

function G.state()
   local out = { installed = _installed and 1 or 0 }
   for k, v in pairs(_c) do out[k] = v end
   local ok = pcall(function()
      local n, players = 0, 0
      for pid, inv in pairs(stonehearth.inventory._sv.inventories or {}) do
         n = n + 1
         if stonehearth.player:is_player_npc(pid) == false then players = players + 1 end
      end
      out.inventories, out.player_inventories = n, players
   end)
   if not ok then out.inventories = -1 end
   return out
end

return G
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e9f91d5a
