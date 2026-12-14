--[[
   V208DISPATCH (gate v208_fix, DEFAULT ON per G-433: product GO for
   R-208/R-072 -- correctness matrix, real 2-player fixture, exact
   Ottoman state parity, save->load round trip, F5 negative and the
   frozen calibrated netto pair are all closed) -- central
   root-container dispatch for stockpiles (V-208, A/RT). Stock: every
   StockpileComponent owns its own SYNC children-trace on the root
   container (stockpile_component.lua _install_traces) and 96.7% of
   add attempts are outside-zone misses (C-316 window; the v072 shadow
   run: 67 180 callbacks, shadow_diff=0 over 8 order identities).

   Phase delivered here, per the Verified minimum:
     - ONE shared SYNC trace; members join in exact activation order.
     - adds: the central gate calls the SAME bounds_contain the stock
       body evaluates first, and dispatches _add_item (the live
       composed z32/ACE body) only to containing members -- a skipped
       member is exactly a stock no-op avoided.
     - removes: transient item-id reverse index (seeded from
       _sv._item_locations on join, updated after every dispatched
       add/remove) routes _remove_item only to owners; non-owners are
       stock no-ops avoided.
     - pre-destroy chain stays STOCK per contract (only sync add/
       remove centralizes).
     - C-315 destroy order: hub deregistration happens BEFORE
       old_destroy, never in or after it.
     - Fail-open: unknown body/wrapper drift keeps stock everywhere.

   Cell (gate v208_cell): ordering, bounds gating, reverse-index
   remove routing, late-join seeding, destroy-order arm.
]]

local V208 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v208'))

local _installed = false
local _c = { members = 0, joined = 0, left = 0,
             add_events = 0, remove_events = 0,
             add_calls = 0, add_gate_skips = 0,
             remove_calls = 0, remove_skips = 0,
             seeded_ids = 0, err = 0 }
V208.counters = _c

local _order = {}
local _index = setmetatable({}, { __mode = 'k' })
local _n = 0
local _owners = {}   -- item_id -> { [comp] = true }
local _ec_trace = nil
-- G-377 handover-verdict state (gate v208_handover, nil when off):
-- duplicate-add detection across the real initial replays.
local _h = nil

-- G-409: deferred compaction. _leave tombstones its slot (mid-loop
-- safety: a dispatch iteration may be live), marks dirty, and the
-- array is compacted -- _n bounded to live members again -- as soon
-- as no dispatch is on the stack. Churn can therefore never grow the
-- dispatch loop unboundedly.
local _depth = 0
local _dirty = false

local function _compact()
   _dirty = false
   local order2, n2 = {}, 0
   for i = 1, _n do
      local m = _order[i]
      if m then
         n2 = n2 + 1
         order2[n2] = m
         _index[m] = n2
      end
   end
   _order, _n = order2, n2
end
V208._compact = _compact

-- G-410: members whose stock trace could not be proven destroyed at
-- handover. While recorded here the member is SKIPPED by central
-- dispatch -- a surviving stock trace then owns its events exactly as
-- before takeover; a dead one is loud and retried every 60 s until
-- the destroy succeeds and the member rejoins central dispatch.
local _unsafe_stock = setmetatable({}, { __mode = 'k' })
local _unsafe_timer = nil
local function _arm_unsafe_retry()
   if _unsafe_timer then return end
   _unsafe_timer = radiant.set_realtime_interval('sperf v208 unsafe stock retry', 60000, function()
      local any = false
      for comp, h in pairs(_unsafe_stock) do
         any = true
         local okD = pcall(function() h:destroy() end)
         if okD then
            _unsafe_stock[comp] = nil
            pcall(function() comp._ec_trace = nil end)
            log:always('V208 STOCKTRACE UPPLOST: medlem ateransluten till central dispatch')
         end
      end
      if not any and _unsafe_timer then
         pcall(function() _unsafe_timer:destroy() end)
         _unsafe_timer = nil
      end
   end)
end

local function _note_owner(id, comp, has)
   local set = _owners[id]
   if has then
      if set == nil then
         set = {}
         _owners[id] = set
      end
      set[comp] = true
   elseif set ~= nil then
      set[comp] = nil
      if next(set) == nil then
         _owners[id] = nil
      end
   end
end

-- G-428 netto probe hook: when v208_nettoprobe arms us with a clock,
-- the WHOLE _on_added/_on_removed bodies (loop + bounds + pcall +
-- owner/index + delegated member bodies) accumulate wall time here.
local _netto = { add_us = 0, rm_us = 0 }
local _netto_clock = nil
V208._netto = _netto
function V208._arm_netto(clock)
   _netto_clock = clock
end

