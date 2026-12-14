--[[
   V311CENSUS2 (gate v311_census2, default OFF) -- the measurement
   CORRECTION the V-311 verdict demands before any fix: the old
   V311THROWN read shared AStarSearch progress and its steps must not
   be called wasted. This census wraps FindPathToEntity's own methods
   and reports, per source-rebase restart: pathfinder progress and
   metadata BEFORE the cleanup and for the FRESH pathfinder right after
   the restart (steps==0 check), plus rebase distance. The first few
   metadata payloads are dumped verbatim so the native job identity
   surface is documented instead of guessed.
]]

local V311 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v311b'))
local _installed = false

local _c = { rebases = 0, starts = 0, cleanups = 0,
             pre_progress_sum = 0, post_progress_sum = 0,
             post_nonzero = 0, meta_dumped = 0, err = 0,
             -- corr mode (G-652 p5): old/new native-job pairing per
             -- rebase, old-handle liveness after stock's destroy, and
             -- destination attribution + start wall.
             pairs_seen = 0, job_changed = 0, job_same = 0,
             job_unknown = 0, old_dead = 0, old_alive = 0,
             start_wall_us = 0 }
local _in_rebase = false
local _corr = false
local _dest = {}        -- destination entity id -> rebase count
local _dest_n = 0       -- distinct destinations tracked (capped)
local DEST_CAP = 400

local _clock = nil
pcall(function()
   local SP = require 'lib.sub_profiler'
   local now = SP.pick_clock()
   if now then _clock = function() return now() * 1000000 end end
end)

local function _job_id_of(pf)
   local jid = nil
   pcall(function()
      if pf and pf.get_pathfinder_metadata then
         local m = pf:get_pathfinder_metadata()
         if type(m) == 'table' then jid = m.job_id end
      end
   end)
   return jid
end

local SHAPES = {
   pos = { name = '_on_position_changed', from = 144, to = 168 },
   start = { name = '_start_pathfinder' },
   cleanup = { name = '_cleanup' },
}

local function _progress_of(self)
   local p = -1
   pcall(function()
      if self._pathfinder and self._pathfinder.get_progress then
         local v = self._pathfinder:get_progress()
         p = tonumber(v) or -1
      end
   end)
   return p
end

