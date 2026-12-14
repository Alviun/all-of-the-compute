--[[
   V-278 census (gate v278_census, default OFF). Vanilla appeal builds
   the surrounding-items map keyed by entity ID
   (appeal_component.lua:480-512, result[id] = item) but the
   preference/thought loop iterates it with ipairs (:465), which yields
   nothing for real (large) entity IDs. The contracted next verdict is
   a low/high/sparse-ID comparison; the strongest automatic evidence
   is live: count pairs-size vs ipairs-size of the ACTUAL map at every
   _check_and_reveal_preferences call. pairs>0 with ipairs==0 is the
   deterministic dead-loop proof. Read-only; the fix itself is a
   gameplay product decision and is NOT built here.
]]

local V278 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v278'))
local _installed = false
local _c = { calls = 0, pairs_items = 0, ipairs_items = 0,
             dead_calls = 0, live_calls = 0,
             fix_reveals = 0, fix_thoughts = 0, err = 0 }
V278.counters = _c

-- Fix-path reporting threshold; 0 keeps the fix silent.
local _fix_report_at = 0
local _fix_next = 0
local _fix_rows = 0

local function _install()
   local AC = radiant.mods.require('stonehearth.components.appeal.appeal_component')
   assert(type(AC) == 'table', 'AppealComponent saknas')
   assert(rawget(AC, '_sperf_v278') == nil, 'already installed')
   local old = AC._check_and_reveal_preferences
   assert(type(old) == 'function', '_check_and_reveal_preferences saknas')
   local d = debug.getinfo(old, 'S')
   assert(d.short_src:find('appeal_component', 1, true)
      and d.linedefined == 458 and d.lastlinedefined == 478,
      '_check_and_reveal_preferences driftad: ' .. tostring(d.short_src)
         .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   AC._sperf_v278 = true

   -- Report threshold. The row rides the wrapped call itself instead of
   -- a timer: an interval armed at install (before the world exists) is
   -- discarded at world creation, which is why this census had never
   -- produced a single row in any archived log.
   local report_at = tonumber(radiant.util.get_config('v278_report_at', 40)) or 40
   local next_report = report_at
   local rows = 0

   AC._check_and_reveal_preferences = function(self, items, ...)
      local okS = pcall(function()
         _c.calls = _c.calls + 1
         if type(items) == 'table' then
            local np = 0
            for _ in pairs(items) do np = np + 1 end
            -- G-533: count the ACTUAL ipairs traversal, not `#items`.
            -- The length operator is only a proxy for what ipairs would
            -- walk, and on a table with a border it can disagree. The
            -- claim being made here is about the stock loop, so the
            -- stock loop is what gets run.
            local ni = 0
            for _ in ipairs(items) do ni = ni + 1 end
            _c.pairs_items = _c.pairs_items + np
            _c.ipairs_items = _c.ipairs_items + ni
            if np > 0 and ni == 0 then
               _c.dead_calls = _c.dead_calls + 1
            elseif ni > 0 then
               _c.live_calls = _c.live_calls + 1
            end
         end
         -- Reports at the threshold and then at every further multiple
         -- of it, up to a cap. A single row cannot distinguish "the
         -- carrier stopped" from "the carrier never grew"; a short
         -- series can.
         if report_at > 0 and _c.calls >= next_report and rows < 8 then
            rows = rows + 1
            next_report = _c.calls + report_at
            log:always('V278CENSUS SUMMARY#%d calls=%d pairs_items=%d ipairs_items=%d dead_calls=%d live_calls=%d err=%d',
               rows, _c.calls, _c.pairs_items, _c.ipairs_items, _c.dead_calls,
               _c.live_calls, _c.err)
         end
      end)
      if not okS then _c.err = _c.err + 1 end
      return old(self, items, ...)
   end

   -- Baseline row at world-ready, emitted inline. Two rows per boot --
   -- a BASELINE and, once the carrier arrives, a SUMMARY -- means a
   -- silent census can never be mistaken for a zero-defect world: if
   -- only the baseline appears, the world produced no calls at all.
   local function baseline()
      log:always('V278CENSUS BASELINE calls=%d report_at=%d', _c.calls, report_at)
   end
   radiant.events.listen_once(radiant, 'radiant:new_game', baseline)
   radiant.events.listen_once(radiant, 'radiant:game_loaded', baseline)
   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('v278', _c)
   end)
