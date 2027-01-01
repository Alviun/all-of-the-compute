--[[
   V-761 start pacing (v761_pace_fix, default on; kill switch false; MPGate first). ACE's watchdog rule that
   restarts a stuck restock director is kept unchanged (Alviun G-1176: "behåll återhämtningsregeln").

   Cost. A director's start (ACE restock_director.lua RestockDirector:_ensure_started) hands every inventory item that
   is not in the world to _on_item_added(item, true), which rates and queues it, inside one server turn; the next turn's
   generation pass then pops the whole queue. In a town where nothing can be restocked the watchdog restarts the
   director every 3.5 game hours: Rhekholm (16,500 stored items), 37 of 37 restarts between 23 and 28 December 2026 had
   a turn of 188-418 ms followed by one of 102-224 ms; Ottoman 2 of 152 over 100 ms, New Sumter 0 of 23. In
   Rhekholm it is the director of the workshops' input bins; six restarts by turns gave a longest stop of 284, 258 and
   308 ms without and 144, 134 and 119 ms with the pacing (cells_fix_20261229_024208).

   Fix, by wrappers only (no ACE body is copied):
   1. While ACE's own _ensure_started runs, the instance's _on_item_added collects the (item, true) calls. Up to SLICE
      items are added as soon as the body returns; a longer list over the next game loops, SLICE per loop, through the
      director's live _on_item_added. A request for a generation pass made meanwhile is held until the last slice.
   2. An item the director's own restockable test refuses (nearly all for the storages, few for the input bins) goes through the same
      _on_item_added, so ACE's quality, undeploy and rating caches are filled as before, but its push lands in a list
      beside the queue. ACE's pass would pop it, ask the same test twice and forget it. The list keeps ACE's rating. It
      is pushed for real when a storage is added or its filter changes (the one stored-item change that ACE's queue
      would still have noticed), counts as queued for the watchdog's has_items_in_queue, and is dropped when a pass
      returns nothing, which is when ACE's queue would be empty too.
   What may differ from ACE: an item's turn among items of the same rating; up to N/SLICE game loops before the first pass
   of a start; and after a filter change also the crate's items that ACE's passes had already forgotten are found, which
   ACE does at the next restart.
   _ensure_stopped retires the slices first and then runs ACE's body; a slice never touches a stopped director. An
   error in one item is reported once and costs that item only.
   A director built from a V-439 handoff (haulers were on their way when ACE restarted it) has that patch's shadow on
   _on_item_added during its constructor: its start runs ACE's body in one go.
   Installed after V-1027, which pins ACE's _on_storage_added.
   Receipt: one bounded `V761PACE DELIVERED #1`, outside a cell, the first time a start is spread.
]]

local MPGate = require 'lib.mp_gate'

local V761P = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v761pace'))
local _installed = false
local _active = false
local _c = { starts = 0, spread_starts = 0, items = 0, slices = 0, max_items = 0, retired = 0, stopped_mid = 0,
             delegated_mp = 0, cell_spread = 0, delivered = 0, err = 0, gen_held = 0, gen_withdrawn = 0,
             gen_released = 0, aside = 0, aside_back = 0, aside_done = 0 }
V761P.counters = _c
V761P._cell_active = false
V761P.aside = true   -- control bit v761_aside=false: every item goes to the queue, only the spread remains

local SLICE = 150
V761P.SLICE = SLICE
local RD_PATH = 'stonehearth.services.server.inventory.restock_director'
local WRAPPED = { '_ensure_started', '_ensure_stopped', '_mark_ready_to_generate_new_errands', '_on_storage_added',
                  '_get_next_restockable_item', 'has_items_in_queue' }

-- the items a start's restockable test refused: ACE's queue contents that no pass can use, with ACE's ratings
local Aside = {}
Aside.__index = Aside
function Aside:push(rating, item)
   local n = self.n + 1
   self.n = n
   self.rating[n], self.item[n] = rating, item
end
local function _new_aside() return setmetatable({ n = 0, rating = {}, item = {} }, Aside) end

local function _give_back(self)
   local a = rawget(self, '_aoc_v761_aside')
   if a == nil then return end
   self._aoc_v761_aside = nil
   for i = 1, a.lq.n do self._restockable_items_queue:push(a.lq.rating[i], a.lq.item[i]) end
   for i = 1, a.hq.n do self._restockable_high_quality_items_queue:push(a.hq.rating[i], a.hq.item[i]) end
   _c.aside_back = _c.aside_back + a.lq.n + a.hq.n
end

local function _add_aside(self, item)
   local a = rawget(self, '_aoc_v761_aside')
   if a == nil then
      a = { lq = _new_aside(), hq = _new_aside() }
      self._aoc_v761_aside = a
   end
   local lq, hq = self._restockable_items_queue, self._restockable_high_quality_items_queue
   self._restockable_items_queue, self._restockable_high_quality_items_queue = a.lq, a.hq
   local ok, err = pcall(self._on_item_added, self, item, true)
   self._restockable_items_queue, self._restockable_high_quality_items_queue = lq, hq
   _c.aside = _c.aside + 1
   if not ok then error(err, 0) end
end

local function _add(self, item)
   if V761P.aside and item and item:is_valid() and
         not stonehearth.ai:fast_call_filter_fn(self._is_restockable_predicate, item) then
      _add_aside(self, item)
   else
      self:_on_item_added(item, true)
   end
end

