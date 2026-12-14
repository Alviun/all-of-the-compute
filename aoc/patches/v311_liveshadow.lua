--[[
   V-311 live-FPTE-shadow telemetry (gate v311_liveshadow, default
   OFF). Sourceform v3 + the four binding corrections from
   research/C481_C482_READBACK_2026-08-26.md:

   1. The fresh oracle handle is read from the ASSIGNED
      self._pathfinder after stock _start_pathfinder returns (the
      method returns nothing).
   2. The callback seam is the PathFinderComponent.find_path_to_entity
      CALL made under an exact token (instance/seq/location/dest);
      receipts run in pcall BEFORE the original callback, which is
      then invoked exactly once with unchanged args/return/throw
      semantics. All other component calls pass through untouched.
   3. The transient restart nonce only spans the synchronous
      _on_position_changed -> _cleanup -> _start_pathfinder chain and
      is cleared in the outer finally. A separate sample RECORD keyed
      by generation survives until both terminal callbacks, explicit
      cancellation, or timeout.
   4. Every lifecycle is closed and counted: oracle_missing,
      oracle_cancelled, clone_timeout, clone_completed_before_rebase,
      rebase_refused, old_not_last_destination, record leaks. The
      clone is destroyed exactly once in every branch. Only events
      where the old job actually lost its LAST destination, the
      rebase happened after positive progress, and both arms reached
      a terminal outcome count toward parity; everything else is
      coverage/inconclusive.

   Parity compares the FULL canonical path structure (points, pruned
   points, POI, distance, length, start, finish, destination -- the
   get_points/get_pruned_points surfaces are live-consumed in
   ai/lib/follow_path.lua:90-100); the 32-bit hash in the rows is
   readability only, never the gate. A clean series opens the next
   phase, never a correctness-GO by itself. No lease/output claims.

   Deliberate Lua-state read (documented, not a native-private read):
   PathFinderComponent._astar_pathfinders[pfkey] is checked after
   cleanup to decide old_not_last_destination (the AStarSearch is
   shared per location key; component source :127-141).
]]

local V311LS = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v311'))
local _installed = false
local _c = { restarts_seen = 0, sampled = 0, unsampled = 0,
             parity_clean = 0, parity_mismatch = 0,
             oracle_missing = 0, oracle_cancelled = 0,
             clone_timeout = 0, clone_completed_before_rebase = 0,
             rebase_refused = 0, old_not_last_destination = 0,
             qualifier_unknown = 0,
             clone_created = 0, clone_destroyed = 0, destroy_failed = 0,
             record_leaks = 0, err = 0 }
V311LS.counters = _c

-- 20 -> 60 (2026-08-31): with deterministic 1/10 sampling only ~2 of
-- 20 samples survive to a terminal verdict (churn cancels the rest);
-- the >=5 terminal CLEAN gate needs the larger budget.
local MAX_SAMPLES = 60
local _gen = 0
local _records = {}          -- gen -> record
local _active_token = nil    -- set only inside the wrapped _start_pathfinder extent

