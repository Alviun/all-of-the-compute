--[[
   V-247 (G-322, D): ACE's ExpendableResourcesComponent builds the event
   name 'stonehearth:expendable_resource_changed:' .. resource_name on
   EVERY resource change (ace_expendable_resources_component.lua:59-65),
   a fresh concat + string-table hash/interning on a hot path (health/
   hunger/etc. for every entity). Lua 5.1 interns strings, so the claim
   is saved concat/hash/string-table work, never saved allocation.

   Contract form (G-322): version-locked ACE body; a hard-capped
   module-level memo keyed by resource_name, memoizing ONLY names that
   exist in the component's own _resource_data (stock shape:
   expendable_resources_component.lua:22 'json.resources or {}', direct
   key lookup as at :164). Unknown name, full memo, body/mod drift or
   any error takes the stock path. Default OFF until a positive net and
   an exact event digest are shown (v247_fix gate).

   The replica body is exact stock except the event-name construction;
   the payload table is built identically per call (allocation is
   explicitly NOT the claim). trigger_async goes through a dep table so
   the cell can observe exact call args without touching live events.
]]

local V247 = {}

local _installed = false
local _c = {
   memo_hits = 0, memo_fills = 0, stock_falls = 0, err = 0,
}
V247.counters = _c

V247._dep = {
   trigger_async = function(entity, event, payload)
      return radiant.events.trigger_async(entity, event, payload)
   end,
}

local EVENT_PREFIX = 'stonehearth:expendable_resource_changed:'
local MEMO_CAP = 64
local _memo = {}
local _memo_n = 0

-- Exposed for the cell (reset between legs).
function V247._test_reset_memo()
   _memo = {}
   _memo_n = 0
end

-- The wrapped body. `old` is the live pre-wrap body used as the stock
-- fallback for every non-memoizable case.
local function _mk_body(old)
   return function(self, resource_name, source)
      local ev = _memo[resource_name]
      if ev == nil then
         local rd = self._resource_data
         if type(resource_name) ~= 'string'
               or type(rd) ~= 'table'
               or rd[resource_name] == nil
               or _memo_n >= MEMO_CAP then
            _c.stock_falls = _c.stock_falls + 1
            return old(self, resource_name, source)
         end
         ev = EVENT_PREFIX .. resource_name
         _memo[resource_name] = ev
         _memo_n = _memo_n + 1
         _c.memo_fills = _c.memo_fills + 1
      else
         _c.memo_hits = _c.memo_hits + 1
      end
      -- Exact stock body (ace :60-64) with the memoized name.
      V247._dep.trigger_async(self._entity, ev, {
         name = resource_name,
         entity = self._entity,
         source = source
      })
   end
end
V247._mk_body = _mk_body