end

-- V-278 FIX (gate v278_fix, default OFF until the Codex fixture matrix
-- is green -- Alviun product GO given 2026-08-23): line-locked replica
-- of _check_and_reveal_preferences (:458-478) whose ONLY change is the
-- iteration: entity-ID keys sorted ascending instead of the dead
-- ipairs. Sorted order makes the equal-rank thought winner
-- DETERMINISTIC (an improvement over raw pairs order for the digest
-- matrix); everything else -- preference lookup, reveal call, ranking
-- comparison and the thought-uri assignment -- is verbatim stock.
local function _install_fix()
   local AC = radiant.mods.require('stonehearth.components.appeal.appeal_component')
   assert(type(AC) == 'table', 'AppealComponent saknas')
   assert(rawget(AC, '_sperf_v278f') == nil, 'fix already installed')
   local old = AC._check_and_reveal_preferences
   assert(type(old) == 'function', '_check_and_reveal_preferences saknas')
   local d = debug.getinfo(old, 'S')
   assert(d.short_src:find('appeal_component', 1, true)
      and d.linedefined == 458 and d.lastlinedefined == 478,
      '_check_and_reveal_preferences driftad: ' .. tostring(d.short_src)
         .. ':' .. tostring(d.linedefined))
   assert(type(AC._reveal_item_preference) == 'function', '_reveal_item_preference saknas')
   AC._sperf_v278f = true
   AC._sperf_v278f_old = old

   -- The stock file's ranking tables are pure file-local literals
   -- (appeal_component.lua:14-28) and unreachable from outside, so
   -- they are replicated verbatim here; the :458-478 body lock above
   -- pins the version this replication belongs to.
   local PREFERENCES_DISLIKE = 'dislike'
   local DISPLAY_RANKING = { love = 2, like = 1, dislike = 0 }

   AC._check_and_reveal_preferences = function(self, items)
      _c.calls = _c.calls + 1
      -- G-420 gate: unknown key/data form goes to EXACT stock BEFORE
      -- any mutation. The validation pass touches nothing.
      if type(items) ~= 'table' then
         return old(self, items)
      end
      local ids = {}
      for id, item in pairs(items) do
         if type(id) ~= 'number'
            or type(item) ~= 'userdata' and type(item) ~= 'table'
            or type(item.get_uri) ~= 'function' then
            _c.form_stock = (_c.form_stock or 0) + 1
            return old(self, items)
         end
         ids[#ids + 1] = id
      end
      table.sort(ids)
      -- Approved sequential fix loop: errors PROPAGATE exactly like a
      -- working stock loop's would (G-420: no swallowing, no partial-
      -- commit fallback that would double-run state).
      if _fix_report_at > 0 and _c.calls >= _fix_next and _fix_rows < 8 then
         _fix_rows = _fix_rows + 1
         _fix_next = _c.calls + _fix_report_at
         log:always('V278FIX SUMMARY#' .. _fix_rows .. ' calls=%d reveals=%d thoughts=%d form_stock=%d err=%d',
            _c.calls, _c.fix_reveals, _c.fix_thoughts,
            (_c.form_stock or 0), _c.err)
      end
      local highest_preference_found = PREFERENCES_DISLIKE
      self._thought_provoking_item_uri = nil
      for _, id in ipairs(ids) do
         local item = items[id]
         local uri = item:get_uri()
         local preference = self._sv.item_preferences[uri]
         if preference then
            self:_reveal_item_preference(uri)
            _c.fix_reveals = _c.fix_reveals + 1
            if DISPLAY_RANKING[preference] > DISPLAY_RANKING[highest_preference_found] then
               highest_preference_found = preference
               self._thought_provoking_item_uri = uri
               _c.fix_thoughts = _c.fix_thoughts + 1
            end
         end
      end
   end
