--[[
   V-1496 Destroying a finished trade no longer releases its items a second time (gate v1496_fix, default on; kill
   switch mods.aoc.v1496_fix=false; server; vanilla and ACE; MPGate first).

   Every way a stock trade finishes (accept, reject, cancel: services/server/trade/trade.lua) releases its offered items
   and posts the end bulletin; the trade then waits in the service's closed_trades until its cleanup timer, a dismissal
   or the next load destroys it. Trade:destroy (:81-109) starts with release_all_items again: for an item the source
   player has meanwhile offered in a newer trade, that adds it back to the source's trackers and enables its commands
   under the newer trade's lease (Codex G-1398/G-1401, research/open_evidence_20261201_trade: four extra tracker adds,
   commands enabled despite the newer lease).

   Fix: destroy of a finished trade (its end bulletin was posted, or the service holds it in closed_trades under its id)
   runs without that first release_all_items call; everything else destroy does (bulletins, timer, gold traces, the
   trade entity) is the stock body. A draft or an open trade is destroyed as before and still frees its items. Pinned on
   the stock destroy and release_all_items; any other body keeps the stock path.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1496'))
local _installed = false
local _c = { kept = 0, released = 0, mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

local TRADE = 'stonehearth/services/server/trade/trade.lua'
V.PINS = {   -- release-949
   destroy = { TRADE, 81, 109, '87419f99:850' },
   release_all_items = { TRADE, 267, 275, '51237bb6:737' },
}

local function _matches(fn, p)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   if src:sub(-#p[1]) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3] and h == p[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

-- finished: the end bulletin was posted, or the service keeps this very trade among the closed ones
function V.finished(self)
   local sv = self._sv
   if type(sv) ~= 'table' then return false end
   if sv._trade_end_bulletin ~= nil then return true end
   local ok, closed = pcall(function() return stonehearth.trade._sv.closed_trades end)
   return ok and type(closed) == 'table' and sv.trade_id ~= nil and closed[sv.trade_id] == self
end

local function _noop() end

function V._install(T)
   assert(type(T) == 'table', 'Trade missing')
   assert(rawget(T, '_aoc_v1496_installed') == nil, 'already patched')
   -- the game's class library renames a controller's own destroy to __user_destroy (unclasslib; the class's destroy then
   -- calls it), so the body lives under that name in the game and under destroy in a plain class
   local DESTROY = rawget(T, '__user_destroy') ~= nil and '__user_destroy' or 'destroy'
   V.destroy_name = DESTROY
   for name, p in pairs(V.PINS) do
      local key = name == 'destroy' and DESTROY or name
      local ok, why = _matches(rawget(T, key), p)
      assert(ok, key .. ' is not the pinned body: ' .. tostring(why))
   end
   local orig = rawget(T, DESTROY)
   rawset(T, '_aoc_v1496_installed', true)
   T[DESTROY] = function(self, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, ...)
      end
      local okf, fin = pcall(V.finished, self)
      if not (okf and fin) or rawget(self, 'release_all_items') ~= nil then
         _c.released = _c.released + 1
         return orig(self, ...)
      end
      _c.kept = _c.kept + 1
      if _c.delivered == 0 and not V._cell_active then
         _c.delivered = 1
         pcall(function() log:always('V1496 DELIVERED #1 a finished trade was cleaned up without releasing its items again (%s)', tostring(self._sv.trade_id)) end)
      end
      -- the stock body's first call reaches this instance's no-op; the class method is untouched
      rawset(self, 'release_all_items', _noop)
      local r = { pcall(orig, self, ...) }
      rawset(self, 'release_all_items', nil)
      if not r[1] then error(r[2], 0) end
      return unpack(r, 2)
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1496_fix', true) == false then
      log:always('PATCH v1496_fix SKIPPED (kill switch mods.aoc.v1496_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V._install(radiant.mods.require('stonehearth.services.server.trade.trade'))
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1496', _c) end) end
   log:always('PATCH v1496_fix %s', ok and 'INSTALLED (destroying a finished trade does not release its items a second time)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3ecf299f
