--[[
   Shared read-only helper for the V-485/V-486 diagnostics: a short while
   after an action was stopped from outside, read what the same entity is
   doing now (AIComponent:get_status_text_key(), ai_component.lua:220, and the
   active activity set, :109-117) so the preemptor can be named without
   touching the AI. One owned non-persistent realtime timer per probe, capped
   in flight; every failure is swallowed into the callback as '?'.
]]

local M = {}

M.MAX_INFLIGHT = 24
M.counters = { probes = 0, fired = 0, dropped = 0, err = 0 }
local _c = M.counters
local _inflight = {}   -- timer -> true (owned handles; destroyed on fire)
local _n = 0

local function _read(entity)
   local key, acts = '?', '?'
   local ok = pcall(function()
      if not entity or not entity:is_valid() then key = 'invalid'; acts = ''; return end
      local ai = entity:get_component('stonehearth:ai')
      if not ai then key = 'no-ai'; acts = ''; return end
      local k = ai.get_status_text_key and ai:get_status_text_key() or nil
      key = tostring(k or '')
      local list = {}
      if ai.get_active_activities then
         for a in pairs(ai:get_active_activities() or {}) do list[#list + 1] = tostring(a) end
      end
      table.sort(list)
      acts = table.concat(list, ',')
   end)
   if not ok then _c.err = _c.err + 1 end
   return key, acts
end

-- cb(key, activities_csv) runs once, delay_ms later, on the owning thread.
function M.probe(entity, delay_ms, cb)
   if _n >= M.MAX_INFLIGHT then
      _c.dropped = _c.dropped + 1
      return false
   end
   local t
   local ok = pcall(function()
      t = radiant.set_realtime_timer('aoc ai status probe', delay_ms or 500, function()
         if t then _inflight[t] = nil; _n = _n - 1; t = nil end
         _c.fired = _c.fired + 1
         local key, acts = _read(entity)
         pcall(cb, key, acts)
      end)
   end)
   if not ok or not t then
      _c.err = _c.err + 1
      return false
   end
   _inflight[t] = true
   _n = _n + 1
   _c.probes = _c.probes + 1
   return true
end

-- Idempotent teardown of every owned timer (module reload / tests).
function M.destroy_all()
   for t in pairs(_inflight) do
      pcall(function() t:destroy() end)
      _inflight[t] = nil
   end
   _n = 0
end

-- Test seam: fire every pending probe synchronously.
function M._fire_all()
   local list = {}
   for t in pairs(_inflight) do list[#list + 1] = t end
   for _, t in ipairs(list) do
      if type(t.fn) == 'function' then t.fn() end
   end
end

return M
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5ffd5d20
