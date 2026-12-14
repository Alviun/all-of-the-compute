--[[
   V-446 stress endpoints (harness only; the stress, GC and config-reserve probes are gated by mods.aoc.drive_rpc).

   The engine's Lua->JSON converter turns every Lua `true` into a copy of one
   process-global static JSONNode whose refcount is bumped without a lock from
   whichever thread converts. A server-endpoint reply is converted on the
   simulation thread, a client-endpoint reply on the client thread; hammering
   both at once from the UI makes the two threads touch that one counter
   hundreds of thousands of times per second, which is the race the research
   binds (research/V446_JSON_NODE_TEARDOWN_STACK_2026-09-06.md). The reply
   carries `count` booleans under string keys; never the key `n` (V-460 rule).
]]

local V446Handler = class()

local MAX_COUNT = 20000

local function _burst(response, count, side)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:resolve({ ok = false, reason = 'drive_rpc off' })
      return
   end
   local n = tonumber(count) or 2000
   if n < 1 then n = 1 end
   if n > MAX_COUNT then n = MAX_COUNT end
   local items = {}
   for i = 1, n do
      items['b' .. i] = true
   end
   response:resolve({ ok = true, ok_n = 1, side = side, count = n, items = items })
end

-- The router passes (session, response, ...); this endpoint ignores the session.
-- endpoint "server": converted on the simulation thread
function V446Handler:v446_bool_burst(...)
   local _, response, count = ...
   _burst(response, count, 'server')
end

-- endpoint "client": converted on the client thread
function V446Handler:v446_bool_burst_client(...)
   local _, response, count = ...
   _burst(response, count, 'client')
end

-- Forced full Lua GC on the answering side (harness only). The server-only lane frees the
-- shared true node after a fixed amount of garbage rather than at a fixed call, so the
-- question is whether a collection cycle (a finalizer holding a JSONNode copy) is the
-- release. Numbers only in the reply (V-360 rule).
local function _gc(response, side)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:resolve({ ok = false, reason = 'drive_rpc off' })
      return
   end
   local before_kb = collectgarbage('count')
   collectgarbage('collect')
   local after_kb = collectgarbage('count')
   response:resolve({ ok = true, ok_n = 1, side = side, before_kb = math.floor(before_kb), after_kb = math.floor(after_kb) })
end

function V446Handler:v446_gc(...)
   local _, response = ...
   _gc(response, 'server')
end

function V446Handler:v446_gc_client(...)
   local _, response = ...
   _gc(response, 'client')
end

-- Config reserve probe (harness only, drive_rpc). Writes `count` true and `count` false array elements into the
-- reserve key of patches/v446_config_reserve.lua (one key, so a rewrite here is the module's own key) through the
-- client's radiant:set_config, i.e. through the Lua->JSON converter that copies the shared constants (array elements
-- are never renamed, so each keeps the shared node). Numbers-only reply.
function V446Handler:v446_config_reserve(...)
   local _, response, count = ...
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:resolve({ ok = false, reason = 'drive_rpc off' })
      return
   end
   -- Relative require inside a closure, not as a tail call (env.lua resolves the module from stack level 3).
   local okM, M = pcall(function()
      local m = require 'patches.v446_config_reserve'
      return m
   end)
   if not okM or type(M) ~= 'table' or type(M.KEY) ~= 'string' then
      response:resolve({ ok = false, reason = 'reserve module unavailable' })
      return
   end
   local n = tonumber(count) or 4096
   if n < 1 then n = 1 end
   if n > MAX_COUNT then n = MAX_COUNT end
   local arr = {}
   for i = 1, n do arr[i] = true end
   for i = n + 1, 2 * n do arr[i] = false end
   _radiant.call('radiant:set_config', M.KEY, arr)
   response:resolve({ ok = true, ok_n = 1, count = n })
end

return V446Handler
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c3515a68
