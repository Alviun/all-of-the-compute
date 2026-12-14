--[[
   V-311 destination binding census (gate v311_bind, default OFF).
   G-495's read-only points 1-3: per remove_destination on the SHARED
   AStarSearch, record destination/callback counts before/after, whether
   the removed destination was the last one (job actually stops), and
   the node/wall progress attributed to a real stop -- only a stop
   discards accumulated A* progress; a remove that leaves consumers
   keeps the job and its steps. Wraps astar_search.lua:68-88 (public
   remove_destination) and :160-169 (_stop_pathfinder) with line guards;
   read-only, sampled logging, aggregate SUMMARY/FINAL.

   v2 (G-497): restart-nonce correlation. FPTE._cleanup is wrapped
   (on top of v311_census's wrap when both run) to stamp a fresh nonce
   on the owned AStarSearch for the synchronous span of the cleanup;
   remove/stop events read the stamp, so every row and counter can be
   split into restart-correlated vs organic. The stamp is cleared
   right after the stock cleanup returns.
]]

local V311BIND = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v311'))
local _installed = false
local _c = { removes = 0, last_cb_for_dst = 0, shared_remains = 0,
             last_dst_stop = 0, stop_steps = 0, stop_open = 0,
             stop_closed = 0, stops_seen = 0, meta_miss = 0,
             rst_removes = 0, rst_stops = 0, rst_stop_steps = 0,
             err = 0 }
local _rst_nonce = 0
V311BIND.counters = _c
local _sampled = 0

local function _parse_progress(p)
   -- Same proven shape v311_census.lua:43-46 reads:
   -- 'steps: N open: M closed: K jid: J'.
   local s = nil
   pcall(function() s = p:get_progress() end)
   if type(s) ~= 'string' then return nil end
   local steps = tonumber(s:match('steps:%s*(%d+)'))
   if steps == nil then return nil end
   local open = tonumber(s:match('open:%s*(%d+)')) or -1
   local closed = tonumber(s:match('closed:%s*(%d+)')) or -1
   return steps, open, closed
end

local function _install()
   local AStarSearch = radiant.mods.require('stonehearth.components.pathfinder.astar_search')
   assert(type(AStarSearch) == 'table', 'AStarSearch saknas')
   assert(rawget(AStarSearch, '_sperf_v311bind') == nil, 'already bound')
   local old_remove = AStarSearch.remove_destination
   local old_stop = AStarSearch._stop_pathfinder
   local old_add = AStarSearch.add_destination
   assert(type(old_remove) == 'function' and type(old_stop) == 'function'
      and type(old_add) == 'function', 'remove/stop/add saknas')
   -- Guard, wrapper-aware (boot F/H finding): AOC's own V-326 replaces
   -- remove_destination (and V-326/V-187 add_destination) with
   -- version-locked full stock replicas AFTER verifying the stock body
   -- 68-88/39-61 -- so when the live function lives in v326_logargs or
   -- v187_astar AND that module's attest marker is set, the stock form
   -- is transitively attested. _stop_pathfinder is never replaced and
   -- must be the stock body (span 9 in astar_search).
   local function span(d) return d.lastlinedefined - d.linedefined end
   local ds = debug.getinfo(old_stop, 'S')
   assert(ds.short_src:find('astar_search', 1, true) and span(ds) == 9,
      '_stop_pathfinder driftad: ' .. tostring(ds.short_src) .. '@'
         .. tostring(ds.linedefined) .. '-' .. tostring(ds.lastlinedefined))
   local dr = debug.getinfo(old_remove, 'S')
   local rm_form
   if dr.short_src:find('astar_search', 1, true) and span(dr) == 20 then
      rm_form = 'stock'
   elseif dr.short_src:find('v326_logargs', 1, true)
      and rawget(AStarSearch, '_sperf_v326') == true then
      rm_form = 'v326-replika (stockattesterad)'
   else
      error('remove_destination okand form: ' .. tostring(dr.short_src)
         .. '@' .. tostring(dr.linedefined) .. '-'
         .. tostring(dr.lastlinedefined))
   end
   log:always('V311BIND guard ok (stop=stock, remove=%s)', rm_form)
   AStarSearch._sperf_v311bind = true

   -- Stop side: capture the dying job's progress BEFORE native destroy.
   AStarSearch._stop_pathfinder = function(self)
      local okC = pcall(function()
         if self._pathfinder then
            _c.stops_seen = _c.stops_seen + 1
            local steps, open, closed = _parse_progress(self._pathfinder)
            if steps == nil then
               _c.meta_miss = _c.meta_miss + 1
            else
               _c.stop_steps = _c.stop_steps + steps
               _c.stop_open = _c.stop_open + open
               _c.stop_closed = _c.stop_closed + closed
               self._sperf_stop_steps = steps
            end
            if V311BIND._active_nonce then
               _c.rst_stops = _c.rst_stops + 1
               _c.rst_stop_steps = _c.rst_stop_steps + (steps or 0)
            end
         end
      end)
      if not okC then _c.err = _c.err + 1 end
      return old_stop(self)
   end

   -- Restart-nonce producer (v3.2): FPTE's _pathfinder is the
   -- pathfinder COMPONENT handle, not the shared AStarSearch, so a
   -- per-instance stamp lands on the wrong object (H3: rst=0). Lua is
   -- single-threaded: everything that runs synchronously inside the
   -- restart's cleanup IS the restart's work, so a MODULE-scoped nonce
   -- held for exactly that span is a correct correlation. old_jid comes
   -- from the handle's metadata; clearing is guaranteed even when
   -- stock cleanup throws.
   pcall(function()
      local FPTE = radiant.mods.require('stonehearth.ai.actions.find_path_to_entity')
      if type(FPTE) == 'table' and type(FPTE._cleanup) == 'function'
         and rawget(FPTE, '_sperf_v311bind_cleanup') == nil then
         FPTE._sperf_v311bind_cleanup = true
         local old_cleanup = FPTE._cleanup
         FPTE._cleanup = function(self)
            local stamped = false
            if self._sperf311_restarting and self._pathfinder then
               _rst_nonce = _rst_nonce + 1
               stamped = true
               V311BIND._active_nonce = _rst_nonce
               pcall(function()
                  local md = self._pathfinder.get_pathfinder_metadata
                     and self._pathfinder:get_pathfinder_metadata()
                  V311BIND._active_old_jid = md and md.job_id or nil
               end)
            end
            local okC, r = pcall(old_cleanup, self)
            if stamped then
               V311BIND._active_nonce = nil
               V311BIND._active_old_jid = nil
            end
            if not okC then
               error(r)   -- preserve the stock error after clearing
            end
            return r
         end
         log:always('V311BIND restart-nonce hook armed (FPTE cleanup, span-scoped)')
      end
   end)

   AStarSearch.remove_destination = function(self, id, solved_cb, exhausted_cb)
      local pre_dsts, pre_cbs, had = 0, 0, false
      local okP = pcall(function()
         for _ in pairs(self._destinations) do pre_dsts = pre_dsts + 1 end
         local di = self._destinations[id]
         if di then
            had = true
            for _ in pairs(di.solved_cbs) do pre_cbs = pre_cbs + 1 end
         end
      end)
      if not okP then _c.err = _c.err + 1 end
      self._sperf_stop_steps = nil
      local r = old_remove(self, id, solved_cb, exhausted_cb)
      local okA = pcall(function()
         _c.removes = _c.removes + 1
         local post_dsts = 0
         for _ in pairs(self._destinations) do post_dsts = post_dsts + 1 end
         local dst_gone = had and self._destinations[id] == nil
         if dst_gone then _c.last_cb_for_dst = _c.last_cb_for_dst + 1 end
         local job_stopped = (post_dsts == 0 and self._pathfinder == nil)
         if job_stopped then
            _c.last_dst_stop = _c.last_dst_stop + 1
         elseif dst_gone then
            _c.shared_remains = _c.shared_remains + 1
         end
         local nonce = V311BIND._active_nonce
         if nonce then _c.rst_removes = _c.rst_removes + 1 end
         if _sampled < 40 or (_sampled % 100 == 0)
            or (nonce and _c.rst_removes <= 40) then
            log:always('V311BIND rm dst=%s pre_dsts=%d pre_cbs=%d dst_gone=%s job_stopped=%s stop_steps=%s rst=%s old_jid=%s',
               tostring(id), pre_dsts, pre_cbs, tostring(dst_gone),
               tostring(job_stopped), tostring(self._sperf_stop_steps),
               tostring(nonce), tostring(V311BIND._active_old_jid))
         end
         _sampled = _sampled + 1
      end)
      if not okA then _c.err = _c.err + 1 end
      return r
   end

   radiant.set_realtime_interval('sperf v311 bind', 60000, function()
      log:always('V311BIND SUMMARY removes=%d last_cb_for_dst=%d shared_remains=%d job_stops=%d stops_seen=%d stop_steps=%d stop_open=%d stop_closed=%d rst_removes=%d rst_stops=%d rst_stop_steps=%d meta_miss=%d err=%d',
         _c.removes, _c.last_cb_for_dst, _c.shared_remains,
         _c.last_dst_stop, _c.stops_seen, _c.stop_steps, _c.stop_open,
         _c.stop_closed, _c.rst_removes, _c.rst_stops, _c.rst_stop_steps,
         _c.meta_miss, _c.err)
   end)
   pcall(function()
      require('lib.perf_counters').register('v311bind', _c)
   end)
   log:always('PATCH v311_bind INSTALLED (astar destination binding census)')
end

function V311BIND.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v311_bind', false) ~= true then
      log:always('PATCH v311_bind SKIPPED (gate off; census-first)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v311_bind SKIPPED err=' .. tostring(err))
   end
end

return V311BIND
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file bb7d5514
