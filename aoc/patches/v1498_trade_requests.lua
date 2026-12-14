--[[
   V-1498 A trade's emptied request group no longer blocks its acceptance (gate v1498_fix, default on; kill switch
   mods.aoc.v1498_fix=false; server; vanilla and ACE; MPGate first).

   The stock Trade controller (services/server/trade/trade.lua) keeps requests as requested_items[uri][quality] = count.
   remove_requests (:310-324) clears a quality but leaves its uri's map in place when it was the last one, and accept
   (:373-487) looks every uri up in the target's sellable tracker before it reads the qualities: an empty map for an item
   the target no longer has fails the whole trade with "target", so a pure gold gift can be refused after a request was
   added and taken back (Codex G-1398/G-1401, research/open_evidence_20261201_trade).

   Fix: remove_requests drops the uri's map when its last quality goes (the producer), and accept first drops any empty
   map an open trade already holds (the reader; an empty table is dropped by every save and load anyway). Real requests,
   counts, qualities and the gold checks are untouched. Pinned on the stock bodies; any other body keeps the stock path.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1498'))
local _installed = false
local _c = { dropped_on_remove = 0, dropped_on_accept = 0, mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

local TRADE = 'stonehearth/services/server/trade/trade.lua'
V.PINS = {   -- release-949
   remove_requests = { TRADE, 310, 324, '54693572:462' },
   accept = { TRADE, 373, 487, '929755ab:4801' },
}

local function _matches(fn, p)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   if src:sub(-#p[1]) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3] and h == p[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

local function _receipt(where)
   if _c.delivered ~= 0 or V._cell_active then return end
   _c.delivered = 1
   pcall(function() log:always('V1498 DELIVERED #1 an emptied trade request group was dropped (%s)', where) end)
end

-- every empty request map of the trade, after collection (never during pairs)
local function _drop_empty(self)
   local req = self._sv.requested_items
   if type(req) ~= 'table' then return 0 end
   local empty = {}
   for uri, q in pairs(req) do
      if type(q) == 'table' and next(q) == nil then empty[#empty + 1] = uri end
   end
   for i = 1, #empty do req[empty[i]] = nil end
   if #empty > 0 then self.__saved_variables:mark_changed() end
   return #empty
end

function V._install(T)
   assert(type(T) == 'table', 'Trade missing')
   assert(rawget(T, '_aoc_v1498_installed') == nil, 'already patched')
   for name, p in pairs(V.PINS) do
      local ok, why = _matches(rawget(T, name), p)
      assert(ok, name .. ' is not the pinned body: ' .. tostring(why))
   end
   local o_remove, o_accept = T.remove_requests, T.accept
   rawset(T, '_aoc_v1498_installed', true)
   T.remove_requests = function(self, uri, quality, quantity)
      local r = o_remove(self, uri, quality, quantity)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return r
      end
      local req = self._sv.requested_items
      local e = type(req) == 'table' and req[uri]
      if type(e) == 'table' and next(e) == nil then
         req[uri] = nil
         self.__saved_variables:mark_changed()
         _c.dropped_on_remove = _c.dropped_on_remove + 1
         _receipt('remove')
      end
      return r
   end
   T.accept = function(self, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return o_accept(self, ...)
      end
      local n = _drop_empty(self)
      if n > 0 then
         _c.dropped_on_accept = _c.dropped_on_accept + n
         _receipt('accept')
      end
      return o_accept(self, ...)
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1498_fix', true) == false then
      log:always('PATCH v1498_fix SKIPPED (kill switch mods.aoc.v1498_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V._install(radiant.mods.require('stonehearth.services.server.trade.trade'))
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1498', _c) end) end
   log:always('PATCH v1498_fix %s', ok and 'INSTALLED (an emptied trade request group is dropped, so it no longer blocks the trade)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7c3c5181
