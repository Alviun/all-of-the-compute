--[[
   Same-query path exhaustion memo (used by patches/v784_reachbackoff.lua). Pure bookkeeping, no engine calls.

   A key is (searching entity, exact start grid position, destination entity, exact destination grid position): the
   same query. An exhausted single-destination A* for a key records it (consecutive count n, time t); a solved
   search for the same entity and destination drops every key of that pair. wait_s(key, now) is the time still to
   wait before the same query runs again: BASE_S * 2^(n-1), at most CAP_S, counted from the last exhaustion; 0 when
   there is no entry or it has run out. Any change of start position or destination position is a different key and
   never waits; a terrain change is not observed, so CAP_S bounds how long a query that has become solvable can wait.
   Entries older than 2*CAP_S are swept; the table is bounded (a full table only stops new records).

   Near starts (V-836, NEAR_R > 0): a record also keeps its start cell and destination cell; near_wait_s waits out any
   record of the same pair toward the same destination cell whose start lies within NEAR_R blocks (Chebyshev), and a
   new record near an older one continues its count, so the wait doubles across that area instead of restarting at
   every block the worker shuffles to. With NEAR_R = 0 only the exact key counts.

   Clock: game seconds, 20 s doubling to 8 game min (about 1 real second at most at speed 4, where the game clock runs
   about 425 times real time). mods.aoc.v830_fix=true selects real seconds, 5 s doubling to 60 s (V-830, the default in
   0.91); since 0.92.0 it is off (V-840): a worker waiting out real seconds on one search stood idle instead of taking
   other work, and Alviun's town restocked 43 % of stock's items with 4.4 times the idle citizens. Every caller reads
   M.now() and arms M.set_timer() so records, waits and sweeps share one unit.

   Known failures (V-1134, M.valid_on): a record also keeps the real time of its exhaustion and the count of real
   exhaustions (rn). For VALID.base * 2^(rn-1) real seconds, at most VALID.cap, the same query (or, with NEAR_R, one
   from a near start toward the same destination cell) is known to fail: valid_s() returns what is left of that time.
   The caller then gives the exhausted answer without running the search and books it with answered(), which moves the
   wait (n, t) on exactly as a record of a real exhaustion would and tells the observers the same, but leaves rn and
   the real time alone: the time a failure stays known is counted from the last search that really ran, so every
   window ends in a real search. Waits are therefore paced as before; only the search inside the window is not run.
]]

local M = {}

M.REAL = { base = 5, cap = 60 }      -- real seconds
M.GAME = { base = 20, cap = 480 }    -- game seconds (the default; v830_fix=true selects REAL)
M.VALID = { base = 5, cap = 60 }     -- V-1134: real seconds a real exhaustion answers the same query
M.valid_on = false                   -- V-1134 (set by patches/v784_reachbackoff.lua)
M.MAX_ENTRIES = 50000
M.NEAR_R = 0                         -- V-836: blocks a start may differ by and still wait (0 = exact key only)

local function _real_now()
   local ok, t = pcall(function() return radiant.get_realtime() end)
   return (ok and type(t) == 'number') and t or nil
end

local _real = true

-- selects the clock and its policy; the install reads the config once, tests may call it directly
function M.use_real_time(on)
   _real = on ~= false
   local p = _real and M.REAL or M.GAME
   M.BASE_S, M.CAP_S = p.base, p.cap
end
pcall(function() M.use_real_time(radiant.util.get_config('v830_fix', false) == true) end)
if M.BASE_S == nil then M.use_real_time(false) end

function M.real_time() return _real end

function M.now()
   if _real then return radiant.get_realtime() end
   return stonehearth.calendar:get_elapsed_time()
end

-- a one-shot wait of s seconds on the memo clock; the returned timer has destroy()
function M.set_timer(reason, s, cb)
   if _real then return radiant.set_realtime_timer(reason, s * 1000, cb) end
   return stonehearth.calendar:set_timer(reason, s, cb)
end

local _map, _n = {}, 0
local _pair = {}     -- 'entity|destination' -> { [key] = true }
-- V-1142 (v1142_fix): entity id -> number of its entries. Nearly every question concerns a searcher nothing is recorded
-- for (since V-1136 only real failures are booked: a few hundred entries against some 19 000 search starts in three
-- minutes), and each question used to build its text key first (two protected closures and two string.format per
-- key, up to three keys per search start). With this count the answer "nothing known" needs no key.
local _ents = {}
M.fast = true
local function _gone(e)
   local id = e.eid
   if id == nil then return end
   local n = (_ents[id] or 1) - 1
   _ents[id] = n > 0 and n or nil
end
-- true when nothing is recorded for the searcher (always false with the fast path off)
function M.none_for(entity_id)
   return M.fast and _ents[entity_id] == nil
end
function M.none_for_entity(entity)
   return M.fast and _ents[entity:get_id()] == nil
