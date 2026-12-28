
local V249 = {}

local _installed = false
local _c = { sorts = 0, sort_skips = 0, mp_stock = 0, v371_delivered = 0, overrides = 0 }
V249.counters = _c
V249._latched = function() return false end   -- rebound to MPGate.latched at install
V249._in_cell = false                          -- cell/live-leg calls never emit the receipt
V249._delivered = false
local _rlog = require('lib.quiet_log').wrap(radiant.log.create_logger('v371'))   -- receipt logger for the wrapped body

local function _get_class()
   local SS = radiant.mods.require('stonehearth.services.server.seasons.seasons_service')
   assert(type(SS) == 'table', 'SeasonsService saknas')
   return SS
end

-- ACE 0.9.6.23 ships the seasons service as its own file (the game's file and ACE's monkey patch are gone). Its
-- get_season_for_day is the body this module replaced before, with one branch in front: a season in force by an
-- event (set_season_override) answers for every day at mid-season.
V249.PIN = { 'SS', 'get_season_for_day', { 'stonehearth_ace/services/server/seasons/seasons_service.lua' }, 123, 169, '698e758c:1962' }

-- The weather queue (V-371): each morning ACE takes today's weather out and draws a new last one for two days ahead, but
-- its place is played three days ahead. Every season's first day then drew from the season before (a blizzard on the
-- first day of spring); ACE's own calendar, a day early, hid most of it. While the body runs, that one question is
-- answered for the day the new place is played. The queue, the draws and saved weather are ACE's.
V249.QUEUE_PIN = { 'WS', '_switch_weather', { 'stonehearth_ace/monkey_patches/ace_weather_service.lua' }, 28, 47, '88a17baa:1158' }
V249.QUEUE_ASKED = 2   -- the body's own NUM_DAYS_TO_PLAN_AHEAD - 1