-- items s.i+1 .. last; an error costs its own item
local function _run(self, s, last)
   while s.i < last do
      local ok, err = pcall(function()
         while s.i < last do
            local k = s.i + 1
            local item = s.list[k]
            s.list[k] = false
            s.i = k
            _c.items = _c.items + 1
            _add(self, item)
         end
      end)
      if not ok then
         _c.err = _c.err + 1
         require('lib.runtime_fault').once('v761.item', err)
      end
   end
end

-- the owned slicer of one director: retired first by _ensure_stopped, and by itself when done
local function _retire(self)
   local s = rawget(self, '_aoc_v761_slicer')
   if s then
      self._aoc_v761_slicer = nil
      if s.handle then pcall(function() s.handle:destroy() end); s.handle = nil end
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
         log:always('V761PACE DELIVERED #1 a restock director start queued %d stored items over %d game loops instead of one', #list, math.ceil(#list / SLICE))
      end)
   end
   local s = { list = list, i = 0 }
   self._aoc_v761_slicer = s
   s.handle = radiant.on_game_loop('aoc v761 restock start slicer', function()
      if rawget(self, '_aoc_v761_slicer') ~= s or not self._started then
         -- stopped or replaced meanwhile
         if rawget(self, '_aoc_v761_slicer') == s then _retire(self) end
         if s.handle then pcall(function() s.handle:destroy() end); s.handle = nil end
         _c.stopped_mid = _c.stopped_mid + 1
         return
      end
      _c.slices = _c.slices + 1
      _run(self, s, math.min(s.i + SLICE, #list))
      if s.i >= #list and rawget(self, '_aoc_v761_slicer') == s then
         _retire(self)
         if s.gen_pending then
            _c.gen_released = _c.gen_released + 1
            self:_mark_ready_to_generate_new_errands()
         end
      end
   end)
end

local function _pass_done(self, ...)
   if (...) == nil and rawget(self, '_aoc_v761_aside') ~= nil then
      self._aoc_v761_aside = nil
      _c.aside_done = _c.aside_done + 1
   end
   return ...
end

function V761P._wrap(RD)
   local o = {}
   for _, name in ipairs(WRAPPED) do
      o[name] = RD[name]
      assert(type(o[name]) == 'function', name .. ' missing')
   end
   assert(type(RD._on_item_added) == 'function', '_on_item_added missing')
   V761P.orig = o
   RD._aoc_v761p = true

   RD._ensure_started = function(self, ...)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return o._ensure_started(self, ...)
      end
      if not _active or self._started or rawget(self, '_on_item_added') ~= nil then
         return o._ensure_started(self, ...)
      end
      _c.starts = _c.starts + 1
      local list = {}
      self._on_item_added = function(s, item, first, ...)
         if s == self and first == true and select('#', ...) == 0 then
            list[#list + 1] = item
            return
         end
         return RD._on_item_added(s, item, first, ...)
      end
      local ok, err = pcall(o._ensure_started, self, ...)
      self._on_item_added = nil
      if not ok then error(err, 0) end
      if #list > SLICE and self._started then
         _retire(self)
         _start_slicer(self, list)
         -- a pass already asked for waits for the full queue
         local gt = rawget(self, '_generate_on_next_frame_timer')
         if gt then
            gt:destroy()
            self._generate_on_next_frame_timer = nil
            self._aoc_v761_slicer.gen_pending = true
            _c.gen_withdrawn = _c.gen_withdrawn + 1
         end
      else
         _run(self, { list = list, i = 0 }, #list)
      end
   end

   RD._ensure_stopped = function(self, ...)
      _retire(self)
      self._aoc_v761_aside = nil   -- a later start hands over every stored item again
      return o._ensure_stopped(self, ...)
   end

   RD._mark_ready_to_generate_new_errands = function(self, ...)
      local s = rawget(self, '_aoc_v761_slicer')
      if s then
         if not s.gen_pending then
            s.gen_pending = true
            _c.gen_held = _c.gen_held + 1
         end
         return
      end
      return o._mark_ready_to_generate_new_errands(self, ...)
   end

   RD._on_storage_added = function(self, ...)
      if rawget(self, '_aoc_v761_aside') ~= nil then _give_back(self) end
      return o._on_storage_added(self, ...)
   end

   RD._get_next_restockable_item = function(self, ...)
      if rawget(self, '_aoc_v761_aside') == nil then return o._get_next_restockable_item(self, ...) end
      return _pass_done(self, o._get_next_restockable_item(self, ...))
   end

   RD.has_items_in_queue = function(self, ...)
      if rawget(self, '_aoc_v761_aside') ~= nil or rawget(self, '_aoc_v761_slicer') ~= nil then return true end
      return o.has_items_in_queue(self, ...)
   end
end

local function _install()
   local RD = radiant.mods.require(RD_PATH)
   assert(type(RD) == 'table', 'RestockDirector missing')
   assert(rawget(RD, '_aoc_v761p') == nil, 'already patched')
   V761P._wrap(RD)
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
   if radiant.util.get_config('v761_pace_fix', true) == false then
      log:always('PATCH v761_pace_fix SKIPPED (kill switch mods.aoc.v761_pace_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if ok then
      _active = true
      V761P.aside = radiant.util.get_config('v761_aside', true) ~= false
   end
   log:always('PATCH v761_pace_fix %s', ok and ('INSTALLED (restock director starts queue stored items over game loops, ' .. SLICE .. ' per loop, items already in place kept beside the queue' .. (V761P.aside and '' or ' OFF') .. '; watchdog rule unchanged; MP runs ACE\'s body)') or ('SKIPPED (' .. tostring(err) .. ')'))
   if ok then pcall(function() require('lib.perf_counters').register('v761pace', _c) end) end
end

V761P._set_active = function(on) _active = on == true end

return V761P
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2877e887
