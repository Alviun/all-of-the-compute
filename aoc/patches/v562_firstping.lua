--[[
   V-562 (gate v562_fix, default on; kill switch mods.aoc.v562_fix=false; client only, no save data).
   Stock SignalService (services/client/signal/signal_service.lua) skips the first non-empty delivery of the chat
   service's signals as history from before the player joined (_on_signals_changed :88-103). When the first snapshot
   was empty it returns early (:90-92) without remembering that, so the first ping of the session, the player's own or
   another player's, is never shown; the watermark is only set after it (:102).
   Fix (pinned body, original kept): an empty first snapshot is remembered. The first non-empty delivery after it is
   new by definition and goes through the original body with an open watermark, so every signal in it is rendered in
   the original order and the original sets the next watermark; a signal in it more than HISTORY_S seconds older than its
   newest (history in a snapshot that was empty only because it had not arrived yet) is still skipped. A non-empty first
   snapshot keeps the stock skip. Pings exist only with remote connections on, so single-player is unaffected.
]]

local V562 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v562'))
local _installed = false
local _c = { empty_first = 0, opened = 0, rendered_first = 0, stale = 0 }
V562.counters = _c
V562.HISTORY_S = 60
V562.PIN = { 'services/client/signal/signal_service.lua', 88, 103 }

local function _pin(fn)
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('\\', '/')
   local p = V562.PIN
   assert(src:find(p[1], 1, true) and d.linedefined == p[2] and d.lastlinedefined == p[3],
      '_on_signals_changed is not the stock body: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
end


function V562.wrap(old)
   return function(self, ...)
      if rawget(self, '_last_signal_timestamp') == nil then
         local data = self._chat_service and self._chat_service:get_data()
         local signals = data and data.signals
         if type(signals) == 'table' then
            if #signals == 0 then
               if not rawget(self, '_aoc_v562_empty') then
                  self._aoc_v562_empty = true
                  _c.empty_first = _c.empty_first + 1
               end
               return
            end
            if rawget(self, '_aoc_v562_empty') then
               -- the first delivery after an empty snapshot: open the watermark for what is new
               self._aoc_v562_empty = nil
               -- the client has no wall clock (no os in the game's Lua): what is new is measured against the newest
               -- signal of this delivery, so older history in the same delivery is still skipped
               local newest = -math.huge
               for _, s in ipairs(signals) do
                  if type(s.timestamp) == 'number' and s.timestamp > newest then newest = s.timestamp end
               end
               local floor = newest - V562.HISTORY_S
               for _, s in ipairs(signals) do
                  if type(s.timestamp) == 'number' and s.timestamp < floor then _c.stale = _c.stale + 1 end
               end
               self._last_signal_timestamp = floor
               _c.opened = _c.opened + 1
               _c.rendered_first = _c.rendered_first + #signals
            end
         end
      end
      return old(self, ...)
   end
end

function V562.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('v562_fix', true) == false then
      log:always('PATCH v562_fix SKIPPED (kill switch mods.aoc.v562_fix=false)')
      return
   end
   local ok, err = pcall(function()
      local SS = radiant.mods.require('stonehearth.services.client.signal.signal_service')
      assert(type(SS) == 'table' and type(SS._on_signals_changed) == 'function', 'SignalService missing')
      assert(rawget(SS, '_aoc_v562') == nil, 'already patched')
      _pin(SS._on_signals_changed)
      SS._aoc_v562 = true
      SS._on_signals_changed = V562.wrap(SS._on_signals_changed)
   end)
   if not ok then
      log:always('PATCH v562_fix SKIPPED err=%s', tostring(err))
      return
   end
   log:always('PATCH v562_fix INSTALLED (the first ping after an empty signal snapshot is shown; client only)')
end

return V562
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1da469d3
