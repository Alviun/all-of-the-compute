--[[
   V451CENSUS (gate v451_census, default OFF) -- read-only counters for
   FabricateChunk's exhaustion->retry loop (V-451). Wraps the class
   method _start_item_finder: every call is a native
   find_reachable_entity_type start; a call arriving while
   self._retry_timer is set is the 2500 ms retry path, and retries map
   1:1 to exhaustions (each exhausted_cb arms exactly one retry).
   Diagnostics only; the conservative defer seam is a later, separately
   judged step.
]]

local V451 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v451'))
local _installed = false

local _c = { starts = 0, retries = 0, wall_us = 0, err = 0 }

local _clock = nil
pcall(function()
   local SP = require 'lib.sub_profiler'
   local now = SP.pick_clock()
   if now then _clock = function() return now() * 1000000 end end
end)

local SHAPE = { src = 'fabricate_chunk_action', from = 37, to = 100 }

local function _shape_ok(fn)
   local ok, d = pcall(debug.getinfo, fn, 'S')
   return ok and d and type(d.source) == 'string'
      and d.source:find(SHAPE.src, 1, true) ~= nil
      and d.linedefined == SHAPE.from
      and d.lastlinedefined == SHAPE.to
end

local function _install()
   local factory = radiant.mods.require('stonehearth.ai.actions.fabrication.fabricate_chunk_action')
   assert(type(factory) == 'table', 'FabricateChunk saknas')
   local A = factory._base_action or factory
   assert(type(A) == 'table', 'FabricateChunk basklass saknas')
   local old = A._start_item_finder
   assert(type(old) == 'function', '_start_item_finder saknas')
   assert(rawget(A, '_sperf_v451') == nil, 'already wrapped')
   assert(_shape_ok(old), '_start_item_finder matchar inte fryst shape')
   A._sperf_v451 = true
   A._start_item_finder = function(self, ai, entity, args)
      _c.starts = _c.starts + 1
      if self._retry_timer ~= nil then
         _c.retries = _c.retries + 1
      end
      local t0 = _clock and _clock()
      old(self, ai, entity, args)
      if t0 then _c.wall_us = _c.wall_us + (_clock() - t0) end
   end
end

-- Gen2 (gate v451_census2, G-652 p6 analog): bind the native search
-- lifecycle and the callback wall BEFORE any defer seam is proposed.
-- Seam is the shared ItemSearch class (one search per key, ALL clients
-- multiplex through it): _start_item_finder = one real native finder
-- launch, destroy = its teardown, _call_found_cbs = found-callback
-- dispatch wall. Attributed per description so fabricate's 'Finding
-- chunk' churn separates from the rest of the town's searches.
-- NOTE: ItemFinderComponent.find_reachable_entity_type is deliberately
-- NOT wrapped -- v130_wins K6A owns it with a full replica.
local _s = { launches = 0, launch_wall_us = 0, destroys = 0,
             found_disp = 0, found_wall_us = 0 }
local _desc = {}      -- description -> { l = launches, d = destroys }
local _desc_n = 0
local DESC_CAP = 60

local S_SHAPES = {
   { name = '_start_item_finder', from = 119, to = 176 },
   { name = 'destroy', from = 33, to = 46 },
   { name = '_call_found_cbs', from = 204, to = 228 },
}

local function _desc_slot(d)
   d = tostring(d or '?')
   local s = _desc[d]
   if s == nil and _desc_n < DESC_CAP then
      -- l/d = launches/destroys; lw = launch wall; fd/fw = found
      -- dispatches and their wall (G-653 p4: per-description walls so
      -- the global 3,0 ms/s cannot be misattributed to one client).
      s = { l = 0, d = 0, lw = 0, fd = 0, fw = 0 }
      _desc[d] = s
      _desc_n = _desc_n + 1
   end
   return s
end

-- Same empty-wrapper calibration form as V165CAL (G-653: calibrated
-- instrument before any wall is quoted).
local function _calibrate()
   if not _clock then
      log:always('V451CAL no clock')
      return
   end
   local noop = function(a) return a end
   local n = 200000
   local t0 = _clock()
   for i = 1, n do noop(i) end
   local bare = _clock() - t0
   local cnt, wall = 0, 0
   local wrapped = function(...)
      cnt = cnt + 1
      local w0 = _clock()
      local r = noop(...)
      wall = wall + (_clock() - w0)
      return r
   end
   local t1 = _clock()
   for i = 1, n do wrapped(i) end
   local full = _clock() - t1
   log:always('V451CAL n=%d bare_us=%d wrapped_us=%d overhead_ns_per_call=%.1f',
      n, bare, full, (full - bare) * 1000 / n)
