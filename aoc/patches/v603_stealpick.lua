--[[
   V-603 (gate v603_fix, default on; kill switch mods.aoc.v603_fix=false; SP only via lib.mp_gate; Alviun chose a
   uniform pick among the items that pass the filter and can be reserved, G1080). ChooseItemInStockpileAction
   (ai/actions/choose_item_in_stockpile_action.lua:22-50; raiders stealing from a stockpile reach it through
   steal_items_in_stockpile) picks one item with reservoir sampling, but counts every filter-passing item, also those it
   cannot reserve (:39), so an item after reserved ones is picked less often than the others.

   Fix: start_thinking (pinned span and body hash, stop_thinking pinned too) is replaced by a replica of :22-50 whose
   only change is that the count grows when the item could be reserved, inside the lease branch. Start value 1, pairs
   order, filter before lease, the first possible item taken without a draw, the number of draws and the retry timer
   are stock's; only the draw range for later items changes.
]]

local MPGate = require 'lib.mp_gate'

local V603 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v603'))
local _installed = false
local _c = { thinks = 0, skipped_leased = 0, mp = 0, delivered = 0 }
V603.counters = _c
V603._cell_active = false

local CLASS = 'stonehearth.ai.actions.choose_item_in_stockpile_action'
local SRC = 'ai/actions/choose_item_in_stockpile_action.lua'
-- stonehearth release-949 choose_item_in_stockpile_action.lua: span and string.dump body hash (V-630's body_hash form)
local PINS = {
   start_thinking = { 22, 50, 'd8f8c965:1469' },
   stop_thinking = { 52, 57, '4046a8a0:224' },   -- destroys the replica's retry timer as stock
}

function V603._wrap(orig)
   return function(self, ai, entity, args)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, ai, entity, args)
      end
      _c.thinks = _c.thinks + 1
      -- stock :23-49; item_count grows only for an item that can be reserved
      local items = args.stockpile:get_component('stonehearth:stockpile')
                                    :get_items()

      local random_item
      local item_count = 1
      local rng = _radiant.math.get_default_rng()
      local filter_fn = args.filter_fn
      local leased_skip = 0

      for id, item in pairs(items) do
         if filter_fn == nil or filter_fn(item) then
            if stonehearth.ai:can_acquire_ai_lease(item, entity) then
               if not random_item or rng:get_int(1, item_count) == 1 then
                  random_item = item
               end
               item_count = item_count + 1
            else
               leased_skip = leased_skip + 1
            end
         end
      end
      if leased_skip > 0 then
         _c.skipped_leased = _c.skipped_leased + leased_skip
         if _c.delivered == 0 and not V603._cell_active then
            _c.delivered = 1
            pcall(function() log:always('V603 DELIVERED #1 a stockpile pick left %d reserved item(s) out of its odds', leased_skip) end)
         end
      end
      if random_item then
         ai:set_think_output({ item = random_item })
      else
         -- Try again later.
         self._retry_timer = stonehearth.calendar:set_timer('retry choose_item_in_stockpile', args.retry_delay, function()
            ai:reject('could not reserve any item in choose_item_in_stockpile')
         end)
      end
   end
end

local function _pin(fn, name)
   local p = PINS[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('\\', '/')
   assert(src:sub(-#SRC) == SRC and d.linedefined == p[1] and d.lastlinedefined == p[2],
      name .. ' drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = require('patches.v630_legacylist').body_hash(fn)
   assert(h == p[3], name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. p[3])
end

local function _install()
   local C = radiant.mods.require(CLASS)
   assert(type(C) == 'table', 'ChooseItemInStockpileAction missing')
   assert(rawget(C, '_aoc_v603') == nil, 'already patched')
   local orig = rawget(C, 'start_thinking')
   _pin(orig, 'start_thinking')
   _pin(rawget(C, 'stop_thinking'), 'stop_thinking')
   rawset(C, '_aoc_v603', true)
   rawset(C, 'start_thinking', V603._wrap(orig))
end

function V603.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v603_fix', true) == false then
      log:always('PATCH v603_fix SKIPPED (kill switch mods.aoc.v603_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v603_fix SKIPPED (fault: %s)', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v603', _c) end)
   log:always('PATCH v603_fix INSTALLED (a stockpile pick is uniform among the items that can be reserved; MP keeps stock)')
end

return V603
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7c89e2f4