end

-- G-420 fix cell (gate v278_fixcell; requires v278_fix installed):
-- mechanical arms on the INSTALLED fix body via synthetic components.
-- The real-citizen save/load leg is a separate boot arm.
function V278._run_fixcell()
   local AC = radiant.mods.require('stonehearth.components.appeal.appeal_component')
   local log2 = log
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   if rawget(AC, '_sperf_v278f') == nil then
      log2:always('V278FIXCELL FAIL fails=[fixen inte installerad (v278_fix=true kravs)]')
      return
   end
   local function mk_item(uri, boom)
      return { get_uri = function()
         if boom then error('get_uri-kast', 0) end
         return uri
      end }
   end
   local function mk_self(prefs)
      local revealed = {}
      return setmetatable({
         _sv = { item_preferences = prefs or {}, item_discovered_flags = {} },
         _reveal_item_preference = function(self2, uri)
            revealed[#revealed + 1] = uri
         end,
      }, { __index = AC }), revealed
   end

   -- Arm 1: empty map -> no reveals, thought uri nil.
   local s1, r1 = mk_self({})
   s1:_check_and_reveal_preferences({})
   check(#r1 == 0 and s1._thought_provoking_item_uri == nil, 'arm1: tom map')

   -- Arm 2: sparse high IDs reveal in ASCENDING id order.
   local s2, r2 = mk_self({ ['u:a'] = 'like', ['u:b'] = 'love' })
   s2:_check_and_reveal_preferences({
      [59914938] = mk_item('u:b'),
      [7] = mk_item('u:a'),
      [123456] = mk_item('u:none'),
   })
   check(#r2 == 2 and r2[1] == 'u:a' and r2[2] == 'u:b',
      'arm2: stigande ID-ordning over gles map')
   check(s2._thought_provoking_item_uri == 'u:b', 'arm2b: love vinner over like')

   -- Arm 3: reversed insertion order changes nothing (sort owns order).
   local s3, r3 = mk_self({ ['u:a'] = 'like', ['u:b'] = 'love' })
   s3:_check_and_reveal_preferences({
      [7] = mk_item('u:a'),
      [59914938] = mk_item('u:b'),
   })
   check(r3[1] == 'u:a' and r3[2] == 'u:b', 'arm3: insertionsordning irrelevant')

   -- Arm 4: equal rank -> LOWEST id wins the thought.
   local s4, r4 = mk_self({ ['u:x'] = 'love', ['u:y'] = 'love' })
   s4:_check_and_reveal_preferences({
      [50] = mk_item('u:y'),
      [10] = mk_item('u:x'),
   })
   check(#r4 == 2 and s4._thought_provoking_item_uri == 'u:x',
      'arm4: lagsta ID vinner equal-rank')

   -- Arm 5: dislike reveals but never sets the thought; no-pref skips.
   local s5, r5 = mk_self({ ['u:d'] = 'dislike' })
   s5:_check_and_reveal_preferences({ [3] = mk_item('u:d'), [4] = mk_item('u:z') })
   check(#r5 == 1 and r5[1] == 'u:d' and s5._thought_provoking_item_uri == nil,
      'arm5: dislike avslojas utan thought; no-pref hoppas')

   -- Arm 6: duplicate URI reveals per item (stock per-item contract).
   local s6, r6 = mk_self({ ['u:a'] = 'like' })
   s6:_check_and_reveal_preferences({ [1] = mk_item('u:a'), [2] = mk_item('u:a') })
   check(#r6 == 2, 'arm6: dubblett-URI ger per-item-reveal')

   -- Arm 7: mixed/unknown key form -> EXACT stock before any mutation.
   -- Boot lesson: a DENSE low key ([1]) IS iterated by stock ipairs,
   -- so the stock-fallback proof must use a high key only.
   local s7, r7 = mk_self({ ['u:a'] = 'like' })
   s7:_check_and_reveal_preferences({ [50] = mk_item('u:a'), foo = mk_item('u:a') })
   check(#r7 == 0 and s7._thought_provoking_item_uri == nil,
      'arm7: okand nyckelform gar stock fore mutation')

   -- Arm 8: get_uri throw at first/mid/last PROPAGATES (no swallow),
   -- and earlier reveals in the same call stand (sequential contract).
   for _, pos in ipairs({ 1, 2, 3 }) do
      local s8, r8 = mk_self({ ['u:a'] = 'like', ['u:b'] = 'like', ['u:c'] = 'like' })
      local items = {
         [1] = mk_item('u:a', pos == 1),
         [2] = mk_item('u:b', pos == 2),
         [3] = mk_item('u:c', pos == 3),
      }
      local okT = pcall(function() s8:_check_and_reveal_preferences(items) end)
      check(okT == false, 'arm8: get_uri-kast pos ' .. pos .. ' propagerar')
      check(#r8 == pos - 1, 'arm8b: exakt ' .. (pos - 1) .. ' reveals fore kastet')
   end

   -- Arm 9: reveal throw propagates too.
   local s9 = setmetatable({
      _sv = { item_preferences = { ['u:a'] = 'like' }, item_discovered_flags = {} },
      _reveal_item_preference = function() error('reveal-kast', 0) end,
   }, { __index = AC })
   local okR = pcall(function()
      s9:_check_and_reveal_preferences({ [1] = mk_item('u:a') })
   end)
   check(okR == false, 'arm9: reveal-kast propagerar')

   log2:always('V278FIXCELL %s arms=12%s',
      #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V278.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local want_census = radiant.util.get_config('v278_census', false) == true
   -- Default ON since 2026-08-26: operator order after V278FIXCELL
   -- PASS arms=12 (G-518 frozen form verified by the G-420 cell). The
   -- real-citizen save/load leg remains a booked follow-up regression.
   local want_fix = radiant.util.get_config('v278_fix', true) == true
   if not want_census and not want_fix then
      log:always('PATCH v278_census SKIPPED (census gate off; fix explicitly disabled)')
      return
   end
   if want_fix then
      local ok, err = pcall(_install_fix)
      log:always('PATCH v278_fix %s%s',
         ok and 'INSTALLED (sorted id iteration replaces the dead ipairs loop)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
      if ok then
         -- G-420: quiet in normal play -- the reporter exists only
         -- under the telemetry/benchmark gate. It no longer uses an
         -- interval armed at install: that is discarded at world
         -- creation, which is why no archived log ever carried a
         -- V278FIX row. A baseline is emitted inline at world-ready and
         -- the summary rides the fix body's own call counter.
         if require('lib.telemetry_gate').enabled() then
            _fix_report_at = tonumber(radiant.util.get_config('v278_report_at', 40)) or 40
            _fix_next = _fix_report_at
            local function baseline()
               log:always('V278FIX BASELINE calls=%d report_at=%d', _c.calls, _fix_report_at)
            end
            radiant.events.listen_once(radiant, 'radiant:new_game', baseline)
            radiant.events.listen_once(radiant, 'radiant:game_loaded', baseline)
         end
      end
      if radiant.util.get_config('v278_fixcell', false) == true then
         radiant.set_realtime_timer('sperf v278 fixcell', 32000, function()
            local okc, errc = pcall(V278._run_fixcell)
            if not okc then
               log:always('V278FIXCELL FAIL err=%s', tostring(errc))
            end
         end)
      end
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v278_census %s%s',
      ok and 'INSTALLED (appeal ipairs dead-loop census)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
end

return V278
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1729c5d1
