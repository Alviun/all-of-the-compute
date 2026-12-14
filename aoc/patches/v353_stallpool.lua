--[[
   V-353 (CPU #13; default OFF, mods.aoc.v353_fix=true; kill switch false; SP only via lib.mp_gate). Candidate:
   default-on needs Codex pre-GO (native spatial-cache semantics, see the binding assumptions below).

   ACE WorkAtStall:start_thinking (stonehearth_ace/ai/actions/merchant/work_at_stall_action.lua:77-109) registers its
   stall filter through filter_from_key under 'owner|<merchant entity id>|<tier or uri>' (:89-99); the closure captures
   the merchant id (:8-51). filter_from_key keeps the first closure per key in the file-local ALL_FILTERS for the
   session (ai_service.lua:548-565) and the item finder creates one native spatial cache per filter identity
   (item_finder.lua:17-22 via ai_service.lua:632-642, AOC R130 v130_wins.lua:457-460) that is never destroyed and pins
   the closure. Every merchant visit therefore leaves one permanent filter, one native cache and one Z4 mirror entry.

   Form: a pool of filter slots per (kind, owner, tier|uri). A slot's registered function delegates to the stock
   closure of the merchant bound to it -- the closure stock built for that merchant's first think, i.e. the one
   filter_from_key would have kept. The stock body runs unchanged; only its single filter_from_key call is answered
   with the slot identity (registered under 'owner|aoc353#<n>|<tier or uri>', never a merchant id). A slot is rebound
   to a new merchant only when it is provably equivalent to the fresh identity stock would create:
     1. its previous merchant is no longer a valid entity (its AI, searches and reconsider traces are gone);
     2. its native cache was created here, synchronously, and the creation was observed to evaluate every registered
        stall (otherwise the slot is never rebound: per-merchant, stock-equivalent; with no registered stall this holds
        vacuously and is sound only because every later stall enters unknown, see below);
     3. for every registered stall of every player, the value the native cache last computed for the slot (mirror:
        the creation results, then every reconsider of that stall) equals the new merchant's own stock predicate now,
        and the stall's player is the one recorded with that value.
   ACE set_merchant never reconsiders on its effect branch (market_stall_component.lua:96-108; all ACE stalls carry
   setup/teardown effects; V-544), so occupancy changes are invisible to native caches. A stall changed since its
   last native evaluation shows up as a mirror mismatch and the merchant gets a fresh slot, exactly like stock. This
   module never adds a reconsider and never changes a predicate, rating, reservation, path or order.

   The mirror holds only evaluations the module observed: cache creation (through the slot function, inside the
   synchronous create call) and reconsider batches (on_reconsider_specific_entity). A stall entering the world (its
   registration, MercantileService:register_merchant_stall, wrapped on the service instance) becomes unknown to every
   slot: the engine may evaluate it at entry or at a search's first touch, neither observable. Unknown blocks rebinds.
   Seams: WorkAtStall.start_thinking and the service instance's register_merchant_stall; no AOC module owns either.

   Binding native assumptions (offline unprovable; the cell measures them): every reconsider batch re-evaluates its
   entities in every cache, and once a stall's value was observed nothing re-evaluates it unobserved except a player
   change (detected, see 3). Synchronous creation is checked per slot (see 2); R29 measured no synchronous creation
   evaluation, in which case slots created while stalls exist stay per-merchant. Residual: the creation snapshot is
   taken at the merchant's think, up to a game loop before stock's first search would create it.

   Receipt: one bounded `V353 DELIVERED #1` the first time, outside a cell, a slot is rebound where stock would have
   registered a new permanent identity. Merchants registered in V353._cell_ids or acquired while V353._in_cell is set
   book cell_* counters and never consume it.
]]

local MPGate = require 'lib.mp_gate'
local TXN = require 'lib.txn_install'

local V353 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v353'))
local _installed = false
local _c = { thinks = 0, memo = 0, slots = 0, rebinds = 0, unhandled = 0,
             refused_unknown = 0, refused_mismatch = 0, refused_player = 0, refused_registry = 0, lazy_create = 0,
             delegated_mp = 0, fallback_shape = 0, fallback_error = 0, reconsidered = 0, entered = 0, cb_err = 0,
             cell_slots = 0, cell_rebinds = 0, delivered = 0, receipt_err = 0, release_err = 0 }
V353.counters = _c
V353._in_cell = false
V353._cell_ids = {}
V353.orig = nil

local ACE_VERSION_LOCK = '0.9.6.22/0.9.6.22b'   -- lib/ace_version.lua decides
local NS = 'stonehearth_ace:merchant:work_at_stall'
local DESC = 'finding market stall entities'   -- the search description stock passes (work_at_stall_action.lua:116)
local SRC = 'ai/actions/merchant/work_at_stall_action.lua'
local PINS = { start_thinking = { SRC, 77, 109, '0f2e6e8d:1520' } }
V353.NS, V353.DESC, V353.PINS = NS, DESC, PINS

local _spaces = {}   -- space key -> array of slots in creation order
local _bound = {}    -- merchant entity id -> { [space key] = slot }
local _subs = {}     -- stall entity id -> { handle, entity }
V353._spaces, V353._bound, V353._subs = _spaces, _bound, _subs
local _next_slot = 0
local _lazy_logged = false

function V353.body_hash(fn)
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
   local h, why = V353.body_hash(fn)
   if h ~= p[4] then return false, 'body ' .. tostring(h or why) .. ' pinned ' .. p[4] end
   return true
end
V353._matches = _matches

local function _valid(e)
   if e == nil then return false end
   local ok, v = pcall(function() return e:is_valid() end)
   return ok and v == true
end

local function _is_cell(eid)
   return V353._in_cell or V353._cell_ids[eid] == true
end

-- The shape stock reads at :82-100. nil = stock owns the call (idle merchant or an unknown shape).
local function _plan(entity)
   local mc = entity:get_component('stonehearth_ace:merchant')
   if not mc or mc:should_depart() then return nil end
   local owner = mc:get_player_id()
   if type(owner) ~= 'string' or owner == '' then return nil, 'owner' end
   local eid = entity:get_id()
   local req = mc:get_required_stall()
   local kind, param, tail
   if req then
      if type(req) ~= 'string' then return nil, 'required_stall' end
      kind, param, tail = 'uri', req, req
   else
      local tier = mc:get_stall_tier()
      if type(tier) ~= 'number' then return nil, 'tier' end
      kind, param, tail = 'tier', tier, tostring(tier)
   end
   return { kind = kind, owner = owner, param = param, entity = entity, eid = eid,
            stock_key = owner .. '|' .. eid .. '|' .. tail,
            space = kind .. '|' .. owner .. '|' .. tail }
end
V353._plan = _plan

-- Every registered in-world stall of every player (player_mercantile_controller.lua:99-107; a stall registers under
-- its player when it enters the world, mercantile_service.lua:186-191). nil = unknown shape.
local function _all_stalls()
   local merc = rawget(_G, 'stonehearth_ace') and stonehearth_ace.mercantile
   local sv = type(merc) == 'table' and merc._sv or nil
   local players = type(sv) == 'table' and sv.players or nil
   if type(players) ~= 'table' then return nil end
   local out = {}
   for _, pc in pairs(players) do
      local t = type(pc) == 'table' and pc._merchant_stalls or nil
      if type(t) ~= 'table' then return nil end
      for id, e in pairs(t) do out[id] = e end
   end
   return out
end

local function _each_slot(fn)
   for _, list in pairs(_spaces) do
      for _, slot in ipairs(list) do fn(slot) end
   end
end

local function _forget(id)
   _each_slot(function(slot) slot.mirror[id] = nil end)
end

-- A reconsider batch re-evaluates the stall in every native cache (ai_service.lua:142-162: this callback runs in the
-- same call, before _radiant.sim.reconsider_entities). Stock calls it without protection, so it must never throw.
local function _on_reconsider(id)
   local s = _subs[id]
   local e = s and s.entity
   if not _valid(e) then return end
   local player = radiant.entities.get_player_id(e)
   _c.reconsidered = _c.reconsidered + 1
   _each_slot(function(slot)
      slot.mirror[id] = { v = slot.impl(e), player = player }
   end)
end

local function _subscribe(e, id)
   if _subs[id] ~= nil then return end
   local rec = { entity = e }
   _subs[id] = rec
   rec.handle = stonehearth.ai:on_reconsider_specific_entity(e, function()
      local ok = pcall(_on_reconsider, id)
      if not ok then
         _c.cb_err = _c.cb_err + 1
         -- unknown native value from here on: no slot may be rebound across this stall
         pcall(_forget, id)
      end
   end)
end

-- A stall entering the world (registration, mercantile_service.lua:186-191) may be evaluated by the engine at entry
-- or only when a search first touches it; neither is visible here (R29: creation evaluated nothing synchronously).
-- Its value is unknown to every slot until a reconsider is observed.
local function _on_enter(stall)
   if not _valid(stall) then return end
   local id = stall:get_id()
   _c.entered = _c.entered + 1
   _forget(id)
   _subscribe(stall, id)
end

-- A record leaves only after its handle is confirmed released; a destroy that throws keeps the record (and the handle)
-- owned for the next prune (G-1035).
local function _prune_subs()
   for id, s in pairs(_subs) do
      if not _valid(s.entity) then
         local released = true
         if s.handle then
            released = pcall(function() s.handle:destroy() end)
            if released then s.handle = nil else _c.release_err = _c.release_err + 1 end
         end
         if released then _subs[id] = nil end
      end
   end
end
V353._prune_subs = _prune_subs

local function _bind(plan, slot)
   local old = _bound[slot.eid]
   if old ~= nil then
      old[slot.space] = nil
      if next(old) == nil then _bound[slot.eid] = nil end
   end
   slot.merchant, slot.eid = plan.entity, plan.eid
   local mine = _bound[plan.eid]
   if mine == nil then
      mine = {}
      _bound[plan.eid] = mine
   end
   mine[plan.space] = slot
end

local function _try_rebind(slot, impl)
   if not slot.reusable or _valid(slot.merchant) then return false end
   local stalls = _all_stalls()
   if stalls == nil then
      _c.refused_registry = _c.refused_registry + 1
      return false
   end
   for id, e in pairs(stalls) do
      if _valid(e) then
         _subscribe(e, id)
         local rec = slot.mirror[id]
         if rec == nil then
            _c.refused_unknown = _c.refused_unknown + 1
            return false
         end
         -- a player change re-evaluates natively without a reconsider; the mirror no longer knows that value
         if rec.player ~= radiant.entities.get_player_id(e) then
            _c.refused_player = _c.refused_player + 1
            return false
         end
         if rec.v ~= impl(e) then
            _c.refused_mismatch = _c.refused_mismatch + 1
            return false
         end
      end
   end
   slot.impl = impl
   return true
end

local function _create(plan, impl, prev, svc)
   _prune_subs()
   local stalls = _all_stalls()
   _next_slot = _next_slot + 1
   local slot = { idx = _next_slot, space = plan.space, owner = plan.owner, impl = impl, mirror = {},
                  reusable = false, eid = plan.eid, merchant = plan.entity }
   slot.fn = function(item)
      local r = slot.impl(item)
      local probe = slot.probe
      if probe ~= nil then probe(item, r) end
      return r
   end
   local id_fn = prev(svc, NS, plan.owner .. '|aoc353#' .. slot.idx .. '|' .. tostring(plan.param), slot.fn)
   assert(type(id_fn) == 'function', 'slot registration returned ' .. type(id_fn))
   slot.id_fn = id_fn
   -- Create the native cache now and record what it computes for each registered stall.
   local want, seen = {}, {}
   for id, e in pairs(stalls or {}) do
      if _valid(e) then want[id] = e end
   end
   slot.probe = function(item, r)
      local ok, id = pcall(item.get_id, item)
      if ok and want[id] ~= nil then seen[id] = r end
   end
   local okC, errC = pcall(svc.create_spatial_cache, svc, id_fn, tostring(id_fn), DESC)
   slot.probe = nil
   assert(okC, errC)
   local complete = stalls ~= nil
   for id, e in pairs(want) do
      local v = seen[id]
      if v == nil or v ~= impl(e) then
         complete = false
      else
         slot.mirror[id] = { v = v, player = radiant.entities.get_player_id(e) }
      end
      _subscribe(e, id)
   end
   slot.reusable = complete
   return slot
end

local function _book_rebind(plan, slot)
   if _is_cell(plan.eid) then
      _c.cell_rebinds = _c.cell_rebinds + 1
      return
   end
   _c.rebinds = _c.rebinds + 1
   if _c.delivered == 0 then
      _c.delivered = 1
      if not pcall(function()
         log:always('V353 DELIVERED #1 merchant %s reused stall filter slot %d (%s); stock registers a new permanent filter and native spatial cache for every visit',
            tostring(plan.eid), slot.idx, plan.space)
      end) then _c.receipt_err = _c.receipt_err + 1 end
   end
end

local function _acquire(plan, impl, prev, svc)
   local mine = _bound[plan.eid]
   local slot = mine and mine[plan.space]
   if slot ~= nil then
      -- stock keeps the first closure per key as well; later thinks reuse the identity
      _c.memo = _c.memo + 1
      return slot.id_fn
   end
   local list = _spaces[plan.space]
   if list == nil then
      list = {}
      _spaces[plan.space] = list
   end
   for _, s in ipairs(list) do
      if _try_rebind(s, impl) then
         _bind(plan, s)
         _book_rebind(plan, s)
         return s.id_fn
      end
   end
   local s = _create(plan, impl, prev, svc)
   list[#list + 1] = s
   _bind(plan, s)
   if _is_cell(plan.eid) then _c.cell_slots = _c.cell_slots + 1 else _c.slots = _c.slots + 1 end
   if not s.reusable then
      _c.lazy_create = _c.lazy_create + 1
      if not _lazy_logged then
         _lazy_logged = true
         log:always('V353 slot %d not reusable: its native creation did not evaluate every registered stall synchronously (per-merchant, stock-equivalent)', s.idx)
      end
   end
   return s.id_fn
end

-- WorkAtStall:start_thinking. The stock body runs unchanged; its filter_from_key call (:89-99) is answered with the
-- slot identity while the original instance slot is restored byte-exact afterwards.
local function _start_thinking(self, ai, entity, args)
   if MPGate.latched() then
      _c.delegated_mp = _c.delegated_mp + 1
      return V353.orig(self, ai, entity, args)
   end
   local okP, plan, why = pcall(_plan, entity)
   if not okP or plan == nil then
      if not okP or why ~= nil then _c.fallback_shape = _c.fallback_shape + 1 end
      return V353.orig(self, ai, entity, args)
   end
   _c.thinks = _c.thinks + 1
   local svc = stonehearth.ai
   local raw = rawget(svc, 'filter_from_key')
   local prev = svc.filter_from_key
   local handled = false
   rawset(svc, 'filter_from_key', function(s, namespace, key, impl, ...)
      if handled or namespace ~= NS or key ~= plan.stock_key or type(impl) ~= 'function' then
         return prev(s, namespace, key, impl, ...)
      end
      handled = true
      local okA, fn = pcall(_acquire, plan, impl, prev, s)
      if okA and type(fn) == 'function' then return fn end
      _c.fallback_error = _c.fallback_error + 1
      if _c.fallback_error == 1 then
         log:always('V353 acquire failed, stock registration kept: %s', tostring(fn))
      end
      return prev(s, namespace, key, impl, ...)
   end)
   local ok, err = pcall(V353.orig, self, ai, entity, args)
   rawset(svc, 'filter_from_key', raw)
   if not handled then _c.unhandled = _c.unhandled + 1 end
   if not ok then error(err, 0) end
end
V353.start_thinking = _start_thinking

-- Runs the pinned stock body with filter_from_key captured and nothing registered; returns the stock closure, key and
-- think output. Used by the cell's fresh-identity oracle.
function V353.capture_stock(entity)
   local svc = stonehearth.ai
   local raw = rawget(svc, 'filter_from_key')
   local got = {}
   rawset(svc, 'filter_from_key', function(_, namespace, key, impl)
      got.namespace, got.key, got.impl = namespace, key, impl
      return impl
   end)
   local out = nil
   local stub = { set_think_output = function(_, o) out = o end }
   local ok, err = pcall(V353.orig, {}, stub, entity, {})
   rawset(svc, 'filter_from_key', raw)
   if not ok then error(err, 0) end
   return got.impl, got.key, out
end

function V353.slot_of(eid)
   local mine = _bound[eid]
   if mine == nil then return nil end
   local _, slot = next(mine)
   return slot
end

function V353.slot_count()
   local n = 0
   _each_slot(function() n = n + 1 end)
   return n
end

local function _class()
   local factory = radiant.mods.require('stonehearth_ace.ai.actions.merchant.work_at_stall_action')
   assert(type(factory) == 'table', 'work_at_stall_action missing')
   local WAS = rawget(factory, '_base_action')
   assert(type(WAS) == 'table', '_base_action missing (compound_action_factory.lua:39)')
   assert(WAS.does == NS, 'unexpected action ' .. tostring(WAS.does))
   return WAS
end

local function _pinned(WAS)
   local ok, why = _matches(rawget(WAS, 'start_thinking'), PINS.start_thinking)
   assert(ok, 'WorkAtStall.start_thinking is not the pinned ACE body: ' .. tostring(why))
end

-- For a cell in a leg without the install: binds the pinned stock body read-only.
function V353.bind()
   local WAS = _class()
   if V353.orig == nil then
      _pinned(WAS)
      V353.orig = rawget(WAS, 'start_thinking')
   end
   return true
end

-- deps = { version = ACE version string, safe = safe_spatial_cache flag, fault_arm = string|nil }
function V353.arm(deps)
   return TXN.run('v353_fix', function(t)
      local WAS, merc
      t:preflight(function()
         assert(require('lib.ace_version').known(deps.version, 'v353_stallpool'), 'ACE ' .. tostring(deps.version) .. ' != locked ' .. ACE_VERSION_LOCK)
         assert(deps.safe ~= true, 'safe_spatial_cache is on')
         WAS = _class()
         assert(rawget(WAS, '_aoc_v353') == nil, 'already patched')
         _pinned(WAS)
         local svc = stonehearth.ai
         assert(type(svc) == 'table' and type(svc.filter_from_key) == 'function' and type(svc.create_spatial_cache) == 'function'
            and type(svc.on_reconsider_specific_entity) == 'function', 'AiService surface missing')
         merc = stonehearth_ace.mercantile
         assert(type(merc) == 'table' and type(merc.get_player_controller) == 'function'
            and type(merc.register_merchant_stall) == 'function', 'mercantile surface missing')
      end)
      V353.orig = rawget(WAS, 'start_thinking')
      local old_reg = merc.register_merchant_stall
      t:mut(merc, 'register_merchant_stall', function(self, stall, ...)
         if MPGate.latched() then return old_reg(self, stall, ...) end
         local r = old_reg(self, stall, ...)
         if not pcall(_on_enter, stall) then
            _c.cb_err = _c.cb_err + 1
            pcall(function() _forget(stall:get_id()) end)
         end
         return r
      end)
      t:fault('after_register')
      t:mut(WAS, 'start_thinking', _start_thinking)
      t:fault('after_start_thinking')
      t:sentinel(WAS, '_aoc_v353', true)
      t:commit()
   end, deps.fault_arm)
end

function V353.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v353_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   local gate = radiant.util.get_config('v353_fix', 'unset')
   if gate == false then
      log:always('PATCH v353_fix SKIPPED (kill switch mods.aoc.v353_fix=false)')
      return
   end
   if gate ~= true then
      log:always('PATCH v353_fix SKIPPED (default off; mods.aoc.v353_fix=true enables; Codex pre-GO before default-on)')
      return
   end
   local ok, err = pcall(function()
      assert(rawget(_G, 'stonehearth_ace'), 'ACE not present (vanilla mode)')
      local info = radiant.resources.load_json('/stonehearth_ace/version.json')
      local okA, errA = V353.arm({ version = info and tostring(info.version),
                                   safe = radiant.util.get_global_config('safe_spatial_cache', false) == true })
      assert(okA, errA)
   end)
   log:always('PATCH v353_fix %s', ok and 'INSTALLED (WorkAtStall stall filters pooled per owner/tier|uri; a slot is rebound only when its native cache provably equals a fresh identity; MP delegates to stock)'
      or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v353f', _c) end)   -- 'v353' is the census's
   end
end

return V353
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 928338d8
