--[[
   V-761 start pacing (gate v761_pace_fix, default OFF until its fix/control cells; kill switch false; SP only via
   lib.mp_gate). ACE's watchdog reboot rule is kept unchanged (Alviun G-1176: "behåll återhämtningsregeln").

   Cost. RestockDirector:_ensure_started (ace restock_director.lua:319-364) runs, inside the frame that starts the
   director, _on_item_added(item, true) -- a full _rate_item -- for every inventory item that is not in the world
   (:352-357). Every watchdog reboot (ace_inventory.lua:184-186) and every load starts directors this way; on the
   Ottoman save 167 reboots in 18 minutes cost 7.3 s of reboot callback wall, single frames up to 184 ms
   (cells_fix_20261020_082430).

   Fix. A replica of _ensure_started in which only that loop changes: the same items are selected at the same moment
   by the same exists_in_world test (an array snapshot in pairs order), and the director's own _on_item_added(item,
   true) runs for them over the following game loops, SLICE per loop, from an owned game-loop listener. Every other
   line -- asserts, spatial cache, search-source entity, item filter finder, lease listener, rating-cache interval,
   _started -- is ACE's, in ACE's order. _ensure_stopped retires the listener first (idempotent) and then runs ACE's
   body; a slice never touches a stopped or destroyed director. Total work is the same, only its spread changes.
   Errand generation waits for the whole queue, as in ACE: while a director's slicer is live its
   _mark_ready_to_generate_new_errands (:394-401) only records that a pass is wanted, a pass scheduled during the
   spread start itself is withdrawn the same way ACE's destroy (:131-134) withdraws it, and after the last slice one
   ACE pass runs over the complete queue. Without that hold every slice scheduled its own pass over a partial queue
   (more passes, more failed-item requeues: cells_fix_20261020_092849 against cells_control_20261020_095022).
   Admission: ACE 0.9.6.22; all three bodies at their pinned spans and body hashes; not with V-439's handoff (its
   pre-init shadow blocks the constructor's own walk). MP: MPGate.latched() first -> ACE's body.
   Receipt: one bounded `V761PACE DELIVERED #1` the first time, outside a cell, a start spread more than SLICE items.
   Diagnostics only while the census (mods.aoc.v288_census) is on: slice wall (total, max, >=5/10/30 ms) and a frame
   probe that times each server game loop and books it as a slice frame, the frame of a released generation pass, or
   another frame (counts, >=60/100 ms, max per class).
]]

local MPGate = require 'lib.mp_gate'

local V761P = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v761pace'))
local _installed = false
local _active = false
local _c = { starts = 0, spread_starts = 0, items = 0, slices = 0, max_items = 0, retired = 0, stopped_mid = 0,
             delegated_mp = 0, cell_spread = 0, delivered = 0, err = 0, slice_us = 0, slice_max_us = 0,
             gen_held = 0, gen_withdrawn = 0, gen_released = 0, slice_ge5 = 0, slice_ge10 = 0, slice_ge30 = 0 }
V761P.counters = _c
V761P._cell_active = false
local _clock = nil   -- lib.host_clock while the diagnostic census is on

-- frame probe (census only): fs_* slice frames, fp_* released-pass frames, fo_* other frames
local _fr = { prev = nil, slice = false, pass = false, pass_next = false }
local _fc = { fs_n = 0, fs_60 = 0, fs_100 = 0, fs_max = 0, fp_n = 0, fp_60 = 0, fp_100 = 0, fp_max = 0,
              fo_n = 0, fo_60 = 0, fo_100 = 0, fo_max = 0 }
V761P.frames = _fc
local function _book_frame(cls, us)
   _fc[cls .. '_n'] = _fc[cls .. '_n'] + 1
   if us >= 60000 then _fc[cls .. '_60'] = _fc[cls .. '_60'] + 1 end
   if us >= 100000 then _fc[cls .. '_100'] = _fc[cls .. '_100'] + 1 end
   if us > _fc[cls .. '_max'] then _fc[cls .. '_max'] = us end
end
local function _frame_probe()
   local now = _clock.now_us()
   if now == nil then return end
   if _fr.prev then
      local us = now - _fr.prev
      _book_frame(_fr.pass and 'fp' or (_fr.slice and 'fs' or 'fo'), us)
   end
   _fr.prev, _fr.slice, _fr.pass = now, false, _fr.pass_next
   _fr.pass_next = false
end

local SLICE = 150
V761P.SLICE = SLICE
local RD_PATH = 'stonehearth.services.server.inventory.restock_director'
local FILE = 'stonehearth_ace/services/server/inventory/restock_director.lua'
local PINS = {
   _ensure_started = { FILE, 319, 364, 'fd66c6d8:3051' },
   _ensure_stopped = { FILE, 366, 392, 'c692c2b9:664' },
   _mark_ready_to_generate_new_errands = { FILE, 394, 401, 'e95bf427:442' },
}
V761P.PINS = PINS

