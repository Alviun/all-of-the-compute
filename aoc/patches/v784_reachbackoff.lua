--[[
   V-784 path-search retry policy (gate v784_fix, default ON since its fix/control pair and Alviun's timing decision
   2026-10-21; kill switch false; parts v784_fpre_backoff / v784_memo, each default on under the gate, kill switch
   false; SP only via lib.mp_gate). An intentional retry policy: it changes when a failed search is asked again,
   never what is asked.

   Cost. On the Ottoman save ~80 % of native A* steps are in exhausted searches; the native A* stops at its cost bound
   max(1024, 20 x estimate) (research/REA_ASTAR_LIMITS_2026-10-21; engine log 'max cost ... marking search as
   exhausted'), while ACE topology still reports the target reachable, so the same searches are asked again.
   ~37-40 % of all steps are repeats from the exact same start point to the same destination position.

   Part 1, FindPathToReachableEntity backoff (v784_fpre_backoff). Stock FPRE (find_path_to_reachable_entity.lua:72-84)
   retries an exhausted search at once; its sibling FindPathToEntity (find_path_to_entity.lua:45-56) waits count*50 ms
   plus up to the same again (max 30 s) after count exhausted searches and resets on success. This applies that policy
   to FPRE: a replica of start_thinking (:20-85) in which only the pathfinder start may wait, with a deterministic jitter
   instead of a game RNG draw. Every other line is stock, in stock order.

   Part 2, same-query memo (v784_memo, lib/path_memo.lua). An exhausted single-destination AStarSearch (stock
   astar_search.lua or a known AOC form) records (worker, exact start grid position, destination, destination grid
   position) before its callbacks run; a solved search drops that worker's entries for the destination. Before the same
   query runs again -- FindPathToEntity._start_pathfinder (stock :59-114 or AOC's V-452 form) or FPRE's pathfinder
   start -- it waits 20 game s after the first exhaustion, doubling per further exhaustion, at most 8 game min (about
   1 real s at speed 4). V-830 (gate v830_fix, default off since 0.92.0 / V-840) waits 5 real s doubling to 60 real s
   instead; on real time workers stood idle through the wait (Alviun's town: 43 % of stock's restocking). A multi-destination
   search is not recorded (its cost bound depends on the nearest destination). Terrain changes are not observed;
   CAP_S bounds the wait of a query that has become solvable.

   Delayed starts. Each wait sits in the action's own timer slot (FPRE _wait_timer, destroyed by stock _cleanup :93-107;
   FindPathToEntity _timer, destroyed by stock stop_thinking :185-196) and carries a token: it starts the search only
   if it is still the slot's current wait, the action still thinks, with the same ai and destination.
   Admission: the stock FPRE start_thinking/_cleanup and FPE stop_thinking at pinned spans and body hashes; the live
   FPE._start_pathfinder and AStarSearch terminals only from known owners; one transaction (lib.txn_install), so a
   refusal anywhere leaves every slot stock. MP: MPGate.latched() first.
   Receipt: one bounded `V784 DELIVERED #1` the first time, outside a cell, a start waited after an exhaustion.

   V-834 (gate v834_fix, kill switch false): an entity with a live combat target (combat_state primary target) is never
   held by the memo; its search is asked again at once, as stock. With the memo on real time the v180combat fight had
   19 memo waits of fighters, 17 toward their own target, 87 real s in total (CR-88).

   V-836 (gate v836_fix, kill switch false): the memo also waits out an exhaustion of the same worker toward the same
   destination cell from a start within NEAR_R (4) blocks, and the count continues across that area
   (lib/path_memo.lua near_wait_s). On Ottoman 79 % of a worker's repeated exhaustions toward one item started within 4
   blocks of the previous one, 2 051 of 2 898 within one real second (ASTARCENSUS REPEATDIST, CR-89).

   V-1049 (gate v1049_fix, kill switch false): the part-1 wait is real time (count*50 ms and up to as much again, at
   most 30 s) and sits in the action's own slot, which stock _cleanup destroys whenever the action stops thinking. A
   parent with a fixed failsafe (ACE FabricateChunk and the fixture placers: 5 s) stops and offers again; the count is
   kept per destination (V-821), so every offer armed the WHOLE wait again, and once the wait is longer than the
   parent's failsafe the path was never asked again, also after it had opened. Archived Ottoman legs reach waits of
   5.4 and 12.7 s. Now the real time at which the wait toward a destination is over is kept with the instance: an
   offer after an outside stop waits only the rest, and starts the search at once when the time has passed. The wait
   formula, the count and the 30 s cap are unchanged; a new exhaustion computes a new wait.

   V-1134 (gate v1134_fix, kill switch false): the memo's wait ended in the search itself, so a query that had just
   failed was run again about once a real second at speed 4 (the wait is game time since V-840): in a 34-citizen
   town 413 of 474 and 387 of 430 failed searches in two 3-minute control legs were such repeats (ASTARCENSUS
   TERMINALS and REPEATS, 2026-11-14; most of their steps belong to fighters, which V-834 keeps out). Holding the
   search longer is what idled workers (V-840): it is the exhausted answer that lets the errand be given up and other
   work taken. So the answer is kept and the search dropped: for 5 real s after a search really exhausted, doubling
   per further real exhaustion to 60 s (lib/path_memo.lua valid_s; the times Alviun chose for V-830), the same query
   -- same worker, same or near start, same destination cell -- gets the exhausted terminal of its action (stock
   find_path_to_entity.lua:85-89, the replica's on_exhausted below) at the moment its search would have started,
   after the same waits as before, and the memo and its observers book it as an exhaustion. Every such window ends in
   a real search; a solved search clears the pair; a fighter is asked for real (V-834). What changes for the game: a
   target that becomes reachable from that place is noticed by that worker up to 60 real s later.
   What counts as a failure: the recorder's callback (AStarSearch._on_exhausted) comes for nearly every search, not
   only for one that ran out -- the engine also calls it from inside the removal of a search's last destination, so
   every solved or stopped search ends with it (20 272 callbacks against 2 671 exhausted searches in one 3-minute
   leg; a first form of V-1134 that took them all for failures answered 16 000 questions "no way" and halved the
   finished restock errands). A failure is a callback somebody still listens for, of a search that has not solved
   toward the destination. The others are booked as the waits they always were (n, t) and never answer.

   V-1135 (gate v1135_fix, kill switch false; needs v1134_fix): the answer is also given to an entity with a live
   combat target when the destination has no AI of its own (a door, a building part, a place marker). In a
   34-citizen town three Candledark bats that could not reach a door made 225 of 474 failed searches in 3 minutes,
   about 7 200 A* steps each (9.4 % of all the town's steps), because V-834 keeps a fighter out of the memo. Toward a
   figure a fighter still searches every time; its wait is still never held.

   V-1136 (gate v1136_fix, kill switch false): the recorder books only failures. Before, every exhausted callback
   with one destination was booked, and the engine sends one when it ends a solved or stopped search: 19 602
   records against 442 failures in one leg. The next search of the same worker toward the same cell from the same or
   a near start then waited although nothing had failed (1 599 waits in that leg), and the memo's observers (V-852's
   errand fail, V-870's far-area hold, V-831's "recent") counted those records as exhaustions.

   V-1137 (gate v1137_fix, kill switch false; lib/path_solved.lua): a search that found its way is asked again and
   again. The engine restarts the thinking of a waiting action when its figure moves, and each restart of
   FindPathToEntity or FindPathToReachableEntity ran a new A* search toward the same destination: 61-77 % of all A*
   steps in a 34-citizen town (ASTARCENSUS SOLVEDREPEATS, 2026-11-14), most within a real second of the search before.
   For 5 real s after a search by a figure found a path to a destination, the same figure asking these two actions
   for a path to it gets that path instead of a search: itself from the same start cell, its rest from a cell it
   passes, or a straight piece joined to its rest from a cell within 4 blocks of its first 48 cells on the same level
   (the join stock FollowPath makes at run time, follow_path.lua:358-403). Only while the destination stands on the
   same cell and the point the path leads to is still inside the destination's region and not reserved (what stock
   ReserveEntityDestination requires on arrival: a crop that was harvested or a block somebody took since is searched
   for again); a real failure toward it forgets the path; a walk that starts uses up the path that ends where the walk
   ends (PathFinderComponent.set_mover), so a path the world has blocked aborts at most one walk, as in stock; answers
   are never remembered, so every 5 s ends in a real search. FindPathToEntity gets its solved terminal
   (V784._fpe_solved, stock :64-82), the replica below its own on_success, both from a 0 ms timer in the action's own
   slot: on a later tick and never inside the call that asked, as a search result arrives. Other callers of the
   pathfinder always search, and what they find replaces what is remembered. What changes for the game: the path may
   be up to 5 s old when the walk starts (stock has the same gap between finding and walking), and a path joined from
   beside the old one can be a few cells longer than the shortest.
   A first form answered inside the asking call and without the point-of-interest rule: one of its two fix legs ended
   in a Lua panic of the server after 86 s (cells_fix_20261114_184715, the only one of 468 archived legs), and field
   harvests were 31 in the other against 37-59 in six legs without it.
]]

local MPGate = require 'lib.mp_gate'
local Memo = require 'lib.path_memo'
local TXN = require 'lib.txn_install'
local PerDst = require 'lib.per_dst_backoff'   -- V-821: the FPRE count per destination when v821_fix is on

local V784 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v784'))
local _installed = false
local _active = false
local _fpre_on, _memo_on = false, false
local _c = { starts = 0, immediate = 0, waited = 0, wait_ms = 0, max_wait_ms = 0, exhausted = 0, solved = 0,
             dead_destination = 0, wait_fired = 0, stale_fire = 0, delegated_mp = 0, delivered = 0,
             memo_fpe = 0, memo_fpre = 0, memo_wait_s = 0, memo_fired = 0, memo_records = 0, memo_multi = 0,
             memo_clears = 0, memo_faults = 0, dst_faults = 0, memo_combat_skips = 0, memo_near = 0,
             due_resumed = 0, due_served = 0, due_saved_ms = 0, due_delivered = 0,
             answers_fpe = 0, answers_fpre = 0, answers_after_wait = 0, answer_combat_skips = 0, answer_delivered = 0,
             memo_after_solve = 0, memo_echo = 0, answers_fighter = 0, memo_not_booked = 0,
             solved_fpe = 0, solved_fpre = 0, solved_faults = 0, solved_delivered = 0,
             texts_skipped = 0, memo_fast = 0,
             holds = 0, hold_begun = 0, hold_walk_end = 0, hold_capped = 0, hold_released = 0, hold_delivered = 0,
             lean = 0 }
V784.memo = Memo
V784.counters = _c
V784._cell_active = false
V784._on_memo = nil   -- V-834 census: (kind, entity, destination, wait s) at each memo wait
V784.combat_exempt = false   -- V-834 (v834_fix): no memo wait for an entity with a live combat target
V784.NEAR_R = 4              -- V-836 (v836_fix): start cells within this many blocks share a memo wait
-- V-1182 (v1182_fix, off by default: it changes when a figure's next errand is ready, Alviun decides): the engine
-- restarts an action's thinking again and again while its figure moves, and every restart of FindPathToEntity that
-- asks from where the figure stands runs a new search toward the same target (2 296 of 5 261 think starts in five
-- minutes of a two-player town, 2026-11-16; 75 % of all A* steps were such re-runs). While the figure is on a
-- follow-path walk for something else the search is held in stock's own backoff slot. It starts in the loop after
-- the walk has ended (the set_mover seam below), or when HOLD_CAP_S real seconds have passed since the hold toward
-- this target began, so a figure that should turn to something else is never kept longer than that. Not held: a
-- search from a place ahead (the next step of the errand it is on) and a figure with a combat target.
V784.HOLD_CAP_S = 1
local _hold_on = false
-- figure id -> the actions whose search is held for it, in the order they were held (weak: an action that is gone
-- holds nothing)
local _held = {}

local STEP_MS = 50
local MAX_BACKOFF = 30000
V784.STEP_MS, V784.MAX_BACKOFF = STEP_MS, MAX_BACKOFF

local FPRE_PATH = 'stonehearth.ai.actions.find_path_to_reachable_entity'
local FILE = 'stonehearth/ai/actions/find_path_to_reachable_entity.lua'
local FPE_FILE = 'stonehearth/ai/actions/find_path_to_entity.lua'
local AS_FILE = 'stonehearth/components/pathfinder/astar_search.lua'
local PINS = {
   start_thinking = { FILE, 20, 85, 'd81e9086:2508' },
   _cleanup = { FILE, 93, 107, '1d2f4d92:350' },
   fpe_stop_thinking = { FPE_FILE, 185, 196, '88ffb556:549' },
}
V784.PINS = PINS
-- live AStarSearch terminals: stock spans, or AOC forms that keep the _destinations table shape
local AS_STOCK = { add_destination = { 39, 61 }, _on_solved = { 120, 142 }, _on_exhausted = { 144, 155 } }
local AS_AOC = { 'v187_astar.lua', 'v326_logargs.lua', 'v086_progress.lua', 'v312_shadow.lua' }
V784.AS_AOC = AS_AOC

function V784.body_hash(fn)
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
   for k = 1, #body do h = (h * 33 + body:byte(k)) % 4294967296 end
   return string.format('%08x:%d', h, #body)
end

local function _srcinfo(fn)
   local d = debug.getinfo(fn, 'S')
   return (tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower()), d.linedefined, d.lastlinedefined
end

local function _pin(fn, name)
   local p = PINS[name]
   assert(type(fn) == 'function', name .. ' missing')
   local src, a, b = _srcinfo(fn)
   assert(src:sub(-#p[1]) == p[1] and a == p[2] and b == p[3],
      name .. ' drifted: ' .. src .. ':' .. tostring(a) .. '-' .. tostring(b))
   local h, why = V784.body_hash(fn)
   assert(h == p[4], name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. p[4])
end

-- 'stock' for the stock body at its span (never an ACE file), the AOC patch file name for a known form, nil otherwise
function V784.owner(fn, stock_file, span, aoc)
   if type(fn) ~= 'function' then return nil end
   local src, a, b = _srcinfo(fn)
   if src:sub(-#stock_file) == stock_file and not src:find('stonehearth_ace', 1, true) then
      return (a == span[1] and b == span[2]) and 'stock' or nil
   end
   for i = 1, #aoc do
      local tail = '/patches/' .. aoc[i]
      if src:sub(-#tail) == tail then return aoc[i] end
   end
   return nil
end

-- FindPathToEntity's wait (find_path_to_entity.lua:46-48) with the jitter taken from the entity id and count instead
-- of the game RNG
function V784.wait_ms(count, entity_id)
   if count <= 0 then return 0 end
   local base = count * STEP_MS
   local h = ((tonumber(entity_id) or 0) * 2654435761 + count * 40503) % 4294967296
   local w = base + base * (h % 1000) / 1000
   return math.min(MAX_BACKOFF, w)
end

-- V-1141 (v1141_fix, see patches/v452_fix.lua): the "found solution" text of a solved search has a reader when the
-- action was asked for its debug info or its logger writes spam rows
local _lean_text = false
local SPAM = radiant.log.SPAM or 9   -- radiant/modules/log.lua:8
function V784._text_wanted(self)
   if not _lean_text then return true end
   if self._debugging_enabled then return true end
   local l = self._log
   if l ~= nil and l.is_enabled ~= nil and l:is_enabled(SPAM) then return true end
   return false
end
V784._set_lean_text = function(on) _lean_text = on == true end

-- V-834: the entity has a live combat target
local function _fighting(entity)
   local cs = entity:get_component('stonehearth:combat_state')
   local t = cs and cs:get_primary_target()
   return t ~= nil and t:is_valid()
end

-- V-1182: a follow-path walk of this figure is running (the pathfinder component holds its mover from the walk's
-- start to its stop, stock pathfinder_component.lua:308-315)
local function _walking(entity)
   local pf = entity:get_component('stonehearth:pathfinder')
   return pf ~= nil and pf:get_mover() ~= nil
end

-- V-1142 (v1142_fix, lib/path_memo.lua): nothing is recorded for this searcher, so every question about it is
-- answered without reading the destination's place or building a key
local function _nothing_known(entity)
   local ok, none = pcall(Memo.none_for_entity, entity)
   if ok and none then
      _c.memo_fast = _c.memo_fast + 1
      return true
   end
   return false
end

-- V-1306 (v1306_fix, default on): the guarded reads of the three memo lookups below run as fixed functions that return
-- their answer, instead of a closure made on every search start; the same reads, counters, receipts and faults.
V784.lean = false
local function _memo_wait_of(entity, from, dst)
   if not (dst and dst:is_valid()) then return 0 end
   local now = Memo.now()
   local eid = entity:get_id()
   local to = radiant.entities.get_world_grid_location(dst)
   local w = Memo.wait_s(Memo.key(eid, from, dst:get_id(), to), now)
   if Memo.NEAR_R > 0 then
      local wn = Memo.near_wait_s(eid, from, dst:get_id(), to, now)
      if wn > w then w = wn; _c.memo_near = _c.memo_near + 1 end
   end
   return w
end

-- seconds on the memo clock the same-query memo still asks this search to wait (0 when off or on any unreadable field)
local function _memo_wait(entity, from, dst)
   if not _memo_on then return 0 end
   if _nothing_known(entity) then return 0 end
   local w = 0
   local ok
   if V784.lean then
      ok, w = pcall(_memo_wait_of, entity, from, dst)
   else
   ok = pcall(function()
      if not (dst and dst:is_valid()) then return end
      local now = Memo.now()
      local eid = entity:get_id()
      local to = radiant.entities.get_world_grid_location(dst)
      w = Memo.wait_s(Memo.key(eid, from, dst:get_id(), to), now)
      if Memo.NEAR_R > 0 then
         -- V-836: an exhaustion from a start a few blocks away toward the same cell waits too
         local wn = Memo.near_wait_s(eid, from, dst:get_id(), to, now)
         if wn > w then w = wn; _c.memo_near = _c.memo_near + 1 end
      end
   end)
   end
   if not ok then _c.memo_faults = _c.memo_faults + 1; return 0 end
   if w > 0 and V784.combat_exempt then
      -- a fighter is asked again at once, as stock: on the real-time memo the wait was seconds in a fight (V-834)
      local okf, fighting = pcall(_fighting, entity)
      if okf and fighting then
         _c.memo_combat_skips = _c.memo_combat_skips + 1
         return 0
      end
   end
   return w
end
V784._memo_wait = _memo_wait

-- V-1134: true when this query is known to fail (a search of it really exhausted a moment ago, real time) and the
-- answer was booked; the caller then gives its exhausted terminal instead of starting the search. False when off, on
-- a fighter, on any unreadable field and when nothing is known.
local _answer_on = false
local _fighter_answers = false   -- V-1135 (v1135_fix)
local _failures_only = false     -- V-1136 (v1136_fix)
local function _is_figure(dst) return dst:get_component('stonehearth:ai') ~= nil end
-- V-1306: the body of _memo_answer's guarded step; true when the query was answered (same order as the closure below)
local function _memo_answer_of(kind, entity, from, dst)
   if not (dst and dst:is_valid()) then return false end
   local eid, did = entity:get_id(), dst:get_id()
   local to = radiant.entities.get_world_grid_location(dst)
   local rnow = radiant.get_realtime()
   local rem, src = Memo.valid_s(eid, from, did, to, rnow)
   if rem <= 0 then return false end
   if V784.combat_exempt then
      local okf, fighting = pcall(_fighting, entity)
      if okf and fighting then
         local okd, figure = pcall(_is_figure, dst)
         if not (_fighter_answers and okd and not figure) then
            _c.answer_combat_skips = _c.answer_combat_skips + 1
            return false
         end
         _c.answers_fighter = _c.answers_fighter + 1
      end
   end
   Memo.answered(eid, did, Memo.key(eid, from, did, to), Memo.now(), from, to, src)
   _c[kind] = _c[kind] + 1
   if not V784._cell_active and _c.answer_delivered == 0 then
      _c.answer_delivered = 1
      local age = rnow - (src.rt or rnow)
      pcall(log.always, log, 'V1134 DELIVERED #1 a path search that had failed %.1f real s earlier from the same place to the same target was answered without being run again', age)
   end
   return true
end

local function _memo_answer(kind, entity, from, dst)
   if not _answer_on then return false end
   if _nothing_known(entity) then return false end
   if V784.lean then
      local okl, answered = pcall(_memo_answer_of, kind, entity, from, dst)
      if not okl then _c.memo_faults = _c.memo_faults + 1; return false end
      return answered
   end
   local hit = false
   local ok = pcall(function()
      if not (dst and dst:is_valid()) then return end
      local eid, did = entity:get_id(), dst:get_id()
      local to = radiant.entities.get_world_grid_location(dst)
      local rnow = radiant.get_realtime()
      local rem, src = Memo.valid_s(eid, from, did, to, rnow)
      if rem <= 0 then return end
      if V784.combat_exempt then
         local okf, fighting = pcall(_fighting, entity)
         if okf and fighting then
            -- V-1135: a fighter is answered too when its destination is not a figure that can move away (a door, a
            -- building part): the same failed search from the same place tells it nothing new. Toward a figure it is
            -- asked for real, as before (V-834).
            local okd, figure = pcall(function() return dst:get_component('stonehearth:ai') ~= nil end)
            if not (_fighter_answers and okd and not figure) then
               _c.answer_combat_skips = _c.answer_combat_skips + 1
               return
            end
            _c.answers_fighter = _c.answers_fighter + 1
         end
      end
      Memo.answered(eid, did, Memo.key(eid, from, did, to), Memo.now(), from, to, src)
      _c[kind] = _c[kind] + 1
      hit = true
      if not V784._cell_active and _c.answer_delivered == 0 then
         _c.answer_delivered = 1
         local age = rnow - (src.rt or rnow)
         pcall(function()
            log:always('V1134 DELIVERED #1 a path search that had failed %.1f real s earlier from the same place to the same target was answered without being run again', age)
         end)
      end
   end)
   if not ok then _c.memo_faults = _c.memo_faults + 1; return false end
   return hit
end
V784._memo_answer = _memo_answer
V784._set_answer = function(on) _answer_on = on == true; Memo.valid_on = _answer_on end
V784._set_fighter_answers = function(on) _fighter_answers = on == true end
V784._set_failures_only = function(on) _failures_only = on == true end

-- V-1137: the path this searcher found to this destination a moment ago (lib/path_solved.lua), made to start where
-- the search would start, or nil: when off, when nothing is remembered, when the start is not on or beside that
-- path, and on any unreadable field. On nil the search runs.
local Solved = require 'lib.path_solved'
local _solved_on = false
local _solved_ops = {
   -- what stock ReserveEntityDestination:start requires of a path's point of interest when the walker arrives
   -- (reserve_entity_destination.lua:46-71): inside the destination's region and outside its reserved region. A
   -- destination without a region has no point that can be taken.
   open = function(dst, poi)
      if dst:get_component('destination') == nil then return true end
      local inside = radiant.entities.point_in_destination_region(dst, poi)
      if inside == nil then return true end
      if not inside then return false end
      return not radiant.entities.point_in_destination_reserved(dst, poi)
   end,
   subset = function(path, i, j) return _radiant.sim.create_path_subset(path, i, j) end,
   -- stock FollowPath's intercept path (follow_path.lua:427-432); nil when something is in the way
   straight = function(entity, from, to)
      return _radiant.sim.create_direct_path_finder(entity)
                        :set_start_location(from)
                        :set_end_location(to)
                        :set_allow_incomplete_path(false)
                        :set_reversible_path(false)
                        :get_path()
   end,
   join = function(list) return _radiant.sim.combine_paths(list) end,
}
-- V-1306: the body of _solved_answer's guarded step; the remembered path or nil (same order as the closure below)
local function _solved_answer_of(kind, entity, from, dst)
   if not (dst and dst:is_valid()) then return nil end
   local to = radiant.entities.get_world_grid_location(dst)
   if to == nil then return nil end
   local p, how, age = Solved.lookup(entity:get_id(), from, dst:get_id(), to, radiant.get_realtime(), _solved_ops, entity, dst)
   if p == nil then return nil end
   _c[kind] = _c[kind] + 1
   if not V784._cell_active and _c.solved_delivered == 0 then
      _c.solved_delivered = 1
      pcall(log.always, log, 'V1137 DELIVERED #1 a path search toward a target this searcher had found a path to %.1f real s earlier was answered from that path (%s) without being run again', age, how)
   end
   return p
end

local function _solved_answer(kind, entity, from, dst)
   if not _solved_on then return nil end
   if V784.lean then
      _c.lean = _c.lean + 1
      local okl, known = pcall(_solved_answer_of, kind, entity, from, dst)
      if not okl then _c.solved_faults = _c.solved_faults + 1; return nil end
      return known
   end
   local path
   local ok = pcall(function()
      if not (dst and dst:is_valid()) then return end
      local to = radiant.entities.get_world_grid_location(dst)
      if to == nil then return end
      local p, how, age = Solved.lookup(entity:get_id(), from, dst:get_id(), to, radiant.get_realtime(), _solved_ops, entity, dst)
      if p == nil then return end
      path = p
      _c[kind] = _c[kind] + 1
      if not V784._cell_active and _c.solved_delivered == 0 then
         _c.solved_delivered = 1
         pcall(function()
            log:always('V1137 DELIVERED #1 a path search toward a target this searcher had found a path to %.1f real s earlier was answered from that path (%s) without being run again', age, how)
         end)
      end
   end)
   if not ok then _c.solved_faults = _c.solved_faults + 1; return nil end
   return path
end
V784._solved_answer = _solved_answer
V784.solved = Solved
V784._set_solved = function(on) _solved_on = on == true end

-- V-870 (nil unless patches/v870_farhold installed it): true when the search would start toward a held far area
V784.far_hold = nil
-- a held start counts as an exhaustion for the attempt's backoff only up to this count (count*50 ms .. 2*count*50 ms):
-- held starts are cheap and frequent, and the count stays with a reused action instance into its next destination
V784.FAR_HOLD_MAX_COUNT = 4
local function _far_held(entity, from, dst)
   local f = V784.far_hold
   if f == nil then return false end
   local ok, held = pcall(f, entity, from, dst)
   return ok and held == true
end

local function _receipt(fmt, v)
   if V784._cell_active or _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function() log:always(fmt, v) end)
end

local function _book_memo(kind, w)
   _c[kind] = _c[kind] + 1
   _c.memo_wait_s = _c.memo_wait_s + w
   _receipt('V784 DELIVERED #1 a path search that had just failed from the same place to the same target waited %s before it was asked again',
      string.format(Memo.real_time() and '%.1f real s' or '%.0f game s', w))
end

-- V-1049: per instance, destination id -> { due = real time (s) at which the wait is over, n = the count it was
-- computed for }. Returns the wait still to serve (ms): w for a new wait, the rest of a wait that was cut short, 0
-- when its time has passed. The entry goes when the search starts (below) or with the bank at DUE_CAP entries.
local _due_on = false
local _dead_check = true   -- control bit mods.aoc.v784_dead_check=false: the deferred start skips the check (the defect)
function V784.dead_check() return _dead_check end
local DUE_CAP = 64
local function _due_wait(self, dst, n, w)
   local id = dst:get_id()
   local bank = rawget(self, '_aoc_v1049_due')
   if bank == nil then
      bank = {}
      rawset(self, '_aoc_v1049_due', bank)
      rawset(self, '_aoc_v1049_n', 0)
   end
   local now = radiant.get_realtime()
   local e = bank[id]
   if e ~= nil and e.n == n then
      local left = (e.due - now) * 1000
      if left > w - 1 then return w end   -- nothing waited yet (within the clock's rounding)
      if left <= 0 then
         _c.due_served = _c.due_served + 1
         _c.due_saved_ms = _c.due_saved_ms + w
         left = 0
      else
         _c.due_resumed = _c.due_resumed + 1
         _c.due_saved_ms = _c.due_saved_ms + (w - left)
      end
      if not V784._cell_active and _c.due_delivered == 0 then
         _c.due_delivered = 1
         pcall(function() log:always('V1049 DELIVERED #1 a path wait that its parent had cut short was not started over: %d of %d ms were already waited', math.floor(w - left), math.floor(w)) end)
      end
      return left
   end
   if e == nil then
      local k = rawget(self, '_aoc_v1049_n') + 1
      if k > DUE_CAP then
         bank = {}
         rawset(self, '_aoc_v1049_due', bank)
         k = 1
      end
      rawset(self, '_aoc_v1049_n', k)
   end
   bank[id] = { due = now + w / 1000, n = n }
   return w
end
local function _due_clear(self, dst)
   local bank = rawget(self, '_aoc_v1049_due')
   if bank == nil or dst == nil then return end
   local id = dst:get_id()
   if bank[id] ~= nil then
      bank[id] = nil
      rawset(self, '_aoc_v1049_n', rawget(self, '_aoc_v1049_n') - 1)
   end
end
V784._due = function(self) return rawget(self, '_aoc_v1049_due'), rawget(self, '_aoc_v1049_n') end

local function _book_wait(w)
   _c.waited = _c.waited + 1
   _c.wait_ms = _c.wait_ms + w
   if w > _c.max_wait_ms then _c.max_wait_ms = w end
   _receipt('V784 DELIVERED #1 a path search to a reachable entity waited %d ms after repeated exhausted searches before it was asked again', math.floor(w))
end

-- arms fn in the action's slot; the callback runs fn only while it is that slot's current wait and the action still
-- thinks with the same ai and destination
local function _arm(self, slot, ai, make_timer, fn)
   local tok = {}
   self._aoc_v784_tok = tok
   local timer
   timer = make_timer(function()
      if rawget(self, '_aoc_v784_tok') ~= tok or (timer ~= nil and rawget(self, slot) ~= timer) then
         _c.stale_fire = _c.stale_fire + 1
         return
      end
      self[slot] = nil
      self._aoc_v784_tok = nil
      if not self._thinking or not self._destination or not rawequal(self._ai, ai) then return end
      fn()
   end)
   self[slot] = timer
end

function V784._make_fpre_start(orig_start)
   -- the stock module's logger (:18) under the same name, created once as stock does
   local fpre_log = require('lib.quiet_log').wrap(radiant.log.create_logger('find_path_to_reachable_entity'))

   -- replica of start_thinking (:20-85); only the pathfinder start (:78-84) may wait
   return function(self, ai, entity, args)
      if MPGate.latched() or not _active then
         if MPGate.latched() then _c.delegated_mp = _c.delegated_mp + 1 end
         return orig_start(self, ai, entity, args)
      end
      assert(not self._wait_timer)
      assert(not self._pathfinder)
      -- we're suspended, probably
      if not ai.CURRENT.location then
         return
      end
      assert(args.destination)

      self._ai = ai
      self._log = fpre_log
      self._entity = entity
      self._location = ai.CURRENT.location
      self._destination = args.destination
      self._ready = false
      self._thinking = true
      if PerDst.on() then
         -- before the memo branch too, so an exhaustion after a memo wait is booked to this destination
         if not pcall(PerDst.swap, self, '_aoc_v784_exhausted', self._destination) then
            _c.dst_faults = _c.dst_faults + 1
         end
      end

      ai:unprotect_argument(self._destination)

      self._destroy_listener = radiant.events.listen_once(self._destination, 'radiant:entity:pre_destroy', self, self._on_destination_destroyed)

      if not radiant.entities.exists(self._destination) then
         self:_on_destination_destroyed()
         return
      end

      local on_success = function (path)
         if not self._thinking or self._ready then
            return
         end

         if not radiant.entities.exists(self._destination) then
            self:_on_destination_destroyed()
            return
         end

         ai:protect_argument(self._destination)

         self._aoc_v784_exhausted = 0
         _c.solved = _c.solved + 1
         -- V-1141: stock evaluates both texts for a row only a spam-level log writes (:62-64)
         if V784._text_wanted(self) then
            self._log:spam('found solution: from %s to %s',
                                       tostring(path:get_start_point()),
                                       tostring(path))
         else
            _c.texts_skipped = _c.texts_skipped + 1
         end
         self:_cleanup()

         self._ready = true
         ai:set_think_output({ path = path })
      end

      local on_exhausted = function()
         self._aoc_v784_exhausted = (self._aoc_v784_exhausted or 0) + 1
         _c.exhausted = _c.exhausted + 1
         self._log:info('aborting search because exhausted')
         self:_cleanup()
         ai:reject('search exhausted looking for entity!')
      end

      local location = ai.CURRENT.location
      local function start_pathfinder()
         -- A destination that died during a wait: stock starts at once and checks it there (:44-47); the deferred start
         -- checks it the same way, or the pathfinder's get_id throws on the dead reference (players 0.98.7/0.99.3).
         if _dead_check and not radiant.entities.exists(self._destination) then
            _c.dead_destination = _c.dead_destination + 1
            self:_on_destination_destroyed()
            return
         end
         if _due_on then pcall(_due_clear, self, self._destination) end   -- V-1049: the wait is served
         if _memo_answer('answers_fpre', entity, location, self._destination) then
            -- V-1134: the same query is known to fail; on_exhausted (above) without the search
            self._aoc_v784_exhausted = (self._aoc_v784_exhausted or 0) + 1
            self._log:info('aborting search because exhausted')
            self:_cleanup()
            ai:reject('search exhausted looking for entity!')
            return
         end
         local known = _solved_answer('solved_fpre', entity, location, self._destination)
         if known ~= nil then
            -- V-1137: the path found a moment ago answers; on_success (above) without the search. It arrives as a
            -- search result does, from a timer on a later tick and never inside the call that asked: an answer given
            -- inside start_thinking ran the whole chain of actions behind it in one nested call.
            _arm(self, '_wait_timer', ai, function(cb)
               return radiant.set_realtime_timer('FindPathToReachableEntity remembered path', 0, cb)
            end, function()
               on_success(known)
            end)
            return
         end
         self._log:info('starting pathfinder to %s', self._destination)
         self._pathfinder = self._entity:add_component('stonehearth:pathfinder')
                                          :find_path_to_entity(location,
                                                               self._destination,
                                                               on_success,
                                                               on_exhausted,
                                                               true)
      end

      _c.starts = _c.starts + 1
      if _far_held(entity, location, self._destination) then
         -- V-870: the destination's area is held for far searches; the exhausted answer without a search, its count
         -- capped at FAR_HOLD_MAX_COUNT
         local n = self._aoc_v784_exhausted or 0
         if n < V784.FAR_HOLD_MAX_COUNT then self._aoc_v784_exhausted = n + 1 end
         self:_cleanup()
         ai:reject('search exhausted looking for entity!')
         return
      end
      -- the same-query memo first (memo clock), then the instance backoff (real time, as FindPathToEntity)
      local mw = _memo_wait(entity, location, self._destination)
      if mw > 0 then
         _book_memo('memo_fpre', mw)
         _arm(self, '_wait_timer', ai, function(cb)
            return Memo.set_timer('FindPathToReachableEntity same-place wait', mw, cb)
         end, function()
            _c.memo_fired = _c.memo_fired + 1
            start_pathfinder()
         end)
         return
      end
      local w = _fpre_on and V784.wait_ms(self._aoc_v784_exhausted or 0, entity and entity:get_id()) or 0
      if w > 0 and _due_on then
         -- V-1049: the rest of a wait an outside stop cut short, not the whole wait again
         local okd, left = pcall(_due_wait, self, self._destination, self._aoc_v784_exhausted or 0, w)
         if okd then w = left else _c.dst_faults = _c.dst_faults + 1 end
      end
      if w <= 0 then
         _c.immediate = _c.immediate + 1
         start_pathfinder()
         return
      end
      _book_wait(w)
      _arm(self, '_wait_timer', ai, function(cb)
         return radiant.set_realtime_timer('FindPathToReachableEntity start_thinking', w, cb)
      end, function()
         _c.wait_fired = _c.wait_fired + 1
         start_pathfinder()
      end)
   end
end

-- pass-through recorder on the live AStarSearch terminals: an exhausted single-destination search is recorded before
-- its callbacks run, a solved destination clears its pair before its callbacks run
function V784._make_recorder(o_add, o_solved, o_ex)
   local add = function(self, dst, solved_cb, exhausted_cb)
      if _active and not MPGate.latched() then
         -- V-1134: the destination is asked for (again); an earlier solve toward it no longer speaks for this query
         pcall(function()
            local s = rawget(self, '_aoc_v784_solved')
            if s then s[dst:get_id()] = nil end
         end)
      end
      local r = o_add(self, dst, solved_cb, exhausted_cb)
      if _active and not MPGate.latched() then
         pcall(function()
            local info = self._destinations[dst:get_id()]
            if info then info._aoc_v784_dst = dst end
         end)
      end
      return r
   end
   local ex = function(self, ...)
      if _active and not MPGate.latched() then
         local ok = pcall(function()
            local id, info = next(self._destinations)
            if id == nil then return end
            if next(self._destinations, id) ~= nil then _c.memo_multi = _c.memo_multi + 1; return end
            -- V-1134: this callback comes for nearly every search, not only for one that ran out: the engine also
            -- calls it from inside the removal of a search's last destination (stock remove_destination :78, after
            -- the caller's callbacks were taken out at :72-75), which is how every solved or stopped search ends. A
            -- failure is an exhaustion somebody still listens for, of a search that has not solved toward the
            -- destination.
            local done = rawget(self, '_aoc_v784_solved')
            local heard = type(info.exhausted_cbs) == 'table' and next(info.exhausted_cbs) ~= nil
            local failed = heard and not (done and done[id])
            if not heard then _c.memo_echo = _c.memo_echo + 1
            elseif not failed then _c.memo_after_solve = _c.memo_after_solve + 1 end
            if not failed and _failures_only then
               -- V-1136: no search ran out, so nothing is booked: no wait for the next search of this pair, and
               -- nothing for the memo's observers (V-852, V-870, V-831) to count as an exhaustion. Decided before
               -- the clock, worker and place are read (Codex G-1408: 48 445 such ends in a 105-citizen session).
               _c.memo_not_booked = _c.memo_not_booked + 1
               return
            end
            local now = Memo.now()
            local eid = self._entity:get_id()
            local dst = info._aoc_v784_dst
            local to = (dst and dst:is_valid()) and radiant.entities.get_world_grid_location(dst) or nil
            -- V-1137: a real failure toward the destination ends what was remembered of a path to it
            if failed and _solved_on then Solved.forget(eid, id) end
            Memo.record(eid, id, Memo.key(eid, self._start_location, id, to), now, self._start_location, to, failed)
            _c.memo_records = _c.memo_records + 1
         end)
         if not ok then _c.memo_faults = _c.memo_faults + 1 end
      end
      return o_ex(self, ...)
   end
   local solved = function(self, path, ...)
      if _active and not MPGate.latched() then
         local ok = pcall(function()
            local eid, dst = self._entity:get_id(), path:get_destination()
            -- V-1134: this search has solved toward the destination (until it is asked for again)
            local done = rawget(self, '_aoc_v784_solved')
            if done == nil then done = {}; rawset(self, '_aoc_v784_solved', done) end
            done[dst:get_id()] = true
            if #Memo.solved_observers > 0 or _solved_on then
               local to = dst:is_valid() and radiant.entities.get_world_grid_location(dst) or nil
               -- V-870: who solved toward where, before the pair is cleared
               if #Memo.solved_observers > 0 then Memo.notify_solved(eid, dst:get_id(), self._start_location, to) end
               -- V-1137: the path a real search found is remembered (answers are never recorded, so they renew nothing)
               if _solved_on and to ~= nil then
                  Solved.record(eid, dst:get_id(), self._start_location, to, path, radiant.get_realtime())
               end
            end
            Memo.clear_pair(eid, dst:get_id())
            _c.memo_clears = _c.memo_clears + 1
         end)
         if not ok then _c.memo_faults = _c.memo_faults + 1 end
      end
      return o_solved(self, path, ...)
   end
   return add, solved, ex
end

-- V-1182: true when this start is held (the slot is armed and the caller returns); false when it goes on now
local function _hold(self, ai)
   if not _hold_on or self._is_future then return false end
   local ok, walking = pcall(_walking, self._entity)
   local h = rawget(self, '_aoc_v1182')
   if not ok or not walking then
      if h ~= nil then
         self._aoc_v1182 = nil
         _c.hold_walk_end = _c.hold_walk_end + 1
         if not V784._cell_active and _c.hold_delivered == 0 then
            _c.hold_delivered = 1
            log:always('V1182 DELIVERED #1 a path search asked for while its figure walked with something else waited %.1f real s and ran once when the walk had ended',
               radiant.get_realtime() - h.t0)
         end
      end
      return false
   end
   local okf, fighting = pcall(_fighting, self._entity)
   if okf and fighting then
      self._aoc_v1182 = nil
      return false
   end
   local okd, id, eid = pcall(function() return self._destination:get_id(), self._entity:get_id() end)
   if not okd then return false end
   local now = radiant.get_realtime()
   if h == nil or h.id ~= id then
      h = { id = id, t0 = now }
      self._aoc_v1182 = h
      _c.hold_begun = _c.hold_begun + 1
   end
   if now - h.t0 >= V784.HOLD_CAP_S then
      self._aoc_v1182 = nil
      _c.hold_capped = _c.hold_capped + 1
      return false
   end
   _c.holds = _c.holds + 1
   -- one timer, for what is left of the cap; the walk's end releases the search before it (V784._walk_ended)
   local left_ms = math.max(0, (V784.HOLD_CAP_S - (now - h.t0)) * 1000)
   _arm(self, '_timer', ai, function(cb)
      return radiant.set_realtime_timer('FindPathToEntity walk hold', left_ms, cb)
   end, function()
      -- the live function again: the cap has run out, or the figure stands
      return self:_start_pathfinder(ai)
   end)
   h.timer, h.ai = rawget(self, '_timer'), ai
   local list = _held[eid]
   if list == nil then
      list = setmetatable({ n = 0 }, { __mode = 'v' })
      _held[eid] = list
   end
   local listed = false
   for i = 1, list.n do
      if list[i] == self then listed = true; break end
   end
   if not listed then
      list.n = list.n + 1
      list[list.n] = self
   end
   return true
end

-- V-1182: the figure's walk has ended. Every search still held for it starts in the next loop (asynchronously, as
-- stock starts every search, find_path_to_entity.lua:52-57), in the order the searches were held. A hold whose
-- action stopped thinking, or whose slot now carries another timer, is left alone.
function V784._walk_ended(entity)
   local ok, eid = pcall(function() return entity:get_id() end)
   if not ok then return end
   local list = _held[eid]
   if list == nil then return end
   _held[eid] = nil
   for i = 1, list.n do
      local action = list[i]
      local h = action and rawget(action, '_aoc_v1182')
      if h ~= nil and h.timer ~= nil and rawget(action, '_timer') == h.timer and action._thinking then
         local ai = h.ai
         pcall(function() h.timer:destroy() end)
         _c.hold_released = _c.hold_released + 1
         _arm(action, '_timer', ai, function(cb)
            return radiant.set_realtime_timer('FindPathToEntity walk ended', 0, cb)
         end, function()
            return action:_start_pathfinder(ai)
         end)
         h.timer = rawget(action, '_timer')
      end
   end
end

-- FindPathToEntity: the live _start_pathfinder waits out the memo first, in stock's own backoff slot _timer
function V784._make_fpe_spf(o_spf)
   return function(self, ai)
      if not _active or MPGate.latched() then
         return o_spf(self, ai)
      end
      if not self._timer and _far_held(self._entity, self._location, self._destination) then
         -- V-870: the destination's area is held for far searches; the exhausted terminal of stock :101-111 without a
         -- search (count up to FAR_HOLD_MAX_COUNT, reject)
         local n = self._search_exhausted_count or 0
         if n < V784.FAR_HOLD_MAX_COUNT then self._search_exhausted_count = n + 1 end
         ai:set_debug_progress(string.format('search exhausted (count:%d)!', self._search_exhausted_count))
         ai:reject('search exhausted looking for entity!')
         return
      end
      if self._timer then
         return o_spf(self, ai)
      end
      -- V-1182: not while the figure walks with something else
      if _hold(self, ai) then return end
      -- V-1134: the exhausted terminal of stock :85-89 (the same three statements in AOC's V-452 form) without the
      -- search, for a query that is known to fail
      local function search_or_answer()
         if _memo_answer('answers_fpe', self._entity, self._location, self._destination) then
            self._search_exhausted_count = (self._search_exhausted_count or 0) + 1
            ai:set_debug_progress(string.format('search exhausted (count:%d)!', self._search_exhausted_count))
            ai:reject('search exhausted looking for entity!')
            return
         end
         local known = self._thinking and _solved_answer('solved_fpe', self._entity, self._location, self._destination) or nil
         if known ~= nil then
            -- on a later tick, as a search result arrives (see the replica above); the slot is stock's own backoff
            -- slot, which stop_thinking destroys
            _arm(self, '_timer', ai, function(cb)
               return radiant.set_realtime_timer('FindPathToEntity remembered path', 0, cb)
            end, function()
               V784._fpe_solved(self, ai, known)
            end)
            return
         end
         return o_spf(self, ai)
      end
      local mw = _memo_wait(self._entity, self._location, self._destination)
      if mw <= 0 then
         return search_or_answer()
      end
      _book_memo('memo_fpe', mw)
      -- V-834 census hook (nil unless patches/v834_census installed it)
      if V784._on_memo then pcall(V784._on_memo, 'fpe', self._entity, self._destination, mw) end
      _arm(self, '_timer', ai, function(cb)
         return Memo.set_timer('FindPathToEntity same-place wait', mw, cb)
      end, function()
         _c.memo_fired = _c.memo_fired + 1
         local a0 = _c.answers_fpe
         search_or_answer()
         if _c.answers_fpe ~= a0 then _c.answers_after_wait = _c.answers_after_wait + 1 end
      end)
   end
end

-- V-1137: FindPathToEntity's solved terminal (stock find_path_to_entity.lua:64-82, the same statements in AOC's
-- V-452 form :83-98) for a path that was not searched for. The V-452 form counts its attempts; the count moves on
-- here too, so a terminal still queued from an earlier attempt stays stale.
function V784._fpe_solved(self, ai, path)
   if self._sperf_v452_gen ~= nil then self._sperf_v452_gen = self._sperf_v452_gen + 1 end
   self._search_exhausted_count = 0
   if V784._text_wanted(self) then
      local msg = string.format('found solution: from(%s) to (%s) (count:%d)',
                                 tostring(path:get_start_point()),
                                 tostring(path),
                                 self._search_exhausted_count)
      self._log:spam(msg)
      ai:set_debug_progress(msg)
   else
      -- V-1141: nobody reads the long text (see patches/v452_fix.lua)
      _c.texts_skipped = _c.texts_skipped + 1
      ai:set_debug_progress('found solution')
   end

   self._log:debug('calling cleanup from success fn')
   self:_cleanup()
   self._destination = nil

   if self._ready then
      ai:clear_think_output()
   end
   ai:set_think_output({ path = path })
end

-- V-1137: the pathfinder component's set_mover (stock pathfinder_component.lua:312-315) is called with the mover
-- when a follow-path walk starts (follow_path_action.lua:172, ACE's run :137) and with nil when it stops. A walk
-- that starts uses up the remembered path that ends where it ends (lib/path_solved.lua walk_started).
function V784._make_set_mover(o_set)
   return function(self, mover)
      if mover == nil and _hold_on and next(_held) ~= nil and not MPGate.latched() then
         -- V-1182: the mover is gone before the held searches are released
         local r = o_set(self, mover)
         local okw = pcall(V784._walk_ended, self._entity)
         if not okw then _c.solved_faults = _c.solved_faults + 1 end
         return r
      end
      if MPGate.latched() or not _active or not _solved_on or mover == nil then
         return o_set(self, mover)
      end
      local ok = pcall(function()
         local eid = self._entity:get_id()
         if not Solved.has(eid) then return end
         -- the mover's points end on the path's finish point (follow_path.lua:91-97)
         local okp, last = pcall(function()
            local pts = mover:get_path_points()
            return pts[#pts]
         end)
         Solved.walk_started(eid, okp and last or nil)
      end)
      if not ok then _c.solved_faults = _c.solved_faults + 1 end
      return o_set(self, mover)
   end
end

local PFC_PATH = 'stonehearth.components.pathfinder.pathfinder_component'
local PFC_FILE = 'stonehearth/components/pathfinder/pathfinder_component.lua'

local function _install(t)
   local FPRE, FPE, AS, PFC
   t:preflight(function()
      FPRE = radiant.mods.require(FPRE_PATH)
      assert(type(FPRE) == 'table', 'FindPathToReachableEntity missing')
      assert(rawget(FPRE, '_aoc_v784') == nil, 'already patched')
      _pin(rawget(FPRE, 'start_thinking'), 'start_thinking')
      _pin(rawget(FPRE, '_cleanup'), '_cleanup')
      if _memo_on then
         FPE = radiant.mods.require('stonehearth.ai.actions.find_path_to_entity')
         assert(type(FPE) == 'table', 'FindPathToEntity missing')
         FPE = FPE._base_action or FPE
         assert(rawget(FPE, '_aoc_v784') == nil, 'FindPathToEntity already patched')
         _pin(rawget(FPE, 'stop_thinking'), 'fpe_stop_thinking')
         local who = V784.owner(FPE._start_pathfinder, FPE_FILE, { 59, 114 }, { 'v452_fix.lua' })
         assert(who == 'stock' or (who == 'v452_fix.lua' and rawget(FPE, '_sperf_v452') == true),
            'FindPathToEntity._start_pathfinder has an unknown owner')
         V784.fpe_owner = who == 'stock' and 'stock' or 'v452'
         AS = radiant.mods.require('stonehearth.components.pathfinder.astar_search')
         assert(type(AS) == 'table', 'AStarSearch missing')
         assert(rawget(AS, '_aoc_v784') == nil, 'AStarSearch already patched')
         V784.as_owner = {}
         for name, span in pairs(AS_STOCK) do
            local who_as = V784.owner(AS[name], AS_FILE, span, AS_AOC)
            assert(who_as ~= nil, 'AStarSearch.' .. name .. ' has an unknown owner')
            V784.as_owner[name] = who_as
         end
         assert(type(stonehearth.calendar) == 'table' and type(stonehearth.calendar.set_timer) == 'function', 'calendar timers missing')
         -- V-1137's walk seam is its own admission: without it only v1137_fix stays off
         local okp, mod = pcall(radiant.mods.require, PFC_PATH)
         if okp and type(mod) == 'table' and rawget(mod, '_aoc_v1137') == nil
            and V784.owner(rawget(mod, 'set_mover'), PFC_FILE, { 312, 315 }, {}) == 'stock' then
            PFC = mod
         end
      end
   end)
   t:mut(FPRE, 'start_thinking', V784._make_fpre_start(rawget(FPRE, 'start_thinking')))
   t:sentinel(FPRE, '_aoc_v784', true)
   if _memo_on then
      t:mut(FPE, '_start_pathfinder', V784._make_fpe_spf(FPE._start_pathfinder))
      t:sentinel(FPE, '_aoc_v784', true)
      local add, solved, ex = V784._make_recorder(AS.add_destination, AS._on_solved, AS._on_exhausted)
      t:mut(AS, 'add_destination', add)
      t:mut(AS, '_on_solved', solved)
      t:mut(AS, '_on_exhausted', ex)
      t:sentinel(AS, '_aoc_v784', true)
      if PFC ~= nil then
         t:mut(PFC, 'set_mover', V784._make_set_mover(rawget(PFC, 'set_mover')))
         t:sentinel(PFC, '_aoc_v1137', true)
         V784.walk_seam = true
      end
   end
   t:fault('after_wraps')
   if _memo_on then
      -- last: nothing after it can fail before the commit
      V784._sweeper = radiant.set_realtime_interval('v784 path memo sweep', 60000, function()
         pcall(function() Memo.sweep(Memo.now()) end)
         pcall(function() Solved.sweep(radiant.get_realtime()) end)
      end)
   end
end

function V784.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v784_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   local v1049 = radiant.util.get_config('v1049_fix', true)
   if radiant.util.get_config('v784_fix', true) == false then
      log:always('PATCH v784_fix SKIPPED (kill switch mods.aoc.v784_fix=false)')
      log:always('PATCH v1049_fix SKIPPED (kill switch mods.aoc.v784_fix=false: no path wait to keep)')
      return
   end
   _fpre_on = radiant.util.get_config('v784_fpre_backoff', true) ~= false
   _dead_check = radiant.util.get_config('v784_dead_check', true) ~= false
   _memo_on = radiant.util.get_config('v784_memo', true) ~= false
   -- V-840: game time by default since 0.92.0; v830_fix=true restores 0.91's real-time waits
   Memo.use_real_time(radiant.util.get_config('v830_fix', false) == true)
   if not (_fpre_on or _memo_on) then
      log:always('PATCH v784_fix SKIPPED (v784_fpre_backoff=false and v784_memo=false)')
      log:always('PATCH v1049_fix SKIPPED (kill switch: both v784 parts are off, no path wait to keep)')
      return
   end
   local ok, err = TXN.run('v784_fix', _install)
   if ok then _active = true end
   if not ok then
      log:always('PATCH v1049_fix SKIPPED err=v784_fix is not installed')
   elseif not _fpre_on then
      log:always('PATCH v1049_fix SKIPPED (kill switch: v784_fpre_backoff=false, no path wait to keep)')
   elseif v1049 == false then
      log:always('PATCH v1049_fix SKIPPED (kill switch mods.aoc.v1049_fix=false)')
   else
      _due_on = true
      log:always('PATCH v1049_fix INSTALLED (inside v784: a path wait that its parent cut short is not started over at the next offer; the time already waited counts)')
   end
   log:always('PATCH v784_fix %s', ok and string.format('INSTALLED (retry policy: fpre_backoff=%s memo=%s; FindPathToEntity owner %s; AStarSearch owners %s; MP delegates to stock)',
         tostring(_fpre_on), tostring(_memo_on), tostring(V784.fpe_owner or '-'),
         V784.as_owner and string.format('%s/%s/%s', tostring(V784.as_owner.add_destination), tostring(V784.as_owner._on_solved), tostring(V784.as_owner._on_exhausted)) or '-')
      or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v784', _c) end)
      -- V-1141: its row is logged by patches/v452_fix.lua; this module's own solved terminals follow the same switch
      V784._set_lean_text(radiant.util.get_config('v1141_fix', true) ~= false)
   end
   if ok and _memo_on then
      Memo.fast = radiant.util.get_config('v1142_fix', true) ~= false
      log:always('PATCH v1142_fix %s', Memo.fast
         and 'INSTALLED (inside v784: a question to the path memo about a searcher it has no record of is answered without reading places or building a key)'
         or 'SKIPPED (kill switch mods.aoc.v1142_fix=false: every question builds its key)')
      Memo.lean = radiant.util.get_config('v1305_fix', true) ~= false
      V784.lean = radiant.util.get_config('v1306_fix', true) ~= false
      log:always('PATCH v1306_memoask %s', V784.lean
         and 'INSTALLED (inside v784: the memo wait, the failed-query answer and the solved-path answer read through fixed functions, no closure per search start)'
         or 'SKIPPED (kill switch mods.aoc.v1306_fix=false)')
      log:always('PATCH v1305_memo %s', Memo.lean
         and 'INSTALLED (inside v784: the path memo builds its keys and cells through fixed functions, no closure per key)'
         or 'SKIPPED (kill switch mods.aoc.v1305_fix=false)')
   end
   if ok and _memo_on then
      log:always('PATCH v830_fix %s', Memo.real_time()
         and string.format('INSTALLED (same-query path memo waits real time: %d s doubling to %d s)', Memo.BASE_S, Memo.CAP_S)
         or string.format('SKIPPED (default off since 0.92.0, V-840: memo waits game time, %d s doubling to %d s; v830_fix=true for real time)', Memo.BASE_S, Memo.CAP_S))
      V784.combat_exempt = radiant.util.get_config('v834_fix', true) ~= false
      log:always('PATCH v834_fix %s', V784.combat_exempt
         and 'INSTALLED (inside v784: a path search of an entity with a live combat target is not held by the same-query memo; asked again at once as stock)'
         or 'SKIPPED (kill switch mods.aoc.v834_fix=false)')
      Memo.NEAR_R = radiant.util.get_config('v836_fix', true) ~= false and V784.NEAR_R or 0
      log:always('PATCH v836_fix %s', Memo.NEAR_R > 0
         and string.format('INSTALLED (inside v784: the memo also waits out an exhaustion from a start within %d blocks toward the same destination cell, doubling across that area)', Memo.NEAR_R)
         or 'SKIPPED (kill switch mods.aoc.v836_fix=false)')
      V784._set_answer(radiant.util.get_config('v1134_fix', true) ~= false)
      log:always('PATCH v1134_fix %s', _answer_on
         and string.format('INSTALLED (inside v784: a path search that really failed is not run again from the same place to the same target for %d real s, doubling to %d s; it gets its exhausted answer at once after the same waits as before)', Memo.VALID.base, Memo.VALID.cap)
         or 'SKIPPED (kill switch mods.aoc.v1134_fix=false: the memo waits and then runs the same search again)')
      V784._set_fighter_answers(_answer_on and radiant.util.get_config('v1135_fix', true) ~= false)
      log:always('PATCH v1135_fix %s', _fighter_answers
         and 'INSTALLED (inside v784: a fighter whose path search to a thing that cannot move away, a door or a building part, really failed is answered from that failure too; toward a figure it searches every time as before)'
         or (_answer_on and 'SKIPPED (kill switch mods.aoc.v1135_fix=false: anyone with a combat target searches every time)'
            or 'SKIPPED (v1134_fix is off: no failure is answered)'))
      V784._set_failures_only(radiant.util.get_config('v1136_fix', true) ~= false)
      log:always('PATCH v1136_fix %s', _failures_only
         and 'INSTALLED (inside v784: the path memo books an exhaustion only when a search really ran out; the callback that ends every solved or stopped search is no longer booked)'
         or 'SKIPPED (kill switch mods.aoc.v1136_fix=false: every exhausted callback is booked, also after solved and stopped searches)')
      local engine_ok = type(_radiant.sim.create_path_subset) == 'function' and type(_radiant.sim.combine_paths) == 'function'
         and type(_radiant.sim.create_direct_path_finder) == 'function'
      V784._set_solved(engine_ok and V784.walk_seam == true and radiant.util.get_config('v1137_fix', true) ~= false)
      log:always('PATCH v1137_fix %s', _solved_on
         and string.format('INSTALLED (inside v784: for %d real s after a path search found its way, the same searcher asking for a path to the same target from that place, from a cell on that path or from a cell within %d blocks of it gets that path without a new search; a walk uses the path up)', Solved.TTL_S, Solved.NEAR)
         or (not engine_ok and 'SKIPPED (the engine has no path subset, join or straight path call: every path search runs)'
            or V784.walk_seam ~= true and 'SKIPPED (the pathfinder component\'s set_mover is not the stock one: every path search runs)'
            or 'SKIPPED (kill switch mods.aoc.v1137_fix=false: every path search runs)'))
      local hold_wanted = radiant.util.get_config('v1182_fix', false) == true
      V784._set_hold(hold_wanted and V784.walk_seam == true, tonumber(radiant.util.get_config('v1182_hold_s', V784.HOLD_CAP_S)))
      log:always('PATCH v1182_fix %s', hold_wanted and not _hold_on
         and 'SKIPPED (the pathfinder component\'s set_mover is not the stock one: the end of a walk cannot be seen, so nothing is held)'
         or _hold_on
         and string.format('INSTALLED (inside v784: a path search asked for from where a figure stands while it walks with something else waits until the walk has ended, at most %.1f real s; a figure with a combat target and a search from a place ahead are not held)', V784.HOLD_CAP_S)
         or 'SKIPPED (off by default: it changes when a figure\'s next errand is ready; mods.aoc.v1182_fix=true holds path searches while the figure walks with something else)')
      -- in both legs of a test pair: how many of the memo's records were failures
      if radiant.util.get_config('benchmark', false) == true then
         radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
            pcall(function()
               -- callbacks = every exhausted callback with one destination; failures = those that were a search
               -- running out; booked = those the memo recorded (all of them without v1136_fix)
               local callbacks = _c.memo_records + _c.memo_not_booked
               log:always('V1134 SUMMARY answers_fpe=%d answers_fpre=%d after_wait=%d combat_skips=%d answers_fighter=%d callbacks=%d of_them_failures=%d removal_echoes=%d after_solve=%d booked=%d not_booked=%d memo_waits=%d faults=%d',
                  _c.answers_fpe, _c.answers_fpre, _c.answers_after_wait, _c.answer_combat_skips, _c.answers_fighter, callbacks,
                  callbacks - _c.memo_echo - _c.memo_after_solve, _c.memo_echo, _c.memo_after_solve, _c.memo_records, _c.memo_not_booked,
                  _c.memo_fpe + _c.memo_fpre, _c.memo_faults)
               -- V-1142: questions answered for a searcher without entries (here and in the admission wrapper), and
               -- V-1141's skipped texts in this module's own solved terminals
               local admit_fast = 0
               pcall(function()
                  local VA = require 'patches.v784_admit'   -- not a tail call: env.lua resolves the mod from this frame
                  admit_fast = VA.counters.fast or 0
               end)
               log:always('V1142 SUMMARY memo_fast=%d admit_fast=%d texts_skipped=%d', _c.memo_fast, admit_fast, _c.texts_skipped)
               -- V-1137: searches answered from a remembered path, by how the path was made to fit the start
               local s = Solved.counters
               log:always('V1137 SUMMARY answers_fpe=%d answers_fpre=%d from_start=%d on_path=%d near=%d near_no_straight=%d no_subset=%d records=%d forgotten=%d walked=%d walked_unknown_end=%d poi_closed=%d faults=%d',
                  _c.solved_fpe, _c.solved_fpre, s.from_start, s.on_path, s.near, s.near_no_straight, s.no_subset, s.records, s.forgotten,
                  s.walked, s.walked_unknown_end, s.poi_closed, _c.solved_faults)
            end)
         end)
      end
   else
      log:always('PATCH v834_fix SKIPPED (v784 memo not active: nothing to exempt)')
      log:always('PATCH v836_fix SKIPPED (v784 memo not active)')
      log:always('PATCH v1134_fix SKIPPED (v784 memo not active: nothing is known to fail)')
      log:always('PATCH v1137_fix SKIPPED (v784 memo not active: no found path is remembered)')
      log:always('PATCH v1182_fix SKIPPED (v784 memo not active: the search start is not wrapped)')
   end
end

V784._set_active = function(on) _active = on == true end
-- V-1182: the switch and the longest hold in real seconds (the cells and the A/B measurement turn it at run time)
V784._set_hold = function(on, cap_s)
   _hold_on = on == true
   if not _hold_on then _held = {} end
   if type(cap_s) == 'number' and cap_s > 0 then V784.HOLD_CAP_S = cap_s end
end
V784._hold_is_on = function() return _hold_on end
V784._set_due = function(on) _due_on = on == true end

return V784
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e3de202f