end

local function _install2()
   local S = radiant.mods.require('stonehearth.components.item_finder.item_search')
   assert(type(S) == 'table', 'ItemSearch saknas')
   assert(rawget(S, '_sperf_v451b') == nil, 'already wrapped (gen2)')
   for _, sh in ipairs(S_SHAPES) do
      local fn = S[sh.name]
      assert(type(fn) == 'function', sh.name .. ' saknas')
      local ok, d = pcall(debug.getinfo, fn, 'S')
      assert(ok and d and type(d.source) == 'string'
         and d.source:find('item_search', 1, true) ~= nil
         and d.linedefined == sh.from and d.lastlinedefined == sh.to,
         sh.name .. ' matchar inte fryst shape (source='
            .. tostring(ok and d and d.source) .. '@'
            .. tostring(ok and d and d.linedefined) .. ')')
   end
   S._sperf_v451b = true

   local old_sif = S._start_item_finder
   S._start_item_finder = function(self, ...)
      _s.launches = _s.launches + 1
      local slot = _desc_slot(self._description)
      if slot then slot.l = slot.l + 1 end
      local t0 = _clock and _clock()
      local r = old_sif(self, ...)
      if t0 then
         local dt = _clock() - t0
         _s.launch_wall_us = _s.launch_wall_us + dt
         if slot then slot.lw = slot.lw + dt end
      end
      return r
   end

   local old_destroy = S.destroy
   S.destroy = function(self, ...)
      _s.destroys = _s.destroys + 1
      local slot = _desc_slot(self._description)
      if slot then slot.d = slot.d + 1 end
      return old_destroy(self, ...)
   end

   local old_cfc = S._call_found_cbs
   S._call_found_cbs = function(self, ...)
      _s.found_disp = _s.found_disp + 1
      local slot = _desc_slot(self._description)
      if slot then slot.fd = slot.fd + 1 end
      local t0 = _clock and _clock()
      local r = old_cfc(self, ...)
      if t0 then
         local dt = _clock() - t0
         _s.found_wall_us = _s.found_wall_us + dt
         if slot then slot.fw = slot.fw + dt end
      end
      return r
   end
end

local function _row2(tag)
   log:always('V451SEARCH %s launches=%d launch_wall_us=%d destroys=%d found_disp=%d found_wall_us=%d descs=%d',
      tag, _s.launches, _s.launch_wall_us, _s.destroys,
      _s.found_disp, _s.found_wall_us, _desc_n)
   if tag == 'FINAL' then
      -- Rank by found wall (the misattribution G-653 flagged) and by
      -- launches; print full per-desc walls for offline attribution.
      local top = {}
      for d, s in pairs(_desc) do top[#top + 1] = { d = d, s = s } end
      table.sort(top, function(a, b) return a.s.fw > b.s.fw end)
      for i = 1, math.min(10, #top) do
         local s = top[i].s
         log:always('V451DESC rank=%d launches=%d launch_wall_us=%d destroys=%d found=%d found_wall_us=%d desc=%s',
            i, s.l, s.lw, s.d, s.fd, s.fw, top[i].d)
      end
   end
end

local function _row(tag)
   log:always('V451CENSUS %s starts=%d retries=%d wall_us=%d err=%d',
      tag, _c.starts, _c.retries, _c.wall_us, _c.err)
end

function V451.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local g1 = radiant.util.get_config('v451_census', false) == true
   local g2 = radiant.util.get_config('v451_census2', false) == true
   if not g1 and not g2 then
      return
   end
   if g1 then
      local ok, err = pcall(_install)
      log:always('PATCH v451_census %s',
         ok and 'INSTALLED (read-only FabricateChunk start-/retryraknare)'
            or ('SKIPPED err=' .. tostring(err)))
      if ok then _row('SUMMARY') end
      g1 = ok
   end
   if g2 then
      pcall(_calibrate)
      local ok2, err2 = pcall(_install2)
      log:always('PATCH v451_census2 %s',
         ok2 and 'INSTALLED (ItemSearch-livscykel + callback-wall per description)'
            or ('SKIPPED err=' .. tostring(err2)))
      if ok2 then _row2('SUMMARY') end
      g2 = ok2
   end
   if (g1 or g2) and radiant.util.get_config('benchmark', false) == true then
      radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
         if g1 then pcall(function() _row('FINAL') end) end
         if g2 then pcall(function() _row2('FINAL') end) end
      end)
   end
end

return V451
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2e422d54
