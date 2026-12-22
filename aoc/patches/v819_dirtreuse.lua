--[[
   V-819 (v819_fix, default on; client-local): a field's dirt nodes are rebuilt only where their model changes.

   ACE's FarmerFieldRenderer:_update_dirt_models (ace_farmer_field_renderer.lua:98-137) destroys every dirt node when the
   field's effective water level changes, and _update_and_get_dirt_node_array (:200-226) recreates them, because an
   existing node is otherwise reused whatever model its plot now wants. PLENTY and EXTRA pick the same base models and
   only the overwatered plots change (their puddle model), so most nodes are recreated identical (V-819: 40 ms of a
   146 ms frame in Ottoman, 2026-11-20).

   Here both bodies are replicas except that teardown. A level change only marks the next node pass; that pass keeps a
   node whose creation key (model, matrix, offset, scale, rotation, plot position: everything ACE's _create_node at
   :258-265 reads) equals the key it would be created with now, recreates the others, and destroys the nodes of plots
   no longer in the field, exactly the nodes the game's teardown would not have recreated. Between level changes nodes
   are reused as in the game. The result is the same node set, with the same models, as the game's full rebuild.
]]

local Point3 = _radiant.csg.Point3

local V819 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v819'))
local _installed = false
local _c = { relevel_passes = 0, kept = 0, rebuilt = 0, dropped = 0, delivered = 0 }
V819.counters = _c

