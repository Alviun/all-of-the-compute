--[[
   V-797 AI switch census (harness gate mods.aoc.v797_census, default off; observation only).

   Steam report 2026-10-22 (Cyber): crafters rarely "stutter step" -- idle -> crafting / drink / food and back a
   hundred times within a short time, so they move extremely slowly or stay in place. Two cheap signals bind that:
   the AI loop's own spin counter (stonehearth/components/ai/ai_component.lua:536, one per finished or aborted run of
   the top execution frame) and the status text every action start sets (AceAIComponent.set_status_text_key,
   stonehearth_ace/monkey_patches/ace_ai_component.lua:6-26). The wrapper calls the original first and only counts.
   Every 10 real seconds each AI seen in the window is compared with its previous sample; one at or over the threshold
   writes a V797SPIN row (entity, player, job, spins, status changes, its last status keys, the AI's last abort
   reasons). A V797SUM row per minute gives the population's maxima. Nothing is changed.
]]

local V797 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v797'))
local _installed = false

local WINDOW_MS = 10000
local FLAG_SPINS = 15
local FLAG_CHANGES = 15
local ROW_BUDGET = 300
local RING = 10

local _rec = setmetatable({}, { __mode = 'k' })   -- AI component -> { entity, changes, keys, last_key, spins0 }
local _c = { rows = 0, flagged = 0, samples = 0, max_spins = 0, max_changes = 0, faults = 0 }
V797.counters = _c

local function _short(key)
   return (tostring(key or 'none'):gsub('^stonehearth[_%w]*:ai%.actions%.status_text%.', ''))
end