end
function M.entries_of(entity_id) return _ents[entity_id] or 0 end
M.counters = { records = 0, clears = 0, swept = 0, full = 0, lean = 0 }

-- V-1305 (set by patches/v784_reachbackoff.lua from v1305_fix): the protected reads below through fixed functions
-- instead of a closure per call; the same text, numbers and fallbacks
M.lean = false
local floor = math.floor
local function _grid_text(p)
   return string.format('%d,%d,%d', floor(p.x + 0.5), floor(p.y + 0.5), floor(p.z + 0.5))
end
local function _grid_cell(p)
   return floor(p.x + 0.5), floor(p.y + 0.5), floor(p.z + 0.5)
end

local function _grid(p)
   if p == nil then return 'nil' end
   if M.lean then
      M.counters.lean = M.counters.lean + 1
      local ok, s = pcall(_grid_text, p)
      return ok and s or tostring(p)
   end
   local ok, s = pcall(function()
      return string.format('%d,%d,%d', math.floor(p.x + 0.5), math.floor(p.y + 0.5), math.floor(p.z + 0.5))
   end)
   return ok and s or tostring(p)
end

function M.key(entity_id, from, dst_id, to)
   return tostring(entity_id) .. '|' .. _grid(from) .. '|' .. tostring(dst_id) .. '|' .. _grid(to)
end

local function _pair_key(entity_id, dst_id) return tostring(entity_id) .. '|' .. tostring(dst_id) end

local function _rem(e, now)
   local ttl = math.min(M.CAP_S, M.BASE_S * 2 ^ (e.n - 1))
   local rem = e.t + ttl - now
   return rem > 0 and rem or 0
end

function M.wait_s(key, now)
   local e = _map[key]
   if not e or type(now) ~= 'number' then return 0 end
   return _rem(e, now)
end

local function _cell(p)
   if p == nil then return nil end
   if M.lean then
      M.counters.lean = M.counters.lean + 1
      local ok, x, y, z = pcall(_grid_cell, p)
      if ok then return x, y, z end
      return nil
   end
   local ok, x, y, z = pcall(function() return math.floor(p.x + 0.5), math.floor(p.y + 0.5), math.floor(p.z + 0.5) end)
   if ok then return x, y, z end
   return nil
end

-- the records of one pair toward destination cell `to` whose start cell lies within NEAR_R blocks of `from`
local function _near(entity_id, from, dst_id, to, fn)
   local keys = _pair[_pair_key(entity_id, dst_id)]
   if not keys then return end
   local x, y, z = _cell(from)
   if x == nil then return end
   local tk, r = _grid(to), M.NEAR_R
   for key in pairs(keys) do
      local e = _map[key]
      if e and e.to == tk and e.fx and math.abs(e.fx - x) <= r and math.abs(e.fy - y) <= r and math.abs(e.fz - z) <= r then
         fn(e)
      end
   end
end

-- the longest wait among this query's own record and, with NEAR_R > 0, the pair's records from near starts toward
-- the same destination cell
function M.near_wait_s(entity_id, from, dst_id, to, now)
   if type(now) ~= 'number' then return 0 end
   local w = M.wait_s(M.key(entity_id, from, dst_id, to), now)
   if M.NEAR_R <= 0 then return w end
   _near(entity_id, from, dst_id, to, function(e)
      local r = _rem(e, now)
      if r > w then w = r end
   end)
   return w
end