function V249._install_queue(WS)
   local body = rawget(WS, '_switch_weather')
   local ok, why = require('patches.v098_lazy_matmap').matches(body, V249.QUEUE_PIN)
   assert(ok, '_switch_weather is not the body of ACE 0.9.6.23: ' .. tostring(why))
   V249._queue_body = body
   WS._switch_weather = function(self, ...)
      if V249._v371_on and not V249._latched() then
         local today = stonehearth.calendar:get_day_since_epoch()
         V249._queue = { asked = today + V249.QUEUE_ASKED, played = today + math.max(1, #self._sv.next_weather_types) }
      end
      body(self, ...)
      V249._queue = nil
   end
end

local function _install(SS)
   local okp, whyp = require('patches.v098_lazy_matmap').matches(rawget(SS, 'get_season_for_day'), V249.PIN)
   assert(okp, 'get_season_for_day is not the body of ACE 0.9.6.23: ' .. tostring(whyp))
   V249._stock_get = SS.get_season_for_day
   -- Server MP gate for the V-371 branch (G-817); the cell swaps this seam.
   local MPG = require 'lib.mp_gate'
   V249._latched = function() return MPG.latched() end

   local CALENDAR_CONSTANTS = radiant.resources.load_json('/stonehearth/data/calendar/calendar_constants.json')
   local DAYS_PER_YEAR = CALENDAR_CONSTANTS.days_per_month * CALENDAR_CONSTANTS.months_per_year
   assert(type(DAYS_PER_YEAR) == 'number' and DAYS_PER_YEAR > 0, 'DAYS_PER_YEAR okänd')

   SS.get_season_for_day = function(self, day_since_epoch)
      -- MP: the pinned stock body, before any memo, sort or mutation below
      -- (CLAUDE.md server rule; G-819 moved this from the V-371 branch).
      if V249._latched() then
         _c.mp_stock = (_c.mp_stock or 0) + 1
         return V249._stock_get(self, day_since_epoch)
      end
      if not self._seasons then
         return nil  -- Not loaded yet.
      else
         -- ACE's own first branch (seasons_service.lua:127-135): the event season in force, at mid-season, before the
         -- calendar is read. Neither the sort memo nor the V-371 arithmetic below applies to it.
         local override = self._sv.season_override
         if override then
            for _, season in ipairs(self._seasons) do
               if season.id == override.id then
                  _c.overrides = _c.overrides + 1
                  return season, 0.5
               end
            end
         end

         assert(next(self._seasons))
         local seasons = self._seasons
         local fp = self._sperf_v249_fp
         local valid = fp ~= nil and fp.arr == seasons and fp.n == #seasons
         if valid then
            for i = 1, fp.n do
               local s = seasons[i]
               if s ~= fp.objs[i] or s.start_day ~= fp.starts[i] or s.end_day ~= fp.ends[i] then
                  valid = false
                  break
               end
            end
         end
         if valid then
            _c.sort_skips = _c.sort_skips + 1
         else
            _c.sorts = _c.sorts + 1
            table.sort(seasons, function(a, b)
               return a.start_day < b.start_day
            end)

            for i, season in ipairs(seasons) do
               season.end_day = seasons[i == #seasons and 1 or (i + 1)].start_day
            end

            local n = #seasons
            local strict = true
            for i = 2, n do
               if not (seasons[i - 1].start_day < seasons[i].start_day) then
                  strict = false
                  break
               end
            end
            if strict then
               local objs, starts, ends = {}, {}, {}
               for i = 1, n do
                  objs[i] = seasons[i]
                  starts[i] = seasons[i].start_day
                  ends[i] = seasons[i].end_day
               end
               self._sperf_v249_fp = { arr = seasons, n = n, objs = objs,
                                       starts = starts, ends = ends }
            else
               self._sperf_v249_fp = nil
            end
         end

         -- V-371 (G-398, independent gate v371_fix): the stock body is
         -- off by one -- get_day_since_epoch and the live SeasonsService
         -- are ZERO-based but the query adds +1, so the next season's
         -- weather pool is chosen one day early; and the LAST season's
         -- end_day is the first season's start_day WITHOUT year wrap,
         -- so its duration goes negative and completion clamps to 0 all
         -- season (Highlands winter never reaches mid/late weights).
         -- The fix drops the +1 and wraps query/end_day with
         -- DAYS_PER_YEAR when they lie before the season start. RNG,
         -- chosen queue, WeightedSet, override and the V-249
         -- fingerprint above are untouched.
         -- G-817/G-819: the V-371 correction is a gameplay semantic (season/
         -- weather choice); an MP session already returned the stock body above.
         if V249._v371_on then
            local queue = V249._queue
            if queue and day_since_epoch == queue.asked then
               V249._queue = nil
               day_since_epoch = queue.played
            end
            local day_of_year = day_since_epoch % DAYS_PER_YEAR
            local current_season = nil
            for i = #seasons, 1, -1 do
               if day_of_year >= seasons[i].start_day then
                  current_season = seasons[i]
                  break
               end
            end
            if not current_season then
               -- Before the first season's start: the LAST season wraps
               -- across the year boundary and owns these days.
               current_season = seasons[#seasons]
            end
            local start_day = current_season.start_day
            local end_day = current_season.end_day
            local q = day_of_year
            if end_day <= start_day then
               end_day = end_day + DAYS_PER_YEAR
            end
            if q < start_day then
               q = q + DAYS_PER_YEAR
            end
            local duration = end_day - start_day
            if duration <= 0 then
               -- Degenerate table: fall through to the stock arithmetic
               -- below rather than divide badly.
            else
               local completion = math.max(0, math.min((q - start_day) / duration, 1))
               -- One bounded receipt per VM at the first REAL call whose season or
               -- completion differs from the stock arithmetic (cell/live-leg calls
               -- are excluded); the stock comparison stops after the receipt.
               if not V249._delivered and not V249._in_cell then
                  local okS, ss, sc = pcall(V249._stock_get, self, day_since_epoch)
                  if okS and (ss ~= current_season or math.abs((sc or -1) - completion) > 1e-9) then
                     V249._delivered = true
                     _c.v371_delivered = (_c.v371_delivered or 0) + 1
                     _rlog:always('V371 DELIVERED #1 season calendar corrected for day %d: v371=%s@%.3f stock=%s@%.3f',
                        day_since_epoch, tostring(current_season and current_season.id), completion,
                        tostring(ss and ss.id), tonumber(sc) or -1)
                  end
               end
               return current_season, completion
            end
         end

         local day_of_year = 1 + day_since_epoch % DAYS_PER_YEAR
         local season = nil
         local current_season = nil
         for i = #seasons, 1, -1 do
            season = seasons[i]
            if day_of_year >= season.start_day then
               current_season = season
               break
            end
         end

         if current_season then
            local duration = current_season.end_day - current_season.start_day
            local day_of_season = math.max(1, (day_of_year - season.start_day))
            local completion = math.max(0, math.min(day_of_season / duration, 1))
            if completion then
               return current_season, completion
            else
               return current_season
            end
         end
         assert(false, 'Could not find season for day ' .. tostring(day_of_year))
      end
   end
end

-- ==== Telemetry ==========================================================
local function _start_telemetry(log)
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('v249 telemetry', 60000, function()
      if done then
         return
      end
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      log:always('V249COUNTERS %s sorts=%d sort_skips=%d',
         finished and 'FINAL' or 'SUMMARY', _c.sorts, _c.sort_skips)
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)
end

-- ==== Cell ================================================================
local function _mk_seasons()
   return { { id = 'summer', start_day = 50 },
            { id = 'winter', start_day = 200 },
            { id = 'spring', start_day = 0 } }
end

local function _mk_svc(SS, seasons)
   return setmetatable({ _seasons = seasons, _sv = {} }, { __index = SS })
end

local function _result_digest(season, completion)
   if season == nil then
      return 'nil'
   end
   return string.format('%s@%d-%s c=%.6f', tostring(season.id),
      season.start_day, tostring(season.end_day), completion or -1)
end

local function _run_cell(k)
   local SS = _get_class()
   local stock = V249._stock_get
   if not stock then
      -- No stock body was captured, so V-249 never installed (kill
      -- switch or refused seam) and there is nothing to compare. The
      -- -1 sentinels stay; the reason is recorded so the row is not
      -- silently ambiguous.
      k.reason = 'v249 not installed'
      return
   end

   -- Two of the arms below compare the PATCHED body against pristine
   -- stock, and V-371 deliberately changes the calendar (zero-based
   -- query plus cyclic end/query wrap), so those arms are only
   -- meaningful with it off. This cell tests V-249's SORT mechanics;
   -- the calendar is covered by the V-371 cell's six arms, which
   -- already force the flag per arm. Same save/force/restore pattern.
   local was_v371 = V249._v371_on
   V249._v371_on = false
   k.reason = 'ok'
   local ok, err = pcall(function()

   local days = { 0, 10, 49, 50, 51, 199, 200, 363, 400, 999 }

   local fS = _mk_svc(SS, _mk_seasons())
   local fP = _mk_svc(SS, _mk_seasons())
   fS.get_season_for_day = stock
   local parity_ok = true
   for _, day in ipairs(days) do
      local sS, cS = fS:get_season_for_day(day)
      local sP, cP = fP:get_season_for_day(day)
      if _result_digest(sS, cS) ~= _result_digest(sP, cP) then
         parity_ok = false
      end
   end
   k.season_parity = parity_ok and 1 or 0

   local f2 = _mk_svc(SS, _mk_seasons())
   local sorts0, skips0 = _c.sorts, _c.sort_skips
   local d1 = _result_digest(f2:get_season_for_day(75))
   local d2 = _result_digest(f2:get_season_for_day(75))
   local d3 = _result_digest(f2:get_season_for_day(75))
   k.skip_path = (_c.sorts == sorts0 + 1 and _c.sort_skips == skips0 + 2
      and d1 == d2 and d2 == d3) and 1 or 0

   local f3 = _mk_svc(SS, _mk_seasons())
   f3:get_season_for_day(75)
   f3._seasons[1].start_day = 30   -- External mutation of the sorted array.
   local sorts3 = _c.sorts
   local got = _result_digest(f3:get_season_for_day(40))
   local oracle = _mk_svc(SS, { { id = 'summer', start_day = 50 },
                                { id = 'winter', start_day = 200 },
                                { id = 'spring', start_day = 30 } })
   oracle.get_season_for_day = stock
   local want = _result_digest(oracle:get_season_for_day(40))
   k.mutation_resort = (_c.sorts == sorts3 + 1 and got == want) and 1 or 0

   local f4 = _mk_svc(SS, { { id = 'a', start_day = 10 },
                            { id = 'b', start_day = 10 },
                            { id = 'c', start_day = 100 } })
   local sorts4 = _c.sorts
   f4:get_season_for_day(20)
   f4:get_season_for_day(20)
   k.tie_no_skip = (_c.sorts == sorts4 + 2 and f4._sperf_v249_fp == nil) and 1 or 0

   local f5 = _mk_svc(SS, nil)
   f5.get_season_for_day = nil   -- Exercise class-method dispatch.
   local f5b = _mk_svc(SS, nil)
   f5b.get_season_for_day = stock
   k.nil_seasons = (f5:get_season_for_day(1) == nil
      and f5b:get_season_for_day(1) == nil) and 1 or 0

   end)
   -- Restore on every path, throw or not, so the live calendar is never
   -- left on the cell's forced setting.
   V249._v371_on = was_v371
   if not ok then
      k.reason = 'threw'
      error(err, 0)
   end
end

-- V-371 cell: pure-data arms on the INSTALLED body with an independent
-- oracle, over synthetic Highlands-shaped seasons and every boundary
-- across three years. The kill-switch arm proves _v371_on=false is
-- byte-identical with the stock arithmetic.
function V249._run_v371_cell(SS, log)
   local CAL = radiant.resources.load_json('/stonehearth/data/calendar/calendar_constants.json')
   local DPY = CAL.days_per_month * CAL.months_per_year
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end

   -- Highlands-shaped set: four seasons, LAST one starts late in the
   -- year so its span wraps the boundary (the exact V-371 carrier).
   local q1 = math.floor(DPY / 4)
   local seasons = {
      { id = 's1', start_day = 0 },
      { id = 's2', start_day = q1 },
      { id = 's3', start_day = q1 * 2 },
      { id = 's4', start_day = math.floor(DPY * 2 / 3) },
   }
   local svc = setmetatable({ _seasons = seasons, _sv = {} }, { __index = SS })

   -- Independent oracle (zero-based, wrapped).
   local function oracle(day)
      local doy = day % DPY
      local cur, idx = nil, nil
      for i = #seasons, 1, -1 do
         if doy >= seasons[i].start_day then cur, idx = seasons[i], i break end
      end
      if not cur then cur, idx = seasons[#seasons], #seasons end
      local nxt = seasons[idx == #seasons and 1 or idx + 1].start_day
      local e = nxt
      local q = doy
      if e <= cur.start_day then e = e + DPY end
      if q < cur.start_day then q = q + DPY end
      return cur.id, (q - cur.start_day) / (e - cur.start_day)
   end

   local was_on = V249._v371_on
   V249._v371_on = true
   local okA, errA = pcall(function()
      -- Arm 1: boundary sweep -1/0/+1 per season over three years plus
      -- day 0, DPY-1 and DPY: fixed matches the oracle exactly.
      local checked = 0
      for year = 0, 2 do
         local base = year * DPY
         local probes = { base, base + DPY - 1, base + DPY }
         for _, s in ipairs(seasons) do
            probes[#probes + 1] = base + s.start_day - 1
            probes[#probes + 1] = base + s.start_day
            probes[#probes + 1] = base + s.start_day + 1
         end
         for _, day in ipairs(probes) do
            if day >= 0 then
               local sea, comp = svc:get_season_for_day(day)
               local oid, ocomp = oracle(day)
               checked = checked + 1
               if not (sea and sea.id == oid) then
                  fails[#fails + 1] = 'orakel-id dag ' .. day .. ': ' .. tostring(sea and sea.id) .. ' vantat ' .. oid
               elseif math.abs(comp - ocomp) > 1e-9 then
                  fails[#fails + 1] = 'orakel-comp dag ' .. day
               elseif comp < 0 or comp >= 1 then
                  fails[#fails + 1] = 'comp utanfor [0,1) dag ' .. day .. ': ' .. tostring(comp)
               end
            end
         end
      end
      check(checked >= 30, 'arm1: minst 30 sondpunkter (' .. checked .. ')')

      -- Arm 2: the wrapped LAST season progresses monotonically and
      -- resets at its boundary (the stock stuck-at-0 defect).
      local s4 = seasons[4].start_day
      local prev = -1
      local mono = true
      for d = s4, DPY + seasons[1].start_day + q1 - 1 do
         local sea, comp = svc:get_season_for_day(d)
         if sea.id ~= 's4' then break end
         if comp <= prev then mono = false end
         prev = comp
      end
      check(mono and prev > 0, 'arm2: sista sasongen monoton och > 0 (' .. tostring(prev) .. ')')
      local _, c0 = svc:get_season_for_day(s4)
      check(c0 == 0, 'arm2b: reset till 0 vid boundary (' .. tostring(c0) .. ')')

      -- Arm 3: stock divergence exactly at the off-by-one day -- with
      -- the gate ON, day (start-1) belongs to the PREVIOUS season;
      -- stock (+1) already flips it.
      V249._v371_on = false
      local seaS = svc:get_season_for_day(seasons[2].start_day - 1)
      V249._v371_on = true
      local seaF = svc:get_season_for_day(seasons[2].start_day - 1)
      check(seaF.id == 's1' and seaS.id == 's2',
         'arm3: kand off-by-one-dag skiljer stock/fix (' .. tostring(seaS.id) .. '/' .. tostring(seaF.id) .. ')')

      -- Arm 4: kill switch -- gate OFF is exactly the stock arithmetic.
      V249._v371_on = false
      for d = 0, DPY - 1, 7 do
         local a, ca = svc:get_season_for_day(d)
         local b, cb = V249._stock_get(svc, d)
         if a ~= b or math.abs((ca or -1) - (cb or -1)) > 1e-9 then
            fails[#fails + 1] = 'arm4: killswitch avviker fran stock dag ' .. d
            break
         end
      end

      -- Arm 5: ALL FOUR real biomes (temperate/desert/arctic/ACE
      -- highlands) through the fixed body against the oracle, every
      -- season boundary +-1 across two years; completion always [0,1).
      V249._v371_on = true
      local biomes_ok, biomes_run = 0, 0
      for _, alias in ipairs({ 'stonehearth:biome:temperate',
                               'stonehearth:biome:desert',
                               'stonehearth:biome:arctic',
                               'stonehearth_ace:biome:highlands' }) do
         local okB = pcall(function()
            local bj = radiant.resources.load_json(alias)
            assert(bj and bj.seasons, 'biome saknar seasons')
            local arr = {}
            for name, s in pairs(bj.seasons) do
               arr[#arr + 1] = { id = name, start_day = s.start_day }
            end
            assert(#arr >= 2, 'for fa sasonger')
            local bsvc = setmetatable({ _seasons = arr, _sv = {} }, { __index = SS })
            -- Prime one call so the owned body sorts + assigns end_day.
            bsvc:get_season_for_day(0)
            table.sort(arr, function(a, b) return a.start_day < b.start_day end)
            local function borakel(day)
               local doy = day % DPY
               local cur, idx = nil, nil
               for i = #arr, 1, -1 do
                  if doy >= arr[i].start_day then cur, idx = arr[i], i break end
               end
               if not cur then cur, idx = arr[#arr], #arr end
               local nxt = arr[idx == #arr and 1 or idx + 1].start_day
               local e, q = nxt, doy
               if e <= cur.start_day then e = e + DPY end
               if q < cur.start_day then q = q + DPY end
               return cur.id, (q - cur.start_day) / (e - cur.start_day)
            end
            for year = 0, 1 do
               for _, s in ipairs(arr) do
                  for off = -1, 1 do
                     local day = year * DPY + s.start_day + off
                     if day >= 0 then
                        biomes_run = biomes_run + 1
                        local sea, comp = bsvc:get_season_for_day(day)
                        local oid, ocomp = borakel(day)
                        if not (sea and sea.id == oid
                           and math.abs(comp - ocomp) <= 1e-9
                           and comp >= 0 and comp < 1) then
                           error(alias .. ' dag ' .. day .. ': ' .. tostring(sea and sea.id)
                              .. '/' .. tostring(comp) .. ' vantat ' .. oid .. '/' .. tostring(ocomp), 0)
                        end
                     end
                  end
               end
            end
            biomes_ok = biomes_ok + 1
         end)
         if not okB then
            fails[#fails + 1] = 'arm5: ' .. alias .. ' foll'
         end
      end
      check(biomes_ok == 4 and biomes_run >= 80,
         'arm5: fyra riktiga biomer grona (' .. biomes_ok .. '/4, sonder=' .. biomes_run .. ')')

      -- Arm 6: Highlands' REAL winter weight lists through the REAL
      -- _get_weather_for_season body (avoid-bad and normal path).
      -- Deterministic despite RNG: every returned uri must belong to
      -- the stage's positive-weight set; the early/mid/late sets are
      -- computed independently, and the stock stuck-at-0 completion
      -- must be unable to reach the late set.
      local okW = pcall(function()
         local WS = radiant.mods.require('stonehearth.services.server.weather.weather_service')
         assert(type(WS._get_weather_for_season) == 'function', '_get_weather_for_season saknas (ACE-mixin)')
         local hb = radiant.resources.load_json('stonehearth_ace:biome:highlands')
         local winter = nil
         for name, s in pairs(hb.seasons) do
            if name == 'winter' then winter = s end
         end
         assert(winter and winter.weather, 'highlands winter saknas')
         local function expected_set(completion, avoid)
            local set = {}
            for _, entry in ipairs(winter.weather) do
               local w = entry.weight
               local val
               if type(w) == 'table' then
                  local k = 0
                  for _ in pairs(w) do k = k + 1 end
                  local stage = 1 + math.floor(completion / (1 / k))
                  if stage > k then stage = k end
                  val = w[stage]
               else
                  val = w
               end
               local bad = false
               if avoid then
                  local wj = radiant.resources.load_json(entry.uri)
                  bad = wj and wj.is_bad_weather or false
               end
               if val and val > 0 and not bad then
                  set[entry.uri] = true
               end
            end
            return set
         end
         local staged = false
         for _, entry in ipairs(winter.weather) do
            if type(entry.weight) == 'table' then staged = true break end
         end
         assert(staged, 'winter saknar stegade weightlistor')
         local completions = { 0.05, 0.5, 0.95 }
         for _, avoid in ipairs({ true, false }) do
            for _, comp in ipairs(completions) do
               local allow = expected_set(comp, avoid)
               for n = 1, 25 do
                  local uri = WS._get_weather_for_season({}, winter, comp, avoid)
                  if uri ~= nil and not allow[uri] then
                     error('otillatet val ' .. tostring(uri) .. ' vid comp=' .. comp
                        .. ' avoid=' .. tostring(avoid), 0)
                  end
               end
            end
         end
         -- The defect demonstration: the late set must differ from the
         -- stuck-at-0 early set for at least one staged entry.
         local e0 = expected_set(0, false)
         local e9 = expected_set(0.95, false)
         local differs = false
         for uri in pairs(e9) do if not e0[uri] then differs = true break end end
         for uri in pairs(e0) do if not e9[uri] then differs = true break end end
         assert(differs, 'early- och late-seten ar identiska -- ingen stegskillnad att bevisa')
      end)
      check(okW, 'arm6: Highlands weightlistor genom riktiga kroppen')

      -- Arm 7 (G-817): MP latched -> the gate is on but the body takes the
      -- stock arithmetic (byte-identical to the stock delegate), then back.
      local saved_latched = V249._latched
      V249._latched = function() return true end
      V249._v371_on = true
      local mp_ok = true
      for d = 0, DPY - 1, 7 do
         local a, ca = svc:get_season_for_day(d)
         local b, cb = V249._stock_get(svc, d)
         if a ~= b or math.abs((ca or -1) - (cb or -1)) > 1e-9 then mp_ok = false break end
      end
      local seaMP = svc:get_season_for_day(seasons[2].start_day - 1)
      V249._latched = saved_latched
      check(mp_ok and seaMP.id == 's2', 'arm7: MP-latch -> stockaritmetik trots v371 pa (off-by-one-dagen ger s2)')
   end)
   V249._v371_on = was_on
   if not okA then
      log:always('V371CELL FAIL err=%s', tostring(errA))
      return
   end
   log:always('V371CELL %s arms=7 dpy=%d%s',
      #fails == 0 and 'PASS' or 'FAIL', DPY,
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

-- V-371 live legs (gate v371_live, G-406 booked next dom): drive the
-- REAL weather service through initialize-state, roll, override set,
-- override clear -- every queue entry must be a member of its oracle
-- season's weighted weather set through the LIVE get_season_for_day
-- (v371 body when the gate is on). Then the drift/invalid-table
-- parity arm: on broken seasons data the v371 body must fail exactly
-- like stock (same ok-status; no new error family). The active
-- v249xv371 combo is stamped into the result line so the four-boot
-- matrix can be attested across runs. Disposable boots only: the legs
-- roll live weather.
function V249._run_v371_live(SS, log)
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   local WS = stonehearth.weather
   local CAL = stonehearth.calendar
   local SEA = stonehearth.seasons
   assert(WS and CAL and SEA, 'weather/calendar/seasons saknas')
   assert(type(WS._sv) == 'table' and type(WS._sv.next_weather_types) == 'table',
      'weather-queue saknas')

   -- Lenient membership: any URI listed for the day's season. Used
   -- ONLY for L1 -- a persisted queue was generated on earlier days
   -- with unknown completions, so a stage-weight demand would false-
   -- fail on loaded games.
   local function season_set(day)
      local season = SEA:get_season_for_day(day)
      local set = {}
      if season and type(season.weather) == 'table' then
         for _, e in ipairs(season.weather) do
            if e.uri then set[e.uri] = true end
         end
      end
      return set, season
   end
   -- G-407 positive stage-weight oracle (ace_weather_service.lua
   -- :82-108 replica): a URI is drawable only when its weight,
   -- resolved through the day's completion stage for table weights,
   -- is > 0. Used for freshly generated entries (L2 tail, L4 queue)
   -- where day and completion are exactly known.
   local function stage_weight_set(day)
      local season, completion = SEA:get_season_for_day(day)
      local set = {}
      if season and type(season.weather) == 'table' then
         for _, e in ipairs(season.weather) do
            local w = e.weight
            if radiant.util.is_table(w) and completion then
               local stage = 1 + math.floor(completion / (1 / radiant.size(w)))
               w = w[stage]
            end
            if type(w) == 'number' and w > 0 and e.uri then
               set[e.uri] = true
            end
         end
      end
      return set
   end
   local function queue_valid(queue, day0, label, strict)
      for i, uri in ipairs(queue) do
         local set = strict and stage_weight_set(day0 + i - 1)
            or season_set(day0 + i - 1)
         if not set[uri] then
            return false, label .. ': post ' .. i .. ' (' .. tostring(uri)
               .. ') ej dragbar (' .. (strict and 'stage-vikt>0' or 'medlemskap') .. ')'
         end
      end
      return true
   end

   -- L1: initialize-state -- persisted/generated queue is season-valid
   -- under the LIVE selector (skip membership when an override rules).
   local q0 = WS._sv.next_weather_types
   local day0 = CAL:get_day_since_epoch()
   local had_override = WS._sv.weather_override ~= nil
   check(#q0 >= 1, 'L1: kon ar tom')
   local qlen = #q0
   if not had_override then
      -- the first place is played tomorrow once today's change has been
      local okQ, whyQ = queue_valid(q0, day0, 'L1')
      if not okQ then okQ, whyQ = queue_valid(q0, day0 + 1, 'L1') end
      check(okQ, whyQ or 'L1')
   end

   -- L2: roll -- head becomes current, stamp bumps, queue length kept,
   -- new tail drawn from the horizon day's season.
   local head = q0[1]
   local stamp0 = WS._sv.current_weather_stamp or 0
   WS:_switch_weather()
   local cur = WS._sv.current_weather_state
   check(cur ~= nil and cur:get_uri() == head,
      'L2: rullat current ar inte gamla kohuvudet')
   check((WS._sv.current_weather_stamp or 0) == stamp0 + 1, 'L2: stamp inte +1')
   check(#WS._sv.next_weather_types == qlen, 'L2: kolangd andrad')
   if not had_override then
      local tail = WS._sv.next_weather_types[qlen]
      local setT = stage_weight_set(CAL:get_day_since_epoch() + (V249._queue_body and qlen or qlen - 1))
      check(setT[tail] == true, 'L2: ny svans ej dragbar (stage-vikt>0) ur horisontdagen')
   end

   -- L3: override set (a known-valid URI -- the old head).
   WS:set_weather_override(head)
   check(WS._sv.weather_override == head, 'L3: override inte satt')
   local allOv = true
   for _, uri in ipairs(WS._sv.next_weather_types) do
      if uri ~= head then allOv = false end
   end
   check(allOv, 'L3: kon ar inte helt override-fylld')
   local cur3 = WS._sv.current_weather_state
   check(cur3 ~= nil and cur3:get_uri() == head, 'L3: current ar inte overriden')

   -- L4: override clear -- queue regenerated season-valid, override nil.
   WS:set_weather_override(nil)
   check(WS._sv.weather_override == nil, 'L4: override inte rensad')
   if V249._queue_body then
      local okQ4, whyQ4 = queue_valid(WS._sv.next_weather_types,
         CAL:get_day_since_epoch() + 1, 'L4', true)
      check(okQ4, whyQ4 or 'L4')
   end

   -- L5: drift/invalid-table parity -- stock and the v371 body must
   -- agree on ok-status for broken seasons data (no new error family).
   local legs = 4
   if V249._stock_get ~= nil then
      -- L5 exists only when the v249-owned body (and thus the v371
      -- branch) is installed; in pure-stock mode there is no second
      -- body to compare (G-407 supported-mode contract).
      legs = 5
      local bad_tables = {
         { label = 'saknad start_day',
           seasons = { { id = 'a' }, { id = 'b', start_day = 5 } } },
         { label = 'tomt seasons', seasons = {} },
         { label = 'icke-numerisk start_day',
           seasons = { { id = 'a', start_day = 'x' }, { id = 'b', start_day = 5 } } },
      }
      local was_on = V249._v371_on
      for _, bt in ipairs(bad_tables) do
         local svc = setmetatable({ _seasons = bt.seasons, _sv = {} }, { __index = SS })
         V249._v371_on = false
         local okS = pcall(function() return V249._stock_get(svc, 10) end)
         V249._v371_on = true
         local okF = pcall(function() return SS.get_season_for_day(svc, 10) end)
         check(okS == okF, 'L5: ' .. bt.label .. ' okS=' .. tostring(okS)
            .. ' okF=' .. tostring(okF) .. ' (ny felfamilj)')
      end
      V249._v371_on = was_on
   end

   local combo = string.format('v249=%s v371=%s',
      tostring(radiant.util.get_config('v249_fix', true) == true),
      tostring(V249._v371_on == true))
   log:always('V371LIVE %s legs=' .. legs .. ' combo[%s] qlen=%d had_override=%s%s',
      #fails == 0 and 'PASS' or 'FAIL', combo, qlen, tostring(had_override),
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V249.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v249'))
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v249_fix SKIPPED (ACE absent)')
      return
   end
   local SS_ok, SS = pcall(_get_class)
   if not SS_ok then
      log:always('PATCH v249_fix SKIPPED err=%s', tostring(SS))
      return
   end

   if radiant.util.get_config('v249_fix', true) == true then
      local ok, err = pcall(_install, SS)
      log:always('PATCH v249_fix %s%s',
         ok and 'INSTALLED (season sort fingerprint skip)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
      -- V-371 (independent gate, default ON since G-819: calendar cell 7/7,
      -- accepted LIVE legs, weather queue save/load intact, MP delegation
      -- first; kill switch mods.aoc.v371_fix=false): zero-based calendar
      -- with year wrap inside the V-249-owned body.
      if ok then
         V249._v371_on = radiant.util.get_config('v371_fix', true) == true
         log:always('PATCH v371_fix %s',
            V249._v371_on and 'INSTALLED (zero-based season calendar + year wrap; SP-only, MP takes the stock body)'
            or 'SKIPPED (kill switch mods.aoc.v371_fix=false)')
         if V249._v371_on then
            local okq, errq = pcall(function() V249._install_queue(radiant.mods.require('stonehearth.services.server.weather.weather_service')) end)
            log:always('PATCH v371_queue %s%s', okq and 'INSTALLED (a new weather day is drawn for the day it is played)' or 'SKIPPED',
               okq and '' or (' err=' .. tostring(errq)))
         end
         if radiant.util.get_config('v371_cell', false) == true then
            -- Modules in this install phase run BEFORE the world
            -- exists, and everything scheduled here is discarded at
            -- world creation. The cell is pure calendar arithmetic and
            -- needs no simulation, so it runs INLINE at world-ready.
            local fired = false
            local function arm()
               if fired then return end
               fired = true
               V249._in_cell = true   -- cell calls never emit the receipt
               local okc, errc = pcall(V249._run_v371_cell, SS, log)
               V249._in_cell = false
               if not okc then
                  log:always('V371CELL FAIL err=%s', tostring(errc))
               end
            end
            -- radiant:new_game never fires in the data-driven benchmark micro
            -- world (C-527); the benchmark's own world-ready trigger arms it there.
            radiant.events.listen_once(radiant, 'aoc:benchmark:world_ready', arm)
            radiant.events.listen_once(radiant, 'radiant:new_game', arm)
            radiant.events.listen_once(radiant, 'radiant:game_loaded', arm)
         end
      end
   else
      log:always('PATCH v249_fix SKIPPED (kill switch)')
      -- G-407: v371 lives INSIDE the v249-owned body, so
      -- v371_fix=true with v249_fix=false is not a reachable
      -- combination -- say so loudly instead of silently ignoring it.
      if radiant.util.get_config('v371_fix', false) == true then
         log:always('PATCH v371_fix SKIPPED (REQUIRES v249_fix -- the combination is unreachable; stock active)')
      end
   end

   -- G-406/G-407 live legs: scheduled INDEPENDENTLY of the v249
   -- branch so the supported-mode matrix gets its stock legs too.
   -- The three meaningful modes are (v249 on, v371 on), (v249 on,
   -- v371 off) and (v249 off = pure stock; the L5 parity arm is
   -- skipped since no v371 body exists). Disposable boots only (the
   -- legs roll live weather).
   if radiant.util.get_config('v371_live', false) == true then
      -- The live legs need a RUNNING world, not just a created one, so
      -- an inline world-ready call is too early. But a timer is not the
      -- answer either: armed at install it is discarded at world
      -- creation, and armed from world-ready it still never fires --
      -- the project's negative experiment 4, re-confirmed on
      -- 2026-08-27 when a world-ready-armed cell logged ARMED and never
      -- FIRED across five further minutes.
      --
      -- So the legs ride the very method they measure. WeatherService
      -- calls get_season_for_day for init, the daily three-day roll and
      -- override/clear, so the Nth natural call is proof that the world
      -- is live AND that weather is actually rolling -- a stronger
      -- precondition than any elapsed-time guess.
      local after = tonumber(radiant.util.get_config('v371_live_after', 8)) or 8
      -- G-534: counting must start at world-ready, not at install.
      -- Counting from install mixes load-phase calls into the
      -- threshold, so the legs could fire too early in one boot while
      -- a missing FIRED in another proves nothing about the running
      -- world. `armed` is set ONLY by the world-ready callbacks, and
      -- pre-world calls are counted separately so the row can say how
      -- many were discarded rather than hiding them.
      local armed, seen, pre_world, done = false, 0, 0, false
      local live_prev = SS.get_season_for_day
      SS.get_season_for_day = function(...)
         local r1, r2 = live_prev(...)
         if not armed then
            pre_world = pre_world + 1
         elseif not done then
            seen = seen + 1
            if seen >= after then
               done = true
               log:always('V371LIVE FIRED after %d post-world get_season_for_day calls (pre_world=%d)',
                  seen, pre_world)
               V249._in_cell = true   -- live-leg calls never emit the receipt
               local okl, errl = pcall(V249._run_v371_live, SS, log)
               V249._in_cell = false
               if not okl then
                  log:always('V371LIVE FAIL err=%s', tostring(errl))
               end
            end
         end
         return r1, r2
      end
      -- Arming row. A boot that never reaches the threshold is
      -- INCONCLUSIVE, not zero-carrier: it only proves fewer than
      -- `after` post-world calls. The row says so in those words.
      local function live_arm()
         if armed then return end
         armed = true
         log:always('V371LIVE ARMED post_world_counting_starts_now after=%d pre_world_discarded=%d (no FIRED means fewer than %d post-world calls, NOT zero carrier)',
            after, pre_world, after)
      end
      radiant.events.listen_once(radiant, 'radiant:new_game', live_arm)
      radiant.events.listen_once(radiant, 'radiant:game_loaded', live_arm)
   end

   if radiant.util.get_config('v249_telemetry', false) == true then
      _start_telemetry(log)
   end

   if radiant.util.get_config('v249_cell', false) == true then
      local nonce = tostring(radiant.util.get_config('v249_nonce', 'none'))
      -- Inline at world-ready: the cell is pure sort/season arithmetic
      -- and needs no simulation, and a timer armed at install would be
      -- discarded at world creation.
      local fired = false
      local function arm_cell()
         if fired then return end
         fired = true
         local k = { season_parity = -1, skip_path = -1, mutation_resort = -1,
                     tie_no_skip = -1, nil_seasons = -1, err = 0,
                     reason = 'not run' }
         local okc, errc = pcall(_run_cell, k)
         if not okc then
            k.err = k.err + 1
            log:always('V249CELL korfel: %s', tostring(errc))
         end
         -- schema=2: the row now states the live v371 mode and why any
         -- -1 sentinel is there, so an unrun cell can never be read as
         -- a failing one.
         log:always('V249CELL RESULT nonce=%s schema=2 v371_live=%s reason=%s season_parity=%d skip_path=%d mutation_resort=%d tie_no_skip=%d nil_seasons=%d err=%d',
            nonce, tostring(V249._v371_on == true), tostring(k.reason),
            k.season_parity, k.skip_path, k.mutation_resort,
            k.tie_no_skip, k.nil_seasons, k.err)
      end
      radiant.events.listen_once(radiant, 'radiant:new_game', arm_cell)
      radiant.events.listen_once(radiant, 'radiant:game_loaded', arm_cell)
   end
end

return V249
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7968aa13