local function _pin(fn, name, lo, hi)
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(d.short_src:find('ace_farmer_field_renderer', 1, true) and d.linedefined == lo and d.lastlinedefined == hi,
      name .. ' moved/wrapped: ' .. tostring(d.short_src) .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
end

-- Everything ACE's _create_node reads, as one string.
function V819.key(model_data, rotation, px, py)
   if type(model_data) ~= 'table' then return nil end
   local o = model_data.offset
   return table.concat({ tostring(model_data.model), tostring(model_data.matrix or 'dirt_plot'),
      o and tostring(o.x) or '0', o and tostring(o.y) or '0', o and tostring(o.z) or '0',
      tostring(model_data.scale or 0.1), tostring(rotation), tostring(px), tostring(py) }, '|')
end

-- Replica of ACE's _update_dirt_models (:98-137) without the teardown at :130-135.
function V819.update_dirt_models(self, effective_humidity_level)
   if not self._dirt_models then
      self._dirt_models = self._field_type_data.dirt_models and self._farmer_field_data.dirt_models[self._field_type_data.dirt_models] or
            self._farmer_field_data.dirt_models.default
   end
   local levels = radiant.mods.require('stonehearth.constants').farming.water_levels
   local tilled_dirt_model = 'tilled_dirt'
   local furrow_dirt_model = 'furrow_dirt'
   if effective_humidity_level == levels.SOME then
      if self._dirt_models.tilled_dirt_water_partial then
         tilled_dirt_model = 'tilled_dirt_water_partial'
      end
      if self._dirt_models.furrow_dirt_water_partial then
         furrow_dirt_model = 'furrow_dirt_water_partial'
      end
   elseif effective_humidity_level == levels.PLENTY or effective_humidity_level == levels.EXTRA then
      if self._dirt_models.tilled_dirt_water_full then
         tilled_dirt_model = 'tilled_dirt_water_full'
      end
      if self._dirt_models.furrow_dirt_water_full then
         furrow_dirt_model = 'furrow_dirt_water_full'
      end
   end
   if self._prev_water_level ~= effective_humidity_level then
      self._prev_water_level = effective_humidity_level
      self._tilled_dirt_model = self._dirt_models[tilled_dirt_model]
      self._furrow_dirt_model = self._dirt_models[furrow_dirt_model]
      self._aoc819_relevel = true
   end
end

-- Replica of ACE's _update_and_get_dirt_node_array (:200-226); after a level change it keeps the nodes whose key holds.
function V819.update_and_get_dirt_node_array(self, data)
   local size_x = data.size.x
   local size_y = data.size.y
   local contents = data.contents
   local dirt_node_array = {}
   local relevel = self._aoc819_relevel == true
   local keys = self._aoc819_keys
   if not keys then
      keys = {}
      self._aoc819_keys = keys
   end
   local seen = relevel and {} or nil
   for x = 1, size_x do
      for y = 1, size_y do
         local dirt_plot = contents[x][y]
         if dirt_plot and dirt_plot.x ~= nil then
            local node = self:_get_dirt_node(x, y)
            local model = dirt_plot.overwatered_model or
                  dirt_plot.is_furrow and self._furrow_dirt_model or self._tilled_dirt_model
            if relevel then
               seen[x .. ',' .. y] = true
               if node then
                  local k = V819.key(model, self._rotation, dirt_plot.x - 1, dirt_plot.y - 1)
                  if k ~= nil and keys[x .. ',' .. y] == k then
                     _c.kept = _c.kept + 1
                  else
                     node:destroy()
                     self:_set_dirt_node(x, y, nil)
                     node = nil
                     _c.rebuilt = _c.rebuilt + 1
                  end
               end
            end
            if not node then
               if model.model then
                  node = self:_create_node(Point3(dirt_plot.x - 1, 0, dirt_plot.y - 1), model)
                  self:_set_dirt_node(x, y, node)
                  keys[x .. ',' .. y] = V819.key(model, self._rotation, dirt_plot.x - 1, dirt_plot.y - 1)
               else
                  self:_set_dirt_node(x, y, nil)
                  keys[x .. ',' .. y] = nil
                  log:error('%s no dirt model specified for [%s, %s]', self._entity, x, y)
               end
            end
            table.insert(dirt_node_array, node)
         end
      end
   end
   if relevel then
      -- the game's teardown destroyed every node; the ones of plots not visited above were never recreated
      for x, row in pairs(self._dirt_nodes) do
         for y, node in pairs(row) do
            if not seen[x .. ',' .. y] then
               node:destroy()
               row[y] = nil
               keys[x .. ',' .. y] = nil
               _c.dropped = _c.dropped + 1
            end
         end
      end
      self._aoc819_relevel = false
      _c.relevel_passes = _c.relevel_passes + 1
      if _c.kept > 0 and _c.delivered == 0 then
         _c.delivered = 1
         log:always('V819 DELIVERED #1 a field water level change kept %d unchanged dirt nodes and rebuilt %d', _c.kept, _c.rebuilt)
      end
   end
   return dirt_node_array
end

local function _install()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
   local info = radiant.resources.load_json('/stonehearth_ace/version.json')
   assert(info and require('lib.ace_version').known(info.version, 'v819_dirtreuse'), require('lib.ace_version').why('v819_dirtreuse'))
   local FF = radiant.mods.require('stonehearth.renderers.farmer_field.farmer_field_renderer')
   assert(type(FF) == 'table', 'FarmerFieldRenderer missing')
   assert(rawget(FF, '_sperf_v819') == nil, 'already patched')
   _pin(FF._update_dirt_models, '_update_dirt_models', 98, 137)
   _pin(FF._update_and_get_dirt_node_array, '_update_and_get_dirt_node_array', 200, 226)
   _pin(FF._create_node, '_create_node', 258, 265)
   assert(type(FF._get_dirt_node) == 'function' and type(FF._set_dirt_node) == 'function', 'node accessors missing')
   FF._sperf_v819 = true
   FF._update_dirt_models = V819.update_dirt_models
   FF._update_and_get_dirt_node_array = V819.update_and_get_dirt_node_array
end

function V819.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true
   if radiant.util.get_config('v819_fix', true) == false then
      log:always('PATCH v819_fix SKIPPED (kill switch mods.aoc.v819_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v819_fix %s', ok and 'INSTALLED (a field water level change rebuilds only the dirt nodes whose model changes)'
      or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v819', _c) end)
   end
end

return V819
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 4d2cef55
