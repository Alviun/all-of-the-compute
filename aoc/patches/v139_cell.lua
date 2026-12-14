
local Region3 = _radiant.csg.Region3
local Cube3 = _radiant.csg.Cube3
local Point3 = _radiant.csg.Point3

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v139cell'))

local V139Cell = {}

local _installed = false

local function reg(a, b)
   local r = Region3()
   r:add_cube(Cube3(a, b))
   return r
end

local function _run(k)
   local V139 = require 'patches.v139_census'
   assert(type(V139._make_wrapper) == 'function', 'wrapperbyggaren saknas')

   local stock_calls = 0
   local vision_calls = 0
   local stock_mutator = nil
   local fake_old = function(self)
      stock_calls = stock_calls + 1
      self._shape_node = { id = 'shape' .. stock_calls }
      self._cast_node = { id = 'cast' .. stock_calls }
      if stock_mutator then
         stock_mutator(self)
      end
   end
   local wrapped = V139._make_wrapper(fake_old, function(self)
      vision_calls = vision_calls + 1
   end)

   local visible_state = nil
   local vis_thrower = false
   local function mk_self(uri)
      local s
      s = {
         _uri = uri,
         _ds = { data = { get_collision_region = function()
               return s._shape_src
            end }, hidden = false, invalid = false, working = true },
         _shape_src = reg(Point3(0, 0, 0), Point3(2, 1, 2)),
         _region = reg(Point3(0, 0, 0), Point3(3, 1, 3)),
         _datastore = { get_data = function() return s._ds end },
         _entity = {
            get_uri = function() return s._uri end,
            get = function(_, name)
               return { get_region = function()
                  return { get = function() return s._region end }
               end }
            end,
         },
         _visibility_handle = { set_visible = function(_, v)
            if vis_thrower then
               error('v139 tailfault')
            end
            visible_state = v
         end },
      }
      return s
   end

   local sE = mk_self('stonehearth:build2:entities:perimeter_edge_widget')
   wrapped(sE); wrapped(sE)
   k.family_stock = (stock_calls == 2 and sE._sperf_snap_region == nil) and 1 or 0

   stock_calls = 0
   local s1 = mk_self('stonehearth:build2:entities:wall_widget')
   wrapped(s1)
   local pub = (stock_calls == 1 and s1._sperf_snap_region ~= nil
      and rawequal(s1._sperf_snap_shape_node, s1._shape_node))
   wrapped(s1)
   k.fast_hit = (pub and stock_calls == 1 and vision_calls == 1
      and visible_state == true) and 1 or 0

   s1._ds.hidden = true
   local vc = vision_calls
   wrapped(s1)
   local hid = (stock_calls == 1 and vision_calls == vc and visible_state == false
      and s1._sperf_snap_region == nil)
   wrapped(s1)
   k.hidden_generation = (hid and stock_calls == 2) and 1 or 0
   s1._ds.hidden = false

   -- LEG 4: material, region, or shape changes use stock behavior.
   wrapped(s1)                     -- Stock call 3: the hidden toggle changed no cached geometry, but republishes it.
   local base = stock_calls
   s1._ds.working = false
   wrapped(s1)                     -- A material change uses stock behavior.
   s1._ds.working = true
   wrapped(s1)                     -- Restoring the material uses stock behavior; the snapshot remains unfocused.
   s1._region = reg(Point3(0, 0, 0), Point3(4, 1, 4))
   wrapped(s1)                     -- A region change uses stock behavior.
   s1._shape_src = reg(Point3(0, 0, 0), Point3(5, 1, 5))
   wrapped(s1)                     -- A shape change uses stock behavior.
   k.state_changes = (stock_calls == base + 4) and 1 or 0

   -- LEG 5: an embedded node uses stock behavior even when values match.
   wrapped(s1)                     -- Publish.
   local b5 = stock_calls
   s1._embedded_node = { id = 'emb' }
   wrapped(s1)
   k.embedded_stock = (stock_calls == b5 + 1) and 1 or 0
   s1._embedded_node = nil

   -- LEG 6: a node-identity change uses stock behavior.
   wrapped(s1)
   local b6 = stock_calls
   s1._shape_node = { id = 'foreign' }
   wrapped(s1)
   k.node_identity = (stock_calls == b6 + 1) and 1 or 0

   wrapped(s1)
   local b7 = stock_calls
   s1._ds.invalid = true
   wrapped(s1)
   local inv = (stock_calls == b7 + 1 and s1._sperf_snap_region == nil)
   s1._ds.invalid = false
   s1._vision_mode_listener = {}
   s1._vision_mode = 'rpg'
   wrapped(s1)
   local rpg = (stock_calls == b7 + 2 and s1._sperf_snap_region == nil)
   s1._vision_mode_listener = nil
   s1._vision_mode = nil
   k.invalid_rpg = (inv and rpg) and 1 or 0

   stock_mutator = function(self)
      self._region = reg(Point3(9, 0, 9), Point3(11, 1, 11))
   end
   wrapped(s1)
   stock_mutator = nil
   local b8 = stock_calls
   local noPub = (s1._sperf_snap_region == nil)
   wrapped(s1)
   k.reentrant_nopublish = (noPub and stock_calls == b8 + 1) and 1 or 0

   wrapped(s1)
   local b9 = stock_calls
   vis_thrower = true
   local ok9, err9 = pcall(function() wrapped(s1) end)
   vis_thrower = false
   k.tailfault = ((not ok9) and tostring(err9):find('v139 tailfault', 1, true) ~= nil
      and s1._sperf_snap_region == nil and stock_calls == b9) and 1 or 0

   -- LEG 10: equality failures in preflight fall back to stock.
   wrapped(s1)                     -- Publish.
   local b10 = stock_calls
   local realRegion = s1._region
   s1._region = setmetatable({}, { __index = function()
      error('v139 equals fault')
   end })
   wrapped(s1)                     -- Preflight throws; stock installs fresh nodes.
   s1._region = realRegion
   k.equals_fault = (stock_calls == b10 + 1) and 1 or 0

   -- G-366 ARMS (C-320 paint field regression):

   -- ARM A: exact duplicate WITH tags = positive fast-path control.
   local sT = mk_self('stonehearth:build2:entities:wall_widget')
   sT._region = reg(Point3(0, 0, 0), Point3(3, 1, 3))
   sT._region:set_tag(5)
   wrapped(sT)                     -- Publish (tag 5 snapshotted).
   local bA = stock_calls
   wrapped(sT)                     -- Identical incl tags: fast.
   k.tags_positive = (stock_calls == bA) and 1 or 0

   -- ARM B: same geometry, DIFFERENT tags (the paint carrier) = stock.
   local bB = stock_calls
   local painted = reg(Point3(0, 0, 0), Point3(3, 1, 3))
   painted:set_tag(9)
   sT._region = painted
   wrapped(sT)
   k.paint_tags_stock = (stock_calls == bB + 1) and 1 or 0

   -- ARM C: NEW data object, same geometry/tags = stock (rawequal).
   wrapped(sT)                     -- Re-publish on current state.
   local bC = stock_calls
   local old_get = sT._ds.data.get_collision_region
   sT._ds.data = { get_collision_region = old_get }
   wrapped(sT)
   k.new_data_stock = (stock_calls == bC + 1) and 1 or 0

   -- ARM D: tags_equal unit + iterator fault fail-open.
   local u1 = reg(Point3(0, 0, 0), Point3(2, 1, 2)); u1:set_tag(3)
   local u2 = reg(Point3(0, 0, 0), Point3(2, 1, 2)); u2:set_tag(3)
   local u3 = reg(Point3(0, 0, 0), Point3(2, 1, 2)); u3:set_tag(4)
   local broken = { each_cube = function() error('iterfault') end }
   k.tags_unit = (V139._region_tags_equal(u1, u2) == true
      and V139._region_tags_equal(u1, u3) == false
      and V139._region_tags_equal(broken, u1) == false) and 1 or 0

   local WR = require 'stonehearth.services.client.widget.widget_renderer'
   local wrappedDestroy = (rawget(WR, '_sperf_v139fix') == true)
   wrapped(s1)                     -- Publish.
   V139._clear_snap(s1)
   k.destroy_clear = (wrappedDestroy and s1._sperf_snap_region == nil
      and s1._sperf_snap_shape_node == nil) and 1 or 0