function V761P.body_hash(fn)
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

local function _pin(fn, name)
   local p = PINS[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower()
   assert(src:sub(-#p[1]) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3],
      name .. ' drifted: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = V761P.body_hash(fn)
   assert(h == p[4], name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. p[4])
end

-- the owned slicer of one director: retired first by _ensure_stopped, and by itself when done
local function _retire(self)
   local s = rawget(self, '_aoc_v761_slicer')
   if s then
      self._aoc_v761_slicer = nil
      if s.handle then pcall(function() s.handle:destroy() end) end
      _c.retired = _c.retired + 1
   end
end

local function _start_slicer(self, list)
   _c.spread_starts = _c.spread_starts + 1
   if #list > _c.max_items then _c.max_items = #list end
   if V761P._cell_active then
      _c.cell_spread = _c.cell_spread + 1
   elseif _c.delivered == 0 then
      _c.delivered = 1
      pcall(function()
         log:always('V761PACE DELIVERED #1 a restock director start queued %d stored items over %d game loops instead of one frame', #list, math.ceil(#list / SLICE))
      end)
   end
   local s = { list = list, i = 0 }
   self._aoc_v761_slicer = s
   s.handle = radiant.on_game_loop('aoc v761 restock start slicer', function()
      if rawget(self, '_aoc_v761_slicer') ~= s or not self._started then
         -- stopped (or replaced) meanwhile: _ensure_stopped retired us, or a later start owns the slot
         if rawget(self, '_aoc_v761_slicer') == s then _retire(self) end
         if s.handle then pcall(function() s.handle:destroy() end); s.handle = nil end
         _c.stopped_mid = _c.stopped_mid + 1
         return
      end
      _c.slices = _c.slices + 1
      local t0 = _clock and _clock.now_us()
      local last = math.min(s.i + SLICE, #s.list)
      for k = s.i + 1, last do
         local item = s.list[k]
         s.list[k] = false
         self:_on_item_added(item, true)
      end
      _c.items = _c.items + (last - s.i)
      s.i = last
      if s.i >= #s.list then
         _retire(self)
         -- the queue is complete: the held generation pass runs now, through ACE's own scheduler
         if s.gen_pending then
            _c.gen_released = _c.gen_released + 1
            self:_mark_ready_to_generate_new_errands()
            _fr.pass_next = true
         end
      end
      local t1 = t0 and _clock.now_us()
      if t1 then
         local us = t1 - t0
         _c.slice_us = _c.slice_us + us
         if us > _c.slice_max_us then _c.slice_max_us = us end
         if us >= 5000 then _c.slice_ge5 = _c.slice_ge5 + 1 end
         if us >= 10000 then _c.slice_ge10 = _c.slice_ge10 + 1 end
         if us >= 30000 then _c.slice_ge30 = _c.slice_ge30 + 1 end
         _fr.slice = true
      end
   end)
end

function V761P._wrap(RD, constants)
   local orig_started, orig_stopped = rawget(RD, '_ensure_started'), rawget(RD, '_ensure_stopped')
   local orig_mark = rawget(RD, '_mark_ready_to_generate_new_errands')
   V761P.orig_started, V761P.orig_stopped, V761P.orig_mark = orig_started, orig_stopped, orig_mark
   local exists_in_world = radiant.entities.exists_in_world
   local Point3 = _radiant.csg.Point3
   local RESERVATION_LEASE_NAME = constants.ai.RESERVATION_LEASE_NAME
   local ITEM_RATING_CACHE_RESET_INTERVAL_SEC = constants.inventory.restock_director.ITEM_RATING_CACHE_RESET_INTERVAL_SEC
   RD._aoc_v761p = true

   -- replica of _ensure_started (:319-364); only the stored-items walk (:352-357) is spread
   RD._ensure_started = function(self, ...)
      if MPGate.latched() or not _active then
         if MPGate.latched() then _c.delegated_mp = _c.delegated_mp + 1 end
         return orig_started(self, ...)
      end
      if self._started then
         return
      end
      _c.starts = _c.starts + 1

      assert(not self._item_spatial_cache)
      assert(not self._item_filter_finder_src_entity)
      assert(not self._item_filter_finder)
      assert(not self._lease_release_listener)

      -- Watch for restockable items.
      self._item_spatial_cache = stonehearth.ai:create_spatial_cache(self._is_restockable_predicate, self._is_restockable_predicate_key, 'restock_director')
      self._item_filter_finder_src_entity = radiant.entities.create_entity('stonehearth:object:anchor', { debug_text = 'restock director search source' })
      radiant.terrain.place_entity_at_exact_location(self._item_filter_finder_src_entity, Point3(0, 0, 0))
      self._item_filter_finder = _radiant.sim.create_item_filter_finder(self._item_filter_finder_src_entity, self._is_restockable_predicate_key)
         :set_added_cb(function(e)
               self:_on_item_added(e, true)
            end)
         :set_reappraise_cb(function(e)
               self:_on_item_added(e)
            end)
         :start()

      -- When an item becomes available for interaction, see if we can schedule it (maybe again).
      self._lease_release_listener = radiant.events.listen(radiant, 'stonehearth:lease_released', function(e)
            local entity = radiant.entities.get_entity(e.entity_id)
            if entity and entity:is_valid() and e.lease_name == RESERVATION_LEASE_NAME and stonehearth.ai:fast_call_filter_fn(self._is_restockable_predicate, entity) then
               self:_on_item_added(entity)
            end
         end)

      -- Items already inside crates: the same selection now; up to SLICE of them are added here as in ACE, a longer
      -- list over the next game loops.
      local list = {}
      for _, item in pairs(self._inventory:get_all_items()) do
         if not exists_in_world(item) then
            list[#list + 1] = item
         end
      end
      local spread = #list > SLICE
      if not spread then
         for k = 1, #list do self:_on_item_added(list[k], true) end
         _c.items = _c.items + #list
      end

      self._item_rating_cache_clear_interval = radiant.set_realtime_interval('clear item rating cache', ITEM_RATING_CACHE_RESET_INTERVAL_SEC * 1000.0, function()
            self._item_rating_cache = {}
         end)

      self._started = true

      if spread then
         _retire(self)
         _start_slicer(self, list)
         -- a pass scheduled during this start (world items from the filter finder) waits for the full queue too
         local gt = rawget(self, '_generate_on_next_frame_timer')
         if gt then
            gt:destroy()
            self._generate_on_next_frame_timer = nil
            self._aoc_v761_slicer.gen_pending = true
            _c.gen_withdrawn = _c.gen_withdrawn + 1
         end
      end
   end

   RD._ensure_stopped = function(self, ...)
      _retire(self)
      return orig_stopped(self, ...)
   end

   -- while a slicer is live a generation request is held (once) for the end of the queue; otherwise ACE's body
   RD._mark_ready_to_generate_new_errands = function(self, ...)
      local s = rawget(self, '_aoc_v761_slicer')
      if s and _active and not MPGate.latched() then
         if not s.gen_pending then
            s.gen_pending = true
            _c.gen_held = _c.gen_held + 1
         end
         return
      end
      return orig_mark(self, ...)
   end
end

local function _install()
   local RD = radiant.mods.require(RD_PATH)
   assert(type(RD) == 'table', 'RestockDirector missing')
   assert(rawget(RD, '_aoc_v761p') == nil, 'already patched')
   assert(radiant.util.get_config('v439_handoff', false) ~= true, 'V-439 handoff is on (its pre-init shadow owns the constructor walk)')
   local info = radiant.resources.load_json('/stonehearth_ace/version.json')
   assert(info and require('lib.ace_version').known(info.version, 'v761_pace'), 'ACE ' .. tostring(info and info.version) .. ' != locked 0.9.6.22/0.9.6.22b')
   _pin(rawget(RD, '_ensure_started'), '_ensure_started')
   _pin(rawget(RD, '_ensure_stopped'), '_ensure_stopped')
   _pin(rawget(RD, '_mark_ready_to_generate_new_errands'), '_mark_ready_to_generate_new_errands')
   V761P._wrap(RD, stonehearth.constants)
end

function V761P.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v761_pace_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v761_pace_fix SKIPPED (ACE not present)')
      return
   end
   if radiant.util.get_config('v761_pace_fix', false) ~= true then
      log:always('PATCH v761_pace_fix SKIPPED (default off until its cells; mods.aoc.v761_pace_fix=true opts in)')
      return
   end
   local ok, err = pcall(_install)
   if ok then _active = true end
   log:always('PATCH v761_pace_fix %s', ok and ('INSTALLED (restock director starts queue stored items over game loops, ' .. SLICE .. ' per loop, one errand generation pass after the full queue; watchdog rule unchanged; MP delegates to stock)') or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v761pace', _c) end)
      if radiant.util.get_config('v288_census', false) == true then
         pcall(function()
            local Clock = require 'lib.host_clock'
            if Clock.certify() then
               _clock = Clock
               V761P._probe = radiant.on_game_loop('aoc v761 frame probe', _frame_probe)
            end
         end)
      end
   end
end

V761P._set_active = function(on) _active = on == true end

return V761P
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2877e887
