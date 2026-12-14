--[[
   V-546 (gate v546_fix, default ON since 2026-09-23 after the serialisable persistence fixture, G-961 normal default
   path; kill switch mods.aoc.v546_fix=false): stock DispatchQuest (game_master/controllers/encounters/
   dispatch_quest_encounter.lua 06E2012D...) has no once-only or terminal gate. A second delivered _on_try_dispatch
   (:72-96) runs _dispatch_citizens (:148-165) again: Town suspends the new group, the list and the return timer are
   overwritten (:163-164) and the first group loses its return owner; _complete (:169-174) always returns and triggers
   the out edge, so a timer callback after an abandon edge (:124-131) or a trigger_now_cmd (:228-231) transitions the
   graph twice; Town's own _dispatched_citizens flag is transient and written after the suspension, so a fault in the
   middle of the loop leaves partially dispatched citizens that nothing owns.

   Fix (wrappers on the live class, MPGate.latched() first -> shipped): one persistent journal per encounter,
   `_sv._aoc_v546 = { v, state, serial, timer_serial, attempted, confirmed, returns, edge }`, mark_changed before and
   after every mutation.
     * Adoption (G-957): a controller without a journal -- dispatched by the shipped body or saved before this fix --
       is classified from its own saved state BEFORE anything can treat it as open: resolved_out_edge -> terminal with
       the edge already fired; a published list, the legacy singular dispatched_citizen (restore :24-26) or a return
       timer -> dispatched, its listed citizens confirmed. Only an empty list with no timer and no edge (initialize
       :12-20 / start) stays open.
     * _dispatch_citizens: refused unless the journal is 'open' (a second delivery keeps the first group's owner;
       nothing is mutated). Otherwise: 'reserved' -> the return timer is created and owned FIRST, bound to the shipped
       '_complete' name plus this dispatch's serial -> each citizen is journaled as attempted before its Town mutation
       and confirmed after it, and the published list grows per confirmed citizen -> the ctx registration ->
       'dispatched'. A fault inside leaves 'uncertain' with attempted/confirmed intact and the owned timer watching the
       confirmed citizens; the error propagates unchanged and no later delivery can dispatch again. No rollback, no
       recovery promise beyond that.
     * _return_citizens (:176-205, also reached from destroy :117): each citizen's return is journaled
       attempted -> returned (after town:return_citizen) -> done (after poof/buff/thought/XP). A citizen whose entry is
       done or returned is never returned or rewarded again; one that was only attempted is of unknown outcome: it is
       not retried blindly and stays in the owned list (G-959). The timer is cleaned up as shipped.
     * _complete (:169-174): a timer carrying another serial is stale and ignored (a serial-less call is a legacy
       timer or trigger_now_cmd). The terminal state is latched before the return; one completion runs at a time per
       controller and a completion reached from inside the return is refused (G-959); after the return the edge is
       re-read (an abandon may have reserved it meanwhile). The out edge is reserved AFTER the return and BEFORE
       trigger_next_encounter, and only when no listed return is of unknown outcome: an unknown return is not a
       completed one, so the edge waits and a retry sees the same owned entry. A reserved or fired edge is never
       triggered again (a re-entry only returns still-listed citizens).
     * _on_abandon with an abandon_out_edge reserves the same edge before the shipped body; without an edge the
       shipped body runs unchanged (the quest stays open, the timer still returns the group).
   Everything else (requirements, bulletin, poof, restore, destroy) is the shipped body. Pins: every stock body by
   span AND body hash (string.dump minus chunkname), ACE's start/_check_requirements by file; a drifted body keeps
   stock with one SKIPPED row. Residual: a shipped return that faulted before this fix left no journal, so an adopted
   group can still be returned once more by a retry.

   Receipt: one bounded `V546 DELIVERED #1` the first time a natural second delivery was refused while the first
   group was still dispatched; cell provenance goes to cell_refused through V546._cell_active.

   Addendum 2026-12-11 (Hunter, on at 117 of 353 installs): Hunter mixes its own restore, _on_try_dispatch and
   _return_citizens into the class: the game's bodies plus the citizen's pets, suspended with the citizen
   (town:_suspend_animals after _dispatch_citizens) and continued on its return (town:_continue_animals). The three are
   listed bodies (lib/reseat.lua RS.BODIES, Hunter 2025-06-18) and accepted in place of the game's:
     * restore runs as Hunter wrote it;
     * _return_citizens over Hunter's copy is the journaled replica with Hunter's pet step at its place (after the
       return and the poof, before the rewards, inside the 'returned' -> 'done' part);
     * _on_try_dispatch over Hunter's copy is guarded: once the journal is past 'open' the call is refused before
       Hunter's body, which would otherwise suspend the pets of a group the once-only gate keeps at home.
   Both wrappers are put on again when Hunter mixes its copies in after this install (RS.over). Any other body is
   refused as before; mods.aoc.reseat_fix=false refuses the copies too.
]]