-- G-374 stock-error semantics: a member's throw is COLLECTED so every
-- member still receives the event (matching independent stock traces,
-- where one component's throw never starves another's callback), then
-- the FIRST error is rethrown to the trace dispatcher exactly as an
-- unwrapped stock callback would have thrown.
local function _on_added(id, entity)
   local __t0 = _netto_clock and _netto_clock() or nil
   _c.add_events = _c.add_events + 1
   _depth = _depth + 1
   local first_err = nil
   for i = 1, _n do
      local m = _order[i]
      if m and _index[m] and _unsafe_stock[m] == nil then
         local ok, errA = pcall(function()
            -- Same first gate the stock body evaluates; a miss here is
            -- exactly the no-op stock would have performed.
            if m:bounds_contain(entity) then
               _c.add_calls = _c.add_calls + 1
               m:_add_item(entity)
               if _h then
                  local seen = _h.seen[m]
                  if seen == nil then
                     seen = {}
                     _h.seen[m] = seen
                  end
                  if seen[id] then
                     _h.dup_adds = _h.dup_adds + 1
                     if _h.dup_adds <= 3 then
                        log:always('V208HANDOVER DUP-ADD member=%s id=%s',
                           tostring(_index[m]), tostring(id))
                     end
                  else
                     seen[id] = true
                  end
                  _h.adds = _h.adds + 1
               end
            else
               _c.add_gate_skips = _c.add_gate_skips + 1
            end
         end)
         -- G-390: stock _add_item writes REAL membership
         -- (stockpile_component.lua:276-278) BEFORE storage/mark/event
         -- code that can throw. The owner index is therefore synced
         -- from the real _item_locations after EVERY attempt --
         -- success, gate skip or throw -- so a later remove can never
         -- skip a true member. The sync happens before the exact
         -- rethrow below.
         -- G-410 reentrancy fix (found writing arm 11): a member that
         -- LEFT during its own dispatch must never be resurrected by
         -- this sync -- _leave already stripped it, and re-noting it
         -- would leave a permanent ghost owner (strong ref) no remove
         -- can ever clear. Membership gates the positive sync.
         local okSync = pcall(function()
            _note_owner(id, m, _index[m] ~= nil
               and m._sv._item_locations[id] ~= nil)
         end)
         if not okSync then
            _c.err = _c.err + 1
         end
         if not ok then
            _c.err = _c.err + 1
            if first_err == nil then first_err = errA end
            if _c.err <= 2 then
               log:always('V208ERR add id=%s err=%s', tostring(id), tostring(errA))
            end
         end
      end
   end
   _depth = _depth - 1
   if _depth == 0 and _dirty then
      _compact()
   end
   if __t0 then
      _netto.add_us = _netto.add_us + (_netto_clock() - __t0) * 1000000
   end
   if first_err ~= nil then
      error(first_err, 0)
   end
end

local function _on_removed(id)
   local __t0 = _netto_clock and _netto_clock() or nil
   _c.remove_events = _c.remove_events + 1
   _depth = _depth + 1
   local set = _owners[id]
   local first_err = nil
   for i = 1, _n do
      local m = _order[i]
      if m and _index[m] and _unsafe_stock[m] == nil then
         if set and set[m] then
            local ok, errR = pcall(function()
               _c.remove_calls = _c.remove_calls + 1
               m:_remove_item(id)
               if _h and _h.seen[m] then
                  _h.seen[m][id] = nil
               end
            end)
            if ok then
               -- G-381: ownership is cleared per member ON SUCCESS
               -- only; a throwing member keeps its entry so retry/
               -- cleanup semantics match stock (whose own tracked
               -- state also survives a throwing _remove_item).
               set[m] = nil
            else
               _c.err = _c.err + 1
               if first_err == nil then first_err = errR end
               if _c.err <= 2 then
                  log:always('V208ERR remove id=%s err=%s', tostring(id), tostring(errR))
               end
            end
         else
            _c.remove_skips = _c.remove_skips + 1
         end
      end
   end
   if set and next(set) == nil then
      _owners[id] = nil
   end
   _depth = _depth - 1
   if _depth == 0 and _dirty then
      _compact()
   end
   if __t0 then
      _netto.rm_us = _netto.rm_us + (_netto_clock() - __t0) * 1000000
   end
   if first_err ~= nil then
      error(first_err, 0)
   end
end

-- Exported for the reentrancy cell arm ONLY (G-410); the arm gates
-- itself on an empty live membership so a fake event can never reach
-- a real component.
V208._on_added = _on_added
V208._on_removed = _on_removed

local function _ensure_trace()
   if _ec_trace ~= nil then
      return
   end
   local ec = radiant.entities.get_root_entity():get_component('entity_container')
   -- G-390: the chain is built on a LOCALLY OWNED handle; any chain
   -- fault tears the partial handle down before the error propagates,
   -- so a native trace can never leak unowned into the rollback.
   local h = ec:trace_children('aoc v208 central stockpile dispatch',
                               _radiant.dm.TraceCategories.SYNC_TRACE)
   local ok, err = pcall(function()
      h:on_added(function(id, entity) _on_added(id, entity) end)
      h:on_removed(function(id) _on_removed(id) end)
   end)
   if not ok then
      pcall(function() h:destroy() end)
      error(err, 0)
   end
   _ec_trace = h
end

-- G-410: LIFETIME-OWNED central handle (Codex's offered alternative to
-- commit/rollback). Once created, the central trace lives for the VM
-- session -- there is NO destroy path, so no destroy fault can ever
-- leave a dead-but-non-nil handle for _ensure_trace to trust. With an
-- empty membership every event is a no-op (_n == 0), a bounded idle
-- cost far below stock's S live traces.
local function _drop_trace_if_empty()
   -- Intentionally empty: the handle is session-owned.
