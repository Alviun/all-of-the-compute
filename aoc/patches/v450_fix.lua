--[[
   V450FIX (product gate v450_fix, DEFAULT ON per G-654 DEFAULT-GO
   2026-08-31; explicit --mods.aoc.v450_fix=false is the kill switch.
   v450_census and the cell/fixture gates stay default OFF) -- the
   empty-queue poll in the four permanent place/build actions (V-450).

   Mechanism (AI_IDLE expedition, binding form): when the request table
   is exhausted, _try_next_entry arms a 2000 ms realtime restart timer
   -- ~25 fires/s across a 23-citizen town even when the table is
   EMPTY, although every action already owns the exact
   place/build_item_types_changed listener and first-party request
   methods mutate the table BEFORE firing that event. The poll is only
   needed for NON-empty tables (later crafted/reachable/lease changes
   fire no event).

   Seam (no body replica): post-call wrapper on each class's
   _try_next_entry. Stock runs untouched; afterwards, if stock armed
   the restart timer with the cursor at nil AND the same first-party
   request table is exactly empty, the timer is disarmed -- the owned
   changed-event wakes the action through the stock cursor-nil path
   (_on_items_changed). Non-empty tables keep the stock poll
   unchanged. v450_census counts without disarming (baseline mode).
]]

local TXN = require 'lib.txn_install'

local V450 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v450'))
local _installed = false

local _c = { armed_empty = 0, armed_nonempty = 0, suppressed = 0, err = 0 }
-- Per-action-class attribution so matrix legs can prove every one of
-- the four bodies is actually exercised (tag variants included).
local _by = {}

-- Frozen shapes: ACE action module path + _try_next_entry line span.
local TARGETS = {
   { mod = 'stonehearth.ai.actions.place_item_type_on_structure_2',
     src = 'place_item_type_on_structure_2', from = 118, to = 182,
     tasks = function(town, self) return town:get_requested_placement_tasks() end },
   { mod = 'stonehearth_ace.ai.actions.place_item_type_tag_on_structure',
     src = 'place_item_type_tag_on_structure', from = 120, to = 188,
     tasks = function(town, self) return town:get_requested_placement_tasks(self._required_placement_tag) end },
   { mod = 'stonehearth_ace.ai.actions.build_item_type_on_structure',
     src = 'build_item_type_on_structure', from = 117, to = 181, from2 = 117, to2 = 179,   -- 2: ACE 0.9.6.23b (V-1526 taken in)
     tasks = function(town, self) return town:get_requested_build_placement_tasks() end },
   { mod = 'stonehearth_ace.ai.actions.build_item_type_tag_on_structure',
     src = 'build_item_type_tag_on_structure', from = 120, to = 186,
     tasks = function(town, self) return town:get_requested_build_placement_tasks(self._required_placement_tag) end },
}

local function _stock_shape(fn, tgt)
   local ok, d = pcall(debug.getinfo, fn, 'S')
   return ok and d and type(d.source) == 'string'
      and d.source:find(tgt.src, 1, true) ~= nil
      and ((d.linedefined == tgt.from and d.lastlinedefined == tgt.to)
      or (tgt.from2 ~= nil and d.linedefined == tgt.from2 and d.lastlinedefined == tgt.to2))
end

-- G-652 p2: accept EXACTLY the stock/ACE body, or EXACTLY the named
-- v336_fix composition -- bound through its sentinel, whose saved
-- stock body must itself match the frozen shape and whose live method
-- must be v336's own wrapper. Anything else is foreign: fail open.
local function _shape_ok(A, fn, tgt)
   if _stock_shape(fn, tgt) then
      return true
   end
   local saved = rawget(A, '_sperf_v336_old_try')
   if type(saved) == 'function' and _stock_shape(saved, tgt) then
      local ok, d = pcall(debug.getinfo, fn, 'S')
      if ok and d and type(d.source) == 'string'
         and d.source:find('v336_fix', 1, true) then
         return true
      end
   end
   return false
end