local MPGate = require 'lib.mp_gate'
local RS = require 'lib.reseat'

local V546 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v546'))
local _installed = false
local _c = { dispatches = 0, refused_second = 0, cell_refused = 0, uncertain = 0, completes = 0, completes_retried = 0,
   terminal_reentry = 0, late_returns = 0, abandons_latched = 0, abandons_refused = 0, delegated_mp = 0, delivered = 0,
   adopted = 0, returned = 0, return_done_skipped = 0, return_uncertain_kept = 0, stale_timer = 0, nested_refused = 0,
   completion_held = 0, try_refused = 0 }
V546.counters = _c
V546._cell_active = false

local FILE = 'dispatch_quest_encounter.lua'
local ACE_FILE = 'ace_dispatch_quest_encounter.lua'
-- stock dispatch_quest_encounter.lua 06E2012D57020CB33A98EDA7EC538A18F8FD4A542FA534A8C8E36B4D8EF7A693
local PINS = {
   restore = { 22, 43, '6ab0f72a:1227' },
   _on_try_dispatch = { 72, 96, 'c6a8d733:1138' },
   destroy = { 115, 118, 'd4232281:150' },
   _on_abandon = { 124, 131, '28aacc17:504' },
   _dispatch_citizens = { 148, 165, '142a8308:1032' },
   _complete = { 169, 174, 'fa8c5203:453' },
   _return_citizens = { 176, 205, 'eb6ece81:1293' },
   _destroy_bulletin = { 207, 214, '68458723:353' },
   trigger_now_cmd = { 228, 231, '735dda99:191' },
}
local ACE_PINS = { start = { 4, 29 }, _check_requirements = { 32, 51 } }