end

function V208._join(comp)
   -- G-374 reentry guard: a second _install_traces on the same member
   -- must be a no-op, never a duplicate membership row.
   if _index[comp] then
      return
   end
   _n = _n + 1
   _order[_n] = comp
   _index[comp] = _n
   _c.members = _c.members + 1
   _c.joined = _c.joined + 1
   -- Seed the reverse index from restored/current contents (covers
   -- the delayed restore-rebuild path). Seed errors PROPAGATE (G-374):
   -- the caller's atomic handover rolls the join back and keeps the
   -- member on its stock trace when seeding fails.
   for id in pairs(comp._sv._item_locations or {}) do
      _note_owner(id, comp, true)
      _c.seeded_ids = _c.seeded_ids + 1
   end
end

function V208._leave(comp)
   local i = _index[comp]
   if i then
      _order[i] = false
      _index[comp] = nil
      _c.members = _c.members - 1
      _c.left = _c.left + 1
      for id, set in pairs(_owners) do
         set[comp] = nil
         if next(set) == nil then
            _owners[id] = nil
         end
      end
      -- G-409: bound _n again as soon as no dispatch is live.
      _dirty = true
      if _depth == 0 then
         _compact()
      end
      _drop_trace_if_empty()
   end
end

-- Cell isolation (hard-won lesson: driving fake events through the
-- GLOBAL dispatch paths reached the 8 live members and produced 8
-- cell-induced errors). The test dispatchers therefore operate on
-- their OWN member list, never the live one.
-- Same collect-then-rethrow error policy as the live _on_added/_on_removed
-- bodies (G-374), so the cell proves the semantics the hub runs with.
function V208._dispatch_add_to(members, id, entity)
   local first_err = nil
   for _, m in ipairs(members) do
      local ok, e = pcall(function()
         if m:bounds_contain(entity) then
            m:_add_item(entity)
         end
      end)
      -- G-390 mirror of the live body: the owner index is synced from
      -- the REAL _item_locations after every attempt, including a
      -- throw AFTER stock's membership write.
      pcall(function()
         _note_owner(id, m, m._sv._item_locations[id] ~= nil)
      end)
      if not ok and first_err == nil then first_err = e end
   end
   if first_err ~= nil then
      error(first_err, 0)
   end
end
function V208._dispatch_remove_to(members, id)
   local set = _owners[id]
   local first_err = nil
   for _, m in ipairs(members) do
      if set and set[m] then
         local ok, e = pcall(function() m:_remove_item(id) end)
         if ok then
            set[m] = nil   -- G-381: mirror the live per-member policy
         elseif first_err == nil then
            first_err = e
         end
      end
   end
   if set and next(set) == nil then
      _owners[id] = nil
   end
   if first_err ~= nil then
      error(first_err, 0)
   end
end

-- G-423 p7 fixture helper: are the given item ids absent from the
-- owner index? (Read-only; used by the real 2P teardown arm.)
function V208._owners_empty_for(ids)
   for _, id in ipairs(ids) do
      if _owners[id] ~= nil and next(_owners[id]) ~= nil then
         return false
      end
   end
   return true
end

