--[[
   V-367 (gate v367_fix, default ON 2026-09-05 to 2026-09-11, OFF under the G-909 ownership quarantine, default ON
   again since 2026-09-23 after the G-961 owned release (G-962 GO); kill switch mods.aoc.v367_fix=false; SP-only via
   lib.mp_gate; cell gate v367_cell): ACE normalizes
   the weather debuff fields to LISTS (ace_weather_state.lua:123-131) and
   applies town/citizen/animal/NPC lists URI by URI (:136-207), but stock
   WeatherState:stop passes the whole list to remove_buff as if it were a
   URI (:141) -- a silent no-op against the URI-keyed buff store -- and has
   NO cleanup at all for the town/animal/NPC lists. Debuffs therefore
   survive the weather that applied them.

   Fix form (G-726 ownership; G-873 reference/instance binding): the weather
   releases ONLY the buff references it itself created. The buffs component
   is reference-counted (buffs_component.lua:40-102, ACE :226-412 and
   :414-513): every add_buff adds `stacks` references and returns the live
   buff; remove_buff(entity, uri, false) is the one-reference release the
   component offers (the bare helper call removes ALL stacks, G-908). ACE's
   _apply_buffs (:136-208) is wrapped so that, for the duration of that
   synchronous call, an owned add is ledgered on the state as (entity id, uri)
   -> { count = references created, buff = the live instance, bid = its
   datastore id }. A foreign producer's reference to the same URI stays
   because exactly `count` references are released. A ledgered buff that
   expired on its own and was later re-added by another producer is a
   DIFFERENT instance and is never touched. stop() composes AFTER ACE's stop
   (:30-34 -> stock :125-154): delegate first, THEN release the owned
   references. No ledger (restored weather without one, wrapper never ran)
   means no removal -- stock's behaviour, never a wrong removal. The ledger
   is persisted as plain ids/uris/counts/buff ids so a restored weather
   still releases exactly what it created. Refused adds (cooldown, immunity)
   return nil and are never owned.

   Ownership rules (G-957):
     * Exact producer: only a depth-0 add made inside the window for a URI of
       the weather's own four lists (town_debuff, unsheltered_debuff,
       unsheltered_animal_debuff, unsheltered_npc_debuff) can be owned. A nested
       add (a buff script adding another buff while the weather's add runs) or
       any other URI passes through unowned.
     * Journal before mutation: the in-flight admission row must be written
       (the state's _sv present and mark_changed returned) before the add;
       otherwise the add still runs as the weather's own effect but is never
       owned. A confirmed add whose ledger row cannot be written stays
       uncertain (never released).
     * Release: before EACH single release the live instance must still be the
       owned generation and the release is journaled in flight first (row
       flag r); a release restored in flight is uncertain. A throwing release
       is kept for a retry only when neither the instance, its stacks nor
       ref_counts moved; otherwise its outcome is unknown and it is never
       retried. ACE's non-final remove_buff(uri, false) (:506-511) only removes
       a stack and never writes ref_counts back, so a shared buff never comes
       off by single releases (G-959). The release is bound to the real
       outcome (G-961): when every live reference is ours, one final
       remove_buff(uri, true) is credited only if the instance is gone and the
       count is zero; when the buff is shared, ACE's non-final call is followed
       by the write-back of exactly this one reference (count - 1) and is
       credited only when the count moved by one. Anything else credits
       nothing and the debt stays owned.
     * Generations (G-959): a confirmed add whose live instance is not the one
       the entry was bound to starts the entry over on that new generation; the
       old generation's credit ended with its instance.
]]

local V367 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v367'))
local _installed = false
local _c = { stops = 0, applies = 0, owned = 0, refused = 0, removed_owned = 0, cell_removed = 0, delivered = 0,
             already_gone = 0, replaced = 0, skipped_dead = 0, no_ledger = 0, skipped_shape = 0,
             rehydrated = 0, retained = 0, retry_ok = 0, retry_failed = 0, err = 0,
             -- G-936 admission journal: an add that returned nil or threw AFTER the component
             -- already moved (ACE add_buff:333-343 publishes the count before the controller
             -- exists) is UNCERTAIN, never owned, never released, never retried.
             uncertain = 0, skipped_uncertain = 0, unbound_identity = 0, inflight_restored = 0,
             -- G-957: exact producer, journal-before-mutation and release classification.
             nested_passthrough = 0, foreign_passthrough = 0, journal_failed = 0, unowned_journal = 0,
             persist_failed = 0, release_uncertain = 0, release_journal_failed = 0,
             -- G-959: an admission onto a new generation, and a release call that changed nothing.
             generation_reset = 0, release_ineffective = 0,
             -- G-961: the one-reference count write-back on a shared buff.
             count_written = 0 }
V367.counters = _c
-- Cell provenance (G-849): releases driven by the cell are booked in
-- cell_removed and never consume the product receipt.
V367._in_cell = false

-- Removals that threw stay owned here (module level) and are retried at
-- every later cleanup or application until they release.
local _retained = {}   -- array of { entity, id, uri, count, buff, bid }
V367._retained = _retained

-- Normalize one ACE debuff list to plain URIs (exposed for the cell).
-- Entries are strings or tables with a string .debuff (:154-170);
-- anything else is counted and skipped.
function V367._uris_of(list)
   local uris = {}
   if type(list) ~= 'table' then
      return uris
   end
   for _, entry in ipairs(list) do
      if type(entry) == 'string' then
         uris[#uris + 1] = entry
      elseif type(entry) == 'table' and type(entry.debuff) == 'string' then
         uris[#uris + 1] = entry.debuff
      else
         _c.skipped_shape = _c.skipped_shape + 1
      end
   end
   return uris
end

-- The live buff instance an entity currently holds for a URI (nil when none).
local function _buff_instance(entity, uri)
   local ok, inst = pcall(function()
      local bc = entity:get_component('stonehearth:buffs')
      if not bc then return nil end
      local buffs = nil
      if type(bc.get_buffs) == 'function' then buffs = bc:get_buffs() end
      if buffs == nil and type(bc._sv) == 'table' then buffs = bc._sv.buffs end
      return buffs and buffs[uri] or nil
   end)
   if ok then return inst end
   return nil
end
V367._buff_instance = _buff_instance

-- Persistent identity of a buff instance (its datastore id); false when the
-- instance carries no readable id (identity then holds by object only).
local function _buff_id(inst)
   if inst == nil then return false end
   local ok, id = pcall(function() return inst.__saved_variables:get_id() end)
   if ok and id ~= nil then return id end
   return false
end
V367._buff_id = _buff_id

-- The component's own reference count for a URI (ACE _sv.ref_counts), nil when unreadable.
-- Read before and after an add so a nil return or a throw can be told apart from a
-- refusal: a moved count or a new instance means the component mutated.
local function _ref_count(entity, uri)
   local ok, n = pcall(function()
      local bc = entity:get_component('stonehearth:buffs')
      if not bc or type(bc._sv) ~= 'table' or type(bc._sv.ref_counts) ~= 'table' then return nil end
      return bc._sv.ref_counts[uri]
   end)
   if ok then return n end
   return nil
end
V367._ref_count = _ref_count

-- Strict: a state without saved variables cannot journal anything (G-957).
local function _mark(state)
   state.__saved_variables:mark_changed()
end

local function _journal_error(what, err)
   _c.journal_failed = _c.journal_failed + 1
   if _c.journal_failed == 1 then
      log:always('v367: %s journal write failed (%s); the entry is not owned', what, tostring(err))
   end
end

-- The weather's own debuff URIs (the four lists ACE applies, :176-207): the only adds it may own.
local function _weather_uris(state)
   local set = {}
   local sv = type(state) == 'table' and state._sv or nil
   if type(sv) ~= 'table' then return set end
   for _, field in ipairs({ 'town_debuff', 'unsheltered_debuff', 'unsheltered_animal_debuff', 'unsheltered_npc_debuff' }) do
      local list = sv[field]
      if type(list) == 'string' then list = { list } end
      for _, uri in ipairs(V367._uris_of(list)) do set[uri] = true end
   end
   return set
end
V367._weather_uris = _weather_uris

-- In-flight journal (G-936): written BEFORE the add, cleared after it resolved. A save or
-- crash between the two leaves the row behind, and a restored row is UNCERTAIN. Returns
-- whether the row was written and marked (G-957: ownership needs it).
local function _journal_inflight(state, id, uri, row)
   local ok, err = pcall(function()
      local sv = state._sv
      assert(type(sv) == 'table', 'no saved variables')
      local key = tostring(id)
      if row == nil then
         if sv._aoc_v367_inflight and sv._aoc_v367_inflight[key] then
            sv._aoc_v367_inflight[key][uri] = nil
            if next(sv._aoc_v367_inflight[key]) == nil then sv._aoc_v367_inflight[key] = nil end
            if next(sv._aoc_v367_inflight) == nil then sv._aoc_v367_inflight = nil end
         end
      else
         sv._aoc_v367_inflight = sv._aoc_v367_inflight or {}
         sv._aoc_v367_inflight[key] = sv._aoc_v367_inflight[key] or {}
         sv._aoc_v367_inflight[key][uri] = row
      end
      _mark(state)
   end)
   if not ok then _journal_error('admission', err) end
   return ok
end
V367._journal_inflight = _journal_inflight

-- Writes (or drops) one ledger row; `releasing` flags a release in flight. Returns whether the
-- row was written and marked; callers treat a failure as an unknown durable state.
local function _persist(state, id, uri, e, releasing)
   local ok, err = pcall(function()
      local sv = state._sv
      assert(type(sv) == 'table', 'no saved variables')
      sv._aoc_v367_owned = sv._aoc_v367_owned or {}
      local key = tostring(id)
      sv._aoc_v367_owned[key] = sv._aoc_v367_owned[key] or {}
      -- An uncertain entry persists at any count: it is a "never release" marker, not a debt.
      if e == nil or (e.count <= 0 and not e.uncertain) then
         sv._aoc_v367_owned[key][uri] = nil
         if next(sv._aoc_v367_owned[key]) == nil then sv._aoc_v367_owned[key] = nil end
         if next(sv._aoc_v367_owned) == nil then sv._aoc_v367_owned = nil end
      else
         sv._aoc_v367_owned[key][uri] = { n = e.count, b = e.bid or false, u = e.uncertain or nil, r = releasing or nil }
      end
      _mark(state)
   end)
   if not ok then
      _c.persist_failed = _c.persist_failed + 1
      _journal_error('ledger', err)
   end
   return ok
end

local function _stacks(inst)
   if inst == nil then return nil end
   local ok, n = pcall(function() return inst:get_stacks() end)
   if ok then return n end
   return nil
end

-- true / false when the live instance is / is not the owned generation; nil when no identity was captured.
local function _same_generation(cur, e)
   if e.buff ~= nil then return cur == e.buff end
   if e.bid then return _buff_id(cur) == e.bid end
   return nil
end

-- Writes the component's reference count for a URI (the write-back ACE's non-final branch omits).
local function _write_ref_count(entity, uri, n)
   return pcall(function()
      local bc = entity:get_component('stonehearth:buffs')
      assert(bc and type(bc._sv) == 'table' and type(bc._sv.ref_counts) == 'table', 'no ref_counts')
      bc._sv.ref_counts[uri] = n
      bc.__saved_variables:mark_changed()
   end)
end

-- Releases the owned references of one entry, bound to the component's real outcome (G-961). ACE's non-final
-- remove_buff(uri, false) (ace_buffs_component.lua:506-511) removes a stack but never writes the decremented count
-- back, so once a buff holds more than one reference no sequence of single releases removes it.
--   * every live reference is ours (count <= owned): ONE final remove_buff(uri, true) takes exactly those
--     references; credited only when the instance is gone and the count is zero
--   * shared (count > owned): ACE's non-final call, then the write-back it omits for this one reference
--     (count - 1); credited only when the count moved by exactly one -- the foreign references and the instance stay
-- Before each release the live instance must still be the owned generation and the release is journaled in
-- flight. Returns 'done', 'retain' (a throw that moved nothing: safe to retry), 'ineffective' or 'uncertain'.
local function _release_refs(state, entity, id, uri, e)
   while e.count > 0 do
      local cur = _buff_instance(entity, uri)
      if cur == nil then
         return 'done'
      end
      if _same_generation(cur, e) ~= true then
         _c.replaced = _c.replaced + 1
         return 'done'
      end
      local pre_count, pre_stacks = _ref_count(entity, uri), _stacks(cur)
      if not _persist(state, id, uri, e, true) then
         _c.release_journal_failed = _c.release_journal_failed + 1
         e.uncertain = true
         return 'uncertain'
      end
      local all_ours = (type(pre_count) == 'number' and pre_count >= 1 and pre_count <= e.count)
      -- Never the helper's default: remove_all_stacks defaults to true and ACE then zeroes the reference count,
      -- deleting every other producer's reference (G-908). true only when no other producer holds one.
      local ok = pcall(radiant.entities.remove_buff, entity, uri, all_ours)
      if not ok then
         local post = _buff_instance(entity, uri)
         if post ~= cur or _ref_count(entity, uri) ~= pre_count or _stacks(post) ~= pre_stacks then
            -- The component moved before it threw: this release's outcome is unknown.
            e.uncertain = true
            _c.release_uncertain = _c.release_uncertain + 1
            _persist(state, id, uri, e)
            return 'uncertain'
         end
         _c.err = _c.err + 1
         if not _persist(state, id, uri, e) then
            e.uncertain = true
            return 'uncertain'
         end
         return 'retain'
      end
      local post = _buff_instance(entity, uri)
      local post_count = _ref_count(entity, uri)
      if post ~= cur and not (all_ours and post == nil) then
         -- the owned generation ended during the call (expired, or replaced by another producer's add): the owned
         -- references ended with it and the new instance is never touched
         _c.replaced = _c.replaced + 1
         e.count = 0
         _persist(state, id, uri, e)
         return 'done'
      end
      local credit = 0
      if all_ours then
         if post == nil and (post_count == nil or post_count == 0) then credit = e.count end
      else
         if type(pre_count) == 'number' and pre_count > 1 and post_count == pre_count then
            -- ACE removed at most a stack and left the count: write back exactly this one reference
            if _write_ref_count(entity, uri, pre_count - 1) then
               _c.count_written = _c.count_written + 1
            end
            post_count = _ref_count(entity, uri)
         end
         if type(pre_count) == 'number' and post_count == pre_count - 1 then credit = 1 end
      end
      if credit == 0 then
         -- G-959: nothing observable moved as intended (or the count cannot be read): no release is credited and
         -- the debt stays owned.
         _c.release_ineffective = _c.release_ineffective + 1
         _persist(state, id, uri, e)
         return 'ineffective'
      end
      e.count = e.count - credit
      if not _persist(state, id, uri, e) then
         e.uncertain = true
         return 'uncertain'
      end
      if V367._in_cell then
         _c.cell_removed = _c.cell_removed + credit
      else
         _c.removed_owned = _c.removed_owned + credit
         -- One bounded receipt per VM at the first real delivery: stock's stop
         -- passed the whole list as a URI and left this reference behind.
         if _c.delivered == 0 then
            _c.delivered = 1
            log:always('V367 DELIVERED #1 owned weather debuff reference released after stock stop left it (%s)', tostring(uri))
         end
      end
   end
   return 'done'
end

-- One ledger entry. Returns true when the entry is finished (released,
-- gone, replaced or dead) and false when it stays (retained or uncertain).
local function _process_entry(state, entity, id, uri, e, from_retained)
   local valid = false
   pcall(function() valid = entity ~= nil and entity:is_valid() end)
   if not valid then
      _c.skipped_dead = _c.skipped_dead + 1
      return true
   end
   local cur = _buff_instance(entity, uri)
   if cur == nil then
      _c.already_gone = _c.already_gone + 1
      return true
   end
   -- G-936: an uncertain admission is never released. The entry only leaves
   -- the ledger once the instance is gone (handled above); while it lives the
   -- entry is kept, and never retained for retry.
   if e.uncertain then
      _c.skipped_uncertain = _c.skipped_uncertain + 1
      return false
   end
   -- Instance binding: the reference is released only on the instance it
   -- was created on. An expired buff re-added by another producer is a new
   -- instance and stays untouched.
   local same = _same_generation(cur, e)
   if same == nil then
      -- G-909 "unknown restored identity": no instance and no datastore id
      -- were captured, so the live instance cannot be proven ours. The old
      -- presence rule released a foreign same-URI instance here; now the
      -- entry is kept unreleased until the instance is gone.
      _c.unbound_identity = _c.unbound_identity + 1
      e.uncertain = true
      return false
   end
   if not same then
      _c.replaced = _c.replaced + 1
      return true
   end
   local res = _release_refs(state, entity, id, uri, e)
   if res == 'retain' then
      if not from_retained then
         _retained[#_retained + 1] = { state = state, entity = entity, id = id, uri = uri, count = e.count, buff = e.buff, bid = e.bid }
         _c.retained = _c.retained + 1
      end
      return false
   end
   return res == 'done'
end

-- Retries every retained entry; finished entries leave the list and their ledger row.
function V367._retry_retained()
   if #_retained == 0 then return 0, 0 end
   local keep = {}
   local ok_n, still = 0, 0
   for _, r in ipairs(_retained) do
      local done = _process_entry(r.state, r.entity, r.id, r.uri, r, true)
      if done then
         _c.retry_ok = _c.retry_ok + 1
         ok_n = ok_n + 1
         _persist(r.state, r.id, r.uri, nil)
      elseif r.uncertain then
         -- the retry itself became uncertain: kept in the ledger, never retried again
         _c.retry_failed = _c.retry_failed + 1
         _persist(r.state, r.id, r.uri, r)
      else
         _c.retry_failed = _c.retry_failed + 1
         still = still + 1
         keep[#keep + 1] = r
      end
   end
   for i = #_retained, 1, -1 do _retained[i] = nil end
   for i, r in ipairs(keep) do _retained[i] = r end
   return ok_n, still
end

-- Ownership ledger (exposed for the cell): run `apply_fn` (ACE's
-- _apply_buffs) while radiant.entities.add_buff records every (entity,
-- uri) reference the weather actually created. The swap is strictly
-- scoped to the synchronous call and restored on every path.
function V367._record_apply(state, apply_fn, ...)
   V367._retry_retained()
   local real_add = radiant.entities.add_buff
   local ledger = state._sperf_v367_owned or {}
   state._sperf_v367_owned = ledger
   -- AOC's own V-195 replica of _apply_buffs (default on) adds through a
   -- dependency captured at its install, not through the global: swap that
   -- slot for the same window so its adds are ledgered too.
   ---@type table|nil
   local V195 = nil
   -- the game's require: package.loaded is never filled in the game (the lookup always read nil there)
   pcall(function() local m = require('patches.v195_shelter'); V195 = m end)
   local v195_add = V195 and rawget(V195, '_dep_add_buff') or nil
   local allowed = _weather_uris(state)
   local depth = 0
   local function recording_add(entity, uri, options, ...)
      if depth > 0 then
         -- A buff script adding another buff while the weather's add runs: not the weather's.
         _c.nested_passthrough = _c.nested_passthrough + 1
         return real_add(entity, uri, options, ...)
      end
      if not allowed[uri] then
         _c.foreign_passthrough = _c.foreign_passthrough + 1
         return real_add(entity, uri, options, ...)
      end
      local okId, id = pcall(function() return entity:get_id() end)
      if not okId or id == nil then
         -- No identity to journal against: plain pass-through, nothing owned.
         return real_add(entity, uri, options, ...)
      end
      local stacks = (type(options) == 'table' and tonumber(options.stacks)) or 1
      -- G-936: journal the admission BEFORE the call. ACE add_buff (:333-343)
      -- publishes the reference count before the controller and the script
      -- callbacks run, so a nil return or a throw may already be a mutation.
      local pre_inst = _buff_instance(entity, uri)
      local pre_count = _ref_count(entity, uri)
      if not _journal_inflight(state, id, uri, { n = pre_count or false, b = _buff_id(pre_inst) }) then
         -- G-957: no written journal, no ownership; the add is still the weather's own effect.
         _c.unowned_journal = _c.unowned_journal + 1
         return real_add(entity, uri, options, ...)
      end
      depth = depth + 1
      local okA, r = pcall(real_add, entity, uri, options, ...)
      depth = depth - 1
      local post_inst = _buff_instance(entity, uri)
      local post_count = _ref_count(entity, uri)
      local mutated = (post_inst ~= pre_inst)
         or (pre_count ~= nil and post_count ~= nil and post_count ~= pre_count)
         or (pre_count == nil and post_count ~= nil)
      local row = ledger[id]
      if okA and r ~= nil then
         -- Confirmed: the component returned the live buff.
         if not row then row = { entity = entity, uris = {} }; ledger[id] = row end
         local inst = post_inst
         if inst == nil and type(r) == 'table' then inst = r end
         local e = row.uris[uri]
         if not e then e = { count = 0 }; row.uris[uri] = e end
         if e.uncertain then
            -- An earlier uncertain admission on the same URI keeps the entry uncertain:
            -- the confirmed reference cannot be told apart from the unknown one.
            _c.uncertain = _c.uncertain + 1
            _persist(state, id, uri, e)
         else
            if _same_generation(inst, e) == false then
               -- G-959: the entry's old generation is gone (one live instance per uri); its credit ends with it
               -- and this add is credited on the new generation alone, never on top of the old count.
               _c.generation_reset = _c.generation_reset + 1
               e.count = 0
            end
            e.count = e.count + stacks
            e.buff = inst
            e.bid = _buff_id(inst)
            if _persist(state, id, uri, e) then
               _c.owned = _c.owned + 1
            else
               e.uncertain = true
               _c.uncertain = _c.uncertain + 1
            end
         end
      elseif mutated then
         -- POSTMUTATION (G-936): the component moved but handed nothing back
         -- (or threw). Ownership of that reference is unknown: record it as
         -- uncertain so it is never released, never retried, never credited.
         if not row then row = { entity = entity, uris = {} }; ledger[id] = row end
         local e = row.uris[uri]
         if not e then e = { count = 0 }; row.uris[uri] = e end
         e.uncertain = true
         e.buff = e.buff or post_inst
         if not e.bid then e.bid = _buff_id(post_inst) end
         _c.uncertain = _c.uncertain + 1
         _persist(state, id, uri, e)
      else
         -- The component refused (cooldown, immunity, disallowed) or failed
         -- before touching anything: no reference was created, nothing to own.
         _c.refused = _c.refused + 1
      end
      _journal_inflight(state, id, uri, nil)
      if not okA then error(r, 0) end
      return r
   end
   radiant.entities.add_buff = recording_add
   if v195_add then V195._dep_add_buff = recording_add end
   local ok, err = pcall(apply_fn, state, ...)
   radiant.entities.add_buff = real_add
   if v195_add then V195._dep_add_buff = v195_add end
   if not ok then error(err, 0) end
end

-- The corrected cleanup pass (exposed for the cell): release exactly the
-- owned references that are still held on the same instance; entries are
-- consumed only after their removals were confirmed.
function V367._cleanup(state)
   V367._retry_retained()
   local ledger = state._sperf_v367_owned
   if not ledger then
      -- Restored weather (or the wrapper never ran): rehydrate from the
      -- persisted id/uri/count/buff-id ledger, entity by id; unknown ids are
      -- skipped as dead.
      local sv = state._sv
      local persisted = type(sv) == 'table' and sv._aoc_v367_owned or nil
      local inflight = type(sv) == 'table' and sv._aoc_v367_inflight or nil
      local has_owned = type(persisted) == 'table' and next(persisted) ~= nil
      local has_inflight = type(inflight) == 'table' and next(inflight) ~= nil
      if has_owned or has_inflight then
         ledger = {}
         local function row_for(key)
            local row = ledger[key]
            if not row then
               local entity = nil
               pcall(function() entity = radiant.entities.get_entity(tonumber(key) or key) end)
               row = { entity = entity, uris = {} }
               ledger[key] = row
            end
            return row
         end
         if has_owned then
            for key, uris in pairs(persisted) do
               local row = row_for(key)
               for uri, v in pairs(uris) do
                  if type(v) == 'table' then
                     -- r: a release was in flight at the save, so its outcome is unknown.
                     row.uris[uri] = { count = tonumber(v.n) or 1, buff = nil, bid = v.b or false, uncertain = (v.u == true or v.r == true) or nil }
                  elseif v == true then
                     -- Ledger written by the older bool form: one presence-ruled reference.
                     row.uris[uri] = { count = 1, buff = nil, bid = false }
                  else
                     _c.skipped_shape = _c.skipped_shape + 1
                  end
               end
            end
         end
         if has_inflight then
            -- G-936: an admission that was in flight at the save is of unknown
            -- outcome. It becomes an uncertain entry (never released) and the
            -- journal row is consumed.
            for key, uris in pairs(inflight) do
               local row = row_for(key)
               for uri, _ in pairs(uris) do
                  local e = row.uris[uri]
                  if not e then e = { count = 0, buff = nil, bid = false }; row.uris[uri] = e end
                  e.uncertain = true
                  _c.inflight_restored = _c.inflight_restored + 1
               end
            end
            pcall(function() sv._aoc_v367_inflight = nil; _mark(state) end)
         end
         _c.rehydrated = _c.rehydrated + 1
      else
         _c.no_ledger = _c.no_ledger + 1
         return
      end
   end
   state._sperf_v367_owned = nil
   for key, row in pairs(ledger) do
      for uri, e in pairs(row.uris) do
         local okP, done = pcall(_process_entry, state, row.entity, key, uri, e, false)
         if not okP then
            -- an unexpected fault mid-entry: keep it, never release it again
            _c.err = _c.err + 1
            e.uncertain = true
            done = false
         end
         -- Persist the remainder (unconfirmed removals) or drop the entry.
         local remainder = nil
         if not done then remainder = e end
         _persist(state, key, uri, remainder)
      end
   end
end

local function _install()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
   local WS = radiant.mods.require('stonehearth.services.server.weather.weather_state')
   assert(type(WS) == 'table', 'WeatherState missing')
   assert(rawget(WS, '_sperf_v367f') == nil, 'already patched')
   local old = WS.stop
   assert(type(old) == 'function', 'stop missing')
   -- Live stop must be ACE's composition (:30-34); its stored stock
   -- delegate must be the :125-154 body the defect lives in.
   local d = debug.getinfo(old, 'S')
   assert(d.short_src:find('ace_weather_state', 1, true)
      and d.linedefined == 30 and d.lastlinedefined == 34,
      'ACE stop drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined))
   local stock = WS._ace_old_stop
   assert(type(stock) == 'function', '_ace_old_stop missing')
   local ds = debug.getinfo(stock, 'S')
   assert(ds.short_src:find('weather_state', 1, true)
      and ds.linedefined == 125 and ds.lastlinedefined == 154,
      'stock stop drifted: ' .. tostring(ds.short_src) .. ':' .. tostring(ds.linedefined))
   -- The application side: ACE's _apply_buffs (:136-208) is the only
   -- producer whose adds the weather may later release.
   local apply = WS._apply_buffs
   assert(type(apply) == 'function', '_apply_buffs missing')
   local da = debug.getinfo(apply, 'S')
   -- Accept ACE's body (136-208) or AOC's own V-195 replica of it (default
   -- on, marker _sperf_v195), whose adds go through V195._dep_add_buff.
   local ace_body = da.short_src:find('ace_weather_state', 1, true) and da.linedefined == 136 and da.lastlinedefined == 208
   local v195_body = da.short_src:find('v195_shelter', 1, true) and rawget(WS, '_sperf_v195') == true
   assert(ace_body or v195_body,
      'ACE _apply_buffs drifted: ' .. tostring(da.short_src) .. ':' .. tostring(da.linedefined))
   WS._sperf_v367f = true
   local MPG = require 'lib.mp_gate'

   -- SP-only: a latched multiplayer session runs stock on both seams.
   WS._apply_buffs = function(self, ...)
      if MPG.latched() then return apply(self, ...) end
      _c.applies = _c.applies + 1
      return V367._record_apply(self, apply, ...)
   end

   WS.stop = function(self, ...)
      if MPG.latched() then return old(self, ...) end
      _c.stops = _c.stops + 1
      local r = old(self, ...)
      local okS = pcall(V367._cleanup, self)
      if not okS then _c.err = _c.err + 1 end
      return r
   end
end

-- Fake reference-counted buff store for the cell (mirrors the component:
-- add creates the instance at count 0 and adds `stacks`, remove releases one
-- only with an explicit false third argument -- the bare call removes all stacks
-- like the Radiant helper (G-908) -- and destroys the instance at 0). Exposed so
-- the offline test shares it.
function V367._mk_store(removed)
   -- behave[uri] models ACE's admission outcomes (G-936): 'nil_after_mutate'
   -- (count and instance published, nil returned), 'throw_after_mutate' (same,
   -- then a throw) and 'throw_before' (a throw with nothing touched).
   local st = { next_id = 0, behave = {} }
   function st.ent(name, valid)
      local e = { name = name, refs = {}, inst = {},
                  get_id = function() return name end,
                  is_valid = function() return valid ~= false end }
      -- The fake component exposes ACE's saved shape: _sv.ref_counts is the
      -- store's own reference table, so _ref_count reads what the store does.
      local comp = { get_buffs = function() return e.inst end, _sv = { ref_counts = e.refs } }
      e.get_component = function(_, c)
         if c == 'stonehearth:buffs' then return comp end
         return nil
      end
      return e
   end
   function st.add(e, uri, options)
      local how = st.behave[uri]
      if how == 'throw_before' then error('add threw before mutation', 0) end
      local n = (e.refs[uri] or 0) + ((type(options) == 'table' and options.stacks) or 1)
      e.refs[uri] = n
      if not e.inst[uri] then
         st.next_id = st.next_id + 1
         local id = st.next_id
         e.inst[uri] = { uri = uri, __saved_variables = { get_id = function() return id end } }
      end
      if how == 'nil_after_mutate' then return nil end
      if how == 'throw_after_mutate' then error('add threw after mutation', 0) end
      return e.inst[uri]
   end
   function st.remove(e, uri, remove_all_stacks)
      local n = e.refs[uri] or 0
      if n <= 0 then return end
      if remove_all_stacks == nil or remove_all_stacks then n = 0 else n = n - 1 end
      e.refs[uri] = n
      removed[#removed + 1] = tostring(e.name) .. '|' .. tostring(uri)
      if n == 0 then e.inst[uri] = nil end
   end
   function st.has(e, uri) return (e.refs[uri] or 0) > 0 end
   -- Natural expiry: every reference released, instance destroyed.
   function st.expire(e, uri) e.refs[uri] = 0; e.inst[uri] = nil end
   return st
end

local function _run_cell()
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   local saved_add, saved_has, saved_rb = radiant.entities.add_buff, radiant.entities.has_buff, radiant.entities.remove_buff
   local saved_get = radiant.entities.get_entity
   local ok, err = pcall(function()
      local removed = {}
      -- The store's remove closure captured this table: clear it in place,
      -- never rebind it (batch123 v123b arm 8 read a fresh empty table).
      local function clear_removed() for i = #removed, 1, -1 do removed[i] = nil end end
      local st = V367._mk_store(removed)
      radiant.entities.add_buff = st.add
      radiant.entities.has_buff = st.has
      radiant.entities.remove_buff = st.remove
      -- A weather state whose own lists name `uris` (G-957: only those adds can be owned).
      local function wst(list) return { _sv = { unsheltered_debuff = list }, __saved_variables = { mark_changed = function() end } } end

      -- Arm 1: normalization -- strings, {debuff=...} tables, junk.
      local s0 = _c.skipped_shape
      local uris = V367._uris_of({ 'a:b', { debuff = 'c:d', time = 'day' }, { weird = 1 }, 42 })
      check(#uris == 2 and uris[1] == 'a:b' and uris[2] == 'c:d'
         and _c.skipped_shape == s0 + 2,
         'arm1: normalization string/table/unknown shape')

      -- Arm 2 (G-726/G-873 ownership by reference): cit1 already carries a
      -- foreign wet:1 reference; the weather adds one reference each. The
      -- cleanup releases exactly the weather's references: cit1 keeps the
      -- foreign wet:1 (count back to 1, same instance), everything else is gone.
      local cit1, cit2 = st.ent('cit1'), st.ent('cit2')
      st.add(cit1, 'wet:1')
      local foreign_inst = cit1.inst['wet:1']
      local state = wst({ 'wet:1', 'town:1' })
      V367._record_apply(state, function()
         radiant.entities.add_buff(cit1, 'wet:1'); radiant.entities.add_buff(cit2, 'wet:1')
         radiant.entities.add_buff(cit1, 'town:1'); radiant.entities.add_buff(cit2, 'town:1')
      end)
      check(cit1.refs['wet:1'] == 2 and state._sperf_v367_owned.cit1.uris['wet:1'].count == 1
         and state._sperf_v367_owned.cit1.uris['wet:1'].buff == foreign_inst,
         'arm2a: the ledger counts references on the live instance')
      clear_removed()
      V367._cleanup(state)
      table.sort(removed)
      check(#removed == 4 and cit1.refs['wet:1'] == 1 and cit1.inst['wet:1'] == foreign_inst
         and (cit2.refs['wet:1'] or 0) == 0 and (cit1.refs['town:1'] or 0) == 0 and state._sperf_v367_owned == nil,
         'arm2b: exactly the owned references are released, the foreign reference survives')

      -- Arm 3: no ledger (restored weather / wrapper never ran) removes nothing.
      clear_removed()
      V367._cleanup({ _sv = {} })
      V367._cleanup({})
      check(#removed == 0, 'arm3: no ledger removes nothing')

      -- Arm 4: already-gone owned buff and dead entity are skipped; add_buff restored after a throw.
      local c3 = st.ent('c3'); local c4 = st.ent('c4', false)
      local s2 = wst({ 'x:1' })
      V367._record_apply(s2, function() radiant.entities.add_buff(c3, 'x:1'); radiant.entities.add_buff(c4, 'x:1') end)
      st.expire(c3, 'x:1')
      clear_removed()
      V367._cleanup(s2)
      local before_add = radiant.entities.add_buff
      local okT = pcall(V367._record_apply, {}, function() error('boom') end)
      check(#removed == 0 and not okT and radiant.entities.add_buff == before_add,
         'arm4: gone/dead skipped, add_buff restored after a throw')

      -- Arm 5 (G-873): an owned buff that expired and was re-added by another
      -- producer is a different instance and is never touched.
      local c5 = st.ent('c5')
      local s5 = wst({ 'wet:1' })
      V367._record_apply(s5, function() radiant.entities.add_buff(c5, 'wet:1') end)
      st.expire(c5, 'wet:1')
      st.add(c5, 'wet:1')   -- foreign producer, new instance
      local r0 = _c.replaced
      clear_removed()
      V367._cleanup(s5)
      check(#removed == 0 and c5.refs['wet:1'] == 1 and _c.replaced == r0 + 1,
         'arm5: replaced instance is left alone (' .. #removed .. ')')

      -- Arm 6 (G-873): a refused add (nil return) is never owned.
      local c6 = st.ent('c6')
      local real_store_add = radiant.entities.add_buff
      radiant.entities.add_buff = function(e, uri, o) if uri == 'cool:1' then return nil end return real_store_add(e, uri, o) end
      local s6 = wst({ 'cool:1', 'ok:1' })
      local o0, rf0 = _c.owned, _c.refused
      V367._record_apply(s6, function() radiant.entities.add_buff(c6, 'cool:1'); radiant.entities.add_buff(c6, 'ok:1') end)
      radiant.entities.add_buff = real_store_add
      check(_c.refused == rf0 + 1 and _c.owned == o0 + 1 and s6._sperf_v367_owned.c6.uris['cool:1'] == nil
         and s6._sperf_v367_owned.c6.uris['ok:1'].count == 1,
         'arm6: a refused add is not ledgered')
      V367._cleanup(s6)

      -- Arm 7 (G-873): a throwing removal keeps the entry retained; the next
      -- cleanup retries it and releases it once the removal succeeds.
      local c7 = st.ent('c7')
      local s7 = wst({ 'wet:1' })
      V367._record_apply(s7, function() radiant.entities.add_buff(c7, 'wet:1') end)
      local real_remove = radiant.entities.remove_buff
      radiant.entities.remove_buff = function(e, uri) if e == c7 then error('remove throw', 0) end return real_remove(e, uri) end
      local ret0 = _c.retained
      V367._cleanup(s7)
      check(_c.retained == ret0 + 1 and #V367._retained >= 1 and c7.refs['wet:1'] == 1,
         'arm7a: a throwing removal is retained, the reference still held')
      radiant.entities.remove_buff = real_remove
      local ok0 = _c.retry_ok
      V367._cleanup({})   -- any later cleanup retries the retained entries
      check(_c.retry_ok == ok0 + 1 and #V367._retained == 0 and (c7.refs['wet:1'] or 0) == 0,
         'arm7b: the retry releases the retained reference')

      -- Arm 8: the wrap delegates stock FIRST (order: stock effects before
      -- our removals). Verified through call order on a fake.
      local WS = radiant.mods.require('stonehearth.services.server.weather.weather_state')
      if rawget(WS, '_sperf_v367f') ~= nil then
         local order = {}
         local fake = setmetatable({
            _sv = { unsheltered_debuff = { 'x:y' } },
            _for_each_player_character = function(self, fn)
               order[#order + 1] = 'cleanup'
               fn({ name = 'c' })
            end,
            _destroy_dynamic_weather_timer = function()
               order[#order + 1] = 'ace'
            end,
         }, { __index = WS })
         -- Give the stock body (:125-154) everything it dereferences:
         -- the debuff timer (:138) and saved_variables (:153).
         fake._sv.is_active = true
         fake._sv._unsheltered_debuff_timer = { destroy = function() end }
         fake.__saved_variables = { mark_changed = function() end }
         -- Ownership ledger with one owned reference: our pass runs AFTER the
         -- delegate (ace -> stock walker -> our removal).
         local c8 = st.ent('c8')
         local inst8 = st.add(c8, 'x:y')
         fake._sperf_v367_owned = { c8 = { entity = c8, uris = { ['x:y'] = { count = 1, buff = inst8, bid = false } } } }
         local stock_list_calls = 0
         radiant.entities.remove_buff = function(e, uri)
            if type(uri) == 'table' then stock_list_calls = stock_list_calls + 1; return end
            return real_remove(e, uri)
         end
         clear_removed()
         local okW = pcall(function() WS.stop(fake) end)
         radiant.entities.remove_buff = real_remove
         local n_cleanup = 0
         for _, o in ipairs(order) do
            if o == 'cleanup' then n_cleanup = n_cleanup + 1 end
         end
         -- Stock's :141 call with the whole LIST as the URI (the defect; a no-op
         -- in the engine) is counted separately: exactly one such stock call,
         -- exactly our owned reference released, nothing else.
         check(okW and order[1] == 'ace' and n_cleanup == 1
            and #removed == 1 and removed[1] == 'c8|x:y' and stock_list_calls == 1 and fake._sperf_v367_owned == nil,
            'arm8: the wrap delegates before the cleanup (ace -> stock(list as URI) -> our owned release)')
      else
         log:always('V367CELL arm8 SKIPPED (v367_fix gate off; mechanism arms 1-7 and 9-15 apply)')
      end

      -- Arms 9-15 (G-936 admission journal; mirror of tools/tests/v367_ownership.test.lua J1-J7):
      -- the same fake store inside the game's own VM. get_entity is swapped for the rehydration
      -- arms and restored by the outer cleanup line whatever happens.
      local ents = {}
      radiant.entities.get_entity = function(id) return ents[tostring(id)] end
      local function sv_state(list) return wst(list) end

      -- Arm 9: nil after mutation is uncertain: never owned, never released, dropped once gone.
      local j1 = st.ent('j1')
      st.behave['nilmut:1'] = 'nil_after_mutate'
      local sJ1 = sv_state({ 'nilmut:1', 'plain:1' })
      local u0, o0 = _c.uncertain, _c.owned
      V367._record_apply(sJ1, function() radiant.entities.add_buff(j1, 'nilmut:1'); radiant.entities.add_buff(j1, 'plain:1') end)
      st.behave['nilmut:1'] = nil
      local eJ1 = sJ1._sperf_v367_owned and sJ1._sperf_v367_owned.j1 and sJ1._sperf_v367_owned.j1.uris['nilmut:1']
      clear_removed()
      local su0 = _c.skipped_uncertain
      V367._cleanup(sJ1)
      check(_c.uncertain == u0 + 1 and _c.owned == o0 + 1 and eJ1 ~= nil and eJ1.uncertain == true
         and #removed == 1 and removed[1] == 'j1|plain:1' and j1.refs['nilmut:1'] == 1 and _c.skipped_uncertain == su0 + 1
         and sJ1._sv._aoc_v367_owned['j1']['nilmut:1'].u == true and sJ1._sv._aoc_v367_inflight == nil,
         'arm9: nil after mutation is uncertain, never released')
      st.expire(j1, 'nilmut:1'); clear_removed(); V367._cleanup(sJ1)
      check(#removed == 0 and sJ1._sv._aoc_v367_owned == nil, 'arm9b: uncertain entry dropped once the instance is gone')

      -- Arm 10: throw after mutation is uncertain, the error propagates, add_buff is restored.
      local j2 = st.ent('j2')
      st.behave['thrmut:1'] = 'throw_after_mutate'
      local sJ2 = sv_state({ 'thrmut:1' })
      local u1 = _c.uncertain
      local before2 = radiant.entities.add_buff
      local okJ2, errJ2 = pcall(V367._record_apply, sJ2, function() radiant.entities.add_buff(j2, 'thrmut:1') end)
      st.behave['thrmut:1'] = nil
      clear_removed(); V367._cleanup(sJ2)
      check(not okJ2 and tostring(errJ2):find('after mutation', 1, true) ~= nil and radiant.entities.add_buff == before2
         and _c.uncertain == u1 + 1 and sJ2._sv._aoc_v367_owned['j2']['thrmut:1'].u == true and #removed == 0 and j2.refs['thrmut:1'] == 1,
         'arm10: throw after mutation is uncertain and rethrows')

      -- Arm 11: throw before any mutation is a refusal: nothing ledgered, journal cleared.
      local j3 = st.ent('j3')
      st.behave['thrpre:1'] = 'throw_before'
      local sJ3 = sv_state({ 'thrpre:1' })
      local rf1, u2 = _c.refused, _c.uncertain
      local okJ3 = pcall(V367._record_apply, sJ3, function() radiant.entities.add_buff(j3, 'thrpre:1') end)
      st.behave['thrpre:1'] = nil
      check(not okJ3 and _c.refused == rf1 + 1 and _c.uncertain == u2 and sJ3._sperf_v367_owned.j3 == nil
         and sJ3._sv._aoc_v367_owned == nil and sJ3._sv._aoc_v367_inflight == nil and (j3.refs['thrpre:1'] or 0) == 0,
         'arm11: throw before mutation is refused')

      -- Arm 12: the in-flight row exists DURING the add and is gone after it.
      local j4 = st.ent('j4')
      local sJ4 = sv_state({ 'watch:1' })
      local seen = nil
      local store_add = radiant.entities.add_buff
      radiant.entities.add_buff = function(e, uri, o)
         if uri == 'watch:1' then
            local sv = sJ4._sv
            seen = (sv._aoc_v367_inflight ~= nil and sv._aoc_v367_inflight['j4'] ~= nil and sv._aoc_v367_inflight['j4']['watch:1'] ~= nil)
         end
         return store_add(e, uri, o)
      end
      V367._record_apply(sJ4, function() radiant.entities.add_buff(j4, 'watch:1') end)
      radiant.entities.add_buff = store_add
      check(seen == true and sJ4._sv._aoc_v367_inflight == nil and sJ4._sv._aoc_v367_owned['j4']['watch:1'].n == 1
         and sJ4._sv._aoc_v367_owned['j4']['watch:1'].u == nil, 'arm12: in-flight row present during the add, gone after')
      V367._cleanup(sJ4)

      -- Arm 13: a row left in flight at a save restores as uncertain: no release, dropped once gone.
      local j5 = st.ent('55'); ents['55'] = j5
      st.add(j5, 'wet:1')
      local ir0 = _c.inflight_restored
      local loadedJ5 = { _sv = { _aoc_v367_inflight = { ['55'] = { ['wet:1'] = { n = false, b = false } } } }, __saved_variables = { mark_changed = function() end } }
      clear_removed(); V367._cleanup(loadedJ5)
      local ok13 = (#removed == 0 and j5.refs['wet:1'] == 1 and _c.inflight_restored == ir0 + 1 and loadedJ5._sv._aoc_v367_inflight == nil
         and loadedJ5._sv._aoc_v367_owned['55']['wet:1'].u == true)
      st.expire(j5, 'wet:1'); clear_removed(); V367._cleanup(loadedJ5)
      check(ok13 and #removed == 0 and loadedJ5._sv._aoc_v367_owned == nil, 'arm13: in-flight at save restores uncertain, never released')

      -- Arm 14: a restored entry with no instance and no datastore id is never released by presence.
      local j6 = st.ent('66'); ents['66'] = j6
      st.add(j6, 'wet:1')
      local ub0 = _c.unbound_identity
      local loadedJ6 = { _sv = { _aoc_v367_owned = { ['66'] = { ['wet:1'] = { n = 1, b = false } } } }, __saved_variables = { mark_changed = function() end } }
      clear_removed(); V367._cleanup(loadedJ6)
      local ok14 = (#removed == 0 and j6.refs['wet:1'] == 1 and _c.unbound_identity == ub0 + 1 and loadedJ6._sv._aoc_v367_owned['66']['wet:1'].u == true)
      st.expire(j6, 'wet:1'); clear_removed(); V367._cleanup(loadedJ6)
      check(ok14 and #removed == 0 and loadedJ6._sv._aoc_v367_owned == nil, 'arm14: unreadable restored identity is never released')

      -- Arm 15: a confirmed add on an already uncertain URI stays uncertain (no credit).
      local j7 = st.ent('j7')
      st.behave['mix:1'] = 'nil_after_mutate'
      local sJ7 = sv_state({ 'mix:1' })
      V367._record_apply(sJ7, function() radiant.entities.add_buff(j7, 'mix:1') end)
      st.behave['mix:1'] = nil
      local o7 = _c.owned
      V367._record_apply(sJ7, function() radiant.entities.add_buff(j7, 'mix:1') end)
      clear_removed(); V367._cleanup(sJ7)
      check(_c.owned == o7 and #removed == 0 and j7.refs['mix:1'] == 2 and sJ7._sv._aoc_v367_owned['j7']['mix:1'].u == true,
         'arm15: a confirmed add on an uncertain uri stays uncertain')
   end)
   radiant.entities.add_buff, radiant.entities.has_buff, radiant.entities.remove_buff = saved_add, saved_has, saved_rb
   radiant.entities.get_entity = saved_get
   if not ok then
      log:always('V367CELL FAIL err=%s', tostring(err))
      return
   end
   log:always('V367CELL %s arms=15 (normalization + reference ownership + no ledger + gone/dead + replaced instance + refused add + retained retry + order + admission journal: uncertain nil/throw after mutation, refused before, in-flight during add, in-flight at save, unreadable identity, confirmed-on-uncertain)%s',
      #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V367.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local want_fix = radiant.util.get_config('v367_fix', true) ~= false
   local want_cell = radiant.util.get_config('v367_cell', false) == true
   if not want_fix and not want_cell then
      log:always('PATCH v367_fix SKIPPED (kill switch v367_fix=false)')
      return
   end
   if want_fix then
      local ok, err = pcall(_install)
      log:always('PATCH v367_fix %s%s',
         ok and 'INSTALLED (reference- and instance-bound weather debuff release after stock stop)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
      if ok then
         pcall(function()
            require('lib.perf_counters').register('v367f', _c)
         end)
      end
   end
   if want_cell and not want_fix then
      -- Cell-only boot (kill switch + cell gate): the mechanism arms run against the fake store inside the VM with no
      -- takeover, and the row keeps the harness gate honest.
      log:always('PATCH v367_fix SKIPPED (kill switch v367_fix=false; cell-only boot: mechanism arms in the VM, no takeover)')
   end
   if want_cell then
      radiant.set_realtime_timer('sperf v367 cell', 38000, function()
         V367._in_cell = true
         local ok, err = pcall(_run_cell)
         V367._in_cell = false
         if not ok then
            log:always('V367CELL FAIL err=%s', tostring(err))
         end
      end)
   end
end

return V367
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 973a9953