end

function V139Cell.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true
   if radiant.util.get_config('v139_cell', false) ~= true then
      log:always('PATCH v139_cell SKIPPED (default off)')
      return
   end
   local nonce = tostring(radiant.util.get_config('v139_nonce', 'none'))
   radiant.set_realtime_timer('v139 cell start', 20000, function()
      local k = {
         family_stock = -1, fast_hit = -1, hidden_generation = -1,
         state_changes = -1, embedded_stock = -1, node_identity = -1,
         invalid_rpg = -1, reentrant_nopublish = -1, tailfault = -1,
         equals_fault = -1, destroy_clear = -1, err = 0,
         tags_positive = -1, paint_tags_stock = -1, new_data_stock = -1,
         tags_unit = -1,
      }
      local ok, err = pcall(_run, k)
      if not ok then
         k.err = k.err + 1
         log:always('V139CELL korfel: %s', tostring(err))
      end
      log:always('V139CELL RESULT nonce=%s schema=2 family_stock=%d fast_hit=%d hidden_generation=%d state_changes=%d embedded_stock=%d node_identity=%d invalid_rpg=%d reentrant_nopublish=%d tailfault=%d equals_fault=%d destroy_clear=%d tags_positive=%d paint_tags_stock=%d new_data_stock=%d tags_unit=%d err=%d',
         nonce, k.family_stock, k.fast_hit, k.hidden_generation,
         k.state_changes, k.embedded_stock, k.node_identity, k.invalid_rpg,
         k.reentrant_nopublish, k.tailfault, k.equals_fault,
         k.destroy_clear, k.tags_positive, k.paint_tags_stock,
         k.new_data_stock, k.tags_unit, k.err)
   end)
end

return V139Cell
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9ef8f08d
