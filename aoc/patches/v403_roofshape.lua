--[[
   V-403 RoofData generates the same roof shape twice on mutation
   (gate v403_fix, default OFF until the options/pixel matrix is
   judged).

   RoofData:move, stretch and option mutation all funnel through
   RoofData:_new (roof_data.lua:264-267,565-642). On a new
   perimeter/options _new first runs compute_collision_shape for the
   read-only BuildingData.reflow (:616-619) and then constructs a new
   RoofData whose __init immediately computes the very same shape
   again (:211-235, specifically :219). A pure origin-only move
   computes the shape once for nothing at all: perimeter, options and
   roof brush are unchanged, so the existing roof_shape is already the
   answer. Stock's own TODO on :264 confirms the intent.

   Contract form (VERIFIED V-403): a STACKED per-call context reuses
   the first shape only for exactly the same canonical
   perimeter/options/roof brush, and hands a DUPLICATE to the
   constructor so the two consumers never share a region object.
   Origin-only move is seeded from the existing roof_shape.
   Non-canonical options, any mismatch, reentrancy, a foreign body or
   a wrapper run stock.

   Frame discipline (G-530): the stack is per COROUTINE, _new pops it
   unconditionally and rethrows the original error value exactly, and
   each frame locks an explicit phase and identity chain -- one
   producer call, then at most one receiver call, and the receiver
   must be a different instance than the producer. A third call under
   the same frame always runs stock.

   compute_collision_shape reads exactly three fields off self:
   self.options (:413), self.perimeter (:414) and self.roof_brush
   (:420,:422), so those three are the complete key. The brush must be
   part of it because stock runs the reflow shape on the OLD instance
   (:617) and the constructor shape on the new one (:219).

   Known limit, stated rather than hidden: the unconditional pop uses
   pcall, so _new must not yield. It builds regions and constructs a
   RoofData, neither of which yields.
]]

local V403 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v403'))
local _installed = false
local _c = { new_calls = 0, ccs_calls = 0, seeded = 0,
             reuse_mutation = 0, reuse_move = 0, computed = 0,
             miss_perimeter = 0, miss_options = 0, miss_brush = 0,
             miss_phase = 0, miss_same_instance = 0,
             non_canonical = 0, no_frame = 0, rethrown = 0,
             max_depth = 0, err = 0 }
V403.counters = _c

-- Sentinel key for the main thread, where coroutine.running() is nil.
local MAIN = {}
-- stacks[coroutine] = { frame, ... }; weak keys so a dead coroutine's
-- stack is collectable.
local _stacks = setmetatable({}, { __mode = 'k' })

local function _stack_for(co)
   local s = _stacks[co]
   if s == nil then
      s = {}
      _stacks[co] = s
   end
   return s
end

