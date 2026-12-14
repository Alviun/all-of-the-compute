--[[
   V-353 S1 (G-1103 design, G-1108 BUILD/TEST-GO, G-1110 free-wake accepted; default ON, kill switch
   mods.aoc.v353_fix=false; SP only via lib.mp_gate). Replaces the S2 slot pool (patches/v353_stallpool.lua, no GO),
   which is no longer installed. Merchants re-take a freed stall at their next WorkAtStall think (Alviun's choice).

   ACE WorkAtStall:start_thinking (stonehearth_ace/ai/actions/merchant/work_at_stall_action.lua:77-109) registers its
   stall filter through filter_from_key under 'owner|<merchant entity id>|<tier or uri>' (:89-99); filter_from_key keeps
   it for the session and the item finder creates one native spatial cache per filter identity that is never destroyed.
   Every merchant visit therefore leaves one permanent filter and native cache. S1 splits the stock predicate:
     - a STATIC filter per (owner, tier) and per (owner, uri), registered under aoc:v353:stall, keys the native search:
       owner check with owner '' meaning any owner (as stock), tier from component data / exact uri, and the stall
       component present (missing -> false). Nothing merchant- or occupancy-dependent, so one identity per static key.
     - the merchant's own stock predicate -- the closure stock builds at :8-51, pinned by span and body hash, never
       registered -- is the query-local accept_fn of aoc:find_best_free_stall (ai/actions/find_best_free_stall_action.lua,
       added to ACE's merchant AI pack by data/v353/merchant_ai_pack_mixin.json): checked before the examine budget and
       any result, again at start, and as abort_fn, the filter of step 2 (abort_on_reconsider_rejected).
   The compound's step 1 becomes the AOC finder and step 2 reads abort_fn; rating, order, leases, reserve, path, work
   and depart are stock. Stock wakes a waiting merchant on a freed stall only through a reconsider (C-1022); S1 adds
   none and removes none. Install runs at ACE's required_loaded, before game_loaded creates any merchant AI.

   Fallback (MP latched, unknown shape or an error after the stock body): the stock body registers exactly as stock and
   the think output carries accept_fn = always true and abort_fn = stock's filter, so the AOC finder and step 2 behave
   as the stock steps did.

   Receipt: one bounded `V353 DELIVERED #1` the first time, outside a cell, a merchant think is served by a static
   identity where stock would have registered that merchant's own permanent filter. Merchants registered in
   V353S1._cell_ids or thinking while V353S1._in_cell is set book cell_* counters and never consume it.
]]

local MPGate = require 'lib.mp_gate'
local TXN = require 'lib.txn_install'

local V353S1 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v353'))
local _installed = false
local _c = { thinks = 0, served = 0, statics = 0, idle = 0, delegated_mp = 0, fallback_shape = 0,
             fallback_error = 0, cell_served = 0, cell_accept_calls = 0, cell_accept_rejects = 0, delivered = 0,
             receipt_err = 0 }
V353S1.counters = _c
V353S1._in_cell = false
V353S1._cell_ids = {}
V353S1.orig = nil

local ACE_VERSION_LOCK = '0.9.6.22/0.9.6.22b'   -- lib/ace_version.lua decides
local NS = 'stonehearth_ace:merchant:work_at_stall'
local S1NS = 'aoc:v353:stall'
local FINDER = 'aoc:find_best_free_stall'
local FINDER_ALIAS = 'aoc:actions:v353:find_best_free_stall'
local MERCHANT_PACK = 'stonehearth_ace:ai_pack:merchant'
local DESC = 'finding market stall entities'   -- the search description stock passes (work_at_stall_action.lua:116)
local MSTALL = 'stonehearth_ace:market_stall'
local MERCH = 'stonehearth_ace:merchant'
local SRC = 'ai/actions/merchant/work_at_stall_action.lua'
local PINS = {
   start_thinking = { SRC, 77, 109, '0f2e6e8d:1520' },
   tier_filter = { SRC, 9, 28, '311b7459:853' },    -- _make_tier_stall_filter_fn's closure
   uri_filter = { SRC, 32, 50, '2fc0e437:716' },    -- _make_unique_stall_filter_fn's closure
}
local SEQ = { 'stonehearth:find_best_reachable_entity_by_type', 'stonehearth:abort_on_reconsider_rejected',
              'stonehearth:abort_on_event_triggered', 'stonehearth:reserve_entity',
              'stonehearth:find_path_to_reachable_entity', 'stonehearth:follow_path', 'stonehearth_ace:merchant:work' }
V353S1.NS, V353S1.S1NS, V353S1.DESC, V353S1.PINS = NS, S1NS, DESC, PINS

local ACCEPT_ALL = function() return true end
local _statics = {}     -- static key -> registered static filter (bounded by owner x tier/uri)
local _pin_ok = {}      -- 'source:linedefined' -> pinned (one prototype per span in the loaded chunk)
local _prev_ffk = nil   -- AiService:filter_from_key as bound at install (static registration)
V353S1._statics = _statics

function V353S1.body_hash(fn)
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
   for k = 1, #body do
      h = (h * 33 + body:byte(k)) % 4294967296
   end
   return string.format('%08x:%d', h, #body)
end

local function _ends_with_path(src, suffix)
   if src == suffix then return true end
   local n = #suffix
   return #src > n and src:sub(-n) == suffix and src:sub(-n - 1, -n - 1) == '/'
end

local function _matches(fn, p)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   if not (_ends_with_path(src, p[1]) and d.linedefined == p[2] and d.lastlinedefined == p[3]) then
      return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
   end
   local h, why = V353S1.body_hash(fn)
   if h ~= p[4] then return false, 'body ' .. tostring(h or why) .. ' pinned ' .. p[4] end
   return true
end
V353S1._matches = _matches

local function _is_cell(eid)
   return V353S1._in_cell or V353S1._cell_ids[eid] == true
end

-- 'tier' or 'uri' when fn is the pinned stock stall predicate of that kind, nil otherwise
local function _closure_kind(fn)
   if type(fn) ~= 'function' then return nil end
   local d = debug.getinfo(fn, 'S')
   local ld = d and d.linedefined
   local pin = (ld == PINS.tier_filter[2] and PINS.tier_filter) or (ld == PINS.uri_filter[2] and PINS.uri_filter) or nil
   if pin == nil then return nil end
   local k = tostring(d.source) .. ':' .. tostring(ld)
   local ok = _pin_ok[k]
   if ok == nil then
      ok = _matches(fn, pin) == true
      _pin_ok[k] = ok
   end
   if not ok then return nil end
   return pin == PINS.tier_filter and 'tier' or 'uri'
end

local function _static_tier(owner, min_tier)
   return function(item)
      if owner ~= '' and radiant.entities.get_player_id(item) ~= owner then
         return false
      end
      local d = radiant.entities.get_component_data(item, MSTALL)
      if not d or not d.tier or d.tier < min_tier then
         return false
      end
      return item:get_component(MSTALL) ~= nil
   end
end

local function _static_uri(owner, uri)
   return function(item)
      if owner ~= '' and radiant.entities.get_player_id(item) ~= owner then
         return false
      end
      if item:get_uri() ~= uri then
         return false
      end
      return item:get_component(MSTALL) ~= nil
   end
end
V353S1._static_tier, V353S1._static_uri = _static_tier, _static_uri

-- The static identity for the predicate stock built (got = { key, impl }), or nil, why. The kind comes from the pinned
-- closure; owner, tier/uri and the stock key are cross-checked against the merchant component stock read (:82-100).
local function _static_for(entity, got)
   local kind = _closure_kind(got.impl)
   if kind == nil then return nil, 'closure' end
   local mc = entity:get_component(MERCH)
   if not mc then return nil, 'merchant' end
   local owner = mc:get_player_id()
   if type(owner) ~= 'string' then return nil, 'owner' end
   local req = mc:get_required_stall()
   local tail, param
   if kind == 'uri' then
      if type(req) ~= 'string' then return nil, 'required_stall' end
      tail, param = req, req
   else
      if req then return nil, 'kind' end
      local tier = mc:get_stall_tier()
      if type(tier) ~= 'number' then return nil, 'tier' end
      tail, param = tostring(tier), tier
   end
   if got.key ~= owner .. '|' .. entity:get_id() .. '|' .. tail then return nil, 'key' end
   local skey = kind .. '|' .. owner .. '|' .. tail
   local fn = _statics[skey]
   if fn == nil then
      local impl = kind == 'tier' and _static_tier(owner, param) or _static_uri(owner, param)
      fn = _prev_ffk(stonehearth.ai, S1NS, skey, impl)
      assert(type(fn) == 'function', 'static registration returned ' .. type(fn))
      _statics[skey] = fn
      _c.statics = _c.statics + 1
   end
   return fn, skey
end

-- Cell-only event log (bounded): thinks and accept calls of cell merchants. Every served cell think opens a new
-- generation; its accept closure logs that generation, so a cell can tell a new think from a re-delivery into a
-- search that already existed.
local CELL_EVENT_CAP = 400
V353S1._cell_events = {}
local _cell_gen = 0
local function _cell_event(kind, eid, item_id, r, gen)
   local ev = V353S1._cell_events
   if #ev >= CELL_EVENT_CAP then return end
   ev[#ev + 1] = { t = radiant.get_realtime(), kind = kind, eid = eid, item = item_id, r = r, gen = gen }
end

local function _emit_stock(ai, out)
   if out == nil then return end
   ai:set_think_output({ filter_fn = out.filter_fn, accept_fn = ACCEPT_ALL, abort_fn = out.filter_fn,
                         rating_fn = out.rating_fn, owner_player_id = out.owner_player_id })
end

-- Returns the cell generation of this think (nil outside a cell).
local function _book(entity, skey)
   local eid = entity:get_id()
   if _is_cell(eid) then
      _c.cell_served = _c.cell_served + 1
      _cell_gen = _cell_gen + 1
      _cell_event('think', eid, -1, true, _cell_gen)
      return _cell_gen
   end
   _c.served = _c.served + 1
   if _c.delivered == 0 then
      _c.delivered = 1
      if not pcall(function()
         log:always('V353 DELIVERED #1 merchant %s searched stalls through static filter %s; stock registers a permanent per-merchant filter and native spatial cache for every visit',
            tostring(eid), tostring(skey))
      end) then _c.receipt_err = _c.receipt_err + 1 end
   end
end

-- Cell merchants get a counting wrapper around the same predicate (never in natural play). Each call is also logged
-- with the delivery path the finder names (found / reappraise / start), so a cell can bind what re-delivered a stall.
local function _accept_for(entity, impl, gen)
   if gen == nil then return impl end
   local eid = entity:get_id()
   return function(item, tag)
      local r = impl(item)
      _c.cell_accept_calls = _c.cell_accept_calls + 1
      if not r then _c.cell_accept_rejects = _c.cell_accept_rejects + 1 end
      local okI, iid = pcall(item.get_id, item)
      _cell_event(tostring(tag or 'call'), eid, okI and iid or -1, r and true or false, gen)
      return r
   end
end

-- WorkAtStall:start_thinking. The pinned stock body runs against a capturing think output; its single filter_from_key
-- call (:89-99) is answered with the unregistered stock predicate, which becomes accept_fn/abort_fn beside the static
-- identity. The original instance slot of filter_from_key is restored byte-exact afterwards.
local function _start_thinking(self, ai, entity, args)
   local out = nil
   local proxy = { set_think_output = function(_, o) out = o end }
   if MPGate.latched() then
      _c.delegated_mp = _c.delegated_mp + 1
      V353S1.orig(self, proxy, entity, args)
      return _emit_stock(ai, out)
   end
   _c.thinks = _c.thinks + 1
   local svc = stonehearth.ai
   local raw = rawget(svc, 'filter_from_key')
   local prev = svc.filter_from_key
   local got = nil
   rawset(svc, 'filter_from_key', function(s, namespace, key, impl, ...)
      if got == nil and namespace == NS and type(impl) == 'function' then
         got = { key = key, impl = impl }
         return impl
      end
      return prev(s, namespace, key, impl, ...)
   end)
   local ok, err = pcall(V353S1.orig, self, proxy, entity, args)
   rawset(svc, 'filter_from_key', raw)
   if not ok then error(err, 0) end
   if out == nil then
      -- stock produced no output (departing merchant): stock registers nothing then either
      _c.idle = _c.idle + 1
      return
   end
   if got ~= nil and rawequal(out.filter_fn, got.impl) then
      local okS, fn, skey = pcall(_static_for, entity, got)
      if okS and fn ~= nil then
         local gen = _book(entity, skey)
         ai:set_think_output({ filter_fn = fn, accept_fn = _accept_for(entity, got.impl, gen), abort_fn = got.impl,
                               rating_fn = out.rating_fn, owner_player_id = out.owner_player_id })
         return
      end
      if okS then _c.fallback_shape = _c.fallback_shape + 1 else _c.fallback_error = _c.fallback_error + 1 end
      -- register exactly as stock would have (filter_from_key keeps the first closure per key)
      out.filter_fn = prev(svc, NS, got.key, got.impl)
   else
      _c.fallback_shape = _c.fallback_shape + 1
   end
   return _emit_stock(ai, out)
end
V353S1.start_thinking = _start_thinking

-- Runs the pinned stock body with filter_from_key captured and nothing registered; returns the stock predicate, key
-- and think output. Used by the cell's oracle.
function V353S1.capture_stock(entity)
   local svc = stonehearth.ai
   local raw = rawget(svc, 'filter_from_key')
   local got = {}
   rawset(svc, 'filter_from_key', function(_, namespace, key, impl)
      got.namespace, got.key, got.impl = namespace, key, impl
      return impl
   end)
   local out = nil
   local stub = { set_think_output = function(_, o) out = o end }
   local ok, err = pcall(V353S1.orig, {}, stub, entity, {})
   rawset(svc, 'filter_from_key', raw)
   if not ok then error(err, 0) end
   return got.impl, got.key, out
end

local function _factory()
   local factory = radiant.mods.require('stonehearth_ace.ai.actions.merchant.work_at_stall_action')
   assert(type(factory) == 'table', 'work_at_stall_action missing')
   local WAS = rawget(factory, '_base_action')
   assert(type(WAS) == 'table', '_base_action missing (compound_action_factory.lua:39)')
   assert(WAS.does == NS, 'unexpected action ' .. tostring(WAS.does))
   return factory, WAS
end

-- The exact stock compound (work_at_stall_action.lua:112-138): step names and the argument keys S1 replaces.
local function _check_sequence(factory)
   local seq = rawget(factory, '_activity_sequence')
   assert(type(seq) == 'table' and #seq == #SEQ, 'compound sequence changed')
   for i, name in ipairs(SEQ) do
      assert(type(seq[i]) == 'table' and seq[i].name == name, 'compound step ' .. i .. ' is not ' .. name)
   end
   local a1, a2 = seq[1].args, seq[2].args
   assert(type(a1) == 'table' and a1.description == DESC and a1.filter_fn ~= nil and a1.rating_fn ~= nil
      and a1.owner_player_id ~= nil, 'find step arguments changed')
   local n1 = 0
   for _ in pairs(a1) do n1 = n1 + 1 end
   assert(n1 == 4, 'find step has ' .. n1 .. ' arguments')
   assert(type(a2) == 'table' and a2.filter_fn ~= nil and a2.item ~= nil, 'abort step arguments changed')
   local n2 = 0
   for _ in pairs(a2) do n2 = n2 + 1 end
   assert(n2 == 2, 'abort step has ' .. n2 .. ' arguments')
   return seq
end

-- The AOC finder must be loadable and listed in the merchant pack, or step 1 would have no implementation.
local function _check_finder()
   local pack = radiant.resources.load_json(MERCHANT_PACK)
   local listed = false
   for _, a in ipairs(type(pack) == 'table' and pack.actions or {}) do
      if a == FINDER_ALIAS then listed = true end
   end
   assert(listed, 'finder not in ' .. MERCHANT_PACK .. ' (mixinto missing)')
   local A = radiant.mods.require('aoc.ai.actions.find_best_free_stall_action')
   assert(type(A) == 'table' and A.does == FINDER and type(A.start_thinking) == 'function' and type(A.start) == 'function',
      'finder action shape')
   assert(A.args and A.args.accept_fn == 'function' and A.args.filter_fn == 'function', 'finder arguments')
end

-- deps = { version = ACE version string, safe = safe_spatial_cache flag, fault_arm = string|nil }
function V353S1.arm(deps)
   return TXN.run('v353_fix', function(t)
      local factory, WAS, seq
      t:preflight(function()
         assert(require('lib.ace_version').known(deps.version, 'v353_freestall'), 'ACE ' .. tostring(deps.version) .. ' != locked ' .. ACE_VERSION_LOCK)
         assert(deps.safe ~= true, 'safe_spatial_cache is on')
         factory, WAS = _factory()
         assert(rawget(WAS, '_aoc_v353') == nil and rawget(WAS, '_aoc_v353s1') == nil, 'already patched')
         local ok, why = _matches(rawget(WAS, 'start_thinking'), PINS.start_thinking)
         assert(ok, 'WorkAtStall.start_thinking is not the pinned ACE body: ' .. tostring(why))
         seq = _check_sequence(factory)
         _check_finder()
         local svc = stonehearth.ai
         -- BACK is the engine's placeholder object (C++ when enable_cpp_placeholders, ai_service.lua:10-16,42-44)
         assert(type(svc) == 'table' and type(svc.filter_from_key) == 'function' and type(svc.create_activity) == 'function'
            and svc.BACK ~= nil, 'AiService surface missing')
      end)
      local svc = stonehearth.ai
      _prev_ffk = svc.filter_from_key
      V353S1.orig = rawget(WAS, 'start_thinking')
      local find = svc:create_activity(FINDER, {
         filter_fn = svc.BACK(1).filter_fn,
         accept_fn = svc.BACK(1).accept_fn,
         rating_fn = svc.BACK(1).rating_fn,
         description = DESC,
         owner_player_id = svc.BACK(1).owner_player_id,
      })
      local abort = svc:create_activity(SEQ[2], {
         filter_fn = svc.BACK(2).abort_fn,
         item = svc.BACK(1).item,
      })
      t:mut(WAS, 'start_thinking', _start_thinking)
      t:fault('after_start_thinking')
      t:mut(seq, 1, find)
      t:mut(seq, 2, abort)
      t:fault('after_sequence')
      t:sentinel(WAS, '_aoc_v353s1', true)
      t:commit()
   end, deps.fault_arm)
end

function V353S1.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v353_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   -- default ON (C-720 after the S1 fix leg; stock control cells_control_20261011_111225); false is the kill switch
   if radiant.util.get_config('v353_fix', true) == false then
      log:always('PATCH v353_fix SKIPPED (kill switch mods.aoc.v353_fix=false)')
      return
   end
   local ok, err = pcall(function()
      assert(rawget(_G, 'stonehearth_ace'), 'ACE not present (vanilla mode)')
      local info = radiant.resources.load_json('/stonehearth_ace/version.json')
      local okA, errA = V353S1.arm({ version = info and tostring(info.version),
                                     safe = radiant.util.get_global_config('safe_spatial_cache', false) == true })
      assert(okA, errA)
   end)
   log:always('PATCH v353_fix %s', ok and 'INSTALLED (S1: WorkAtStall searches through a static owner+tier/uri stall filter; occupancy is checked per query before budget/result and at start/abort; MP delegates to stock)'
      or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v353s1', _c) end)
   end
end

return V353S1
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5e6f83b6
