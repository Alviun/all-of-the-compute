
local V072 = {}

local _installed = false
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v072shadow'))

local _order = {}          -- Activation order: [i] = spatial partition.
local _index = setmetatable({}, { __mode = 'k' })   -- sp -> ordering index.
local _n = 0

-- Hi-res wall clock (same probe as v334/v590: radiant.get_realtime is
-- tick-cached and reads 0 over a single callback). pick_clock's now()
-- is in SECONDS -- convert to microseconds (mega6 unit lesson).
local _clock = nil
pcall(function()
   local SP = require 'lib.sub_profiler'
   local picked = SP.pick_clock()
   local now = nil
   if type(picked) == 'table' and type(picked.now) == 'function' then
      now = picked.now
   elseif type(picked) == 'function' then
      now = picked
   end
   if now then
      _clock = function() return now() * 1000000 end
   end
end)

local c = { s_live = 0, sp_created = 0, sp_destroyed = 0,
            wall_us = 0,
            adds = 0, removes = 0, destroys = 0, filters = 0,
            bounds_hits = 0, bounds_miss = 0, shadow_diff = 0,
            distinct_orders = 0, events_add = 0 }
V072.counters = c

local _seqs = {}
local _cur_entity = nil
local _cur_seq = nil

local function _finish_seq()
   if _cur_seq then
      local key = table.concat(_cur_seq, ',')
      if not _seqs[key] then
         _seqs[key] = true
         c.distinct_orders = c.distinct_orders + 1
      end
      c.events_add = c.events_add + 1
   end
   _cur_seq = nil
   _cur_entity = nil
end

-- Transient-stockpile arm (G-363): count creations and destructions
-- so short-lived stockpiles are separately visible in the totals.
function V072._register(sp)
   c.sp_created = c.sp_created + 1
   _n = _n + 1
   _order[_n] = sp
   _index[sp] = _n
   c.s_live = c.s_live + 1
   sp._sperf_v072_model = {}
end

function V072._deregister(sp)
   c.sp_destroyed = c.sp_destroyed + 1
   if _index[sp] then
      _order[_index[sp]] = false
      _index[sp] = nil
      c.s_live = c.s_live - 1
   end
end