-- Test-only negative fixture (gate v450_foreign_fixture, default OFF):
-- plants an anonymous foreign wrapper on the FIRST target before the
-- preflight so the guard must refuse the whole install (fail-open leg
-- of the matrix). Never enabled together with a product run.
local function _plant_foreign()
   local tgt = TARGETS[1]
   local factory = radiant.mods.require(tgt.mod)
   local A = factory._base_action or factory
   local old = A._try_next_entry
   A._try_next_entry = function(...) return old(...) end
   log:always('V450FOREIGN planted on %s', tgt.src)
end

local function _body(t)
   local fix_on = radiant.util.get_config('v450_fix', true) == true
   local wraps = {}
   -- Preflight EVERY class before the first mutation.
   for _, tgt in ipairs(TARGETS) do
      local factory = radiant.mods.require(tgt.mod)
      assert(type(factory) == 'table', tgt.src .. ' saknas')
      -- Compound-action modules export the class via _base_action
      -- (the v0650/v190 pattern); plain class modules export directly.
      local A = factory._base_action or factory
      assert(type(A) == 'table', tgt.src .. ' basklass saknas')
      local old = A._try_next_entry
      assert(type(old) == 'function', tgt.src .. ':_try_next_entry saknas')
      assert(rawget(A, '_sperf_v450') == nil, tgt.src .. ' already wrapped')
      if not _shape_ok(A, old, tgt) then
         local okD, d = pcall(debug.getinfo, old, 'S')
         error(tgt.src .. ' matchar inte fryst shape (fail-open): '
            .. tostring(okD and d and d.source) .. '@'
            .. tostring(okD and d and d.linedefined) .. '-'
            .. tostring(okD and d and d.lastlinedefined))
      end
      wraps[#wraps + 1] = { A = A, old = old, tgt = tgt }
   end
   for _, w in ipairs(wraps) do
      local old = w.old
      local tgt = w.tgt
      local by = { e = 0, n = 0, s = 0 }
      _by[tgt.src] = by
      t:mut(w.A, '_sperf_v450', true)
      t:mut(w.A, '_try_next_entry', function(self, ai, entity)
         old(self, ai, entity)
         -- Only the exhausted branch arms the timer with a nil cursor.
         -- G-652 p2: suppression additionally requires the action's
         -- own changed-event listener to be live -- without it the
         -- event cannot wake us, so keep the stock poll.
         if self._restart_timer ~= nil and self._item_type_cursor == nil
            and self._items_changed_listener ~= nil then
            local okE, empty = pcall(function()
               local pid = radiant.entities.get_work_player_id(self._entity)
               local town = stonehearth.town:get_town(pid)
               return next(tgt.tasks(town, self)) == nil
            end)
            if not okE then
               _c.err = _c.err + 1
            elseif empty then
               _c.armed_empty = _c.armed_empty + 1
               by.e = by.e + 1
               if fix_on then
                  self._restart_timer:destroy()
                  self._restart_timer = nil
                  _c.suppressed = _c.suppressed + 1
                  by.s = by.s + 1
               end
            else
               _c.armed_nonempty = _c.armed_nonempty + 1
               by.n = by.n + 1
            end
         end
      end)
   end
end

local function _row(tag)
   log:always('V450 %s armed_empty=%d armed_nonempty=%d suppressed=%d err=%d',
      tag, _c.armed_empty, _c.armed_nonempty, _c.suppressed, _c.err)
   for src, by in pairs(_by) do
      if by.e > 0 or by.n > 0 then
         log:always('V450BY %s src=%s empty=%d nonempty=%d suppressed=%d',
            tag, src, by.e, by.n, by.s)
      end
   end
end

-- Event-wake cell (gate v450_cell, default OFF; requires v450_fix):
-- after at least one empty poll has been suppressed (actions asleep
-- with NO timer), a genuine first-party placement request must wake
-- them through the owned changed-event alone. PASS when post-request
-- activity (armed_nonempty or a new suppression cycle) appears.
local function _cell()
   local PLAYER = 'player_1'
   -- Resolve the real iconic form from entity_forms data; a guessed
   -- ':iconic' suffix missed the catalog (R142: nil catalog data threw
   -- inside ACE's _request_placement_task).
   local fdata = radiant.entities.get_component_data(
      'stonehearth:furniture:not_much_of_a_bed', 'stonehearth:entity_forms')
   local URI = (fdata and fdata.iconic_form)
      or 'stonehearth:furniture:not_much_of_a_bed'
   local phase = 'quiet'
   local base_activity = 0
   local checks = 0
   local iv
   iv = stonehearth.calendar:set_interval('v450cell poll', '15m', function()
      checks = checks + 1
      local done = false
      if phase == 'quiet' then
         if _c.suppressed > 0 then
            base_activity = _c.armed_empty + _c.armed_nonempty
            local okR, errR = pcall(function()
               stonehearth.town:get_town(PLAYER):request_placement_task(URI, nil)
            end)
            log:always('V450CELL request_sent %s suppressed=%d baseline_activity=%d',
               okR and 'PASS' or ('FAIL err=' .. tostring(errR)), _c.suppressed, base_activity)
            if okR then phase = 'wake' else done = true end
         elseif checks >= 30 then
            log:always('V450CELL FAIL ingen suppression inom fonstret')
            done = true
         end
      elseif phase == 'wake' then
         local activity = _c.armed_empty + _c.armed_nonempty
         if activity > base_activity then
            log:always('V450CELL event_wake PASS activity=%d (baseline=%d) nonempty=%d checks=%d',
               activity, base_activity, _c.armed_nonempty, checks)
            pcall(function()
               stonehearth.town:get_town(PLAYER):unrequest_placement_task(URI, nil)
            end)
            log:always('V450CELL FINAL pass=2 fail=0')
            done = true
         elseif checks >= 60 then
            log:always('V450CELL event_wake FAIL ingen aktivitet efter request')
            log:always('V450CELL FINAL pass=1 fail=1')
            done = true
         end
      end
      if done then iv:destroy() end
   end)
   log:always('V450CELL ARMED (vantar pa forsta suppression)')
end

function V450.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local census = radiant.util.get_config('v450_census', false) == true
   -- G-654 DEFAULT-GO: product default true; explicit false kills.
   local fix = radiant.util.get_config('v450_fix', true) == true
   if not census and not fix then
      return
   end
   if radiant.util.get_config('v450_foreign_fixture', false) == true then
      pcall(_plant_foreign)
   end
   local ok, err = TXN.run('v450_fix', _body)
   log:always('PATCH v450_fix %s',
      ok and ('INSTALLED (mode=' .. (fix and 'fix' or 'census') .. '; tompoll-vakt pa fyra place/build-actions; TXN)')
         or ('SKIPPED err=' .. tostring(err)))
   if not ok then
      return
   end
   V450.active = fix   -- read by V-698: its rest relies on the disarmed empty poll
   _row('SUMMARY')
   if radiant.util.get_config('benchmark', false) == true then
      radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
         pcall(function() _row('FINAL') end)
      end)
   end
   -- Save-cell support (gate v450_heartbeat): a 60 s counter row so a
   -- mid-session save's log position proves suppression happened
   -- BEFORE the save moment. Loaded-world sessions only (a timer armed
   -- before the world boundary would be discarded).
   if radiant.util.get_config('v450_heartbeat', false) == true then
      pcall(function()
         radiant.set_realtime_interval('v450 heartbeat', 60000, function()
            pcall(function() _row('HEARTBEAT') end)
         end)
      end)
   end
   if fix and radiant.util.get_config('v450_cell', false) == true then
      radiant.events.listen_once(radiant, 'aoc:benchmark:world_ready', function()
         local okC, errC = pcall(_cell)
         if not okC then
            log:always('V450CELL FAIL korfel=' .. tostring(errC))
         end
      end)
   end
end

return V450
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c9937392