local function _install()
   local SP = radiant.mods.require('stonehearth.components.stockpile.stockpile_component')
   assert(type(SP) == 'table', 'StockpileComponent saknas')
   assert(rawget(SP, '_sperf_v208') == nil, 'already installed')
   assert(type(SP._install_traces) == 'function', '_install_traces saknas')
   -- G-390: only KNOWN owners of _install_traces are accepted -- the
   -- stock body or AOC's attested wrappers (v410_wins z32-family,
   -- v072 shadow). An arbitrary aoc/patches or 3P owner refuses.
   local d = debug.getinfo(SP._install_traces, 'S')
   assert(d.short_src:find('stockpile_component', 1, true)
      or d.short_src:find('v410_wins', 1, true)
      or d.short_src:find('v072_dispatch_shadow', 1, true),
      '_install_traces okand agare: ' .. tostring(d.short_src))
   -- The live add/remove bodies must be the composed z32-owned pair
   -- (v072 attested :269-285/:305-320 stock pins under them).
   assert(type(SP._add_item) == 'function' and type(SP._remove_item) == 'function',
      'add/remove saknas')
   assert(type(SP.bounds_contain) == 'function', 'bounds_contain saknas')
   -- G-390 atomic preflight: the destroy slot is fully resolved and
   -- shape-checked BEFORE the sentinel or any mutation, so a missing
   -- slot can never leave a half-wrapped class.
   local dname = type(rawget(SP, '__user_destroy')) == 'function' and '__user_destroy' or 'destroy'
   local old_destroy = SP[dname]
   assert(type(old_destroy) == 'function', 'destroy-slot saknas (' .. dname .. ')')
   local dd = debug.getinfo(old_destroy, 'S')
   assert(dd and type(dd.short_src) == 'string'
      and (dd.short_src:find('stockpile_component', 1, true)
           or dd.short_src:find('unclasslib', 1, true)
           or dd.short_src:find('v460_wins', 1, true)),
      'destroy-slot wrapped by unknown code: ' .. tostring(dd and dd.short_src))

   -- C-369 direct form REPLACES the trace body wholesale, so it must
   -- own the EXACT stock body -- a composed AOC/3P wrapper on top may
   -- not be silently erased. Anything else refuses loudly (stock
   -- semantics keep running untouched).
   assert(d.short_src:find('stockpile_component', 1, true)
      and d.linedefined == 146 and d.lastlinedefined == 167,
      'direktformen kraver exakt stockkropp 146-167; toppagare: '
         .. tostring(d.short_src) .. ':' .. tostring(d.linedefined))

   -- COMMIT: assignments only from here on.
   SP._sperf_v208 = true

   -- C-369 DIRECT-HUB FORM: no stock->central handover at all. The
   -- stock _install_traces body (:146-167) is source-pinned above and
   -- REPLICATED verbatim, except :153-159: instead of creating a
   -- native per-member SYNC trace that would immediately be destroyed,
   -- the member gets a Lua PROXY handle in self._ec_trace from the
   -- start. The proxy owns central registration; destroy() leaves
   -- idempotently, so every stock code path that tears _ec_trace works
   -- unchanged. Player-id trace, pre-destroy listener and filter
   -- listener are installed in the exact stock order AFTER the trace
   -- slot, as in stock. Join (incl. the exactly-once child replay in
   -- stock's observed order) failing -> fail-open: the REAL stock
   -- trace is created verbatim and the member stays fully stock.
   local stock_traces = SP._install_traces
   local TraceCategories = _radiant.dm.TraceCategories
   SP._install_traces = function(self)
      local ec = radiant.entities.get_root_entity():get_component('entity_container')

      local joined = pcall(function()
         _ensure_trace()
         V208._join(self)
      end)
      if joined then
         local left = false
         self._ec_trace = {
            _sperf_v208_proxy = true,
            destroy = function()
               if left then return end   -- idempotent
               left = true
               local ok = pcall(function() V208._leave(self) end)
               if not ok then _c.err = _c.err + 1 end
            end,
         }
         _c.proxy_members = (_c.proxy_members or 0) + 1
      else
         -- Fail-open: exact stock trace, member never enters the hub.
         _c.err = _c.err + 1
         pcall(function() V208._leave(self) end)
         log:always('V208ERR direktjoin misslyckades: medlem far exakt stocktrace')
         self._ec_trace = ec:trace_children('tracking stockpile', TraceCategories.SYNC_TRACE)
                              :on_added(function(id, entity)
                                 self:_add_item(entity)
                              end)
                              :on_removed(function(id, entity)
                                 self:_remove_item(id)
                              end)
      end

      self._player_id_trace = self._entity:trace_player_id('stockpile tracking player_id')
                                          :on_changed(function()
                                                self:_assign_to_player()
                                             end)
      self._destroy_listener = radiant.events.listen(radiant, 'radiant:entity:pre_destroy', self, self._on_item_destroyed)
      self._filter_listener = radiant.events.listen(self._entity, 'stonehearth:storage:filter_changed', self, self._on_filter_changed)
   end
   V208._stock_install_traces = stock_traces

   SP[dname] = function(self, ...)
      -- C-315 binding order: deregister BEFORE the stock destroy body
      -- (whose unprotected remove_stockpile call may throw).
      local ok = pcall(function()
         V208._leave(self)
      end)
      if not ok then _c.err = _c.err + 1 end
      return old_destroy(self, ...)
   end
end

local function _run_cell()
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   check(_c.members >= 0, 'sanity')

   -- Synthetic members through the SAME join/dispatch paths.
   local logcalls = {}
   local function mk(name, contains)
      return {
         name = name,
         _sv = { _item_locations = {} },
         bounds_contain = function(self, e) return contains end,
         _add_item = function(self, e)
            logcalls[#logcalls + 1] = self.name .. '+'
            self._sv._item_locations[e.id] = true
         end,
         _remove_item = function(self, id)
            logcalls[#logcalls + 1] = self.name .. '-'
            self._sv._item_locations[id] = nil
         end,
      }
   end
   local A, B, C2 = mk('A', true), mk('B', false), mk('C', true)
   local cellMembers = { A, B, C2 }

   local e1 = { id = 900001 }
   V208._dispatch_add_to(cellMembers, 900001, e1)
   check(table.concat(logcalls, '') == 'A+C+',
      'arm1: boundsgate + ordning (A,C traffas, B skippas): ' .. table.concat(logcalls, ''))

   -- Arm 2: reverse-index remove routes only to owners.
   logcalls = {}
   V208._dispatch_remove_to(cellMembers, 900001)
   check(table.concat(logcalls, '') == 'A-C-',
      'arm2: remove endast till agare i ordning: ' .. table.concat(logcalls, ''))
   check(_owners[900001] == nil, 'arm2c: reverseindex rensat')

   -- Arm 3: late join seeds the reverse index.
   local D = mk('D', true)
   D._sv._item_locations[900002] = true
   V208._join(D)
   check(_owners[900002] and _owners[900002][D] == true, 'arm3: late-join seedade indexet')

   -- Arm 4: leave clears membership and ownership.
   V208._leave(D)
   check(_owners[900002] == nil, 'arm4: leave rensade agarskapet')

   -- Arm 5 (G-374): reentry -- joining the same member twice must not
   -- create a duplicate membership row. Entirely synchronous, so no
   -- live trace event can reach the fake member while it is joined.
   V208._join(A)
   local before = _c.members
   V208._join(A)
   check(_c.members == before, 'arm5: dubbeljoin gav duplicerad medlem')

   -- Arm 6 (G-374): a throwing member must not starve later members,
   -- and the first error must propagate out of the dispatch.
   local T = mk('T', true)
   T._add_item = function() error('cellkast') end
   local okd, errd = pcall(function()
      V208._dispatch_add_to({ T, C2 }, 900003, { id = 900003 })
   end)
   check(not okd and tostring(errd):find('cellkast', 1, true) ~= nil,
      'arm6a: stockfelet propagerade inte')
   check(C2._sv._item_locations[900003] == true,
      'arm6b: senare medlem fick inte eventet efter kast')
   _owners[900003] = nil

   -- Arm 7 (G-385): remove-throw -> the owner entry survives so a
   -- retry is possible, and the retry then clears it.
   local R = mk('R', true)
   V208._dispatch_add_to({ R }, 900010, { id = 900010 })
   check(_owners[900010] ~= nil and _owners[900010][R] == true,
      'arm7a: agare satt fore kastet')
   local origRm = R._remove_item
   R._remove_item = function() error('removekast') end
   local okr, errr = pcall(function()
      V208._dispatch_remove_to({ R }, 900010)
   end)
   check(not okr and tostring(errr):find('removekast', 1, true) ~= nil,
      'arm7b: remove-kastet propagerade')
   check(_owners[900010] ~= nil and _owners[900010][R] == true,
      'arm7c: agaren KVAR efter kast (retry mojlig)')
   R._remove_item = origRm
   V208._dispatch_remove_to({ R }, 900010)
   check(_owners[900010] == nil, 'arm7d: retryn lyckades och rensade agaren')

   -- Arm 8 (G-385): S=0/1/8 with EXACT per-stage callback and mark
   -- counts -- one _add_item and one mark per member, never more.
   local s8 = { calls = 0, marks = 0 }
   local function mk2(name)
      return {
         name = name,
         _sv = { _item_locations = {} },
         __saved_variables = { mark_changed = function()
            s8.marks = s8.marks + 1
         end },
         bounds_contain = function() return true end,
         _add_item = function(self, e)
            s8.calls = s8.calls + 1
            self._sv._item_locations[e.id] = true
            self.__saved_variables.mark_changed()
         end,
         _remove_item = function(self, id)
            s8.calls = s8.calls + 1
            self._sv._item_locations[id] = nil
            self.__saved_variables.mark_changed()
         end,
      }
   end
   V208._dispatch_add_to({}, 900020, { id = 900020 })
   check(s8.calls == 0 and s8.marks == 0, 'arm8a: S=0 ger exakt 0 calls/marks')
   local S1 = mk2('S1')
   V208._dispatch_add_to({ S1 }, 900021, { id = 900021 })
   check(s8.calls == 1 and s8.marks == 1, 'arm8b: S=1 ger exakt 1 call/1 mark')
   local S8m = {}
   for i = 1, 8 do S8m[i] = mk2('S8_' .. i) end
   s8.calls = 0; s8.marks = 0
   V208._dispatch_add_to(S8m, 900022, { id = 900022 })
   check(s8.calls == 8 and s8.marks == 8, 'arm8c: S=8 add ger exakt 8 calls/8 marks')
   local dup8 = true
   for i = 1, 8 do
      if S8m[i]._sv._item_locations[900022] ~= true then dup8 = false end
   end
   check(dup8, 'arm8d: varje S=8-medlem fick exakt sitt item')
   s8.calls = 0; s8.marks = 0
   V208._dispatch_remove_to(S8m, 900022)
   check(s8.calls == 8 and s8.marks == 8, 'arm8e: S=8 remove ger exakt 8 calls/8 marks')
   check(_owners[900022] == nil, 'arm8f: S=8-agarskapet helt rensat')
   V208._dispatch_remove_to({ S1 }, 900021)
   _owners[900020] = nil

   -- Arm 9 (G-390 red control): _add_item writes REAL membership
   -- (stock :276-278) and THEN throws. The post-attempt owner sync
   -- must still index the member, and a later remove must route to it.
   local M9 = mk('M9', true)
   M9._add_item = function(self, e)
      self._sv._item_locations[e.id] = true   -- stock membership write
      error('kast efter mutation')
   end
   local ok9, err9 = pcall(function()
      V208._dispatch_add_to({ M9 }, 900030, { id = 900030 })
   end)
   check(not ok9 and tostring(err9):find('kast efter mutation', 1, true) ~= nil,
      'arm9a: felet omkastades exakt')
   check(_owners[900030] ~= nil and _owners[900030][M9] == true,
      'arm9b: agaren indexerad TROTS kast efter mutation')
   V208._dispatch_remove_to({ M9 }, 900030)
   check(_owners[900030] == nil and M9._sv._item_locations[900030] == nil,
      'arm9c: remove routade till den verkliga agaren och rensade')

   -- Arm 10 (G-409): churn never grows the dispatch loop -- _n
   -- returns to its pre-churn bound after every join/leave wave
   -- (deferred compaction with tombstone mid-loop safety).
   local n0 = _n
   for w = 1, 5 do
      local tmp = {}
      for kk = 1, 4 do
         tmp[kk] = mk('CH' .. w .. '_' .. kk, false)
         V208._join(tmp[kk])
      end
      for kk = 1, 4 do
         V208._leave(tmp[kk])
      end
   end
   check(_n == n0, 'arm10: 20 join/leave-churn -> _n bundet (' .. _n .. ' vs ' .. n0 .. ')')

   V208._leave(A); V208._leave(B); V208._leave(C2)

   -- Arm 11 (G-410 reentrancy): a member that, DURING the real
   -- _on_added dispatch, leaves itself and a sibling and joins a
   -- newcomer. Exact contract: the running loop's bound was captured
   -- at entry (the newcomer is NOT visited this event), the departed
   -- sibling's tombstone is skipped (no dup, no skip of live members),
   -- and the ledger compacts to exactly the live set afterwards.
   -- Gated on an empty live membership: the exported dispatch must
   -- never reach a real component from the cell.
   if _c.members == 0 then
      local feeds = {}
      local function mk11(name)
         local m
         m = {
            name = name,
            _sv = { _item_locations = {} },
            bounds_contain = function() return true end,
            _add_item = function(self, e)
               feeds[#feeds + 1] = name
               self._sv._item_locations[e.id] = true
            end,
            _remove_item = function(self, id)
               self._sv._item_locations[id] = nil
            end,
         }
         return m
      end
      local A11, B11, C11, D11 = mk11('A'), mk11('B'), mk11('C'), mk11('D')
      B11._add_item = function(self, e)
         feeds[#feeds + 1] = 'B'
         self._sv._item_locations[e.id] = true
         -- Reentrant mutations mid-dispatch:
         V208._leave(B11)
         V208._leave(C11)
         V208._join(D11)
      end
      V208._join(A11); V208._join(B11); V208._join(C11)
      local ok11 = pcall(function()
         V208._on_added(910001, { id = 910001 })
      end)
      local order_str = table.concat(feeds, ',')
      check(ok11 and order_str == 'A,B',
         'arm11a: exakt ordning A,B -- C (tombstonad) skippad, D (ny) ej besokt (' .. order_str .. ')')
      check(_n == 2 and _index[A11] == 1 and _index[D11] == 2
         and _order[1] == A11 and _order[2] == D11,
         'arm11b: ledgern kompakt till exakt levande mangd (A,D; _n=' .. _n .. ')')
      check(_owners[910001] ~= nil and _owners[910001][A11] == true
         and _owners[910001][B11] == nil,
         'arm11c: agarsynk foljer verkliga _item_locations (B lamnade -> rensad)')
      V208._leave(A11); V208._leave(D11)
      _owners[910001] = nil
   else
      log:always('V208CELL arm11 SKIPPED (levande medlemmar -- reentransarmen kraver cellisolerad boot)')
   end

   -- Arm 12 (C-369 fault): _remove_item clears REAL membership and
   -- THEN throws. The error rethrows exactly and the post-attempt
   -- owner sync still clears the index (mirror of arm 9).
   local M12 = mk('M12', true)
   V208._dispatch_add_to({ M12 }, 900040, { id = 900040 })
   M12._remove_item = function(self, id)
      self._sv._item_locations[id] = nil   -- stock membership clear
      error('remove-kast efter mutation')
   end
   local ok12, err12 = pcall(function()
      V208._dispatch_remove_to({ M12 }, 900040)
   end)
   check(not ok12 and tostring(err12):find('remove-kast efter mutation', 1, true) ~= nil,
      'arm12a: remove-felet omkastades exakt')
   -- G-381 contract (boot lesson): a THROWING member KEEPS its owner
   -- entry so retry/cleanup semantics match stock; a later successful
   -- remove clears it.
   check(_owners[900040] ~= nil and _owners[900040][M12] == true,
      'arm12b: agarposten KVAR vid kast (G-381-retrysemantik)')
   M12._remove_item = function(self, rid)
      self._sv._item_locations[rid] = nil
   end
   V208._dispatch_remove_to({ M12 }, 900040)
   check(_owners[900040] == nil,
      'arm12c: lyckad retry-remove rensar agarindexet')
   V208._leave(M12)

   -- Arm 13 (C-369 destroy path): leave is idempotent -- a proxy
   -- destroy followed by the destroy-wrap's own leave must be a no-op
   -- the second time, with the ledger untouched.
   local M13 = mk('M13', false)
   V208._join(M13)
   local n13 = _n
   V208._leave(M13)
   local ok13 = pcall(function() V208._leave(M13) end)
   check(ok13 and _n <= n13, 'arm13: dubbel leave ar idempotent och tyst')

   -- Arm 14 (C-369 S=0): dispatch over an empty member set does
   -- nothing -- no calls, no owner entries, no error.
   local ok14 = pcall(function()
      V208._dispatch_add_to({}, 900050, { id = 900050 })
      V208._dispatch_remove_to({}, 900050)
   end)
   check(ok14 and _owners[900050] == nil, 'arm14: S=0 ar exakt no-op')

   log:always('V208CELL %s arms=14%s',
      #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V208.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   -- DEFAULT ON per G-433 (product GO for R-208/R-072): the full
   -- chain is closed -- 14-arm cell (G-381 semantics), real 2-player
   -- fixture 5/5, exact Ottoman state parity, save->load round trip,
   -- separate F5 negative, and the frozen identity- and clock-
   -- calibrated netto pair (add path measurably cheaper, remove
   -- direction supported by all six legs). Instrument gates
   -- (v208_digest/v208_nettoprobe) stay default OFF.
   local want = radiant.util.get_config('v208_fix', true) == true
   local want_cell = radiant.util.get_config('v208_cell', false) == true
   if not want and not want_cell then
      -- The public smoke must SHOW an explicit-disable skip, never
      -- return silently.
      log:always('PATCH v208_fix SKIPPED (explicitly disabled via config)')
      return
   end
   if want then
      -- G-381 pre-armed handover probe: the invocation counter wraps
      -- the CLASS _add_item/_remove_item BEFORE any other wrapping, so
      -- the first member's stock-trace replay AND the central trace's
      -- own construction replay are both visible. A second _add_item
      -- for the same (member, item) without an intervening remove is a
      -- duplicate REGARDLESS of which trace drove it.
      if radiant.util.get_config('v208_handover', false) == true then
         local okA = pcall(function()
            _h = { seen = setmetatable({}, { __mode = 'k' }),
                   inv = setmetatable({}, { __mode = 'k' }),
                   inv_dups = 0, adds = 0, dup_adds = 0,
                   late_created = false }
            local SP = radiant.mods.require('stonehearth.components.stockpile.stockpile_component')
            local old_add = SP._add_item
            SP._add_item = function(self, entity, ...)
               local r = old_add(self, entity, ...)
               pcall(function()
                  local id = entity:get_id()
                  local per = _h.inv[self]
                  if per == nil then
                     per = {}
                     _h.inv[self] = per
                  end
                  if per[id] then
                     _h.inv_dups = _h.inv_dups + 1
                     if _h.inv_dups <= 5 then
                        log:always('V208HANDOVER INV-DUP member=%s id=%s',
                           tostring(self), tostring(id))
                     end
                  else
                     per[id] = true
                  end
               end)
               return r
            end
            local old_rm = SP._remove_item
            SP._remove_item = function(self, id, ...)
               local r = old_rm(self, id, ...)
               pcall(function()
                  if _h.inv[self] then
                     _h.inv[self][id] = nil
                  end
               end)
               return r
            end
            log:always('V208HANDOVER PRE-ARMED (klassniva _add/_remove-rakning fore all wrapping)')
         end)
         if not okA then
            _h = nil
            log:always('V208HANDOVER ARM-FEL (pre) -- proben avstangd')
         end
      end

      local ok, err = pcall(_install)
      log:always('PATCH v208_fix %s%s',
         ok and 'INSTALLED (central stockpile-dispatch: 1 SYNC-trace, boundsgate, id-reverseindex)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))

      -- G-377 handover verdict (gate v208_handover): judge the REAL
      -- initial-replay/handover semantics -- exactly one add per
      -- (member, contained item), full state parity against a direct
      -- bounds scan, and a genuine late join with the central trace
      -- already live. PASS requires dup_adds=0 and a clean second
      -- parity scan (the first may catch in-flight churn).
      if _h ~= nil then
         log:always('V208HANDOVER gate=true fix_ok=%s', tostring(ok))
      end
      if ok and _h ~= nil then
       local okH, errH = pcall(function()
         -- _h was PRE-ARMED before _install (G-381); this block only
         -- registers the world-phase timers.
         local Point3 = _radiant.csg.Point3
         local Point2 = _radiant.csg.Point2

         local function parity_scan()
            local members, missing, extra = 0, 0, 0
            local okp = pcall(function()
               local ec = radiant.entities.get_root_entity()
                  :get_component('entity_container')
               for i = 1, _n do
                  local m = _order[i]
                  if m and _index[m] then
                     members = members + 1
                     local expected = {}
                     for id, child in ec:each_child() do
                        -- Same gates the stock body applies before
                        -- tracking (stockpile_component.lua:270):
                        -- bounds AND catalog item-ness. Citizens,
                        -- plants and effects standing inside a zone
                        -- are never tracked by stock either (mega14h:
                        -- the bounds-only expectation miscounted 103
                        -- such entities as missing).
                        local okc, res = pcall(function()
                           return m:bounds_contain(child)
                              and stonehearth.catalog:is_item(child:get_uri())
                        end)
                        if okc and res then
                           expected[id] = true
                        end
                     end
                     local tracked = m._sv._item_locations or {}
                     for id in pairs(expected) do
                        if tracked[id] == nil then missing = missing + 1 end
                     end
                     for id in pairs(tracked) do
                        if expected[id] == nil then
                           extra = extra + 1
                           -- Diagnose a sample: is the entity gone, carried,
                           -- or somewhere stock would also still track it?
                           if extra <= 5 then
                              local uri, valid, parent = '?', false, '?'
                              pcall(function()
                                 local e = radiant.entities.get_entity(id)
                                 if e and e:is_valid() then
                                    valid = true
                                    uri = tostring(e:get_uri())
                                    local mob = e:get_component('mob')
                                    local p = mob and mob:get_parent()
                                    parent = p and tostring(p) or 'nil'
                                 end
                              end)
                              log:always('V208HANDOVER EXTRA-ID id=%s valid=%s uri=%s parent=%s',
                                 tostring(id), tostring(valid), uri, parent)
                           end
                        end
                     end
                  end
               end
            end)
            return okp, members, missing, extra
         end

         radiant.set_realtime_timer('sperf v208 handover late-join', 60000, function()
            local okl, errl = pcall(function()
               local g = radiant.terrain.get_point_on_terrain(Point3(28, 0, 28))
               local inv = stonehearth.inventory:get_inventory('player_1')
               inv:create_stockpile(g, Point2(2, 2))
               _h.late_created = true
            end)
            log:always('V208HANDOVER late-join %s%s',
               okl and 'CREATED (2x2 stockpile, central trace redan live)' or 'SKIPPED',
               okl and '' or (' err=' .. tostring(errl)))
         end)

         radiant.set_realtime_timer('sperf v208 handover parity1', 90000, function()
            local okp, members, missing, extra = parity_scan()
            log:always('V208HANDOVER PARITY1 ok=%s members=%d missing=%d extra=%d inv_dups=%d dup_adds=%d adds=%d',
               tostring(okp), members, missing, extra, _h.inv_dups, _h.dup_adds, _h.adds)
         end)
         -- Final parity converges to quiescence: a live restock wave
         -- (the late-join stockpile triggers one) legitimately has
         -- items mid-carry at any single instant, so one snapshot can
         -- show transient extra/missing without any leak (observed
         -- extra=24 at 94 s with clean counters). A LEAK is an
         -- extra/missing that persists across repeated scans; churn
         -- converges to 0/0. inv_dups/dup_adds stay binding (G-381).
         local attempts = 0
         local function final_scan()
            attempts = attempts + 1
            local okp, members, missing, extra = parity_scan()
            local clean = okp and missing == 0 and extra == 0
            log:always('V208HANDOVER SCAN%d ok=%s members=%d missing=%d extra=%d',
               attempts, tostring(okp), members, missing, extra)
            if not clean and attempts < 6 then
               radiant.set_realtime_timer('sperf v208 handover rescan', 3000, final_scan)
               return
            end
            local pass = clean and _h.inv_dups == 0 and _h.dup_adds == 0
               and _h.late_created
            log:always('V208HANDOVER %s members=%d missing=%d extra=%d inv_dups=%d dup_adds=%d adds=%d late_join=%s scans=%d',
               pass and 'PASS' or 'FAIL',
               members, missing, extra, _h.inv_dups, _h.dup_adds, _h.adds,
               tostring(_h.late_created), attempts)
         end
         radiant.set_realtime_timer('sperf v208 handover parity2', 94000, final_scan)
         log:always('V208HANDOVER ARMED (timers 60/90/94 s registrerade)')
       end)
       if not okH then
          log:always('V208HANDOVER ARM-FEL err=%s', tostring(errH))
       end
      end
   end
   if want_cell then
      radiant.set_realtime_timer('sperf v208 cell', 60000, function()
         local ok, err = pcall(_run_cell)
         if not ok then
            log:always('V208CELL FAIL err=%s', tostring(err))
         end
      end)
   end

   -- G-377 quiet release: in normal play no interval is created at
   -- all -- a timer that wakes every five seconds forever is not quiet
   -- even when it prints nothing. Telemetry sessions get the minute
   -- SUMMARY; benchmark sessions still need the FINAL counter line.
   local telem = radiant.util.get_config('v208_telemetry', false) == true
   local bench = radiant.util.get_config('benchmark', false) == true
   if not telem and not bench then
      return
   end
   local ticks = 0
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('sperf v208 dispatch', 5000, function()
      if done then return end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if finished or (telem and ticks % 12 == 0) then
         log:always('V208DISPATCH %s members=%d add_ev=%d rm_ev=%d add_calls=%d gate_skips=%d rm_calls=%d rm_skips=%d seeded=%d err=%d',
            finished and 'FINAL' or 'SUMMARY',
            _c.members, _c.add_events, _c.remove_events,
            _c.add_calls, _c.add_gate_skips,
            _c.remove_calls, _c.remove_skips, _c.seeded_ids, _c.err)
      end
      if finished then
         done = true
         if interval then interval:destroy(); interval = nil end
      end
   end)
end

return V208
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 4424c1c6