-- record observers (V-852): fn(entity_id, dst_id, key, n, from, to) after every booked record (n = the key's
-- consecutive count, from/to the search's start and destination positions when known), each in its own pcall; not
-- cleared by _reset
M.observers = {}
function M.observe(fn) M.observers[#M.observers + 1] = fn end

-- solve observers (V-870): fn(entity_id, dst_id, from, to) when a single-destination search solved, before its pair is
-- cleared (from/to its start and destination positions when known), each in its own pcall; not cleared by _reset
M.solved_observers = {}
function M.observe_solved(fn) M.solved_observers[#M.solved_observers + 1] = fn end
function M.notify_solved(entity_id, dst_id, from, to)
   for i = 1, #M.solved_observers do pcall(M.solved_observers[i], entity_id, dst_id, from, to) end
end

-- the entry of a key, created when missing; a new entry near older records of the same pair continues their counts
local function _entry(entity_id, dst_id, key, now, from, to)
   local e = _map[key]
   if e then return e end
   if _n >= M.MAX_ENTRIES then M.counters.full = M.counters.full + 1; return nil end
   e = { n = 0, rn = 0, t = now, pair = _pair_key(entity_id, dst_id) }
   if from ~= nil and to ~= nil then
      e.fx, e.fy, e.fz = _cell(from)
      e.to = _grid(to)
      if M.NEAR_R > 0 and e.fx ~= nil then
         local top, rtop = 0, 0
         _near(entity_id, from, dst_id, to, function(o)
            if o.n > top then top = o.n end
            if (o.rn or 0) > rtop then rtop = o.rn end
         end)
         e.n, e.rn = top, rtop
      end
   end
   _map[key] = e
   _n = _n + 1
   e.eid = entity_id
   _ents[entity_id] = (_ents[entity_id] or 0) + 1
   local pk = e.pair
   _pair[pk] = _pair[pk] or {}
   _pair[pk][key] = true
   return e
end

-- an exhausted callback of a search. from/to (optional) keep the start and destination cells for near_wait_s.
-- failed == false: the search had already solved toward this destination when the callback came (the engine reports
-- "exhausted" after most solved searches too: 20 272 such callbacks against 2 671 searches that ended without a path
-- in one 3-minute leg, 2026-11-14). The wait is booked as it always was; the failure is not known (V-1134).
function M.record(entity_id, dst_id, key, now, from, to, failed)
   local e = _entry(entity_id, dst_id, key, now, from, to)
   if not e then return end
   e.n = e.n + 1
   e.t = now
   if failed ~= false then
      e.rn = (e.rn or 0) + 1
      e.rt = _real_now()
   end
   M.counters.records = M.counters.records + 1
   for i = 1, #M.observers do pcall(M.observers[i], entity_id, dst_id, key, e.n, from, to) end
end

-- V-1134: real seconds the query is still known to fail, and the record that says so (its own, or with NEAR_R one of
-- the pair's from a near start toward the same destination cell); 0 when off, unknown or run out
function M.valid_s(entity_id, from, dst_id, to, real_now)
   if not M.valid_on or type(real_now) ~= 'number' then return 0, nil end
   local best, src = 0, nil
   local function look(e)
      if not e or not e.rt or (e.rn or 0) < 1 then return end
      local rem = e.rt + math.min(M.VALID.cap, M.VALID.base * 2 ^ (e.rn - 1)) - real_now
      if rem > best then best, src = rem, e end
   end
   look(_map[M.key(entity_id, from, dst_id, to)])
   if M.NEAR_R > 0 then _near(entity_id, from, dst_id, to, look) end
   return best, src
end

-- V-1134: the exhausted answer was given from a known failure (src, from valid_s) instead of a search. The wait moves
-- on as after a record and the observers hear the same; the real count and time stay those of the search that ran.
function M.answered(entity_id, dst_id, key, now, from, to, src)
   local e = _entry(entity_id, dst_id, key, now, from, to)
   if not e then return end
   if src and e ~= src and not e.rt then e.rn, e.rt = src.rn, src.rt end
   e.n = e.n + 1
   e.t = now
   M.counters.answers = (M.counters.answers or 0) + 1
   for i = 1, #M.observers do pcall(M.observers[i], entity_id, dst_id, key, e.n, from, to) end
end

function M.clear_pair(entity_id, dst_id)
   local pk = _pair_key(entity_id, dst_id)
   local keys = _pair[pk]
   if not keys then return end
   for k in pairs(keys) do
      local e = _map[k]
      if e then _map[k] = nil; _n = _n - 1; _gone(e) end
   end
   _pair[pk] = nil
   M.counters.clears = M.counters.clears + 1
end

function M.sweep(now)
   if type(now) ~= 'number' then return end
   local horizon = 2 * M.CAP_S
   -- V-1134: a record is also kept while its real exhaustion can still answer (twice the longest such time)
   local rnow = M.valid_on and _real_now() or nil
   local rhorizon = 2 * M.VALID.cap
   for k, e in pairs(_map) do
      if now - e.t > horizon and not (rnow and e.rt and rnow - e.rt <= rhorizon) then
         _map[k] = nil
         _n = _n - 1
         _gone(e)
         local keys = _pair[e.pair]
         if keys then
            keys[k] = nil
            if next(keys) == nil then _pair[e.pair] = nil end
         end
         M.counters.swept = M.counters.swept + 1
      end
   end
end

-- true when this exact key (entity at its grid cell toward the destination at its cell) was recorded within window
-- seconds of now, on the memo's own clock: an exhaustion of the current attempt, not an older one from elsewhere
function M.recent(key, now, window)
   local e = _map[key]
   if not e or type(now) ~= 'number' or type(window) ~= 'number' then return false end
   return now - e.t <= window
end

-- keys and the highest consecutive count recorded for one (entity, destination) pair (cells read this)
function M.pair_stats(entity_id, dst_id)
   local keys = _pair[_pair_key(entity_id, dst_id)]
   local k, top = 0, 0
   for key in pairs(keys or {}) do
      local e = _map[key]
      if e then k = k + 1; if e.n > top then top = e.n end end
   end
   return k, top
end

function M.size() return _n end
function M._reset() _map, _n, _pair, _ents = {}, 0, {}, {}; M.counters = { records = 0, clears = 0, swept = 0, full = 0, lean = 0 } end

return M
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5edb3a10