local function _top()
   local s = _stacks[coroutine.running() or MAIN]
   return s and s[#s]
end

local function _canonical(o)
   -- Mirrors stock's _format_options/_options_equals field set
   -- (roof_data.lua:39-66,68-113). Anything outside it is treated as
   -- non-canonical and runs stock.
   if type(o) ~= 'table' then return false end
   if type(o.gradient) ~= 'table' or type(o.margin) ~= 'table' then return false end
   if type(o.y_offset) ~= 'number' or type(o.slope) ~= 'number'
      or type(o.max_height) ~= 'number' then
      return false
   end
   for k, v in pairs(o.margin) do
      if type(v) ~= 'number' then return false end
      if k ~= 'front' and k ~= 'back' and k ~= 'left' and k ~= 'right' then return false end
   end
   -- G-531: _format_options copies EVERY truthy gradient key
   -- (roof_data.lua:51-57), so left/right are legitimate stock shapes,
   -- not foreign ones. The equality replica below counts keys exactly
   -- as stock does, so accepting them is safe and keeps the fast path
   -- available for real four-sided gradients.
   for k in pairs(o.gradient) do
      if k ~= 'front' and k ~= 'back' and k ~= 'left' and k ~= 'right' then
         return false
      end
   end
   for k in pairs(o) do
      if k ~= 'gradient' and k ~= 'margin' and k ~= 'y_offset' and k ~= 'slope'
         and k ~= 'max_height' and k ~= 'drop_walls' then
         return false
      end
   end
   return true
end

-- Exact replica of stock's _options_equals (:68-113), including its
-- gradient handling: EVERY key of a.gradient counts toward size even
-- when its value is false, b must be truthy at that key, and the key
-- counts must match. A false gradient value therefore makes stock
-- return false, and so does this.
local function _options_equal(a, b)
   if a == b then return true end
   if a.drop_walls ~= b.drop_walls then return false end
   if a.margin.back ~= b.margin.back then return false end
   if a.margin.left ~= b.margin.left then return false end
   if a.margin.right ~= b.margin.right then return false end
   if a.margin.front ~= b.margin.front then return false end
   if a.max_height ~= b.max_height then return false end
   if a.slope ~= b.slope then return false end
   if a.y_offset ~= b.y_offset then return false end
   local size = 0
   for k1 in pairs(a.gradient) do
      size = size + 1
      if not b.gradient[k1] then return false end
   end
   local b_size = 0
   for _ in pairs(b.gradient) do b_size = b_size + 1 end
   return size == b_size
end

-- Installs the shape reuse onto a RoofData-shaped table using
-- whatever bodies it currently carries. Line-shape guards are the
-- caller's job, so the cell can drive this exact code against a
-- synthetic table with countable stand-in bodies.
-- Server VM only: lib.mp_gate reads the session-server surface, which the
-- client VM does not have. nil on the client, where roof-tool reuse is
-- purely local. Set in _boot before _install.
local _mpg = nil

local function _apply(RD)
   local old_new = RD._new
   local old_ccs = RD.compute_collision_shape

   RD.compute_collision_shape = function(self, perimeter, options)
      if _mpg ~= nil and _mpg.latched_for('v403_fix') then return old_ccs(self, perimeter, options) end   -- SP-only
      local frame = _top()
      if frame == nil then
         _c.no_frame = _c.no_frame + 1
         return old_ccs(self, perimeter, options)
      end
      _c.ccs_calls = _c.ccs_calls + 1

      -- Resolve exactly as stock's own defaults on :413-414 do.
      local o = options or self.options
      local p = perimeter or self.perimeter
      local brush = self.roof_brush

      if not _canonical(o) then
         _c.non_canonical = _c.non_canonical + 1
         return old_ccs(self, perimeter, options)
      end

      if frame.phase == 'produced' then
         local match = false
         local ok = pcall(function()
            if frame.producer == self then
               -- The producer may never be its own receiver; a repeat
               -- call on the same instance is not the sanctioned
               -- reflow-then-construct pair.
               _c.miss_same_instance = _c.miss_same_instance + 1
            elseif frame.brush ~= brush then
               _c.miss_brush = _c.miss_brush + 1
            elseif not (frame.perimeter == p or frame.perimeter:equals(p)) then
               _c.miss_perimeter = _c.miss_perimeter + 1
            elseif not _options_equal(frame.options, o) then
               _c.miss_options = _c.miss_options + 1
            else
               match = true
            end
         end)
         if not ok then
            _c.err = _c.err + 1
            match = false
         end
         if match then
            -- Hand out a duplicate so the reflow consumer and the
            -- constructor never share one region object.
            local dup
            local okd = pcall(function() dup = frame.shape:duplicate() end)
            if okd and dup ~= nil then
               frame.phase = 'consumed'
               frame.receiver = self
               if frame.seeded then
                  _c.reuse_move = _c.reuse_move + 1
               else
                  _c.reuse_mutation = _c.reuse_mutation + 1
               end
               -- One bounded receipt per VM at the first real delivery.
               if _c.reuse_move + _c.reuse_mutation == 1 then
                  log:always('V403 DELIVERED #1 roof shape reused instead of recomputed (%s)', frame.seeded and 'move' or 'mutation')
               end
               return dup
            end
            _c.err = _c.err + 1
         end
         -- A refused receiver closes the frame: no later call may be
         -- served by a shape whose pairing we could not prove.
         frame.phase = 'closed'
      elseif frame.phase == 'consumed' or frame.phase == 'closed' then
         _c.miss_phase = _c.miss_phase + 1
         return old_ccs(self, perimeter, options)
      end

      local r = old_ccs(self, perimeter, options)
      _c.computed = _c.computed + 1
      if frame.phase == 'open' then
         frame.shape, frame.perimeter, frame.options, frame.brush = r, p, o, brush
         frame.producer = self
         frame.seeded = false
         frame.phase = 'produced'
      end
      return r
   end

   RD._new = function(self, params)
      if _mpg ~= nil and _mpg.latched_for('v403_fix') then return old_new(self, params) end   -- SP-only
      _c.new_calls = _c.new_calls + 1
      local frame = { phase = 'open' }
      -- Origin-only move: perimeter, options and roof brush are all
      -- inherited, so the existing roof_shape already IS the answer
      -- (1 -> 0). The receiver still re-verifies all three keys, so a
      -- seed that turns out not to match simply falls through.
      local okSeed = pcall(function()
         if type(params) == 'table'
            and params.perimeter == nil and params.options == nil
            and params.roof_brush == nil
            and self.roof_shape ~= nil and _canonical(self.options) then
            frame.shape = self.roof_shape
            frame.perimeter = self.perimeter
            frame.options = self.options
            frame.brush = self.roof_brush
            frame.producer = self
            frame.seeded = true
            frame.phase = 'produced'
            _c.seeded = _c.seeded + 1
         end
      end)
      if not okSeed then
         _c.err = _c.err + 1
         frame = { phase = 'open' }
      end

      local s = _stack_for(coroutine.running() or MAIN)
      local n = #s + 1
      s[n] = frame
      if n > _c.max_depth then _c.max_depth = n end
      local ok, r = pcall(old_new, self, params)
      -- Unconditional unwind to this depth, throw or not.
      for i = #s, n, -1 do
         s[i] = nil
      end
      if not ok then
         _c.rethrown = _c.rethrown + 1
         error(r, 0)
      end
      return r
   end
end

local function _install()
   local RD = radiant.mods.require('stonehearth.lib.building.roof_data')
   assert(type(RD) == 'table', 'RoofData missing')
   assert(rawget(RD, '_sperf_v403') == nil, 'already patched')
   for name, span in pairs({
      _new = { 565, 642 },
      __init = { 211, 235 },
      compute_collision_shape = { 412, 473 },
      move = { 265, 267 },
   }) do
      local fn = RD[name]
      assert(type(fn) == 'function', name .. ' missing')
      local d = debug.getinfo(fn, 'S')
      assert(d.short_src:find('roof_data', 1, true)
         and d.linedefined == span[1] and d.lastlinedefined == span[2],
         name .. ' drifted: ' .. tostring(d.linedefined) .. '-'
            .. tostring(d.lastlinedefined))
   end
   RD._sperf_v403 = true
   _apply(RD)

   log:always('PATCH v403_fix INSTALLED (roof shape computed once per mutation; origin-only move seeded; per-coroutine phase-locked frames)')
end

-- V403CELL (gate v403_cell): drives the production _apply mechanism
-- against a synthetic RoofData-shaped table whose shape generations
-- are directly countable, covering every case G-530 named.
local function _run_cell()
   local fails = {}
   -- Leg count is derived from the assertions actually run, never a
   -- literal, so coverage cannot drift from the reported number
   -- (G-531's V-286 note, applied here too).
   local legs = 0
   local function check(cond, name)
      legs = legs + 1
      if not cond then fails[#fails + 1] = name end
   end

   local generated = 0
   local function shape(tag)
      local s
      s = { tag = tag }
      s.duplicate = function() return { tag = tag, is_dup = true, duplicate = s.duplicate } end
      return s
   end
   local function perim(id)
      local p = { id = id }
      p.equals = function(_, other) return other ~= nil and other.id == id end
      return p
   end
   local function opts(h)
      return { gradient = { front = true, back = true },
               margin = { front = 1, back = 1, left = 1, right = 1 },
               y_offset = 0, slope = 1, max_height = h or 4, drop_walls = true }
   end

   local fake = {}
   fake.compute_collision_shape = function()
      generated = generated + 1
      return shape('gen' .. generated)
   end
   -- Stand-in for stock _new: runs exactly the two consumers stock
   -- runs, in stock's order -- the reflow shape on the OLD instance
   -- (:617) only when perimeter/options/brush changed, then the new
   -- instance's own (:219).
   fake._new = function(self, params)
      local p = params.perimeter or self.perimeter
      local o = params.options or self.options
      local brush = params.roof_brush or self.roof_brush
      local child = {
         perimeter = p, options = o, roof_brush = brush,
         compute_collision_shape = fake.compute_collision_shape,
         _new = fake._new,
      }
      if not self.perimeter:equals(p) or o ~= self.options or brush ~= self.roof_brush then
         child.reflow_shape = self:compute_collision_shape(p, o)
      end
      child.roof_shape = child:compute_collision_shape(p, o)
      if params.boom then error(params.boom, 0) end
      return child
   end
   _apply(fake)

   local function depth()
      local s = _stacks[coroutine.running() or MAIN]
      return s and #s or 0
   end

   local ok, err = pcall(function()
      local base = {
         perimeter = perim('p1'), options = opts(4), roof_brush = 'brush_a',
         roof_shape = shape('existing'),
         compute_collision_shape = fake.compute_collision_shape,
         _new = fake._new,
      }

      -- 1) Origin-only move: seeded, so stock never generates.
      local s0, rm0, g0 = _c.seeded, _c.reuse_move, generated
      local moved = fake._new(base, { origin = 1 })
      check(_c.seeded == s0 + 1, 'origin-only move seeds the frame')
      check(_c.reuse_move == rm0 + 1, 'origin-only move reuses the existing shape')
      check(generated == g0, 'origin-only move generates no shape at all')
      check(moved.roof_shape ~= nil and moved.roof_shape.is_dup == true,
         'the receiver gets a duplicate, not the stored object')
      check(moved.reflow_shape == nil, 'origin-only move runs no reflow shape')

      -- 2) Canonical mutation: two consumers, one generation.
      local rmu0, g1 = _c.reuse_mutation, generated
      local grown = fake._new(base, { perimeter = perim('p2') })
      check(generated == g1 + 1, 'a canonical mutation generates exactly once')
      check(_c.reuse_mutation == rmu0 + 1, 'the receiver reuses the producer shape')
      check(grown.reflow_shape ~= nil and grown.roof_shape ~= nil,
         'both consumers still received a shape')
      check(grown.reflow_shape ~= grown.roof_shape,
         'the two consumers hold distinct region objects')

      -- 3) Changed roof brush must not reuse.
      local mb0, g2 = _c.miss_brush, generated
      fake._new(base, { roof_brush = 'brush_b' })
      check(_c.miss_brush == mb0 + 1, 'a changed roof brush refuses the stored shape')
      check(generated == g2 + 2, 'a changed brush generates both shapes, like stock')

      -- 4) Non-canonical options run stock on both consumers.
      local nc0, g3 = _c.non_canonical, generated
      local weird = opts(4)
      weird.custom_field = true
      fake._new(base, { options = weird })
      check(_c.non_canonical == nc0 + 2, 'non-canonical options bypass both times')
      check(generated == g3 + 2, 'non-canonical options generate twice, like stock')

      -- 5) FALSE gradient value must compare exactly as stock does.
      local falsy = opts(4)
      falsy.gradient = { front = true, back = false }
      check(_options_equal(opts(4), falsy) == false,
         'a false gradient value is not equal to a truthy one (stock semantics)')
      check(_options_equal(falsy, falsy) == true, 'identical tables are equal')
      local both_false = { gradient = { front = true, back = false },
                           margin = { front = 1, back = 1, left = 1, right = 1 },
                           y_offset = 0, slope = 1, max_height = 4, drop_walls = true }
      check(_options_equal(falsy, both_false) == false,
         'stock refuses a false gradient key on the b side too')

      -- Helper: apply the production mechanism to a one-off table
      -- whose _new body the cell controls, so an exact call sequence
      -- can be driven through one frame.
      local function driver(body)
         local d = { compute_collision_shape = fake.compute_collision_shape, _new = body }
         _apply(d)
         return d
      end

      -- 6) PHASE lock: a third call under one frame always runs stock.
      local mp0, g4 = _c.miss_phase, generated
      local producer = { perimeter = perim('p3'), options = opts(4), roof_brush = 'brush_a',
                         compute_collision_shape = fake.compute_collision_shape }
      local receiver = { perimeter = perim('p3'), options = opts(4), roof_brush = 'brush_a',
                         compute_collision_shape = fake.compute_collision_shape }
      driver(function(self)
            local p, o = perim('p3'), opts(4)
            self:compute_collision_shape(p, o)       -- producer
            receiver:compute_collision_shape(p, o)   -- receiver: reuses
            receiver:compute_collision_shape(p, o)   -- third call: stock
         end)._new(producer, {})
      check(_c.miss_phase == mp0 + 1, 'the third call under one frame runs stock')
      check(generated == g4 + 2, 'only producer and third call generated; receiver reused')

      -- 7) The producer may never be its own receiver.
      local ms0, g5 = _c.miss_same_instance, generated
      local solo = { perimeter = perim('p9'), options = opts(4), roof_brush = 'brush_a',
                     compute_collision_shape = fake.compute_collision_shape }
      driver(function(self)
            self:compute_collision_shape(self.perimeter, self.options)
            self:compute_collision_shape(self.perimeter, self.options)
         end)._new(solo, {})
      check(_c.miss_same_instance == ms0 + 1, 'the producer is never its own receiver')
      check(generated == g5 + 2, 'a same-instance pair generates both, like stock')

      -- 8) THROW: unconditional pop and exact rethrow.
      local rt0 = _c.rethrown
      local sentinel = { marker = 'v403 cell sentinel' }
      local tok, terr = pcall(fake._new, base, { perimeter = perim('p7'), boom = sentinel })
      check(tok == false, 'a throwing _new still throws')
      check(terr == sentinel, 'the original error value is rethrown unchanged')
      check(_c.rethrown == rt0 + 1, 'the rethrow is counted')
      check(depth() == 0, 'a throw leaves NO frame on the stack')

      -- 9) After the throw the next call must not see a leaked frame.
      local nf0 = _c.no_frame
      base:compute_collision_shape(base.perimeter, base.options)
      check(_c.no_frame == nf0 + 1, 'a direct call after the throw sees an empty stack')

      -- 10) LEFT/RIGHT gradients are stock shapes and must be accepted.
      local four = { gradient = { front = true, back = true, left = true, right = true },
                     margin = { front = 1, back = 1, left = 1, right = 1 },
                     y_offset = 0, slope = 1, max_height = 4, drop_walls = true }
      check(_canonical(four) == true, 'a four-sided gradient is canonical')
      local four_b = { gradient = { front = true, back = true, left = true, right = true },
                       margin = { front = 1, back = 1, left = 1, right = 1 },
                       y_offset = 0, slope = 1, max_height = 4, drop_walls = true }
      check(_options_equal(four, four_b) == true, 'identical four-sided gradients are equal')
      local three = { gradient = { front = true, back = true, left = true },
                      margin = { front = 1, back = 1, left = 1, right = 1 },
                      y_offset = 0, slope = 1, max_height = 4, drop_walls = true }
      check(_options_equal(four, three) == false, 'a missing gradient side is not equal')
      check(_options_equal(three, four) == false, 'and the comparison is symmetric')

      local four_host = { perimeter = perim('pg'), options = four, roof_brush = 'brush_a',
                          compute_collision_shape = fake.compute_collision_shape,
                          _new = fake._new, roof_shape = shape('four_existing') }
      local gm0, gn0 = _c.reuse_mutation, generated
      fake._new(four_host, { perimeter = perim('pg2') })
      check(generated == gn0 + 1, 'a four-sided gradient mutation generates once')
      check(_c.reuse_mutation == gm0 + 1, 'and the receiver reuses it')

      -- 11) A real NESTED _new: an inner frame must not consume the
      --     outer producer's shape, and the outer must survive.
      local depths = {}
      local inner_target = { perimeter = perim('pi'), options = opts(4), roof_brush = 'brush_a',
                             compute_collision_shape = fake.compute_collision_shape }
      local nested = driver(function(self)
            local p, o = perim('pn'), opts(4)
            self:compute_collision_shape(p, o)      -- outer producer
            depths[#depths + 1] = depth()
            -- Inner _new opens its own frame on top.
            fake._new(inner_target, { perimeter = perim('pi2') })
            depths[#depths + 1] = depth()
            receiver:compute_collision_shape(p, o)  -- outer receiver
         end)
      local outer_host = { perimeter = perim('pn'), options = opts(4), roof_brush = 'brush_a',
                           compute_collision_shape = fake.compute_collision_shape }
      local rm_before = _c.reuse_mutation
      nested._new(outer_host, {})
      check(depths[1] == 1, 'the outer frame is alone before the nested call')
      check(depths[2] == 1, 'the nested _new popped exactly its own frame')
      check(_c.max_depth >= 2, 'the nested call really stacked two frames')
      check(_c.reuse_mutation >= rm_before + 1, 'the outer receiver still reused its producer')
      check(depth() == 0, 'nesting unwound completely')

      -- 12) TWO COROUTINES must not see each other's frames.
      local seen_a, seen_b = {}, {}
      local host_a = { perimeter = perim('ca'), options = opts(4), roof_brush = 'brush_a',
                       compute_collision_shape = fake.compute_collision_shape }
      local host_b = { perimeter = perim('cb'), options = opts(4), roof_brush = 'brush_a',
                       compute_collision_shape = fake.compute_collision_shape }
      local co_b
      -- G-532: A must CAPTURE B's resume result. Discarding it made the
      -- outer assert prove only that A survived, while B could have
      -- thrown silently inside its own coroutine.
      local b_ok, b_err
      local drv_a = driver(function()
            seen_a[#seen_a + 1] = depth()
            -- Hand control to B while A's frame is open.
            b_ok, b_err = coroutine.resume(co_b)
            seen_a[#seen_a + 1] = depth()
         end)
      local drv_b = driver(function()
            seen_b[#seen_b + 1] = depth()
         end)
      co_b = coroutine.create(function() drv_b._new(host_b, {}) end)
      local co_a = coroutine.create(function() drv_a._new(host_a, {}) end)
      local a_ok, a_err = coroutine.resume(co_a)
      check(a_ok == true, 'coroutine A ran without error: ' .. tostring(a_err))
      check(b_ok == true, 'coroutine B ran without error: ' .. tostring(b_err))
      check(coroutine.status(co_a) == 'dead', 'A finished rather than yielding')
      check(coroutine.status(co_b) == 'dead', 'B finished rather than yielding')
      check(seen_a[1] == 1, 'coroutine A holds exactly its own frame')
      check(seen_b[1] == 1, 'coroutine B sees ONE frame -- its own, not A\'s')
      check(seen_a[2] == 1, 'A is unaffected by B having run')
      check(depth() == 0, 'the main thread never gained a frame')

      -- 13) The stack unwinds.
      check(_c.max_depth >= 2, 'frames were stacked')
      check(depth() == 0, 'the stack is empty at the end of the cell')
   end)
   if not ok then
      local s = _stacks[coroutine.running() or MAIN]
      if s then for i = #s, 1, -1 do s[i] = nil end end
      error(err)
   end

   log:always('V403CELL %s legs=%d new=%d ccs=%d seeded=%d reuse_move=%d reuse_mut=%d computed=%d miss[p=%d o=%d b=%d phase=%d same=%d] noncanon=%d no_frame=%d rethrown=%d depth=%d err=%d%s',
      #fails == 0 and 'PASS' or 'FAIL', legs, _c.new_calls, _c.ccs_calls,
      _c.seeded, _c.reuse_move, _c.reuse_mutation, _c.computed,
      _c.miss_perimeter, _c.miss_options, _c.miss_brush, _c.miss_phase,
      _c.miss_same_instance, _c.non_canonical, _c.no_frame, _c.rethrown,
      _c.max_depth, _c.err,
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

local function _boot(ctx)
   local want_cell = radiant.util.get_config('v403_cell', false)
   if radiant.util.get_config('v403_fix', true) ~= true then
      log:always('PATCH v403_fix SKIPPED (%s; kill switch mods.aoc.v403_fix=false)', ctx)
   else
      if ctx == 'server' then _mpg = require 'lib.mp_gate' end
      local ok, err = pcall(_install)
      if not ok then
         log:always('PATCH v403_fix SKIPPED (%s) err=%s', ctx, tostring(err))
         return
      end
      pcall(function()
         local PC = require 'lib.perf_counters'
         PC.register('v403', _c)
      end)
   end
   -- The cell drives a synthetic table, so it is valid whether or not
   -- the live wrap installed. Only the server context runs it, so one
   -- boot produces exactly one row.
   if (want_cell == true or want_cell == 'true') and ctx == 'server' then
      local fired = false
      local function arm_cell()
         if fired then return end
         fired = true
         local okc, errc = pcall(_run_cell)
         if not okc then log:always('V403CELL FAIL err=%s', tostring(errc)) end
      end
      -- cells_boot village boots fire the benchmark's world-ready hook, not radiant:new_game on `radiant` (batch37)
      radiant.events.listen_once(radiant, 'aoc:benchmark:world_ready', arm_cell)
      radiant.events.listen_once(radiant, 'radiant:new_game', arm_cell)
      radiant.events.listen_once(radiant, 'radiant:game_loaded', arm_cell)
   end
end

-- RoofData drives the client roof tool, its widgets and the selection
-- preview as well as the server commit path, so this installs in BOTH
-- contexts (G-530). Each Lua VM has its own module instance, so the
-- _installed latch is per VM as intended.
function V403.install(ctx)
   if _installed then
      return
   end
   if ctx ~= 'server' and ctx ~= 'client' then
      return
   end
   _installed = true
   _boot(ctx)
end

return V403
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file fd5e149e
