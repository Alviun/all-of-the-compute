--[[
   V-896 (gate v896_fix, default on; kill switch mods.aoc.v896_fix=false; client-local; Codex G-1235 SP14-H1, Alviun
   2026-10-30). ACE's ModelsRenderer (renderers/models/models_renderer.lua:57-69) destroys every named extra model
   and builds all of them again whenever one entry of the models datastore changes (set_model_options, set_extension):
   changing one arm of a gear box rebuilds the other five arms' matrix nodes with identical values.

   Fix: _update replicated with reuse per name. A name keeps its nodes when its build inputs are unchanged: a
   value-based snapshot of its options (nested tables and points by value) plus what the build reads from the entity
   (the render scale when scale_with_entity is set, the region origin when a negative direction shifts the origin).
   A snapshot is recorded only for a complete build (every native matrix create returned a node), so a nil create is
   tried again next time. Changed and removed names are destroyed as stock destroys them, before the new ones are
   built as stock builds them (_create_named_node). A value the snapshot cannot read (an unknown userdata) rebuilds
   that name. Teardown is unchanged.
]]

local V896 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v896'))
local _installed = false
local _c = { updates = 0, kept = 0, rebuilt = 0, incomplete = 0, cell_kept = 0, delivered = 0 }
V896.counters = _c
V896._cell_active = false