local function _record(aic, key)
   local r = _rec[aic]
   if not r then
      -- the spin baseline starts at first sight, so a window counts only the spins made inside it
      r = { entity = aic._entity, changes = 0, keys = {}, spins0 = tonumber(aic._sv and aic._sv.spin_count) }
      _rec[aic] = r
   end
   if key ~= r.last_key then
      r.changes = r.changes + 1
      r.last_key = key
      local k = r.keys
      k[#k + 1] = _short(key)
      if #k > RING then table.remove(k, 1) end
   end
end
V797._record = _record

local function _job(e)
   local job = '?'
   pcall(function()
      local j = e:get_component('stonehearth:job')
      job = tostring(j and j:get_job_uri() or 'none'):gsub('^stonehearth[_%w]*:jobs:', '')
   end)
   return job
end

-- one window: compare every AI seen with its previous sample
function V797.sample()
   local win_max_s, win_max_c, live = 0, 0, 0
   for aic, r in pairs(_rec) do
      local e = r.entity
      if e and e:is_valid() then
         live = live + 1
         local spins = tonumber(aic._sv and aic._sv.spin_count) or 0
         local ds = r.spins0 and (spins - r.spins0) or 0
         r.spins0 = spins
         local dc = r.changes
         r.changes = 0
         if ds > win_max_s then win_max_s = ds end
         if dc > win_max_c then win_max_c = dc end
         if ds >= FLAG_SPINS or dc >= FLAG_CHANGES then
            _c.flagged = _c.flagged + 1
            if _c.rows < ROW_BUDGET then
               _c.rows = _c.rows + 1
               local reasons = ''
               pcall(function() reasons = aic:_get_last_abort_reasons_string() end)
               local frame_reason = ''
               pcall(function() frame_reason = tostring(aic._execution_frame and aic._execution_frame:get_last_abort_reason() or '') end)
               log:always('V797SPIN id=%d player=%s job=%s spins=%d changes=%d window_ms=%d status=%s keys=%s reasons=%s frame_reason=%s%s',
                  e:get_id(), tostring(e:get_player_id()), _job(e), ds, dc, WINDOW_MS, _short(r.last_key),
                  table.concat(r.keys, '>'), tostring(reasons):sub(1, 300), frame_reason:sub(1, 40), V797._probe_text and V797._probe_text(e) or '')
            end
         end
      else
         _rec[aic] = nil
      end
   end
   _c.samples = _c.samples + 1
   if win_max_s > _c.max_spins then _c.max_spins = win_max_s end
   if win_max_c > _c.max_changes then _c.max_changes = win_max_c end
   return live, win_max_s, win_max_c
end

local function _summary(tag, live, ms, mc)
   log:always('V797SUM %s ais=%d window_max_spins=%d window_max_changes=%d run_max_spins=%d run_max_changes=%d flagged=%d rows=%d faults=%d',
      tag, live or -1, ms or -1, mc or -1, _c.max_spins, _c.max_changes, _c.flagged, _c.rows, _c.faults)
end

-- Action probes for the two thrash shapes seen on Ottoman (batch15): a crafter alternating its two drop_craftable
-- branches, and a citizen alternating idle and admire_fire. Each wrapper calls the original unchanged and records,
-- per entity, what the branch decided: the storage WaitForClosestStorageSpace picked (and whether the entity and that
-- storage are connected), and whether the firepit was lit when AdmireFireAdjacent.run began.
local _probe = {}   -- entity id -> { picks = {storage_id -> n}, pick_info = {}, fire_runs, fire_unlit, no_storage }; reset per row

local function _p(entity)
   local id = entity:get_id()
   local p = _probe[id]
   if not p then
      p = { picks = {}, pick_info = {}, fire_runs = 0, fire_unlit = 0, no_storage = 0 }
      _probe[id] = p
   end
   return p
end

local function _probe_text(entity)
   local p = _probe[entity:get_id()]
   if not p then return '' end
   local best, bn = nil, 0
   for id, n in pairs(p.picks) do if n > bn then best, bn = id, n end end
   local s = string.format(' fire_runs=%d fire_unlit_at_start=%d storage_none=%d', p.fire_runs, p.fire_unlit, p.no_storage)
   if best then s = s .. string.format(' storage_pick=%s x%d %s', tostring(best), bn, tostring(p.pick_info[best])) end
   if p.drop_runs then
      s = s .. string.format(' drop_runs=%d drop_not_adjacent=%d drop_not_carrying=%d drop_full=%d %s', p.drop_runs,
         p.drop_not_adjacent or 0, p.drop_not_carrying or 0, p.drop_full or 0, p.drop_where or '')
   end
   p.picks, p.pick_info, p.fire_runs, p.fire_unlit, p.no_storage = {}, {}, 0, 0, 0
   p.drop_runs, p.drop_not_adjacent, p.drop_not_carrying, p.drop_full, p.drop_where = nil, nil, nil, nil, nil
   return s
end
V797._probe_text = _probe_text

local function _install_probes()
   local W = radiant.mods.require('stonehearth.ai.actions.wait_for_closest_storage_space')
   local w_orig = type(W) == 'table' and rawget(W, 'start_thinking')
   if type(w_orig) == 'function' then
      W.start_thinking = function(self, ai, entity, args)
         local r = w_orig(self, ai, entity, args)
         pcall(function()
            -- the same choice the original made (it keeps no record of it): the closest public storage that is not
            -- full and passes the item, output crates at half distance
            local storage = stonehearth.inventory:get_inventory(radiant.entities.get_player_id(entity)):get_all_public_storage()
            local best, bd
            for _, se in pairs(storage) do
               local sc = se:get_component('stonehearth:storage')
               if not sc:is_full() and sc:passes(args.item) then
                  local d = radiant.entities.distance_between(entity, se)
                  if sc:get_type() == 'output_crate' then d = d / 2 end
                  if not best or d < bd then best, bd = se, d end
               end
            end
            local p = _p(entity)
            if best then
               local id = best:get_id()
               p.picks[id] = (p.picks[id] or 0) + 1
               local okc, conn = pcall(function() return _radiant.sim.topology.are_connected(entity, best) end)
               p.pick_info[id] = string.format('dist=%.1f type=%s connected=%s', bd, tostring(best:get_component('stonehearth:storage'):get_type()),
                  okc and tostring(conn) or 'err')
            else
               p.no_storage = p.no_storage + 1
            end
         end)
         return r
      end
   end
   local A = radiant.mods.require('stonehearth.ai.actions.admire_fire_adjacent_action')
   local a_orig = type(A) == 'table' and rawget(A, 'run')
   if type(a_orig) == 'function' then
      A.run = function(self, ai, entity, args)
         pcall(function()
            local p = _p(entity)
            p.fire_runs = p.fire_runs + 1
            local fp = self:_get_firepit_from_seat(args.seat)
            if fp and not fp:is_lit() then p.fire_unlit = p.fire_unlit + 1 end
         end)
         return a_orig(self, ai, entity, args)
      end
   end
   -- the drop itself (batch17: the picked crate was 1.2 away and connected, yet the branch kept restarting): whether
   -- the entity carried something, stood adjacent to the storage (the run aborts when not, :50-52) and found it full
   local D = radiant.mods.require('stonehearth.ai.actions.drop_carrying_in_storage_adjacent_action')
   local d_orig = type(D) == 'table' and rawget(D, 'run')
   if type(d_orig) == 'function' then
      D.run = function(self, ai, entity, args)
         pcall(function()
            local p = _p(entity)
            p.drop_runs = (p.drop_runs or 0) + 1
            if not radiant.entities.get_carrying(entity) then p.drop_not_carrying = (p.drop_not_carrying or 0) + 1 end
            if not radiant.entities.is_adjacent_to(entity, args.storage) then
               p.drop_not_adjacent = (p.drop_not_adjacent or 0) + 1
               p.drop_where = string.format('at=%s storage_at=%s', tostring(radiant.entities.get_world_grid_location(entity)),
                  tostring(radiant.entities.get_world_grid_location(args.storage)))
            end
            local sc = args.storage:get_component('stonehearth:storage')
            if sc and sc:is_full() then p.drop_full = (p.drop_full or 0) + 1 end
         end)
         return d_orig(self, ai, entity, args)
      end
   end
   return type(w_orig) == 'function', type(a_orig) == 'function', type(d_orig) == 'function'
end

function V797.install(ctx)
   if _installed or ctx ~= 'server' then return end
   if radiant.util.get_config('v797_census', false) ~= true then return end
   _installed = true
   local ok, err = pcall(function()
      local okp, w_ok, a_ok, d_ok = pcall(_install_probes)
      log:always('V797PROBES storage=%s admire_fire=%s drop=%s', tostring(okp and w_ok), tostring(okp and a_ok), tostring(okp and d_ok))
      local C = radiant.mods.require('stonehearth.components.ai.ai_component')
      assert(type(C) == 'table', 'AIComponent missing')
      assert(rawget(C, '_aoc_v797') == nil, 'already patched')
      local orig = rawget(C, 'set_status_text_key')
      assert(type(orig) == 'function', 'set_status_text_key missing')
      C.set_status_text_key = function(self, key, data)
         local r = orig(self, key, data)
         local okr = pcall(_record, self, key)
         if not okr then _c.faults = _c.faults + 1 end
         return r
      end
      rawset(C, '_aoc_v797', { original = orig })
      local n = 0
      local live, ms, mc
      radiant.set_realtime_interval('v797 census', WINDOW_MS, function()
         local oks, a, b, c = pcall(V797.sample)
         if oks then live, ms, mc = a, b, c else _c.faults = _c.faults + 1 end
         n = n + 1
         if n % 6 == 0 then pcall(_summary, 'window', live, ms, mc) end
      end)
   end)
   log:always('PATCH v797_census %s', ok and 'INSTALLED (observation only)' or ('SKIPPED ' .. tostring(err)))
end

-- like idle_census, the census also arms with patches_enabled=false (a stock-ACE control): ACE fires this after its
-- monkey-patch phase, so the live class already carries AceAIComponent.set_status_text_key
if radiant.is_server and radiant.events and radiant.events.listen_once then
   radiant.events.listen_once(radiant, 'stonehearth_ace:server:required_loaded', function() V797.install('server') end)
end

return V797
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3d8ac437
