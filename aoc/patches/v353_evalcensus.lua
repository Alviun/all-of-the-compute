--[[
   V-353 native evaluation census (gate v353_evalcensus, default OFF; read-only diagnostics; SP only via lib.mp_gate).

   G1035/G1037 park the stall pool because its mirror depends on a native fact nobody has observed: whether the engine
   evaluates a work_at_stall filter for a stall outside an observed reconsider batch, and whether such an evaluation
   can change the value the cache holds. The two-step (static owner/tier|uri filter + local occupancy) form depends on
   the same fact for occupancy changes (V-544: the effect branch of set_merchant queues no reconsider). This census
   binds that fact and changes no predicate, value, order, reconsider or registration count.

   Observation points (all instance/class slots wrapped on top of their current owner; each wrapper runs the original
   exactly once and returns its results unchanged):
     - AiService.filter_from_key (instance): a NEW work_at_stall key registers a wrapper of the stock closure instead of
       the closure itself (one per key, like stock). The wrapper calls the closure first and books afterwards.
     - AiService.create_spatial_cache (instance): evaluations inside the synchronous creation call are 'create'.
       creates counts calls for census identities; stock memoizes the native creation per filter identity.
     - AiService._call_reconsider_callbacks (instance): the window of one batch; the batch set is the table stock swaps
       out at entry. Evaluations inside it are 'bm' (stall in the batch) or 'bo' (not in the batch); otherwise 'out'.
     - MarketStallComponent.set_merchant (class): occupancy transitions (occupy/free/swap) and whether the call itself
       queued a reconsider of the stall.
   Caller: a Lua caller (direct, pcall or xpcall) does not write the native cache and is counted only as 'lua'; a C
   caller or no caller frame is the engine (for this filter only the spatial cache, item_finder.lua:20-23; the
   start re-check and abort_on_reconsider_rejected call it from Lua). Values are compared with the last ENGINE value of the same identity and
   stall: first | same | flip. dup_batch = the same identity and stall evaluated twice by the engine in one batch.

   Decisive rows for the next contract: flip_out/flip_bo (silent value change), first_create vs first_out (eager or
   lazy creation), dup_batch (A3 'late' as a same-batch duplicate), trans_* (what follows an occupancy change).
   Not a retention leg: each wrapper and its record is an extra per-key object retained by ALL_FILTERS.
   batch_unclosed > 0 means a batch threw and later evaluations until the next batch were booked as in-batch.
]]

local V353E = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v353'))
local TXN = require 'lib.txn_install'
local _installed = false

local NS = 'stonehearth_ace:merchant:work_at_stall'
local ACE_STALL = 'stonehearth_ace/components/market_stall/market_stall_component.lua'
local PINS = {
   start_thinking = { 'ai/actions/merchant/work_at_stall_action.lua', 77, 109, '0f2e6e8d:1520' },
   set_merchant = { ACE_STALL, 74, 115, '0a845ea5:1802' },
   call_reconsider = { 'stonehearth/services/server/ai/ai_service.lua', 130, 163, '87e21f8c:1565' },
}
-- Known AOC owners layered on the pinned stock bodies (they run the stock body unchanged).
local OWNERS = {
   set_merchant = { 'aoc/patches/v383_marketstall.lua' },
   call_reconsider = { 'aoc/patches/lua_optimizations.lua' },
}
V353E.PINS, V353E.OWNERS, V353E.NS = PINS, OWNERS, NS

local PHASES = { 'create', 'bm', 'bo', 'out' }
local _c = { idents = 0, ident_reused = 0, create_calls = 0, batches = 0, batch_unclosed = 0,
             ev_total = 0, ev_lua = 0, ev_tail = 0, own = 0, dup_batch = 0,
             trans_occupy = 0, trans_free = 0, trans_swap = 0, trans_sync = 0, trans_batched = 0,
             trans_superseded = 0, trans_flip_out = 0, mp = 0, err = 0 }
for _, p in ipairs(PHASES) do
   _c['ev_' .. p] = 0
   _c['trans_eval_' .. p] = 0
   for _, k in ipairs({ 'first', 'same', 'flip' }) do _c[k .. '_' .. p] = 0 end
end
V353E.counters = _c

local _mp = nil
local _recs = setmetatable({}, { __mode = 'k' })   -- wrapper -> record
local _creating = nil                               -- record whose cache the engine is creating
local _batch = nil                                  -- { set = <batch table>, idx = n }
local _bidx = 0
local _trans = {}                                   -- stall id -> { dir, bidx, batched }
local _samples = {}                                 -- first silent flips, bounded
local _lua_src = {}                                 -- Lua caller source -> count, bounded
local _lua_keys = {}
local _ai = nil
local _next_idx = 0

