--[[
   V-417 private-FRC fix, v2 (gate v417_fix, DEFAULT ON per G-629's
   R-417/LEAK-FIX approval; explicit false is the kill switch; no CPU
   claim attaches to this fix). The finding owns ACE's per-ERRAND
   best_filter_fn closure (stonehearth_ace restock_director.lua:
   792-798), passed as argument 3 to NearbyItemSearch(:816): every
   errand generation mints a new closure, and each one that reaches
   fast_call_filter_fn (the storage fallback, nearby_item_search)
   creates a fresh IMMORTAL global FilterResultCache. The
   director-long _is_restockable_predicate family from v1 is NOT the
   target and is no longer registered (G-562).

   Ownership: register the target at NearbyItemSearch.__init BEFORE
   the original runs (constructor work starts immediately); an init
   throw unregisters and rethrows verbatim. The private FRC lives
   exactly as long as the search: after the original _cleanup has torn
   finders/timer, the registration is released exact-once (idempotent
   -- _cleanup runs on done, timeout and destroy). Unknown/foreign
   filter fns delegate to stock untouched; any fault clears private
   state before delegating (fail-open).

   Release hygiene (G-630): the NORMAL install publishes counter-free
   bodies -- no _c writes anywhere in the hot path. The counting
   variants (G-562's census, feeding the benchmark-only FINAL rows)
   are selected ONCE at install behind the explicit diagnostics gate
   v417_diag (default OFF); evidence runs pass it together with the
   benchmark config.
]]

local V417Fix = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v417fix'))
local _installed = false

local _c = { targets_created = 0, targets_fast = 0, private_calls = 0,
             private_repeats = 0, stock_calls = 0, recon_clears = 0,
             active_owners = 0, retired_owners = 0,
             cleanup_done = 0, cleanup_destroy = 0, cleanup_other = 0,
             init_throw = 0, failopen = 0, global_target_calls = 0, err = 0 }
V417Fix.counters = _c

-- filter_fn (weak) -> { frc, search (weak-ish via owner table), seen_fast }
local _private = setmetatable({}, { __mode = 'k' })
V417Fix._private = _private

-- Counter-free release core (the NORMAL release body). G-578:
-- transactional ownership -- the exact owning search's field is
-- cleared here (only while it still points at this fn), so a failopen
-- release never leaves the search pointing at a retired registration.
local function _release_core(fn)
   local entry = fn ~= nil and _private[fn] or nil
   if entry == nil then
      return false
   end
   _private[fn] = nil
   pcall(function()
      local owner = entry.owner
      if owner ~= nil and owner._sperf_v417_target == fn then
         owner._sperf_v417_target = nil
      end
   end)
   pcall(function() entry.frc:clear() end)
   pcall(function()
      if type(entry.frc.destroy) == 'function' then entry.frc:destroy() end
   end)
   return true
end

-- Swapped once at install for the counting variant under v417_diag;
-- the extra reason argument is ignored by the clean core.
local _release = _release_core

local function _release_diag(fn, reason)
   local had = fn ~= nil and _private[fn] ~= nil
   if had then
      _c.active_owners = _c.active_owners - 1
      _c.retired_owners = _c.retired_owners + 1
      _c[reason] = (_c[reason] or 0) + 1
   end
   return _release_core(fn)
end

-- Full normalized d.source (short_src truncates from the FRONT and is
-- forbidden in ownership guards -- the V-376/V-445 lesson class).
local function _fsrc(fn)
   local d = debug.getinfo(fn, 'S')
   local s = tostring(d.source or '')
   if s:sub(1, 1) == '@' then s = s:sub(2) end
   return s:gsub('\\', '/'):lower(), d.linedefined, d.lastlinedefined
end

local function _ends(s, suffix)
   return s:sub(-#suffix) == suffix
end

-- Strict target identity: the closure minted at ACE restock_director.lua:792-798, or one minted by V-567's pinned replica.
local _resolver = nil   -- bound once by V417Fix._bind_resolver (V-567 only); lines up to 257 keep V-334's pins
local function _is_target(fn)
   if type(fn) ~= 'function' then return false end
   local src, from, to = _fsrc(fn)
   return (_resolver ~= nil and _resolver(fn) == true) or (_ends(src, 'stonehearth_ace/services/server/inventory/restock_director.lua')
      and from == 792 and to == 798)
end
V417Fix._is_target = _is_target

local OWN = {
   'aoc/patches/v061_census.lua',
   'aoc/patches/v165_profile.lua',
   'aoc/patches/v165_fix.lua',
   'aoc/patches/v417_fastcensus.lua',
}

local function _owned_or_stock(fn, stock_suffix, span)
   local src, from, to = _fsrc(fn)
   if _ends(src, stock_suffix) and from == span[1] and to == span[2] then
      return true, src
   end
   for _, own in ipairs(OWN) do
      if _ends(src, own) then return true, src end
   end
   return false, src .. ':' .. tostring(from) .. '-' .. tostring(to)
end

local function _install()
   -- G-625 all-or-none: EVERY assert for every surface (class methods,
   -- NIS lifecycle, and the live instance slot) runs before the first
   -- marker or wrap write.
   local FRC = _radiant.sim.FilterResultCache
   assert(FRC ~= nil, 'FilterResultCache saknas')

   local AiService = require 'stonehearth.services.server.ai.ai_service'
   assert(rawget(AiService, '_sperf_v417f') == nil, 'already patched')
   local FCF_SUFFIX = 'stonehearth/services/server/ai/ai_service.lua'
   for name, span in pairs({
      fast_call_filter_fn = { 570, 585 },
      _add_reconsidered_entity = { 493, 512 },
   }) do
      local fn = AiService[name]
      assert(type(fn) == 'function', name .. ' missing')
      local okd, why = _owned_or_stock(fn, FCF_SUFFIX, span)
      assert(okd, name .. ' foreign: ' .. why)
   end

   local NIS = radiant.mods.require('stonehearth.services.server.inventory.nearby_item_search')
   assert(type(NIS) == 'table', 'NearbyItemSearch saknas')
   assert(rawget(NIS, '_sperf_v417f') == nil, 'search already patched')
   assert(type(rawget(NIS, '__init')) == 'function', '__init saknas')
   assert(type(NIS._cleanup) == 'function', '_cleanup saknas')
   -- The live class is ACE's replacement file; accept either variant
   -- by exact file suffix (the strict source guard sits on the TARGET
   -- closure itself).
   for _, name in ipairs({ '__init', '_cleanup' }) do
      local src = _fsrc(NIS[name])
      assert(_ends(src, 'services/server/inventory/nearby_item_search.lua'),
         name .. ' foreign: ' .. src)
   end

   -- Instance-slot preflight (G-578 point 1) BEFORE any write: V-165
   -- can install a raw fast_call_filter_fn directly on stonehearth.ai,
   -- shadowing the class method. An unknown instance owner fails the
   -- WHOLE install with nothing written.
   local svc = rawget(_G, 'stonehearth') and rawget(stonehearth, 'ai') or nil
   local inst = svc ~= nil and rawget(svc, 'fast_call_filter_fn') or nil
   local inst_src = nil
   if inst ~= nil then
      assert(type(inst) == 'function', 'instansslot ar inte funktion')
      local okd, why = _owned_or_stock(inst, FCF_SUFFIX, { 570, 585 })
      assert(okd, 'okand instansowner pa stonehearth.ai.fast_call_filter_fn: ' .. why)
      inst_src = why
   end

   -- G-630 release hygiene: choose the counter-free release bodies or
   -- the counting diagnostics bodies exactly ONCE, here.
   local DIAG = radiant.util.get_config('v417_diag', false) == true
   if DIAG then
      _release = _release_diag
   end

   -- All asserts passed; from here every write commits together.
   AiService._sperf_v417f = true
   NIS._sperf_v417f = true

   -- Counter-free registration core. G-578: a set_filter_fn throw
   -- after native allocation must also destroy the local FRC --
   -- nothing half-built is ever published.
   local function _register_target(self, filter_fn)
      local registered = false
      local okr = pcall(function()
         if _is_target(filter_fn) and _private[filter_fn] == nil then
            local frc = FRC(FRC.INVALIDATE_ON_MOVE + FRC.INVALIDATE_ON_PLAYER_ID_CHANGED)
            local oks, serr = pcall(function()
               frc:set_filter_fn('aoc v417 errand target', filter_fn)
            end)
            if not oks then
               pcall(function()
                  if type(frc.destroy) == 'function' then frc:destroy() end
               end)
               error(serr, 0)
            end
            _private[filter_fn] = { frc = frc, owner = self }
            self._sperf_v417_target = filter_fn
            registered = true
         end
      end)
      return registered, okr
   end

   local old_init = NIS.__init
   if DIAG then
      NIS.__init = function(self, player_id, src_entity, filter_fn, ...)
         local registered, okr = _register_target(self, filter_fn)
         if registered then
            _c.targets_created = _c.targets_created + 1
            _c.active_owners = _c.active_owners + 1
         end
         if not okr then _c.err = _c.err + 1 end
         local ok, err = pcall(old_init, self, player_id, src_entity, filter_fn, ...)
         if not ok then
            -- Init throw: unregister and rethrow VERBATIM (G-562).
            if registered then
               _c.init_throw = _c.init_throw + 1
               _release(filter_fn, 'cleanup_other')
               self._sperf_v417_target = nil
            end
            error(err, 0)
         end
      end
   else
      NIS.__init = function(self, player_id, src_entity, filter_fn, ...)
         local registered = _register_target(self, filter_fn)
         local ok, err = pcall(old_init, self, player_id, src_entity, filter_fn, ...)
         if not ok then
            if registered then
               _release(filter_fn)
               self._sperf_v417_target = nil
            end
            error(err, 0)
         end
      end
   end

   local old_cleanup = NIS._cleanup
   NIS._cleanup = function(self, ...)
      -- G-572 finally-form: stock runs protected, the release ALWAYS
      -- happens (a throwing stock cleanup must not strand the private
      -- FRC), and the original error is rethrown verbatim afterwards.
      local rets = { pcall(old_cleanup, self, ...) }
      local fn = self._sperf_v417_target
      if fn ~= nil then
         self._sperf_v417_target = nil
         _release(fn, self._sperf_v417_destroying and 'cleanup_destroy' or 'cleanup_done')
      end
      if not rets[1] then
         error(rets[2], 0)
      end
      return unpack(rets, 2)
   end

   local old_nis_destroy = NIS.destroy
   if type(old_nis_destroy) == 'function' then
      NIS.destroy = function(self, ...)
         self._sperf_v417_destroying = true
         return old_nis_destroy(self, ...)
      end
   end

   -- Dispatch: the private fast path over an exact previous function;
   -- failopen releases through _release (G-572). The NORMAL body is
   -- counter-free; the diagnostics body (v417_diag) carries G-562's
   -- census including the zero-global-insertion oracle.
   -- V-1304 (gate v1304_fix, default on): the private fast path calls consider_entity through one fixed helper instead
   -- of a new closure per filter call; the call, its arguments and its error path through pcall are the same
   local _lean = radiant.util.get_config('v1304_fix', true) ~= false
   V417Fix.v1304 = _lean
   local _seen = false
   local function _consider(frc, entity) return frc:consider_entity(entity) end
   local function _call(entry, entity)
      if _lean then
         if not _seen then
            _seen = true
            pcall(function() log:always('V1304 DELIVERED #1 a fast filter call reached its private cache without a new closure') end)
         end
         return pcall(_consider, entry.frc, entity)
      end
      return pcall(function() return entry.frc:consider_entity(entity) end)
   end

   local _dispatch
   if DIAG then
      _dispatch = function(prev, ai_self, filter_fn, entity)
         local entry = filter_fn ~= nil and _private[filter_fn] or nil
         if entry == nil then
            _c.stock_calls = _c.stock_calls + 1
            -- G-625 zero-global-insertion oracle: an UNREGISTERED
            -- target closure reaching the global seam would create a
            -- process-long global FRC. Counted (must stay 0 in the
            -- lifecycle leg); dispatch itself stays fail-open stock.
            if _is_target(filter_fn) then
               _c.global_target_calls = _c.global_target_calls + 1
            end
            return prev(ai_self, filter_fn, entity)
         end
         if not entry.seen_fast then
            entry.seen_fast = true
            _c.targets_fast = _c.targets_fast + 1
         else
            _c.private_repeats = _c.private_repeats + 1
         end
         _c.private_calls = _c.private_calls + 1
         local ok, result = _call(entry, entity)
         if ok then
            return result
         end
         _c.failopen = _c.failopen + 1
         _release(filter_fn, 'cleanup_other')
         return prev(ai_self, filter_fn, entity)
      end
   else
      _dispatch = function(prev, ai_self, filter_fn, entity)
         local entry = filter_fn ~= nil and _private[filter_fn] or nil
         if entry == nil then
            return prev(ai_self, filter_fn, entity)
         end
         local ok, result = _call(entry, entity)
         if ok then
            return result
         end
         _release(filter_fn)
         return prev(ai_self, filter_fn, entity)
      end
   end

   local old_fc = AiService.fast_call_filter_fn
   AiService.fast_call_filter_fn = function(ai_self, filter_fn, entity)
      return _dispatch(old_fc, ai_self, filter_fn, entity)
   end

   -- Instance-slot write (ownership already preflighted above).
   if inst ~= nil then
      svc.fast_call_filter_fn = function(ai_self, filter_fn, entity)
         return _dispatch(inst, ai_self, filter_fn, entity)
      end
      log:always('PATCH v417_fix INSTANCE SLOT owned (previous owner: %s)', tostring(inst_src))
   end

   local old_add = AiService._add_reconsidered_entity
   if DIAG then
      AiService._add_reconsidered_entity = function(ai_self, entity, reason)
         local ok = pcall(function()
            local id = entity:get_id()
            for _, entry in pairs(_private) do
               entry.frc:clear_cache_entry(id)
               _c.recon_clears = _c.recon_clears + 1
            end
         end)
         if not ok then _c.err = _c.err + 1 end
         return old_add(ai_self, entity, reason)
      end
   else
      AiService._add_reconsidered_entity = function(ai_self, entity, reason)
         pcall(function()
            local id = entity:get_id()
            for _, entry in pairs(_private) do
               entry.frc:clear_cache_entry(id)
            end
         end)
         return old_add(ai_self, entity, reason)
      end
   end

   log:always('PATCH v417_fix INSTALLED (v2: line-782-errandtargeten via NearbyItemSearch; exact-once cleanup; fail-open)')
   if V417Fix.v1304 then
      log:always('PATCH v1304_filter INSTALLED (the fast filter call reaches its private cache through a fixed helper, no closure per call)')
   else
      log:always('PATCH v1304_filter SKIPPED (kill switch mods.aoc.v1304_fix=false)')
   end
end

--------------------------------------------------------------------
-- Cell (gate v417_cell): drives the REAL seam at world time -- a real
-- NearbyItemSearch with a target-identical closure is not mintable
-- synthetically (the source guard is the point), so the cell verifies
-- the wrap surfaces: registration via a real search over a synthetic
-- non-target fn must go STOCK; the release path is driven through a
-- real search instance's cleanup; fail-open on a poisoned entry.
--------------------------------------------------------------------
local function _run_cell()
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   -- R14a lesson: the CLASS table has no _reconsidered_entities -- the
   -- cell must drive the live service INSTANCE.
   local AiService = stonehearth.ai
   assert(AiService ~= nil, 'stonehearth.ai saknas')

   -- R13b lesson: the "No matching overload" came from feeding a plain
   -- Lua table to native consider_entity -- the cell must use a REAL
   -- entity. The anchor is destroyed again below.
   local ent = radiant.entities.create_entity('stonehearth:object:anchor')
   assert(ent and ent:is_valid(), 'ankarentity kunde inte skapas')
   -- R17 lesson: an UNPLACED entity makes native consider_entity
   -- answer falsy regardless of the filter -- the anchor must stand
   -- in the world for A2/A4 to measure the cache, not the placement.
   pcall(function()
      radiant.terrain.place_entity_at_exact_location(ent,
         _radiant.csg.Point3(0, 20, 0))
   end)

   -- A1: non-target fn is never registered and goes stock.
   local evals = 0
   local plain = function() evals = evals + 1; return true end
   local s0 = _c.stock_calls
   AiService:fast_call_filter_fn(plain, ent)
   check(_c.stock_calls == s0 + 1 and V417Fix._private[plain] == nil,
      'A1: icke-target gar stock, registreras aldrig')

   -- A2/A3: a hand-registered entry serves privately and repeats count.
   local FRC = _radiant.sim.FilterResultCache
   local pred = function() return true end
   local okf, frc = pcall(function()
      local f = FRC(FRC.INVALIDATE_ON_MOVE + FRC.INVALIDATE_ON_PLAYER_ID_CHANGED)
      f:set_filter_fn('v417 cell', pred)
      return f
   end)
   if okf then
      V417Fix._private[pred] = { frc = frc, seen_fast = false }
      _c.active_owners = _c.active_owners + 1
      local r1 = AiService:fast_call_filter_fn(pred, ent)
      local r2 = AiService:fast_call_filter_fn(pred, ent)
      -- R15: native consider_entity returns a truthy result, not the
      -- Lua literal true -- compare truthiness.
      check((r1 and true or false) == true and (r2 and true or false) == true and _c.private_repeats >= 1,
         'A2: privat vag svarar + repeats raknas')
      AiService:_add_reconsidered_entity(ent, 'v417 cell')
      check(_c.recon_clears >= 1, 'A3: reconsider rensar privata cachear')
      V417Fix._private[pred] = nil
      _c.active_owners = _c.active_owners - 1
      pcall(function() frc:clear() end)
   else
      check(false, 'A2/A3: FRC-konstruktion kastade aven vid varldstid: ' .. tostring(frc))
   end

   -- A4 (G-578 fix 3): the failopen path itself releases through
   -- _release, so the cell must NOT decrement again -- it asserts the
   -- exact pre/post counter pair instead.
   local boom = function() return true end
   V417Fix._private[boom] = {
      frc = { consider_entity = function() error('frc-kast', 0) end,
              clear = function() end },
      seen_fast = true,
   }
   _c.active_owners = _c.active_owners + 1
   local act0 = _c.active_owners
   local ret0 = _c.retired_owners
   local rb = AiService:fast_call_filter_fn(boom, ent)
   check((rb and true or false) == true and V417Fix._private[boom] == nil
         and _c.active_owners == act0 - 1
         and _c.retired_owners == ret0 + 1,
      'A4: kastande cache -> stock + exakt en release (aktiv-1, retirerad+1)')

   -- A5: target identity guard rejects a lookalike closure from the
   -- wrong source.
   check(V417Fix._is_target(function() end) == false,
      'A5: fel-source-closure ar inte target')

   pcall(function() radiant.entities.destroy_entity(ent) end)

   -- G-578 fix 4: the errand-minting driver mutates the world (a real
   -- dropped log) and therefore runs ONLY behind its own gate for
   -- disposable fixture runs; the FINAL2 timer destroys the log so
   -- nothing survives the probe.
   if radiant.util.get_config('v417_driver', false) == true then
      pcall(function()
         local inv = stonehearth.inventory:get_inventory('player_1')
         local s0 = nil
         for _, s in pairs(inv:get_all_public_storage()) do s0 = s; break end
         if s0 then
            local loc = radiant.entities.get_world_grid_location(s0)
            if loc then
               local drop = radiant.entities.create_entity('stonehearth:resources:wood:oak_log', { owner = 'player_1' })
               radiant.terrain.place_entity(drop, loc + _radiant.csg.Point3(2, 0, 2))
               V417Fix._driver_drop = drop
               log:always('V417CELL DRIVER: real log dropped by storage to mint an errand (torn down at FINAL2)')
            end
         end
      end)
   end

   log:always('V417CELL %s sha=%s schema=3 arms=5%s',
      #fails == 0 and 'PASS' or 'FAIL',
      tostring(radiant.util.get_config('v417_sha', 'na')),
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V417Fix.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   -- Default ON per G-629 (R-417/LEAK-FIX approved); explicit false is
   -- the kill switch. No CPU claim is attached to this fix: the
   -- approved value is leak elimination (per-errand immortal global
   -- FRC registrations) plus avoided target re-evaluations.
   if radiant.util.get_config('v417_fix', true) == true then
      local ok, err = pcall(_install)
      if not ok then
         log:always('PATCH v417_fix SKIPPED err=' .. tostring(err))
         return
      end
      if radiant.util.get_config('v417_cell', false) == true then
         radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
            radiant.set_realtime_timer('aoc v417 cell', 200, function()
               local okc, errc = pcall(_run_cell)
               if not okc then
                  log:always('V417CELL FAIL korfel=' .. tostring(errc))
               end
            end)
         end)
      end
      -- G-629/G-630 release hygiene: the FINAL/FINAL2 oracle rows
      -- exist for benchmark evidence only and are meaningful only in
      -- the counting variant. Nothing is registered in an ordinary
      -- session; the INSTALLED line is the only output.
      if radiant.util.get_config('benchmark', false) == true
         and radiant.util.get_config('v417_diag', false) == true then
         radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
            radiant.set_realtime_timer('aoc v417 final2', 6000, function()
               -- G-578 fix 4: the driver's dropped log never survives.
               pcall(function()
                  if V417Fix._driver_drop ~= nil then
                     radiant.entities.destroy_entity(V417Fix._driver_drop)
                     V417Fix._driver_drop = nil
                  end
               end)
               log:always('V417FIX FINAL2 targets_created=%d targets_fast=%d private_calls=%d retired_owners=%d cleanup_done=%d cleanup_destroy=%d err=%d',
                  _c.targets_created, _c.targets_fast, _c.private_calls,
                  _c.retired_owners, _c.cleanup_done, _c.cleanup_destroy, _c.err)
            end)
            log:always('V417FIX FINAL targets_created=%d targets_fast=%d private_calls=%d private_repeats=%d stock_calls=%d recon_clears=%d active_owners=%d retired_owners=%d cleanup_done=%d cleanup_destroy=%d cleanup_other=%d init_throw=%d failopen=%d global_target_calls=%d err=%d',
               _c.targets_created, _c.targets_fast, _c.private_calls,
               _c.private_repeats, _c.stock_calls, _c.recon_clears,
               _c.active_owners, _c.retired_owners, _c.cleanup_done,
               _c.cleanup_destroy, _c.cleanup_other, _c.init_throw,
               _c.failopen, _c.global_target_calls, _c.err)
         end)
      end
   end
end

-- V-567 seam: its replica of ACE RestockDirector._generate_next_errand mints best_filter_fn in its own file, which the
-- creation-site identity above cannot see. V-567 binds ONE resolver over its private minted set at install; only the
-- function compiled at this pinned span is accepted (full normalized source), never a second binding. The exported
-- _is_target stays the same local function, so V-334 keeps classifying through it.
local RESOLVER_PIN = { 'aoc/patches/v567_restockholes.lua', 31, 33 }
function V417Fix._bind_resolver(fn)
   assert(_resolver == nil, 'resolver already bound')
   assert(type(fn) == 'function', 'resolver missing')
   local src, from, to = _fsrc(fn)
   assert(_ends(src, RESOLVER_PIN[1]) and from == RESOLVER_PIN[2] and to == RESOLVER_PIN[3],
      'foreign resolver: ' .. src .. ':' .. tostring(from) .. '-' .. tostring(to))
   _resolver = fn
   return true
end

function V417Fix._resolver_bound()
   return _resolver ~= nil
end

return V417Fix
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 20a21aee