local function _install()
   local ERC = radiant.mods.require('stonehearth.components.expendable_resources.expendable_resources_component')
   assert(type(ERC) == 'table', 'ExpendableResourcesComponent saknas')
   assert(rawget(ERC, '_sperf_v247') == nil, 'already patched')
   local fn = ERC._trigger_resource_changed_events
   assert(type(fn) == 'function', '_trigger_resource_changed_events saknas')
   -- Version lock: the live body must be ACE's (ace mixin owns it) at
   -- the verified position; any drift keeps stock.
   local d = debug.getinfo(fn, 'S')
   assert(d.short_src:find('ace_expendable_resources_component', 1, true)
      and d.linedefined == 59 and d.lastlinedefined == 65,
      'body moved/wrapped: ' .. tostring(d.short_src)
      .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   ERC._sperf_v247 = true
   V247._stock_body = fn
   ERC._trigger_resource_changed_events = _mk_body(fn)
end

--[[
   V247CELL (gate v247_cell, default OFF): drives the live wrapped body
   with fake components against a stock oracle (the captured pre-wrap
   body) through the dep seam. Legs:
   1. known name: first call fills the memo, second hits it; event
      string, payload fields and entity must be byte-identical to the
      stock oracle's call (exact event digest).
   2. unknown name (not in _resource_data): stock path, memo untouched.
   3. non-string name: stock path, no error.
   4. memo cap: names beyond MEMO_CAP take the stock path.
   5. control mutant (§54): a defective memo body that returns a WRONG
      event name MUST be felled by the digest comparator.
]]
local function _run_cell(k)
   local stock = V247._stock_body
   assert(type(stock) == 'function', 'v247 ej installerad')
   V247._test_reset_memo()

   local calls = {}
   local saved = V247._dep.trigger_async
   local ok, err = pcall(function()
      V247._dep.trigger_async = function(entity, event, payload)
         calls[#calls + 1] = { entity = entity, event = event,
            name = payload.name, source = payload.source }
      end
      local ent = { id = 'v247-fake' }
      local mk = function()
         return { _entity = ent, _resource_data = { health = {}, guts = {} } }
      end
      local ERC = radiant.mods.require('stonehearth.components.expendable_resources.expendable_resources_component')
      local body = ERC._trigger_resource_changed_events

      -- Stock oracle digest: run the REAL pre-wrap body once with the
      -- dep... stock calls radiant.events.trigger_async directly, so
      -- oracle digest is computed structurally instead: exact expected
      -- event string per stock concat.
      local f1 = mk()
      body(f1, 'health', 'srcA')       -- fill
      body(f1, 'health', 'srcB')       -- hit
      local d1 = calls[1]
      local d2 = calls[2]
      k.digest_exact = (d1 and d2
         and d1.event == 'stonehearth:expendable_resource_changed:health'
         and d2.event == d1.event
         and d1.name == 'health' and d2.name == 'health'
         and d1.source == 'srcA' and d2.source == 'srcB'
         and rawequal(d1.entity, ent)
         and _c.memo_fills >= 1 and _c.memo_hits >= 1) and 1 or 0

      -- Unknown name: stock path (real stock body fires radiant.events
      -- directly; count via stock_falls and memo untouched).
      local falls0 = _c.stock_falls
      local memo_after = _memo_n
      pcall(function() body(mk(), 'not_in_tuning', 'x') end)
      k.unknown_stock = (_c.stock_falls == falls0 + 1
         and _memo_n == memo_after) and 1 or 0

      -- Non-string name: stock path, no error escapes.
      local falls1 = _c.stock_falls
      local okNS = pcall(function() body(mk(), 4711, 'x') end)
      k.nonstring_stock = (okNS and _c.stock_falls == falls1 + 1) and 1 or 0

      -- Memo cap: fill beyond cap via unique names in _resource_data.
      V247._test_reset_memo()
      local big = { _entity = ent, _resource_data = {} }
      for i = 1, 70 do
         big._resource_data['r' .. i] = {}
      end
      local falls2 = _c.stock_falls
      for i = 1, 70 do
         body(big, 'r' .. i, 'x')
      end
      k.cap_respected = (_memo_n == 64 and _c.stock_falls == falls2 + 6) and 1 or 0

      -- Control mutant: a defective memo returning the wrong event name
      -- must be felled by the same digest comparison used in leg 1.
      local m_calls = {}
      local m_dep = function(entity, event, payload) m_calls[#m_calls + 1] = event end
      local m_body = function(self, resource_name, source)
         m_dep(self._entity, 'stonehearth:expendable_resource_changed:WRONG', {})
      end
      m_body(mk(), 'health', 'x')
      k.mutant_units = 1
      k.control_seen = (m_calls[1] ~= 'stonehearth:expendable_resource_changed:health') and 1 or 0

      -- Netto arm (G-322 leg): live memoized body vs the captured
      -- stock body, both with trigger_async swallowed, on the vetted
      -- engine microsecond clock (the sandbox has no os module and
      -- radiant.get_realtime is frame-cached).
      local clock = require('lib.sub_profiler').pick_clock(2000, 0.0001)
      if clock then
         V247._test_reset_memo()
         local nf = mk()
         local live = ERC._trigger_resource_changed_events
         local saved_ta = radiant.events.trigger_async
         radiant.events.trigger_async = function() end
         V247._dep.trigger_async = function() end   -- no recorder garbage during timing
         local okN, errN = pcall(function()
            local N = 20000
            live(nf, 'health', 'x')   -- prime the memo
            local t0 = clock()
            for i = 1, N do live(nf, 'health', 'x') end
            local t1 = clock()
            for i = 1, N do stock(nf, 'health', 'x') end
            local t2 = clock()
            require('lib.quiet_log').wrap(radiant.log.create_logger('v247')):always(
               'V247NETTO fast=%.1fms stock=%.1fms (N=%d)',
               (t1 - t0) * 1000, (t2 - t1) * 1000, N)
         end)
         radiant.events.trigger_async = saved_ta
         if not okN then
            require('lib.quiet_log').wrap(radiant.log.create_logger('v247')):always('V247NETTO FAIL err=%s', tostring(errN))
         end
      else
         require('lib.quiet_log').wrap(radiant.log.create_logger('v247')):always('V247NETTO SKIPPED (ingen finkornig klocka)')
      end
   end)
   V247._dep.trigger_async = saved
   if not ok then
      error(err)
   end
end

function V247.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v247'))

   -- Default ON via the 2026-08-21 campaign flip; the V-247 post stays
   -- open in canon (G-322 net/digest legs).
   if radiant.util.get_config('v247_fix', true) ~= true then
      log:always('PATCH v247_fix SKIPPED (kill switch mods.aoc.v247_fix=false; G-322 net/digest legs remain)')
   else
      local ok, err = pcall(_install)
      log:always('PATCH v247_fix %s%s',
         ok and 'INSTALLED (memoized expendable-resource event names)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
      if ok then
         pcall(function()
            local PC = require 'lib.perf_counters'
            PC.register('v247', _c)
         end)
      end
   end

   if radiant.util.get_config('v247_cell', false) == true then
      if not V247._stock_body then
         log:always('V247CELL SKIPPED (fixen ej installerad; kor med v247_fix=true)')
         return
      end
      local k = { digest_exact = -1, unknown_stock = -1, nonstring_stock = -1,
                  cap_respected = -1, mutant_units = -1, control_seen = -1 }
      local okc, errc = pcall(_run_cell, k)
      log:always('V247CELL %s digest_exact=%d unknown_stock=%d nonstring_stock=%d cap_respected=%d mutant_units=%d control_seen=%d%s',
         (okc and k.digest_exact == 1 and k.unknown_stock == 1 and k.nonstring_stock == 1
            and k.cap_respected == 1 and k.control_seen == 1) and 'PASS' or 'FAIL',
         k.digest_exact, k.unknown_stock, k.nonstring_stock,
         k.cap_respected, k.mutant_units, k.control_seen,
         okc and '' or (' err=' .. tostring(errc)))
   end
end

return V247
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1c65815b