local function _install()
   local A = radiant.mods.require('stonehearth.ai.actions.find_path_to_entity')
   assert(type(A) == 'table', 'FindPathToEntity saknas')
   assert(rawget(A, '_sperf_v311b') == nil, 'already wrapped')
   for _, s in pairs(SHAPES) do
      assert(type(A[s.name]) == 'function', s.name .. ' saknas')
   end
   local okS, d = pcall(debug.getinfo, A._on_position_changed, 'S')
   assert(okS and d and d.source:find('find_path_to_entity', 1, true)
      and d.linedefined == SHAPES.pos.from and d.lastlinedefined == SHAPES.pos.to,
      '_on_position_changed matchar inte fryst shape')
   A._sperf_v311b = true

   local old_pos = A._on_position_changed
   A._on_position_changed = function(self, ai)
      -- Pre-read BEFORE stock decides; only count when stock actually
      -- rebases (detected via _cleanup firing inside this call).
      local pre = _progress_of(self)
      if _c.meta_dumped < 3 then
         pcall(function()
            if self._pathfinder and self._pathfinder.get_pathfinder_metadata then
               local m = self._pathfinder:get_pathfinder_metadata()
               _c.meta_dumped = _c.meta_dumped + 1
               log:always('V311META %s', radiant.util.table_tostring(m or {}))
            end
         end)
      end
      local old_pf, old_jid, dest_id
      if _corr then
         old_pf = self._pathfinder
         old_jid = _job_id_of(old_pf)
         pcall(function()
            if self._destination and self._destination:is_valid() then
               dest_id = self._destination:get_id()
            end
         end)
      end
      _in_rebase = { pre = pre, cleaned = false }
      old_pos(self, ai)
      local ctx = _in_rebase
      _in_rebase = false
      if ctx and ctx.cleaned then
         _c.rebases = _c.rebases + 1
         if ctx.pre >= 0 then _c.pre_progress_sum = _c.pre_progress_sum + ctx.pre end
         local post = _progress_of(self)
         if post >= 0 then
            _c.post_progress_sum = _c.post_progress_sum + post
            if post > 0 then _c.post_nonzero = _c.post_nonzero + 1 end
         end
         if _corr then
            _c.pairs_seen = _c.pairs_seen + 1
            -- (a) old vs new native job identity.
            local new_jid = _job_id_of(self._pathfinder)
            if old_jid ~= nil and new_jid ~= nil then
               if old_jid == new_jid then
                  _c.job_same = _c.job_same + 1
               else
                  _c.job_changed = _c.job_changed + 1
               end
            else
               _c.job_unknown = _c.job_unknown + 1
            end
            -- (b) did stock's destroy actually stop the old job? Probe
            -- the SAVED old handle: a dead native proxy must refuse the
            -- call; a live answer means the old job survived removal.
            if old_pf ~= nil and old_pf ~= self._pathfinder then
               local okL = pcall(function() return old_pf:get_progress() end)
               if okL then
                  _c.old_alive = _c.old_alive + 1
               else
                  _c.old_dead = _c.old_dead + 1
               end
            end
            -- (c) destination attribution (capped map; FINAL logs top).
            if dest_id ~= nil then
               if _dest[dest_id] ~= nil then
                  _dest[dest_id] = _dest[dest_id] + 1
               elseif _dest_n < DEST_CAP then
                  _dest[dest_id] = 1
                  _dest_n = _dest_n + 1
               end
            end
         end
      end
   end

   local old_cleanup = A._cleanup
   A._cleanup = function(self, ...)
      _c.cleanups = _c.cleanups + 1
      if _in_rebase then _in_rebase.cleaned = true end
      return old_cleanup(self, ...)
   end

   local old_start = A._start_pathfinder
   A._start_pathfinder = function(self, ...)
      _c.starts = _c.starts + 1
      if _corr and _clock then
         local t0 = _clock()
         local a, b = old_start(self, ...)
         _c.start_wall_us = _c.start_wall_us + (_clock() - t0)
         return a, b
      end
      return old_start(self, ...)
   end
end

local function _row(tag)
   log:always('V311CENSUS2 %s rebases=%d starts=%d cleanups=%d pre_prog_sum=%d post_prog_sum=%d post_nonzero=%d err=%d',
      tag, _c.rebases, _c.starts, _c.cleanups,
      _c.pre_progress_sum, _c.post_progress_sum, _c.post_nonzero, _c.err)
   if _corr then
      log:always('V311CORR %s pairs=%d job_changed=%d job_same=%d job_unknown=%d old_dead=%d old_alive=%d start_wall_us=%d dests=%d',
         tag, _c.pairs_seen, _c.job_changed, _c.job_same, _c.job_unknown,
         _c.old_dead, _c.old_alive, _c.start_wall_us, _dest_n)
      if tag == 'FINAL' then
         -- Top rebase destinations, offline-sortable single row each.
         local top = {}
         for id, n in pairs(_dest) do top[#top + 1] = { id = id, n = n } end
         table.sort(top, function(a, b) return a.n > b.n end)
         for i = 1, math.min(5, #top) do
            log:always('V311DEST rank=%d entity=%d rebases=%d', i, top[i].id, top[i].n)
         end
      end
   end
end

function V311.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   _corr = radiant.util.get_config('v311_corr', false) == true
   if radiant.util.get_config('v311_census2', false) ~= true and not _corr then
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v311_census2 %s',
      ok and ((_corr and 'INSTALLED (corr-lage: jobbparning/livstest/destinationer)')
         or 'INSTALLED (rebase-/progress-/metadataraknare pa FindPathToEntity)')
         or ('SKIPPED err=' .. tostring(err)))
   if not ok then
      return
   end
   _row('SUMMARY')
   if radiant.util.get_config('benchmark', false) == true then
      radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
         pcall(function() _row('FINAL') end)
      end)
   end
end

return V311
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a732585c