local function _digest_path(path)
   -- Readability hash over the same fields the canon covers.
   local h = 5381
   local function mix(s)
      s = tostring(s)
      for i = 1, #s do h = (h * 33 + s:byte(i)) % 4294967296 end
   end
   mix(path:get_start_point())
   mix(path:get_finish_point())
   mix(path:get_path_length())
   local okD, d = pcall(function() return path:get_destination() end)
   mix(okD and d or 'nodest')
   -- G-518 p4: full point chain. get_points/get_pruned_points are
   -- live consumed surfaces (ai/lib/follow_path.lua:90-100). POI and
   -- distance are probed openly; an absent field tags the digest
   -- instead of silently narrowing it.
   local okP, pts = pcall(function() return path:get_points() end)
   if okP and type(pts) == 'table' then
      mix('#' .. #pts)
      for i = 1, #pts do mix(pts[i]) end
   else
      mix('nopoints')
   end
   local okQ, pp = pcall(function() return path:get_pruned_points() end)
   if okQ and type(pp) == 'table' then
      mix('p#' .. #pp)
      for i = 1, #pp do mix(pp[i]) end
   else
      mix('nopruned')
   end
   local okE, poi = pcall(function() return path:get_destination_point_of_interest() end)
   mix(okE and poi or 'nopoi')
   local okF, dist = pcall(function() return path:get_total_distance() end)
   mix(okF and dist or 'nodist')
   return string.format('%08x', h)
end

-- G-519: the parity gate compares the exact canonical structure; the
-- 32-bit hash is logged for readability but is never the only gate.
local function _canon_path(path)
   local parts = {}
   local function add(v) parts[#parts + 1] = tostring(v) end
   add(path:get_start_point())
   add(path:get_finish_point())
   add(path:get_path_length())
   pcall(function() add(path:get_destination()) end)
   local okP, pts = pcall(function() return path:get_points() end)
   if okP and type(pts) == 'table' then
      add('#' .. #pts)
      for i = 1, #pts do add(pts[i]) end
   else
      add('nopoints')
   end
   local okQ, pp = pcall(function() return path:get_pruned_points() end)
   if okQ and type(pp) == 'table' then
      add('p#' .. #pp)
      for i = 1, #pp do add(pp[i]) end
   else
      add('nopruned')
   end
   pcall(function() add(path:get_destination_point_of_interest()) end)
   pcall(function() add(path:get_total_distance()) end)
   return table.concat(parts, '|')
end

-- G-518 p5 / G-519 p4: search counters from a metadata table; every
-- absent field prints '-' (never the string 'nil').
local function _md_counters(handle)
   local out = '-'
   pcall(function()
      local md = handle:get_pathfinder_metadata()
      if type(md) == 'table' then
         local function f(v) return v ~= nil and tostring(v) or '-' end
         out = string.format('steps=%s open=%s closed=%s',
            f(md.steps), f(md.open), f(md.closed))
      end
   end)
   return out
end

-- (unchanged) G-519 p4: the fresh handle's own metadata only carries
-- entity_id/job_id; the native counters live on the unwrapped chain
-- destructor -> AStarSearch -> native handle (the same identity-bound
-- Lua chain the last-owner qualifier reads).
local function _fresh_native_counters(destructor)
   local out = '-'
   pcall(function()
      local search = destructor._pathfinder
      local native = search and search._pathfinder
      if native ~= nil then
         out = _md_counters(native)
      end
   end)
   return out
end

local function _jid_from_metadata(handle)
   local ok, md = pcall(function() return handle:get_pathfinder_metadata() end)
   if not ok or type(md) ~= 'table' then return nil end
   -- G-517 p1: the verified stock metadata key is job_id.
   return md.job_id
end

-- G-517 p2: get_progress() returns the verified string containing
-- "steps:N"; parse exactly that field and return nil (inconclusive)
-- when it is absent.
local function _steps_from_progress(handle)
   local steps = nil
   pcall(function()
      local s = tostring(handle:get_progress())
      local m = s:match('steps:%s*(%d+)')
      if m then steps = tonumber(m) end
   end)
   return steps
end

-- G-518 p3: clone_destroyed is counted only after BOTH stop and
-- destroy verifiably succeeded; a failed destroy keeps ownership,
-- counts destroy_failed and stays on the retry list (drained at
-- snapshots; leftovers stay an open failure, never a false balance).
local _destroy_retry = {}

local function _destroy_clone(rec, why)
   if rec.clone_poll then
      pcall(function() rec.clone_poll:destroy() end)
      rec.clone_poll = nil
   end
   if rec.clone == nil or rec.clone_destroyed then
      return
   end
   local ok1 = pcall(function() rec.clone:stop() end)
   local ok2 = pcall(function() rec.clone:destroy() end)
   if ok1 and ok2 then
      rec.clone_destroyed = true
      _c.clone_destroyed = _c.clone_destroyed + 1
      rec.clone = nil
   else
      _c.destroy_failed = _c.destroy_failed + 1
      _destroy_retry[#_destroy_retry + 1] = rec
   end
   rec.clone_end_reason = rec.clone_end_reason or why
end

local function _retire(rec, status)
   if rec.retired then return end
   rec.retired = true
   rec.status = status
   _destroy_clone(rec, status)
   _records[rec.gen] = nil
   local parity = 'inconclusive'
   if status == 'complete' and rec.qualified then
      -- G-519: exact canonical-structure comparison is the gate; the
      -- hashes in the row are readability only.
      if rec.clone_outcome == rec.fresh_outcome
         and rec.clone_canon == rec.fresh_canon then
         _c.parity_clean = _c.parity_clean + 1
         parity = 'CLEAN'
      else
         _c.parity_mismatch = _c.parity_mismatch + 1
         parity = 'MISMATCH'
      end
   end
   log:always('V311LS RECEIPT gen=%d status=%s parity=%s qualified=%s old_jid=%s clone_jid=%s fresh_jid=%s clone=%s/%s fresh=%s/%s dest=%s ctr_pre=[%s] ctr_post=[%s] ctr_term=[%s] ctr_fresh=[%s] (digest=FULL points/pruned/poi/dist/len/start/finish/dest)',
      rec.gen, status, parity, tostring(rec.qualified),
      tostring(rec.old_jid), tostring(rec.clone_jid), tostring(rec.fresh_jid),
      tostring(rec.clone_outcome), tostring(rec.clone_digest),
      tostring(rec.fresh_outcome), tostring(rec.fresh_digest),
      tostring(rec.dest_id),
      tostring(rec.ctr_pre), tostring(rec.ctr_post),
      tostring(rec.ctr_term), tostring(rec.ctr_fresh))
end

local function _maybe_complete(rec)
   if rec.clone_outcome ~= nil and rec.fresh_outcome ~= nil then
      _retire(rec, 'complete')
   end
end

local function _start_clone(rec, entity)
   -- G-517 p5: a partially built clone must be destroyed when any
   -- later builder step throws; track it locally before rec.clone.
   local partial = nil
   local ok = pcall(function()
      -- G-517 p3: the pre-rebase gate applies to BOTH terminal arms,
      -- each arm receipts at most once, and the solved callback
      -- returns terminal true to the native builder. Builder order
      -- mirrors stock (astar_search :100-108): source, solved,
      -- exhausted, managed.
      local pf = _radiant.sim.create_astar_path_finder(entity, 'aoc v311 shadow')
      partial = pf
      -- G-519 p2: the factory has delivered the handle -- count it
      -- here so a later builder/start fault can never leave an
      -- uncounted live handle.
      _c.clone_created = _c.clone_created + 1
      pf = pf:set_source(rec.src_before)
         :set_solved_cb(function(path)
               local okR = pcall(function()
                  if rec.clone_outcome ~= nil then return end
                  if not rec.rebased then
                     _c.clone_completed_before_rebase = _c.clone_completed_before_rebase + 1
                     rec.qualified = false
                  end
                  rec.clone_outcome = 'solved'
                  rec.ctr_term = rec.clone and _md_counters(rec.clone) or '-'
                  rec.clone_digest = _digest_path(path)
                  rec.clone_canon = _canon_path(path)
                  _maybe_complete(rec)
               end)
               if not okR then _c.err = _c.err + 1 end
               return true
            end)
         :set_search_exhausted_cb(function()
               local okR = pcall(function()
                  if rec.clone_outcome ~= nil then return end
                  if not rec.rebased then
                     _c.clone_completed_before_rebase = _c.clone_completed_before_rebase + 1
                     rec.qualified = false
                  end
                  rec.clone_outcome = 'exhausted'
                  rec.ctr_term = rec.clone and _md_counters(rec.clone) or '-'
                  rec.clone_digest = '-'
                  rec.clone_canon = '-'
                  _maybe_complete(rec)
               end)
               if not okR then _c.err = _c.err + 1 end
            end)
         :set_is_managed(false)
      -- G-518 p2: own the handle BEFORE add_destination/start so a
      -- synchronous terminal callback retiring the record still finds
      -- the clone owned and destroyable.
      rec.clone = pf
      partial = nil
      pf:add_destination(rec.dest)
      pf:start()
      rec.clone_jid = pf:get_id()
      -- Explicit synchronous-terminal branch: the callbacks may have
      -- retired the record during start(); never arm the poll then.
      if rec.retired then
         return
      end

      -- G-518 p6: gameloop-owned progress seam (~50 ms per tick; the
      -- 100 ms realtime poll lost most restarts against H4's 77 ms
      -- average restart age). Rebase the clone's OWN handle on first
      -- positive progress; timeout is never PASS.
      local polls = 0
      rec.clone_poll = radiant.on_game_loop('sperf v311ls ' .. rec.gen, function()
            local okP = pcall(function()
               polls = polls + 1
               if rec.retired or rec.clone == nil then
                  if rec.clone_poll then rec.clone_poll:destroy(); rec.clone_poll = nil end
                  return
               end
               if not rec.rebased then
                  -- G-517 p2: parse the verified "steps:N" field; a
                  -- missing field stays inconclusive (no rebase).
                  local prog = _steps_from_progress(rec.clone) or 0
                  if prog > 0 then
                     local jid_before = rec.clone:get_id()
                     rec.ctr_pre = _md_counters(rec.clone)
                     local okS = pcall(function() rec.clone:set_source(rec.src_after) end)
                     if not okS then
                        _c.rebase_refused = _c.rebase_refused + 1
                        rec.qualified = false
                        rec.rebased = true   -- terminal for the rebase attempt
                        return
                     end
                     rec.ctr_post = _md_counters(rec.clone)
                     local jid_after = rec.clone:get_id()
                     rec.rebased = true
                     rec.same_jid = (jid_before ~= nil and jid_before == jid_after)
                     if not rec.same_jid then rec.qualified = false end
                  end
               end
               if polls >= 30 and rec.clone_outcome == nil then
                  _c.clone_timeout = _c.clone_timeout + 1
                  rec.qualified = false
                  rec.clone_outcome = 'timeout'
                  rec.clone_digest = '-'
                  _destroy_clone(rec, 'clone_timeout')
                  _maybe_complete(rec)
               end
            end)
            if not okP then
               -- G-519 p3: the first unexpected poll fault makes the
               -- sample inconclusive exactly once -- destroy the
               -- owned poll, route the clone through the verified
               -- destroy/retry path and retire the record. Never let
               -- a fault loop every game tick.
               _c.err = _c.err + 1
               pcall(function()
                  if not rec.retired then
                     rec.qualified = false
                     rec.clone_outcome = rec.clone_outcome or 'poll_error'
                     rec.clone_digest = rec.clone_digest or '-'
                     rec.clone_canon = rec.clone_canon or '-'
                     rec.fresh_outcome = rec.fresh_outcome or 'poll_error'
                     rec.fresh_digest = rec.fresh_digest or '-'
                     _retire(rec, 'poll_error')
                  elseif rec.clone_poll then
                     rec.clone_poll:destroy()
                     rec.clone_poll = nil
                  end
               end)
            end
         end)
   end)
   if not ok then
      _c.err = _c.err + 1
      rec.qualified = false
      rec.clone_outcome = 'error'
      rec.clone_digest = '-'
      rec.clone_canon = '-'
      -- G-519 p2: whichever variable owns the delivered handle, it
      -- goes through the same verified destroy/retry path, and the
      -- record is closed explicitly -- no live handle or open record
      -- can leak out of a build fault.
      if rec.clone == nil and partial ~= nil then
         rec.clone = partial
      end
      _destroy_clone(rec, 'clone_build_failed')
      rec.fresh_outcome = rec.fresh_outcome or 'clone_build_failed'
      rec.fresh_digest = rec.fresh_digest or '-'
      _retire(rec, 'clone_build_failed')
   end
end

local function _cancel_open_record_for(action, why)
   for _, rec in pairs(_records) do
      if rec.action == action and not rec.retired then
         _c.oracle_cancelled = _c.oracle_cancelled + 1
         rec.qualified = false
         rec.fresh_outcome = rec.fresh_outcome or why
         rec.fresh_digest = rec.fresh_digest or '-'
         _retire(rec, 'cancelled:' .. why)
      end
   end
end

local function _guard(tbl, name, span, src)
   local fn = tbl[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(d.short_src:find(src, 1, true)
      and d.linedefined == span[1] and d.lastlinedefined == span[2],
      name .. ' drifted: ' .. tostring(d.linedefined) .. '-'
         .. tostring(d.lastlinedefined))
   return fn
end

-- G-519 p1: the release body of PathFinderComponent.find_path_to_entity
-- is V-130's default-on K6B wrapper (v130_wins.lua:361-391), which owns
-- the search in self._sperf_astar_pf[tostring(location)][managed or
-- false] and stashes stock in _sperf_old_find_path_to_entity. Compose
-- with that live body -- never run with k6ad off, because that would
-- not verify the release form. Plain stock is accepted as fallback.
local function _guard_component_seam(PFC)
   local live = PFC.find_path_to_entity
   assert(type(live) == 'function', 'find_path_to_entity missing')
   local stock = rawget(PFC, '_sperf_old_find_path_to_entity')
   if type(stock) == 'function' then
      -- K6B is live: lock BOTH the stashed stock body and the wrapper.
      local ds = debug.getinfo(stock, 'S')
      assert(ds.short_src:find('pathfinder_component', 1, true)
         and ds.linedefined == 127 and ds.lastlinedefined == 141,
         'stashed stock find_path_to_entity drifted')
      local dl = debug.getinfo(live, 'S')
      -- Span refreshed 2026-08-31: v130_wins edits moved the wrapper
      -- from 361-391 to 381-411 (stashed stock body unchanged).
      assert(dl.short_src:find('v130_wins', 1, true)
         and dl.linedefined == 381 and dl.lastlinedefined == 411,
         'K6B wrapper drifted: ' .. tostring(dl.linedefined) .. '-'
            .. tostring(dl.lastlinedefined))
      return live, 'k6b'
   end
   return _guard(PFC, 'find_path_to_entity', { 127, 141 }, 'pathfinder_component'), 'stock'
end

-- Map lookup across both live forms. Returns entry, observed.
local function _map_entry(comp, loc_key)
   if comp == nil then return nil, false end
   local k6b = comp._sperf_astar_pf
   if type(k6b) == 'table' then
      local by_m = k6b[loc_key]
      return by_m and by_m[false] or nil, true
   end
   if type(comp._astar_pathfinders) == 'table' then
      return comp._astar_pathfinders[loc_key .. ':false'], true
   end
   return nil, false
end

local function _install()
   assert(radiant.util.get_config('v311_seamcell', false) ~= true,
      'v311_liveshadow is exclusive against v311_seamcell')
   local FPE = radiant.mods.require('stonehearth.ai.actions.find_path_to_entity')
   assert(type(FPE) == 'table', 'FindPathToEntity missing')
   assert(rawget(FPE, '_sperf_v311ls') == nil, 'already shadowed')
   local PFC = radiant.mods.require('stonehearth.components.pathfinder.pathfinder_component')
   assert(type(PFC) == 'table', 'PathFinderComponent missing')

   local old_opc   = _guard(FPE, '_on_position_changed', { 144, 168 }, 'find_path_to_entity')
   local old_start = _guard(FPE, '_start_pathfinder', { 59, 114 }, 'find_path_to_entity')
   local old_stop  = _guard(FPE, 'stop_thinking', { 185, 196 }, 'find_path_to_entity')
   local old_fpte, seam_form = _guard_component_seam(PFC)
   -- Source-lock the builder chain we replicate for the clone.
   local AS = radiant.mods.require('stonehearth.components.pathfinder.astar_search')
   _guard(AS, '_start_pathfinder', { 93, 118 }, 'astar_search')

   FPE._sperf_v311ls = true

   -- Seam 1: restart producer. Transient nonce lives ONLY across this
   -- synchronous call; cleared in the outer finally (correction 3).
   FPE._on_position_changed = function(self, ai)
      local nonce = nil
      local okPre = pcall(function()
         if self._destination ~= nil and self._pathfinder ~= nil then
            nonce = {
               src_before = self._location,
               dest = self._destination,
               dest_id = self._destination:is_valid() and self._destination:get_id() or nil,
               old_jid = _jid_from_metadata(self._pathfinder),
               entity = self._entity,
               -- Shared-search qualifier state (K6B or stock map form):
               loc_key = tostring(self._location),
            }
            -- G-518 p7: identity-bind destructor -> AStarSearch ->
            -- component map BEFORE cleanup (documented Lua-state read).
            -- The post-cleanup check must see this exact identity gone
            -- from whichever map form is live (G-519 p1).
            pcall(function()
               local comp = self._entity:get_component('stonehearth:pathfinder')
               nonce.search_pre = _map_entry(comp, nonce.loc_key)
               nonce.destr_search = self._pathfinder._pathfinder
            end)
            nonce.identity_ok = nonce.search_pre ~= nil
               and nonce.destr_search == nonce.search_pre
         end
      end)
      if not okPre then _c.err = _c.err + 1 end
      self._sperf311ls_nonce = nonce

      local ok, err = pcall(old_opc, self, ai)
      self._sperf311ls_nonce = nil   -- outer finally: unconditional clear
      if not ok then error(err, 0) end
   end

   -- Seam 2: the fresh oracle is THIS instance's next _start_pathfinder
   -- while its nonce is open. The handle is read from the ASSIGNMENT
   -- to self._pathfinder after normal return (correction 1).
   FPE._start_pathfinder = function(self, ai)
      local nonce = self._sperf311ls_nonce
      local rec = nil
      local okPre = pcall(function()
         if nonce == nil or nonce.dest_id == nil then return end
         _c.restarts_seen = _c.restarts_seen + 1
         -- G-653: deterministic 1/10 sampling (every tenth restart,
         -- fixed phase) below the sample cap.
         if _c.sampled >= MAX_SAMPLES or (_c.restarts_seen % 10) ~= 1 then
            _c.unsampled = _c.unsampled + 1
            return
         end
         -- A newer restart on the same instance retires any open record.
         _cancel_open_record_for(self, 'superseded_by_restart')
         _gen = _gen + 1
         rec = { gen = _gen, action = self, dest = nonce.dest,
                 dest_id = nonce.dest_id, old_jid = nonce.old_jid,
                 src_before = nonce.src_before, src_after = self._location,
                 qualified = true, rebased = false }
         _records[_gen] = rec
         _c.sampled = _c.sampled + 1
         -- G-518 p7 last-owner qualifier: qualified only when the
         -- pre-cleanup identity chain was observed intact (destructor
         -- -> AStarSearch == map entry) AND that exact identity is
         -- gone from the map after cleanup. Any other outcome --
         -- unobserved chain, surviving entry, or a lookup fault -- is
         -- inconclusive or not-last, never qualified.
         local post_state = 'unknown'
         pcall(function()
            local comp = self._entity:get_component('stonehearth:pathfinder')
            local cur, observed = _map_entry(comp, nonce.loc_key)
            if observed then
               if cur == nil then
                  post_state = 'gone'
               elseif cur == nonce.search_pre then
                  post_state = 'survived'
               else
                  post_state = 'replaced'
               end
            end
         end)
         if nonce.identity_ok and post_state == 'gone' then
            -- old search was the map entry and lost its last
            -- destination: fully qualified.
         elseif post_state == 'survived' then
            _c.old_not_last_destination = _c.old_not_last_destination + 1
            rec.qualified = false
         else
            _c.qualifier_unknown = _c.qualifier_unknown + 1
            rec.qualified = false
         end
      end)
      if not okPre then _c.err = _c.err + 1 end

      -- G-517 p4: reentrancy-safe token handoff (save/restore).
      local prev_token = _active_token
      if rec then _active_token = rec end
      local ok, err = pcall(old_start, self, ai)
      _active_token = prev_token
      if not ok then
         if rec and rec.fresh_outcome == nil then
            _c.oracle_missing = _c.oracle_missing + 1
            rec.qualified = false
            rec.fresh_outcome = 'start_threw'
            rec.fresh_digest = '-'
            _retire(rec, 'oracle_missing')
         end
         error(err, 0)
      end

      local okPost = pcall(function()
         if rec == nil or rec.retired then return end
         if self._pathfinder == nil then
            -- e.g. early invalid-destination branch (:91-94).
            _c.oracle_missing = _c.oracle_missing + 1
            rec.qualified = false
            rec.fresh_outcome = 'no_handle'
            rec.fresh_digest = '-'
            _retire(rec, 'oracle_missing')
            return
         end
         rec.fresh_jid = _jid_from_metadata(self._pathfinder)
         if rec.fresh_jid == nil or rec.old_jid == nil
            or rec.fresh_jid == rec.old_jid then
            rec.qualified = false
         end
         if rec.src_after == nil or rec.src_before == nil then
            rec.qualified = false
         end
         _start_clone(rec, rec.action._entity)
      end)
      if not okPost then _c.err = _c.err + 1 end
   end

   -- Seam 3: the component call made under the token gets its
   -- callbacks wrapped: receipt in pcall FIRST, then the original
   -- exactly once with unchanged semantics (correction 2). Every
   -- other call passes straight through.
   PFC.find_path_to_entity = function(self, location, item, solved_cb, exhausted_cb, managed)
      local rec = _active_token
      local match = false
      pcall(function()
         -- G-517 p4: bind the exact component instance (via its
         -- entity), the managed form (FPTE's call is 4-arg, managed
         -- nil), and the record generation (rec identity), on top of
         -- location and destination id.
         match = rec ~= nil and not rec.retired
            and managed == nil
            and self._entity ~= nil and rec.action ~= nil
            and self._entity == rec.action._entity
            and tostring(location) == tostring(rec.src_after)
            and item ~= nil and item:is_valid()
            and item:get_id() == rec.dest_id
      end)
      if not match then
         return old_fpte(self, location, item, solved_cb, exhausted_cb, managed)
      end
      -- G-518 p1: terminal-once on the fresh arm too -- a late second
      -- callback after retire or after the first receipt can never
      -- rewrite the record. The ORIGINAL callback always runs.
      local wrapped_solved = function(path, ...)
         pcall(function()
            if rec.retired or rec.fresh_outcome ~= nil then return end
            rec.fresh_outcome = 'solved'
            rec.ctr_fresh = rec.action._pathfinder
               and _fresh_native_counters(rec.action._pathfinder) or '-'
            rec.fresh_digest = _digest_path(path)
            rec.fresh_canon = _canon_path(path)
            _maybe_complete(rec)
         end)
         return solved_cb(path, ...)
      end
      local wrapped_exhausted = function(...)
         pcall(function()
            if rec.retired or rec.fresh_outcome ~= nil then return end
            rec.fresh_outcome = 'exhausted'
            rec.ctr_fresh = rec.action._pathfinder
               and _fresh_native_counters(rec.action._pathfinder) or '-'
            rec.fresh_digest = '-'
            rec.fresh_canon = '-'
            _maybe_complete(rec)
         end)
         return exhausted_cb(...)
      end
      return old_fpte(self, location, item, wrapped_solved, wrapped_exhausted, managed)
   end

   -- Seam 4: lifecycle closers that can retire the oracle without a
   -- callback (correction 4). _cleanup is covered transitively: every
   -- retiring path here or in seam 1/2 owns its record explicitly.
   FPE.stop_thinking = function(self, ai, entity, args)
      pcall(function() _cancel_open_record_for(self, 'stop_thinking') end)
      return old_stop(self, ai, entity, args)
   end

   radiant.set_realtime_interval('sperf v311ls snap', 120000, function()
      local open = 0
      for _ in pairs(_records) do open = open + 1 end
      log:always('V311LS SNAP restarts=%d sampled=%d/%d unsampled=%d clean=%d mismatch=%d miss=%d cancel=%d ctimeout=%d cbefore=%d refused=%d notlast=%d clones=%d/%d open=%d err=%d',
         _c.restarts_seen, _c.sampled, MAX_SAMPLES, _c.unsampled,
         _c.parity_clean, _c.parity_mismatch, _c.oracle_missing,
         _c.oracle_cancelled, _c.clone_timeout,
         _c.clone_completed_before_rebase, _c.rebase_refused,
         _c.old_not_last_destination, _c.clone_created,
         _c.clone_destroyed, open, _c.err)
      -- Records that never reached a terminal state within a snapshot
      -- window of their creation are leaks, not pending work.
      for _, rec in pairs(_records) do
         if rec.snap_seen then
            _c.record_leaks = _c.record_leaks + 1
            rec.qualified = false
            rec.fresh_outcome = rec.fresh_outcome or 'leaked'
            rec.fresh_digest = rec.fresh_digest or '-'
            _retire(rec, 'record_leak')
         else
            rec.snap_seen = true
         end
      end
      -- G-518 p3: drain the destroy-retry list; anything still failing
      -- stays counted in destroy_failed as an open failure.
      local still = {}
      for _, rec in ipairs(_destroy_retry) do
         if rec.clone ~= nil and not rec.clone_destroyed then
            local ok1 = pcall(function() rec.clone:stop() end)
            local ok2 = pcall(function() rec.clone:destroy() end)
            if ok1 and ok2 then
               rec.clone_destroyed = true
               _c.clone_destroyed = _c.clone_destroyed + 1
               rec.clone = nil
            else
               still[#still + 1] = rec
            end
         end
      end
      _destroy_retry = still
      if #still > 0 then
         log:always('V311LS DESTROY-RETRY open=%d (handle leak suspects)', #still)
      end
   end)

   log:always('PATCH v311_liveshadow INSTALLED (restart shadow telemetry; full path parity; component seam=%s; default-off gate)', seam_form)
end

function V311LS.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v311_liveshadow', false) ~= true then
      log:always('PATCH v311_liveshadow SKIPPED (gate off)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v311_liveshadow SKIPPED err=' .. tostring(err))
   end
end

return V311LS
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file bb75afd0
