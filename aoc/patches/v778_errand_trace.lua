--[[
   V-778 errand lifecycle trace (harness gate mods.aoc.v778_trace, default off; observation only).

   G1160 asks to bind a named player, an eligible worker and a RESTOCK director to the real transition that blocks
   work: errand created -> leased for consideration -> started -> finished / given up / failed, and to count finished
   work, not only starts and cancels. ACE's RestockDirector (stonehearth_ace/services/server/inventory/
   restock_director.lua) owns the pool: take_errand_to_consider (:141-189) leases, try_start_errand (:207-222) starts,
   give_up_on_errand (:191-198), _on_errand_failed (:909-) and finish_errand (:275-308) end an errand, and
   _get_max_errands (:1109-1115) caps the pool.

   Every wrapper calls the original first-class method unchanged and only records: per errand its creation time, lease
   count and last executor, start time and executor, and its end (kind, time); per director its pool size against the
   cap at each generation attempt. Every 60 real seconds, and at the end, one row per director summarises the pool:
   errands alive, of those never leased / leased but never started / started but not ended, the oldest age of each,
   finished/given_up/failed counts in the window and the executors holding the stuck ones. Nothing is changed.
]]

local V778T = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v778t'))
local _installed = false

local function now_ms() return radiant.gamestate.now() end

local function eid(e)
   if e and e.is_valid and e:is_valid() then return e:get_id() end
   return -1
end