local function _install()
   local SP = radiant.mods.require('stonehearth.components.stockpile.stockpile_component')
   assert(type(SP) == 'table', 'StockpileComponent saknas')
   assert(rawget(SP, '_sperf_v072') == nil, 'already installed')
   local function _owned(fn, stockname, l1, l2)
      local d = debug.getinfo(fn, 'S')
      if d.short_src:find('aoc/patches/', 1, true) then return true end
      return d.short_src:find(stockname, 1, true)
         and d.linedefined == l1 and (l2 == nil or d.lastlinedefined == l2)
   end
   assert(_owned(SP._add_item, 'stockpile_component', 269, 285),
      '_add_item okand agare: ' .. tostring(debug.getinfo(SP._add_item, 'S').short_src))
   assert(_owned(SP._remove_item, 'stockpile_component', 305, 320),
      '_remove_item okand agare: ' .. tostring(debug.getinfo(SP._remove_item, 'S').short_src))
   -- The active bounds_contain implementation comes from ACE.
   local db = debug.getinfo(SP.bounds_contain, 'S')
   assert(db.short_src:find('ace_stockpile_component', 1, true),
      'bounds_contain ar inte ACE:s: ' .. tostring(db.short_src))
   assert(type(SP._install_traces) == 'function', '_install_traces saknas')
   assert(type(SP._on_item_destroyed) == 'function', '_on_item_destroyed saknas')
   assert(type(SP._on_filter_changed) == 'function', '_on_filter_changed saknas')
   SP._sperf_v072 = true

   local old_traces = SP._install_traces
   SP._install_traces = function(self, ...)
      local r = old_traces(self, ...)
      V072._register(self)
      return r
   end

   local ddname = type(rawget(SP, '__user_destroy')) == 'function' and '__user_destroy' or 'destroy'
   local old_destroy = SP[ddname]
   SP[ddname] = function(self, ...)
      V072._deregister(self)
      return old_destroy(self, ...)
   end

   local old_add = SP._add_item
   SP._add_item = function(self, entity)
      c.adds = c.adds + 1
      local id = nil
      local pred = false
      local okP = pcall(function()
         id = entity:get_id()
         pred = (self:bounds_contain(entity)
            and stonehearth.catalog:is_item(entity:get_uri())) and true or false
      end)
      if okP then
         if pred then
            c.bounds_hits = c.bounds_hits + 1
         else
            c.bounds_miss = c.bounds_miss + 1
         end
      end
      -- Record an order fingerprint for each entity-added event.
      if id ~= _cur_entity then
         _finish_seq()
         _cur_entity = id
         _cur_seq = {}
      end
      if _cur_seq then
         _cur_seq[#_cur_seq + 1] = tostring(_index[self] or '?')
      end
      -- Wall accumulation (G-363 kvarvarande: wall-us). Tenths of ms
      -- accumulated over tens of thousands of events gives a stable
      -- aggregate even though a single call is below the clock's grain.
      local t0 = _clock and _clock() or 0
      local r = old_add(self, entity)
      if _clock then
         c.wall_us = c.wall_us + (_clock() - t0)
      end
      if okP and id then
         pcall(function()
            local actual = self._sv._item_locations[id] ~= nil
            if actual ~= pred then
               c.shadow_diff = c.shadow_diff + 1
            end
            local model = self._sperf_v072_model
            if model then
               model[id] = actual and true or nil
            end
         end)
      end
      return r
   end

   local old_remove = SP._remove_item
   SP._remove_item = function(self, id)
      c.removes = c.removes + 1
      _finish_seq()
      pcall(function()
         local had = self._sv._item_locations[id] ~= nil
         local model = self._sperf_v072_model
         if model then
            local shadow_had = model[id] == true
            if had ~= shadow_had then
               c.shadow_diff = c.shadow_diff + 1
            end
            model[id] = nil
         end
      end)
      local t0 = _clock and _clock() or 0
      local r = old_remove(self, id)
      if _clock then
         c.wall_us = c.wall_us + (_clock() - t0)
      end
      return r
   end

   local old_dest = SP._on_item_destroyed
   SP._on_item_destroyed = function(self, ...)
      c.destroys = c.destroys + 1
      return old_dest(self, ...)
   end
   local old_filter = SP._on_filter_changed
   SP._on_filter_changed = function(self, ...)
      c.filters = c.filters + 1
      return old_filter(self, ...)
   end

   local fake = setmetatable({
      _sv = { _item_locations = {} },
      _sperf_v072_model = {},
      bounds_contain = function() return false end,
   }, { __index = SP })
   local fe = {
      get_id = function() return -72072 end,
      get_uri = function() return 'stonehearth:resources:wood:oak_log' end,
   }
   local okS = pcall(function() SP._add_item(fake, fe) end)
   assert(okS, 'v072 sjalvtest: add-vagen kastade')
   assert(c.adds == 1 and c.bounds_miss == 1 and c.shadow_diff == 0,
      'v072 sjalvtest foll: adds=' .. c.adds .. ' miss=' .. c.bounds_miss
      .. ' diff=' .. c.shadow_diff)
   fake._sperf_v072_model[-72072] = true
   pcall(function() SP._remove_item(fake, -72072) end)
   assert(c.removes == 1 and c.shadow_diff == 1,
      'v072 sjalvtest: remove-larmet tog inte (diff=' .. c.shadow_diff .. ')')
   for k in pairs(c) do c[k] = 0 end
   _seqs = {}
   _cur_seq = nil
   _cur_entity = nil

   local ticks = 0
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('sperf v072 shadow', 5000, function()
      if done then return end
      ticks = ticks + 1
      local sp2 = rawget(_G, 'aoc')
      local finished = sp2 and sp2.benchmark_done == true
      if finished or ticks % 12 == 0 then
         -- callbacks_total = adds + removes ONLY: destroys route through
         -- the remove chain and must not be double-counted (G-363).
         log:always('V072SHADOW %s s_live=%d sp_created=%d sp_destroyed=%d adds=%d removes=%d destroys=%d callbacks_total=%d wall_ms=%d filters=%d bounds_hits=%d bounds_miss=%d shadow_diff=%d add_events=%d distinct_orders=%d',
            finished and 'FINAL' or 'SUMMARY', c.s_live,
            c.sp_created, c.sp_destroyed, c.adds, c.removes,
            c.destroys, c.adds + c.removes,
            math.floor(c.wall_us / 1000 + 0.5),
            c.filters, c.bounds_hits, c.bounds_miss,
            c.shadow_diff, c.events_add, c.distinct_orders)
         if finished then
            log:always('V072CLOCK %s', _clock and 'hi' or 'none')
         end
      end
      if finished then
         done = true
         if interval then interval:destroy(); interval = nil end
      end
   end)
end

function V072.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v072_shadow', false) ~= true then
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v072_shadow %s%s',
      ok and 'INSTALLED (read-only dispatcher shadow, selftest gron)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
end

return V072
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 0208e198