function V546.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil, 'no dump' end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil, 'dump failed' end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil, 'unexpected size_t ' .. tostring(sizet) end
   local len = 0
   for i = sizet, 1, -1 do len = len * 256 + d:byte(12 + i) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil, 'empty body' end
   local h = 5381
   for i = 1, #body do
      h = (h * 33 + body:byte(i)) % 4294967296
   end
   return string.format('%08x:%d', h, #body)
end

local function _basename(short_src)
   local s = tostring(short_src):gsub('\\', '/')
   return (s:match('([^/]+)%.lua$') or s) .. '.lua'
end

local function _pin(fn, name)
   local p = PINS[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(_basename(d.short_src) == FILE and d.linedefined == p[1] and d.lastlinedefined == p[2],
      name .. ' drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = V546.body_hash(fn)
   assert(h == p[3], name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. p[3])
   return fn
end

-- The game's pinned body, or Hunter's listed copy of the same method (restore, _on_try_dispatch, _return_citizens):
-- answers the function and whether it is Hunter's.
local function _pin_or_hunter(fn, name)
   local copy = RS.known_copy(fn)
   if copy and copy.mod == 'hunter' and copy.src:find('hunter_dispatch_quest_encounter', 1, true) then
      return fn, true
   end
   return _pin(fn, name), false
end

local function _pin_ace(fn, name)
   local p = ACE_PINS[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(_basename(d.short_src) == ACE_FILE and d.linedefined == p[1] and d.lastlinedefined == p[2],
      name .. ' is not ACE 0.9.6.22: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
end

local function _commit(self)
   self.__saved_variables:mark_changed()
end

local function _cid(citizen)
   if citizen ~= nil and citizen:is_valid() then
      return citizen:get_id()
   end
   return nil
end

-- A controller without a journal is classified from its own saved state before it can ever read as open.
local function _adopt(self)
   local sv = self._sv
   local j = { v = 2, state = 'open', serial = 0, attempted = {}, confirmed = {}, returns = {} }
   local out = {}
   for _, citizen in pairs(type(sv.dispatched_citizens) == 'table' and sv.dispatched_citizens or {}) do
      out[#out + 1] = citizen
   end
   if #out == 0 and sv.dispatched_citizen then
      out[1] = sv.dispatched_citizen
   end
   if sv.resolved_out_edge ~= nil then
      j.state = 'terminal'
      j.edge = 'fired'
   elseif #out > 0 or sv._return_timer ~= nil then
      j.state = 'dispatched'
   end
   if j.state ~= 'open' then
      j.legacy = true
      for _, citizen in ipairs(out) do
         local id = _cid(citizen)
         if id then
            j.attempted[#j.attempted + 1] = id
            j.confirmed[#j.confirmed + 1] = id
         end
      end
      _c.adopted = _c.adopted + 1
      log:always('v546: adopted a journal-less controller as %s (%d listed citizens, edge %s)', j.state, #out, tostring(j.edge))
   end
   return j
end

local function _journal(self)
   local j = self._sv._aoc_v546
   if type(j) ~= 'table' then
      j = _adopt(self)
      self._sv._aoc_v546 = j
      _commit(self)
   elseif j.v == nil then
      -- a first-version journal: its terminal latch meant the edge had been triggered
      j.v = 2
      j.returns = j.returns or {}
      if j.state == 'terminal' and j.edge == nil then
         j.edge = 'fired'
      end
      _commit(self)
   end
   return j
end

local function _count(list)
   local n = 0
   for _ in pairs(list or {}) do n = n + 1 end
   return n
end

-- Replica of _dispatch_citizens (:148-165) with the journal: the timer first, attempted/confirmed per citizen, the
-- list published as it grows, the ctx registration last. Exposed for the offline test.
function V546._dispatch(self, citizens)
   local j = _journal(self)
   j.state = 'reserved'
   j.serial = (j.serial or 0) + 1
   j.attempted = {}
   j.confirmed = {}
   _commit(self)
   local ok, err = pcall(function()
      -- :164, owned before any Town mutation and bound to this dispatch's serial; the shipped method name keeps old
      -- saves' serial-less timers valid
      self._sv._return_timer = stonehearth.calendar:set_persistent_timer('DispatchQuest return', self._sv._info.return_delay, radiant.bind(self, '_complete', j.serial))
      j.timer_serial = j.serial
      local list = {}
      self._sv.dispatched_citizens = list
      _commit(self)
      -- :150-153, each citizen journaled around its Town mutation
      for _, citizen in pairs(citizens) do
         j.attempted[#j.attempted + 1] = citizen:get_id()
         _commit(self)
         self:_play_poof_for(citizen)
         stonehearth.town:get_town(citizen):dispatch_citizen(citizen)
         list[#list + 1] = citizen
         j.confirmed[#j.confirmed + 1] = citizen:get_id()
         _commit(self)
      end
      -- :156-160
      local reg_var = self._sv._info.ctx_registration_variable
      if reg_var then
         self._sv.ctx[reg_var] = radiant.shallow_copy(citizens)
      end
      j.state = 'dispatched'
      _commit(self)
   end)
   if not ok then
      j.state = 'uncertain'
      _c.uncertain = _c.uncertain + 1
      _commit(self)
      log:error('v546: dispatch fault after %d/%d citizens (journal uncertain, timer owned): %s', #j.confirmed, #j.attempted, tostring(err))
      error(err, 0)
   end
   _c.dispatches = _c.dispatches + 1
end

-- Replica of _return_citizens (:176-205) with a per-citizen return journal; `pets` adds the step of Hunter's copy
-- (hunter_dispatch_quest_encounter.lua:72-110): the citizen's pets continued after its return and poof. Exposed for
-- the offline test.
function V546._return(self, pets)
   local j = _journal(self)
   if type(j.returns) ~= 'table' then
      j.returns = {}
   end
   local ret = j.returns
   local info = self._sv._info
   local town = stonehearth.town:get_town(self._sv.ctx.player_id)
   local kept = {}
   for _, citizen in pairs(self._sv.dispatched_citizens) do
      local id = citizen:get_id()
      local st = ret[id]
      if st == nil then
         ret[id] = 'attempted'
         _commit(self)
         town:return_citizen(citizen)
         ret[id] = 'returned'
         _commit(self)
         self:_play_poof_for(citizen)
         if pets then
            -- Hunter's step, as it wrote it (its `pets ~= {}` test is always true)
            local list = {}
            if citizen:get_component('stonehearth:pet_owner') then
               list = citizen:get_component('stonehearth:pet_owner'):get_pets()
            end
            town:_continue_animals(list)
         end
         if info.buff_on_return then
            radiant.entities.add_buff(citizen, info.buff_on_return)
         end
         if info.thought_on_return then
            radiant.entities.add_thought(citizen, info.thought_on_return)
         end
         if info.xp_gained then
            local job = citizen:get_component('stonehearth:job')
            if job then
               job:add_exp(info.xp_gained, false)
            end
         end
         ret[id] = 'done'
         _commit(self)
         _c.returned = _c.returned + 1
      elseif st == 'done' then
         _c.return_done_skipped = _c.return_done_skipped + 1
      elseif st == 'returned' then
         -- home (town:return_citizen confirmed); only its rewards are unknown and are not granted again
         _c.return_done_skipped = _c.return_done_skipped + 1
      else
         -- started and never confirmed: the outcome is unknown, so it is not run again and stays owned (listed)
         _c.return_uncertain_kept = _c.return_uncertain_kept + 1
         kept[#kept + 1] = citizen
         log:always('v546: citizen %s return left uncertain (%s); kept owned, not retried', tostring(id), tostring(st))
      end
   end
   -- :199-204, keeping the citizens whose return is unknown in the owned list (G-959)
   self._sv.dispatched_citizens = kept
   if self._sv._return_timer then
      self._sv._return_timer:destroy()
      self._sv._return_timer = nil
   end
   _commit(self)
end

-- the once-only refusal of a second dispatch, counted and logged (also the receipt) in one place
local function _refuse(self, j)
   local live = _count(self._sv.dispatched_citizens)
   if V546._cell_active then
      _c.cell_refused = _c.cell_refused + 1
   else
      _c.refused_second = _c.refused_second + 1
      if _c.delivered == 0 and j.state == 'dispatched' and live > 0 then
         _c.delivered = 1
         log:always('V546 DELIVERED #1 second dispatch refused while the first group (%d citizens) is still out: their return owner is kept (the shipped body would have suspended the new group and overwritten the list and the return timer)', live)
      end
   end
   log:always('v546: dispatch refused (journal %s, serial %d, %d citizens still out)', tostring(j.state), tonumber(j.serial) or 0, live)
end

-- _return_citizens: the journaled replica over the game's body or Hunter's copy (pets: Hunter's step)
function V546._make_return(old_return, pets)
   return function(self)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old_return(self)
      end
      return V546._return(self, pets)
   end
end

-- _on_try_dispatch over Hunter's copy: refused before Hunter's body once the journal is past 'open' (Hunter suspends
-- the request's pets after _dispatch_citizens, also when the once-only gate keeps that group at home)
function V546._make_try(old_try)
   return function(self, ...)
      if not MPGate.latched() then
         local j = _journal(self)
         if j.state ~= 'open' then
            _c.try_refused = _c.try_refused + 1
            _refuse(self, j)
            return
         end
      end
      return old_try(self, ...)
   end
end

-- RS.over's wrapping function for one field: Hunter's listed copy only (any other function raises, and lib/reseat.lua
-- leaves the slot as it is)
local function _hunter_only(make, field)
   return function(fn)
      local _, hunter = _pin_or_hunter(fn, field)
      assert(hunter, field .. ' is not Hunter\'s listed copy')
      return make(fn, true)
   end
end

function V546._wrap(C, log_fn)
   assert(type(C) == 'table', 'DispatchQuest missing')
   assert(rawget(C, '_aoc_v546') == nil, 'already patched')
   local old_dispatch = _pin(C._dispatch_citizens, '_dispatch_citizens')
   local old_complete = _pin(C._complete, '_complete')
   local old_abandon = _pin(C._on_abandon, '_on_abandon')
   -- the game's bodies, or Hunter's copies of these three
   local old_return, hunter_return = _pin_or_hunter(C._return_citizens, '_return_citizens')
   local old_try, hunter_try = _pin_or_hunter(C._on_try_dispatch, '_on_try_dispatch')
   local _, hunter_restore = _pin_or_hunter(C.restore, 'restore')
   V546.hunter = { returns = hunter_return, try = hunter_try, restore = hunter_restore }
   -- DispatchQuest is a `class()`: unclasslib renames the user destroy to __user_destroy and the visible
   -- `destroy` key is its wrapper (unclasslib.lua:285-295). Pin the user body (batch206 v206a 2026-09-18).
   _pin(C.__user_destroy or C.destroy, 'destroy')
   _pin(C._destroy_bulletin, '_destroy_bulletin')
   _pin(C.trigger_now_cmd, 'trigger_now_cmd')
   _pin_ace(C.start, 'start')
   _pin_ace(C._check_requirements, '_check_requirements')
   assert(type(C._play_poof_for) == 'function', '_play_poof_for missing')
   C._aoc_v546 = true
   C._dispatch_citizens = function(self, citizens)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old_dispatch(self, citizens)
      end
      local j = _journal(self)
      if j.state ~= 'open' then
         -- the once-only gate: the first group keeps its owner, nothing is suspended, nothing overwritten
         _refuse(self, j)
         return
      end
      return V546._dispatch(self, citizens)
   end
   C._return_citizens = V546._make_return(old_return, hunter_return)
   if hunter_try then C._on_try_dispatch = V546._make_try(old_try) end
   -- Hunter mixing its copies in after this install: the same wrappers over them, once each
   RS.over('v546_fix', C, '_return_citizens', _hunter_only(V546._make_return, '_return_citizens'), C._return_citizens, log_fn)
   RS.over('v546_fix', C, '_on_try_dispatch', _hunter_only(V546._make_try, '_on_try_dispatch'), C._on_try_dispatch, log_fn)
   -- Replica of _complete (:169-174) with the timer generation, the terminal latch and the edge reservation.
   C._complete = function(self, serial)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old_complete(self)
      end
      local j = _journal(self)
      if serial ~= nil and serial ~= j.timer_serial then
         _c.stale_timer = _c.stale_timer + 1
         log:always('v546: stale return timer ignored (serial %s, journal timer %s)', tostring(serial), tostring(j.timer_serial))
         return
      end
      if j.edge ~= nil then
         -- the graph transition is already reserved or fired: return still-listed citizens, never re-trigger
         _c.terminal_reentry = _c.terminal_reentry + 1
         if next(self._sv.dispatched_citizens or {}) then
            _c.late_returns = _c.late_returns + 1
            self:_return_citizens()
            _commit(self)
         end
         return
      end
      -- G-959: one completion at a time per controller; a completion reached from inside the return (a nested
      -- _complete) is refused instead of triggering the edge from within the outer one.
      if rawget(self, '_aoc_v546_completing') then
         _c.nested_refused = _c.nested_refused + 1
         log:always('v546: nested completion refused (a completion is already running on this controller)')
         return
      end
      if j.state == 'terminal' then
         _c.completes_retried = _c.completes_retried + 1
      else
         j.state = 'terminal'
         _commit(self)
         _c.completes = _c.completes + 1
      end
      rawset(self, '_aoc_v546_completing', true)
      local ok, err = pcall(self._return_citizens, self)
      rawset(self, '_aoc_v546_completing', nil)
      if not ok then error(err, 0) end
      if j.edge ~= nil then
         -- reserved while the return ran (an abandon edge): never a second transition
         _c.terminal_reentry = _c.terminal_reentry + 1
         return
      end
      -- an unknown return is not a completed return: the edge waits while any listed citizen is only attempted
      local waiting = 0
      for _, citizen in pairs(self._sv.dispatched_citizens or {}) do
         local st = j.returns and j.returns[citizen:get_id()]
         if st ~= 'done' and st ~= 'returned' then waiting = waiting + 1 end
      end
      if waiting > 0 then
         _c.completion_held = _c.completion_held + 1
         log:always('v546: completion held, %d return(s) of unknown outcome still owned; no edge', waiting)
         return
      end
      j.edge = 'reserved'
      _commit(self)
      self._sv.resolved_out_edge = self._sv.ctx.encounter:get_info().out_edge
      self._sv.ctx.arc:trigger_next_encounter(self._sv.ctx)
      j.edge = 'fired'
      self.__saved_variables:mark_changed()
   end
   C._on_abandon = function(self, session, request)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old_abandon(self, session, request)
      end
      local info = self._sv._info
      if info and info.abandon_out_edge then
         local j = _journal(self)
         if j.edge ~= nil then
            _c.abandons_refused = _c.abandons_refused + 1
            self:_destroy_bulletin()
            return
         end
         j.state = 'terminal'
         j.edge = 'reserved'
         _commit(self)
         _c.abandons_latched = _c.abandons_latched + 1
         old_abandon(self, session, request)
         j.edge = 'fired'
         _commit(self)
         return
      end
      return old_abandon(self, session, request)
   end
   -- published so V-547 (installed after this) can accept exactly this wrapper as its inner body
   V546.abandon_wrapper = C._on_abandon
end

local function _install()
   local C = radiant.mods.require('stonehearth.services.server.game_master.controllers.encounters.dispatch_quest_encounter')
   V546._wrap(C, function(msg) log:always('%s', msg) end)
end

function V546.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v546_fix', true) == false then
      log:always('PATCH v546_fix SKIPPED (kill switch v546_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   local h = V546.hunter or {}
   log:always('PATCH v546_fix %s', ok and ('INSTALLED (DispatchQuest once-only journal: timer owned before any Town mutation, attempted/confirmed per citizen, terminal latch before return; MP delegates to stock'
      .. ((h.returns or h.try or h.restore) and '; restore, _on_try_dispatch and _return_citizens are the listed copies of hunter' or '') .. ')') or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v546', _c) end)
   end
end

return V546
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 192b85c2