function V778T.install(ctx)
   if _installed or ctx ~= 'server' then return end
   if radiant.util.get_config('v778_trace', false) ~= true then return end
   _installed = true
   local ok, err = pcall(function()
      local RD = radiant.mods.require('stonehearth_ace.services.server.inventory.restock_director')
      assert(type(RD) == 'table', 'RestockDirector missing')
      local state = setmetatable({}, { __mode = 'k' })   -- director -> { errands = {id -> rec}, window = counters }
      local function S(self)
         local s = state[self]
         if not s then
            s = { errands = {}, win = { finished = 0, given_up = 0, failed = 0, started = 0, leased = 0, capped = 0 } }
            state[self] = s
         end
         return s
      end
      local function rec(self, id)
         local s = S(self)
         local r = s.errands[id]
         if not r then
            r = { created = now_ms(), leases = 0 }
            s.errands[id] = r
         end
         return r
      end
      local function wrap(name, fn)
         local orig = rawget(RD, name)
         assert(type(orig) == 'function', name .. ' missing')
         RD[name] = function(self, ...)
            return fn(orig, self, ...)
         end
      end
      wrap('take_errand_to_consider', function(orig, self, entity, maybe_id)
         local id, errand, score = orig(self, entity, maybe_id)
         -- a failed take (CR-14): why nothing was offered, read the moment it happened. Leased by another (the same test
         -- as :149), main item unreachable for this worker (_are_reachable, the same call as :153), or free and
         -- reachable; validity is read from ACE's own cache only (_errand_last_validated), never re-validated here
         if not id and not maybe_id and rawget(self, '_director_name') == 'RESTOCK' then
            pcall(function()
               local now = now_ms()
               local s = S(self)
               local f = s.fail_reasons or { takes = 0, leased = 0, unreachable = 0, free = 0, free_unvalidated = 0 }
               s.fail_reasons = f
               f.takes = f.takes + 1
               local lv = rawget(self, '_errand_last_validated') or {}
               for eid_, e in pairs(self._errands or {}) do
                  local ex, exp = rawget(e, 'executor'), rawget(e, 'lease_expiry')
                  if ex and eid(ex) ~= eid(entity) and (not exp or exp > now) then
                     f.leased = f.leased + 1
                  elseif self:_are_reachable(rawget(e, 'main_item'), entity) then
                     f.free = f.free + 1
                     if not rawget(lv, eid_) then f.free_unvalidated = f.free_unvalidated + 1 end
                  else
                     f.unreachable = f.unreachable + 1
                  end
               end
            end)
         end
         if id then
            local r = rec(self, id)
            r.leases = r.leases + 1
            r.lessee = eid(entity)
            r.lessees = r.lessees or {}
            r.lessees[r.lessee] = true
            if not r.item_id and errand and errand.main_item then
               pcall(function()
                  local it = errand.main_item
                  r.item_id = it:get_id()
                  r.item_uri = it:get_uri()
                  local p = radiant.entities.get_world_grid_location(it)
                  r.item_at = p and string.format('%d,%d,%d', p.x, p.y, p.z) or 'none'
                  r.storage_id = errand.storage and errand.storage:is_valid() and errand.storage:get_id() or -1
               end)
            end
            S(self).win.leased = S(self).win.leased + 1
         end
         return id, errand, score
      end)
      wrap('try_start_errand', function(orig, self, entity, id)
         local okS = orig(self, entity, id)
         if okS then
            local r = rec(self, id)
            r.started = now_ms()
            r.executor = eid(entity)
            S(self).win.started = S(self).win.started + 1
         end
         return okS
      end)
      local function ended(self, id, kind)
         local s = S(self)
         if s.errands[id] then s.errands[id] = nil end
         s.win[kind] = s.win[kind] + 1
      end
      wrap('finish_errand', function(orig, self, entity, id)
         local had = self._errands and self._errands[id] ~= nil
         orig(self, entity, id)
         if had then ended(self, id, 'finished') end
      end)
      wrap('give_up_on_errand', function(orig, self, entity, id)
         orig(self, entity, id)
         local r = S(self).errands[id]
         if r then r.given_up = (r.given_up or 0) + 1 end
         S(self).win.given_up = S(self).win.given_up + 1
      end)
      wrap('_on_errand_failed', function(orig, self, id)
         local had = self._errands and self._errands[id] ~= nil
         orig(self, id)
         if had then ended(self, id, 'failed') end
      end)
      wrap('_generate_next_errand', function(orig, self, ...)
         local before = {}
         for id in pairs(self._errands or {}) do before[id] = true end
         local r = orig(self, ...)
         local n = 0
         for id in pairs(self._errands or {}) do
            n = n + 1
            if not before[id] then rec(self, id) end
         end
         local okm, max = pcall(function() return self:_get_max_errands() end)
         if okm and n >= max then S(self).win.capped = S(self).win.capped + 1 end
         return r
      end)

      -- each worker's restock think (CR-14): ACE's ExecuteRestockErrand (stonehearth_ace/ai/actions/
      -- execute_restock_errand_action.lua) takes an errand at start_thinking (:64) or, when none is offered, waits for
      -- the director's next 'errand_available' event (:66-75) and tries again only then. Per worker: the think state
      -- (waiting / holding an errand / started / stopped), since when, and how many takes failed. Observation only.
      local think = {}   -- worker id -> { state, since, take_fails, takes }
      V778T.think = think
      local okp, perr = pcall(function()
         -- the module returns a compound-action factory; the action class is its _base_action
         -- (stonehearth/services/server/ai/compound_action_factory.lua:39), as V-201's census found
         local F = radiant.mods.require('stonehearth_ace.ai.actions.execute_restock_errand_action')
         assert(type(F) == 'table', 'ExecuteRestockErrand not loaded')
         local A = rawget(F, '_base_action') or F
         local function st(entity, kind)
            local id = eid(entity)
            local x = think[id]
            if not x then x = { take_fails = 0, takes = 0 }; think[id] = x end
            if x.state ~= kind then x.state = kind; x.since = now_ms() end
            return x
         end
         local o_think, o_take, o_start, o_stop = rawget(A, 'start_thinking'), rawget(A, '_try_take_errand'), rawget(A, 'start'), rawget(A, 'stop_thinking')
         assert(o_think and o_take and o_start and o_stop, 'ExecuteRestockErrand methods missing')
         -- every start_thinking, so a worker whose restock action thinks at all is seen even before its first take
         A.start_thinking = function(self, ai, entity, ...)
            pcall(function()
               local id = eid(entity)
               if not think[id] then think[id] = { take_fails = 0, takes = 0, state = 'thinking', since = now_ms() } end
               think[id].thinks = (think[id].thinks or 0) + 1
            end)
            return o_think(self, ai, entity, ...)
         end
         A._try_take_errand = function(self, ai, entity, ...)
            local ok = o_take(self, ai, entity, ...)
            pcall(function()
               local x = st(entity, ok and 'holding' or 'waiting')
               if ok then x.takes = x.takes + 1 else x.take_fails = x.take_fails + 1 end
            end)
            return ok
         end
         A.start = function(self, ai, entity, ...)
            pcall(st, entity, 'started')
            return o_start(self, ai, entity, ...)
         end
         A.stop_thinking = function(self, ai, entity, ...)
            pcall(function() if think[eid(entity)] and think[eid(entity)].state ~= 'started' then st(entity, 'stopped') end end)
            return o_stop(self, ai, entity, ...)
         end
      end)
      log:always('V778THINK probe %s', okp and 'installed (ExecuteRestockErrand start_thinking/_try_take_errand/start/stop_thinking)' or ('missing: ' .. tostring(perr)))

      local function report(tag)
         local t = now_ms()
         for self, s in pairs(state) do
            local alive, never, leased_only, running = 0, 0, 0, 0
            local o_never, o_leased, o_running = 0, 0, 0
            local holders = {}
            for id, r in pairs(s.errands) do
               if self._errands and self._errands[id] then
                  alive = alive + 1
                  local age = t - r.created
                  if r.started then
                     running = running + 1
                     o_running = math.max(o_running, t - r.started)
                     holders[#holders + 1] = string.format('%d:%d', id, r.executor or -1)
                  elseif r.leases > 0 then
                     leased_only = leased_only + 1
                     o_leased = math.max(o_leased, age)
                  else
                     never = never + 1
                     o_never = math.max(o_never, age)
                  end
               else
                  s.errands[id] = nil
               end
            end
            local okm, max = pcall(function() return self:_get_max_errands() end)
            -- V-783 carrier: the generator leaves at once while _active_nearby_item_search is set (ACE :747-749); a
            -- search whose done callback already ran (done_cb nil) is a finished search still published as active
            local srch = 'none'
            pcall(function()
               local a = rawget(self, '_active_nearby_item_search')
               if a ~= nil then
                  srch = (type(a) == 'table' and rawget(a, '_done_cb') == nil) and 'done' or 'live'
                  if srch == 'done' then
                     s.done_since = s.done_since or t
                  else
                     s.done_since = nil
                  end
               else
                  s.done_since = nil
               end
            end)
            if srch == 'done' then srch = string.format('done(%ds)', math.floor((t - s.done_since) / 1000)) end
            -- the oldest errands that were leased but never started: their main item and how often they were given up
            local stuck = {}
            for id, r in pairs(s.errands) do
               if not r.started and r.leases > 0 and self._errands and self._errands[id] then stuck[#stuck + 1] = { id = id, r = r } end
            end
            table.sort(stuck, function(a, b) return a.r.created < b.r.created end)
            local parts = {}
            for i = 1, math.min(#stuck, 8) do
               local x = stuck[i]
               local nl = 0
               for _ in pairs(x.r.lessees or {}) do nl = nl + 1 end
               parts[#parts + 1] = string.format('%d:%s#%s@%s to=%s age=%ds leases=%d gave_up=%d workers=%d', x.id, tostring(x.r.item_uri),
                                                 tostring(x.r.item_id), tostring(x.r.item_at), tostring(x.r.storage_id),
                                                 math.floor((t - x.r.created) / 1000), x.r.leases, x.r.given_up or 0, nl)
            end
            if #parts > 0 then
               log:always('V778STUCK %s dir=%s player=%s %s', tag, tostring(self._director_name), tostring(self._player_id), table.concat(parts, ' | '))
            end
            local w = s.win
            log:always('V778TRACE %s dir=%s player=%s pool=%d max=%s never_leased=%d(oldest %dms) leased_not_started=%d(oldest %dms) running=%d(oldest %dms) win finished=%d given_up=%d failed=%d started=%d leased=%d capped=%d search=%s holders=%s',
                       tag, tostring(self._director_name), tostring(self._player_id), alive, okm and tostring(max) or '?', never, o_never,
                       leased_only, o_leased, running, o_running, w.finished, w.given_up, w.failed, w.started, w.leased, w.capped,
                       srch, table.concat(holders, ',', 1, math.min(#holders, 12)))
            s.win = { finished = 0, given_up = 0, failed = 0, started = 0, leased = 0, capped = 0 }
            local f = s.fail_reasons
            if f then
               log:always('V778TAKEFAIL %s dir=%s player=%s failed_takes=%d errands_seen leased=%d unreachable=%d free_reachable=%d free_not_in_validity_cache=%d',
                          tag, tostring(self._director_name), tostring(self._player_id), f.takes, f.leased, f.unreachable, f.free, f.free_unvalidated)
               s.fail_reasons = nil
            end
         end
      end
      V778T.report = report

      -- what player_1's citizens are doing: an AI status-text histogram per job, one row per window. This is the
      -- idle report's own question (which workers stand idle, and what their AI says), next to the errand pool.
      local function activity(tag)
         local pop = stonehearth.population:get_population('player_1')
         if not pop then return end
         local by = {}
         local total = 0
         for _, c in pop:get_citizens():each() do
            if c and c:is_valid() then
               total = total + 1
               local job, status = '?', '?'
               pcall(function()
                  local j = c:get_component('stonehearth:job')
                  job = tostring(j and j:get_job_uri() or 'none'):gsub('^stonehearth[_%w]*:jobs:', '')
                  local aic = c:get_component('stonehearth:ai')
                  status = tostring(aic and aic:get_status_text_key() or 'none'):gsub('^stonehearth[_%w]*:ai%.actions%.status_text%.', '')
               end)
               local k = job .. '/' .. status
               by[k] = (by[k] or 0) + 1
            end
         end
         local list = {}
         for k, n in pairs(by) do list[#list + 1] = { k, n } end
         table.sort(list, function(a, b) return a[2] > b[2] end)
         local parts = {}
         for i = 1, math.min(#list, 24) do parts[#parts + 1] = list[i][1] .. '=' .. list[i][2] end
         log:always('V778IDLE %s citizens=%d %s', tag, total, table.concat(parts, ' '))
         local states, thinkers, thinks = {}, 0, 0
         for _, x in pairs(think) do
            thinkers = thinkers + 1
            thinks = thinks + (x.thinks or 0)
            states[tostring(x.state)] = (states[tostring(x.state)] or 0) + 1
         end
         local sp = {}
         for k, v in pairs(states) do sp[#sp + 1] = k .. '=' .. v end
         table.sort(sp)
         log:always('V778THINK %s workers_seen=%d start_thinking=%d states=%s', tag, thinkers, thinks, table.concat(sp, ','))
         -- what an idle worker could take right now (CR-13): take_errand_to_consider (:141-189) skips an errand another
         -- entity holds under an unexpired lease and one whose main item it cannot reach (_are_reachable, a topology
         -- check); nothing here leases, validates or prunes. One row per idle worker, against player_1's RESTOCK pool
         -- (ACE's own _errands table, so errands loaded with the save count too).
         local dir
         for d in pairs(state) do
            if rawget(d, '_player_id') == 'player_1' and rawget(d, '_director_name') == 'RESTOCK' then dir = d end
         end
         local errands = dir and rawget(dir, '_errands')
         if not errands then return end
         local now = now_ms()
         local n, max = 0, -1
         for _ in pairs(errands) do n = n + 1 end
         pcall(function() max = dir:_get_max_errands() end)
         local rows = 0
         for _, c in pop:get_citizens():each() do
            if rows >= 6 then break end
            local okc, idle_worker = pcall(function()
               local j = c:get_component('stonehearth:job')
               local aic = c:get_component('stonehearth:ai')
               return j and tostring(j:get_job_uri()):find(':jobs:worker', 1, true) ~= nil
                  and tostring(aic and aic:get_status_text_key() or ''):find('status_text.idle', 1, true) ~= nil
            end)
            if okc and idle_worker then
               rows = rows + 1
               local free, leased, unreachable, started = 0, 0, 0, 0
               -- why a free errand is not taken (CR-14): the worker's haul work order, and V-784's memo of this
               -- worker's exhausted searches to the errand's item (pair_stats: records, highest count)
               local haul = '?'
               pcall(function() haul = tostring(c:get_component('stonehearth:work_order'):is_work_order_enabled('haul')) end)
               local memo
               pcall(function() memo = require 'lib.path_memo' end)
               local free_exhausted, free_exhausted_top = 0, 0
               for _, e in pairs(errands) do
                  local ex = rawget(e, 'executor')
                  local exp = rawget(e, 'lease_expiry')
                  if ex and not exp then
                     started = started + 1
                  elseif ex and eid(ex) ~= c:get_id() and exp > now then   -- ids, not userdata equality (luabind)
                     leased = leased + 1
                  else
                     local okr, reach = pcall(function() return dir:_are_reachable(rawget(e, 'main_item'), c) end)
                     if okr and reach then
                        free = free + 1
                        if memo then
                           local okm, k, top = pcall(memo.pair_stats, c:get_id(), eid(rawget(e, 'main_item')))
                           if okm and k and k > 0 then
                              free_exhausted = free_exhausted + 1
                              if top > free_exhausted_top then free_exhausted_top = top end
                           end
                        end
                     else
                        unreachable = unreachable + 1
                     end
                  end
               end
               local th = think[c:get_id()]
               log:always('V778AVAIL %s worker=%d pool=%d max=%s free_reachable=%d leased_by_others=%d unreachable=%d started=%d haul=%s free_with_exhausted_search=%d exhausted_top=%d restock_think=%s for=%ds takes=%d take_fails=%d',
                  tag, c:get_id(), n, tostring(max), free, leased, unreachable, started, haul, free_exhausted, free_exhausted_top,
                  th and tostring(th.state) or 'none', th and th.since and math.floor((now - th.since) / 1000) or -1,
                  th and th.takes or 0, th and th.take_fails or 0)
            end
         end
      end
      V778T.activity = activity
      radiant.set_realtime_interval('v778 errand trace', 60000, function()
         pcall(report, 'window')
         pcall(activity, 'window')
      end)
   end)
   log:always('PATCH v778_trace %s', ok and 'INSTALLED (observation only)' or ('SKIPPED ' .. tostring(err)))
end

return V778T
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 8a91aae6