local SRC = 'renderers/models/models_renderer.lua'
-- stonehearth_ace 0.9.6.22 models_renderer.lua: span and string.dump body hash (V-630's body_hash form)
local PINS = {
   _update = { 57, 69, '0efdcecd:564' },
   _create_named_node = { 71, 88, '81951020:744' },
   _create_single_node = { 146, 157, '819d2507:660' },
}
V896.PINS = PINS
local _orig_update, _orig_single = nil, nil

local function _pinned(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('\\', '/')
   if src:sub(-#SRC) ~= SRC or d.linedefined ~= pin[1] or d.lastlinedefined ~= pin[2] then
      return false, tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
   end
   local h, why = require('patches.v630_legacylist').body_hash(fn)
   if h ~= pin[3] then return false, 'body ' .. tostring(h or why) end
   return true
end

-- a value-based text of v, or nil when part of it cannot be read by value
local function _ser(v, depth)
   local t = type(v)
   if t == 'nil' or t == 'boolean' or t == 'string' then return t .. ':' .. tostring(v) end
   if t == 'number' then return 'n:' .. string.format('%.17g', v) end
   if depth > 8 then return nil end
   if t == 'userdata' then
      local ok, s = pcall(function() return 'P(' .. string.format('%.17g', v.x) .. ',' .. string.format('%.17g', v.y) .. ',' .. string.format('%.17g', v.z) .. ')' end)
      return ok and s or nil
   end
   if t ~= 'table' then return nil end
   local keys = {}
   for k in pairs(v) do
      local kt = type(k)
      if kt ~= 'string' and kt ~= 'number' then return nil end
      keys[#keys + 1] = k
   end
   table.sort(keys, function(a, b)
      if type(a) == type(b) then return a < b end
      return type(a) == 'number'
   end)
   local parts = {}
   for _, k in ipairs(keys) do
      local s = _ser(v[k], depth + 1)
      if s == nil then return nil end
      parts[#parts + 1] = tostring(k) .. '=' .. s
   end
   return '{' .. table.concat(parts, ';') .. '}'
end

-- what the build reads beyond the options (models_renderer.lua:96-98, :111-115)
local function _snapshot(self, options)
   local s = _ser(options, 0)
   if s == nil then return nil end
   local extra = {}
   for _, m in ipairs(type(options) == 'table' and (options.models or { options }) or {}) do
      if type(m) == 'table' then
         if m.scale_with_entity then
            local ok, sc = pcall(function() return self._entity:get_component('render_info'):get_scale() end)
            if not ok then return nil end
            extra[#extra + 1] = 'scale=' .. tostring(sc)
         end
         if m.origin and m.direction and m.length and m.dimension then
            local ok, neg = pcall(function() return m.direction[m.dimension] < 0 end)
            if not ok then return nil end
            if neg then
               local ok2, ro = pcall(function() return self._entity:get_component('mob'):get_region_origin()[m.dimension] end)
               if not ok2 then return nil end
               extra[#extra + 1] = 'ro=' .. string.format('%.17g', ro)
            end
         end
      end
   end
   return s .. '|' .. table.concat(extra, ',')
end
V896._snapshot = _snapshot

-- stock's per-node teardown (models_renderer.lua:42-53) for one named node
local function _destroy_node(node)
   for _, sub_nodes in pairs(node.sub_nodes) do
      if sub_nodes.primary_node then
         sub_nodes.primary_node:destroy()
      end
      if sub_nodes.child_nodes then
         for _, child in ipairs(sub_nodes.child_nodes) do
            child:destroy()
         end
      end
   end
end

local function _replica(self)
   _c.updates = _c.updates + 1
   local data = self._datastore:get_data()
   local models = data.models

   local old = self._model_nodes or {}
   local snaps = rawget(self, '_aoc_v896_snaps') or {}
   local keep, keys, new_snaps = {}, {}, {}
   for name, model in pairs(models) do
      local key = _snapshot(self, model)
      keys[name] = key
      if key ~= nil and old[name] ~= nil and snaps[name] == key then
         keep[name] = old[name]
         new_snaps[name] = key
      end
   end
   -- changed and removed names first, as stock destroys everything before building
   for name, node in pairs(old) do
      if keep[name] == nil then _destroy_node(node) end
   end
   self._model_nodes = keep
   self._aoc_v896_snaps = new_snaps
   local kept = 0
   for _ in pairs(keep) do kept = kept + 1 end

   for name, model in pairs(models) do
      if keep[name] == nil then
         local nils = 0
         -- counts native creates that returned nil during this name's build (instance slot, removed after)
         rawset(self, '_create_single_node', function(s, ...)
            local n = _orig_single(s, ...)
            if not n then nils = nils + 1 end
            return n
         end)
         local ok, node = pcall(self._create_named_node, self, model)
         rawset(self, '_create_single_node', nil)
         if not ok then error(node, 0) end
         if node then
            self._model_nodes[name] = node
            if nils == 0 and keys[name] ~= nil then new_snaps[name] = keys[name] else _c.incomplete = _c.incomplete + 1 end
         end
         _c.rebuilt = _c.rebuilt + 1
      end
   end
   if kept > 0 then
      if V896._cell_active then
         _c.cell_kept = _c.cell_kept + kept
      else
         _c.kept = _c.kept + kept
         if _c.delivered == 0 then
            _c.delivered = 1
            log:always('V896 DELIVERED #1 an extra-model change kept %d unchanged named models instead of rebuilding them', kept)
         end
      end
   end
end
V896._replica = _replica

function V896.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('v896_fix', true) == false then
      log:always('PATCH v896_fix SKIPPED (kill switch mods.aoc.v896_fix=false)')
      return
   end
   local okR, MR = pcall(function() return radiant.mods.require('stonehearth_ace.renderers.models.models_renderer') end)
   if not okR or type(MR) ~= 'table' then
      log:always('PATCH v896_fix SKIPPED (ModelsRenderer class missing)')
      return
   end
   if rawget(MR, '_aoc_v896') ~= nil then
      log:always('PATCH v896_fix SKIPPED (already applied)')
      return
   end
   for name, pin in pairs(PINS) do
      local ok, why = _pinned(rawget(MR, name), pin)
      if not ok then
         log:always('PATCH v896_fix SKIPPED (%s differs: %s)', name, tostring(why))
         return
      end
   end
   _orig_update, _orig_single = rawget(MR, '_update'), rawget(MR, '_create_single_node')
   rawset(MR, '_aoc_v896', { _update = _orig_update })
   rawset(MR, '_update', _replica)
   pcall(function() require('lib.perf_counters').register('v896', _c) end)
   log:always('PATCH v896_fix INSTALLED (named extra models with unchanged build inputs keep their nodes; _update %d-%d; client-local)',
      PINS._update[1], PINS._update[2])
end

return V896
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 8aec2ae8