local function _ends_with_path(src, suffix)
   if src == suffix then return true end
   local n = #suffix
   return #src > n and src:sub(-n) == suffix and src:sub(-n - 1, -n - 1) == '/'
end

function V353E.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil, 'no dump' end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil, 'dump failed' end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil, 'unexpected size_t ' .. tostring(sizet) end
   local len = 0
   for k = sizet, 1, -1 do len = len * 256 + d:byte(12 + k) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil, 'empty body' end
   local h = 5381
   for k = 1, #body do h = (h * 33 + body:byte(k)) % 4294967296 end
   return string.format('%08x:%d', h, #body)
end

-- true,'stock'|'owner:<suffix>' or false,reason. Never throws.
function V353E.owner_of(fn, pin, owners)
   if type(fn) ~= 'function' then return false, 'not a function (' .. type(fn) .. ')' end
   local ok, d = pcall(debug.getinfo, fn, 'S')
   if not ok or type(d) ~= 'table' then return false, 'getinfo failed' end
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   if _ends_with_path(src, pin[1]) and d.linedefined == pin[2] and d.lastlinedefined == pin[3] then
      local h, why = V353E.body_hash(fn)
      if h == pin[4] then return true, 'stock' end
      return false, 'body ' .. tostring(h or why) .. ' pinned ' .. pin[4]
   end
   for _, o in ipairs(owners or {}) do
      if _ends_with_path(src, o) then return true, 'owner:' .. o end
   end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
end

-- 'lua' | 'engine' | 'tail'. Level 3 is the caller of the filter wrapper.
local function _who()
   local d = debug.getinfo(3, 'Sf')
   if d == nil then return 'engine' end
   if d.what == 'C' then
      if d.func == pcall or d.func == xpcall then return 'lua', '[pcall]' end
      return 'engine'
   end
   if d.what == 'tail' then return 'tail' end
   return 'lua', d.short_src
end
V353E._who = _who

local function _occupant(stall)
   local sc = stall:get_component('stonehearth_ace:market_stall')
   local m = sc and sc:get_merchant()
   if m and m:is_valid() then return m:get_id() end
   return false
end

local function _book(rec, who, src, item, v)
   _c.ev_total = _c.ev_total + 1
   if who == 'lua' then
      _c.ev_lua = _c.ev_lua + 1
      local k = tostring(src)
      if _lua_src[k] == nil and #_lua_keys >= 6 then k = 'other' end
      if _lua_src[k] == nil then _lua_keys[#_lua_keys + 1] = k; _lua_src[k] = 0 end
      _lua_src[k] = _lua_src[k] + 1
      return
   end
   if who == 'tail' then _c.ev_tail = _c.ev_tail + 1; return end
   local id = item:get_id()
   local phase
   if _creating == rec then phase = 'create'
   elseif _batch ~= nil then phase = (_batch.set[id] ~= nil) and 'bm' or 'bo'
   else phase = 'out' end
   _c['ev_' .. phase] = _c['ev_' .. phase] + 1
   local prev = rec.last[id]
   local cls = (prev == nil) and 'first' or ((prev == v) and 'same' or 'flip')
   _c[cls .. '_' .. phase] = _c[cls .. '_' .. phase] + 1
   if _batch ~= nil then
      if rec.lb[id] == _batch.idx then _c.dup_batch = _c.dup_batch + 1 end
      rec.lb[id] = _batch.idx
   end
   rec.last[id] = v
   if cls == 'flip' and phase ~= 'bm' and #_samples < 8 then
      _samples[#_samples + 1] = string.format('%s:s%s:i%d:%s>%s:b%d', phase, tostring(id), rec.idx, tostring(prev), tostring(v), _bidx)
   end
   local okO, occ = pcall(_occupant, item)
   if okO and occ ~= false and occ == rec.eid then _c.own = _c.own + 1 end
   local t = _trans[id]
   if t ~= nil then
      _trans[id] = nil
      _c['trans_eval_' .. phase] = _c['trans_eval_' .. phase] + 1
      if cls == 'flip' and phase ~= 'bm' then _c.trans_flip_out = _c.trans_flip_out + 1 end
   end
end
local function _after(rec, who, src, item, ...)
   if not pcall(_book, rec, who, src, item, (...)) then _c.err = _c.err + 1 end
   return ...
end

local function _wrap_filter(rec, impl)
   return function(item, ...)
      local who, src = _who()
      return _after(rec, who, src, item, impl(item, ...))
   end
end

local function _new_rec(key)
   _next_idx = _next_idx + 1
   local eid = tonumber((tostring(key):match('^[^|]*|([^|]*)|')))
   return { idx = _next_idx, eid = eid, last = {}, lb = {} }
end

local function _ffk(old)
   return function(self, namespace, key, impl, ...)
      if _mp.latched() then
         if namespace == NS then _c.mp = _c.mp + 1 end
         return old(self, namespace, key, impl, ...)
      end
      if namespace ~= NS or type(impl) ~= 'function' then return old(self, namespace, key, impl, ...) end
      local rec = _new_rec(key)
      local w = _wrap_filter(rec, impl)
      local fn = old(self, namespace, key, w, ...)
      if rawequal(fn, w) then
         _recs[w] = rec
         _c.idents = _c.idents + 1
      else
         _c.ident_reused = _c.ident_reused + 1
      end
      return fn
   end
end

local function _csc(old)
   return function(self, filter_fn, ...)
      local rec = (not _mp.latched()) and _recs[filter_fn] or nil
      if rec == nil then return old(self, filter_fn, ...) end
      _c.create_calls = _c.create_calls + 1
      if _creating ~= nil then _c.batch_unclosed = _c.batch_unclosed + 1 end
      _creating = rec
      return (function(...) _creating = nil; return ... end)(old(self, filter_fn, ...))
   end
end

local function _begin_batch(set)
   if _batch ~= nil or _creating ~= nil then _c.batch_unclosed = _c.batch_unclosed + 1; _creating = nil end
   _bidx = _bidx + 1
   _c.batches = _c.batches + 1
   _batch = { set = set, idx = _bidx }
   if type(set) == 'table' and next(_trans) ~= nil then
      for id, t in pairs(_trans) do
         if set[id] ~= nil and not t.batched then
            t.batched = true
            _c.trans_batched = _c.trans_batched + 1
         end
      end
   end
end

local function _crc(old)
   return function(self, ...)
      if _mp.latched() then return old(self, ...) end
      local okB = pcall(_begin_batch, self._reconsidered_entities)
      if not okB then _c.err = _c.err + 1 end
      return (function(...) _batch = nil; return ... end)(old(self, ...))
   end
end

local function _note_set(self, before)
   local after = _occupant(self._entity)
   if before == nil or before == after then return end
   local dir = (before == false) and 'occupy' or ((after == false) and 'free' or 'swap')
   _c['trans_' .. dir] = _c['trans_' .. dir] + 1
   local id = self._entity:get_id()
   local pending = _ai._reconsidered_entities
   if type(pending) == 'table' and pending[id] ~= nil then _c.trans_sync = _c.trans_sync + 1 end
   if _trans[id] ~= nil then _c.trans_superseded = _c.trans_superseded + 1 end
   _trans[id] = { dir = dir, bidx = _bidx, batched = false }
end

local function _set_merchant(old)
   return function(self, merchant, ...)
      if _mp.latched() then return old(self, merchant, ...) end
      local before = nil
      local okB, occ = pcall(_occupant, self._entity)
      if okB then before = occ end
      return (function(...)
         if not pcall(_note_set, self, before) then _c.err = _c.err + 1 end
         return ...
      end)(old(self, merchant, ...))
   end
end

-- deps = { ai = <AiService instance>, was = <WorkAtStall class>, ms = <MarketStallComponent class>, mp = <gate>,
--          fault_arm = <str> }
function V353E.arm(deps)
   return TXN.run('v353_evalcensus', function(t)
      local AI, WAS, MS = deps.ai, deps.was, deps.ms
      t:preflight(function()
         assert(type(AI) == 'table' and type(WAS) == 'table' and type(MS) == 'table', 'surface missing')
         assert(rawget(AI, '_aoc_v353e') == nil, 'already patched')
         assert(rawget(WAS, '_aoc_v353') == nil, 'v353 stall pool is installed (exclusive)')
         assert(type(AI.filter_from_key) == 'function' and type(AI.create_spatial_cache) == 'function', 'AiService surface missing')
         local ok1, why1 = V353E.owner_of(rawget(WAS, 'start_thinking'), PINS.start_thinking, {})
         assert(ok1, 'WorkAtStall.start_thinking: ' .. tostring(why1))
         local ok2, why2 = V353E.owner_of(MS.set_merchant, PINS.set_merchant, OWNERS.set_merchant)
         assert(ok2, 'MarketStall.set_merchant foreign owner: ' .. tostring(why2))
         local ok3, why3 = V353E.owner_of(AI._call_reconsider_callbacks, PINS.call_reconsider, OWNERS.call_reconsider)
         assert(ok3, 'AiService._call_reconsider_callbacks foreign owner: ' .. tostring(why3))
      end)
      _mp = deps.mp or require 'lib.mp_gate'
      _ai = AI
      t:mut(AI, 'filter_from_key', _ffk(AI.filter_from_key))
      t:mut(AI, 'create_spatial_cache', _csc(AI.create_spatial_cache))
      t:fault('after_ai')
      t:mut(AI, '_call_reconsider_callbacks', _crc(AI._call_reconsider_callbacks))
      t:mut(MS, 'set_merchant', _set_merchant(MS.set_merchant))
      t:fault('after_stall')
      t:sentinel(AI, '_aoc_v353e', true)
      t:commit()
   end, deps.fault_arm)
end

function V353E.row(tag)
   local parts = {}
   for _, p in ipairs(PHASES) do
      parts[#parts + 1] = string.format('%s=%d/%d/%d/%d', p, _c['ev_' .. p], _c['first_' .. p], _c['same_' .. p], _c['flip_' .. p])
   end
   local open = 0
   for _ in pairs(_trans) do open = open + 1 end
   local lua = {}
   for _, k in ipairs(_lua_keys) do lua[#lua + 1] = k .. ':' .. tostring(_lua_src[k]) end
   return string.format('V353EVAL %s idents=%d reused=%d creates=%d batches=%d unclosed=%d ev=%d lua=%d tail=%d %s dup_batch=%d own=%d trans=%d/%d/%d sync=%d batched=%d eval=%d/%d/%d/%d flip_out=%d superseded=%d open=%d mp=%d err=%d samples=[%s] lua_src=[%s]',
      tostring(tag), _c.idents, _c.ident_reused, _c.create_calls, _c.batches, _c.batch_unclosed, _c.ev_total, _c.ev_lua,
      _c.ev_tail, table.concat(parts, ' '), _c.dup_batch, _c.own, _c.trans_occupy, _c.trans_free, _c.trans_swap,
      _c.trans_sync, _c.trans_batched, _c.trans_eval_create, _c.trans_eval_bm, _c.trans_eval_bo, _c.trans_eval_out,
      _c.trans_flip_out, _c.trans_superseded, open, _c.mp, _c.err, table.concat(_samples, ','), table.concat(lua, ','))
end

function V353E.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v353_evalcensus', false) ~= true then
      log:always('PATCH v353_evalcensus SKIPPED (default off; diagnostics)')
      return
   end
   local ok, err = pcall(function()
      -- the S1 fix is default on: the census measures stock only with the kill switch set
      assert(radiant.util.get_config('v353_fix', true) == false, 'v353_fix is on (exclusive; set mods.aoc.v353_fix=false)')
      assert(rawget(_G, 'stonehearth_ace'), 'ACE not present (vanilla mode)')
      local factory = radiant.mods.require('stonehearth_ace.ai.actions.merchant.work_at_stall_action')
      local WAS = type(factory) == 'table' and rawget(factory, '_base_action') or nil
      local MS = radiant.mods.require('stonehearth_ace.components.market_stall.market_stall_component')
      local okA, errA = V353E.arm({ ai = stonehearth.ai, was = WAS, ms = MS })
      assert(okA, errA)
   end)
   log:always('PATCH v353_evalcensus %s', ok and 'INSTALLED (work_at_stall engine evaluation phases/values and stall occupancy transitions; read-only; MP delegates)'
      or ('SKIPPED err=' .. tostring(err)))
   if not ok then return end
   pcall(function() require('lib.perf_counters').register('v353e', _c) end)
   if require('lib.telemetry_gate').enabled() then
      local ticks, interval = 0, nil
      interval = radiant.set_realtime_interval('sperf v353 evalcensus', 5000, function()
         ticks = ticks + 1
         local sp = rawget(_G, 'aoc')
         local finished = sp and sp.benchmark_done == true
         if finished or ticks % 12 == 0 then log:always('%s', V353E.row(finished and 'FINAL' or 'SUMMARY')) end
         if finished and interval then interval:destroy(); interval = nil end
      end)
   end
end

return V353E
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 0355621c
