--[[
   V-1347 A vine whose drawn faces did not change keeps its face models (kill switch v1347_fix, default on; client, ACE;
   live switch). Codex G-1351 (renderers offline), G-1393 (carriers in saved games).
   ACE's VineRenderer:_update_render (renderers/vine/vine_renderer.lua:126-152) runs on every change of the vine's
   datastore. It destroys every face model and creates them again from render_directions, render_options.faces and
   casts_shadows, also when only the vine's growth budget changed and every face is drawn exactly as before. This
   wrapper runs ACE's body whenever anything it builds from could differ: the first build, empty directions, a changed
   direction set, a changed face (model list, model names, origins, scales, materials), casts_shadows, the renderer's
   facing, the entity node's position, a node list that is not the one ACE's last build left, or anything it cannot
   read as plain data. Otherwise it does what ACE does besides the models (the group highlight trace and the node's
   AABB, unchanged values) and keeps the models. The signature is built from the same fields ACE reads, as text.
]]
local LiveSwitch = require 'lib.live_switch'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1347'))
local _installed = false
local _c = { calls = 0, kept = 0, built = 0, odd = 0, live_off = 0 }
V.counters = _c
V.PIN = { 'stonehearth_ace/renderers/vine/vine_renderer.lua', 126, 152, '88bae88f:1344' }
local _sig = setmetatable({}, { __mode = 'k' })   -- renderer -> { sig, nodes } of its last ACE build

local function _num(v) return type(v) == 'number' and string.format('%.17g', v) or nil end
local function _pt(p)
   if p == nil then return '-' end
   local x, y, z = _num(p.x), _num(p.y), _num(p.z)
   if not (x and y and z) then error('not a point') end
   return x .. ',' .. y .. ',' .. z
end
local function _scalar(v)
   if v == nil then return '-' end
   if type(v) == 'number' then return _num(v) end
   if type(v) == 'string' or type(v) == 'boolean' then return type(v):sub(1, 1) .. tostring(v) end
   error('not a scalar')
end
-- one face's options as ACE's _create_nodes / _create_node read them
local function _face(options)
   if type(options) ~= 'table' then error('no face') end
   local parts = { 'o' .. _pt(options.origin), 's' .. _scalar(options.scale), 'm' .. _scalar(options.material) }
   local m = options.model
   if type(m) == 'string' then
      parts[#parts + 1] = 'M' .. m
   elseif type(m) == 'table' then
      local list = (type(m.model) == 'string') and { m } or m
      for i, e in ipairs(list) do
         if type(e) ~= 'table' then error('model entry') end
         parts[#parts + 1] = i .. ':' .. _scalar(e.model) .. '|' .. _pt(e.origin) .. '|' .. _scalar(e.scale) .. '|' .. _scalar(e.material)
      end
      parts[#parts + 1] = '#' .. #list
   else
      parts[#parts + 1] = 'M-'
   end
   return table.concat(parts, ';')
end

-- the signature of what ACE's build reads, or nil when it cannot be read as plain data
function V._signature(self, data)
   local ok, sig = pcall(function()
      local dirs = data.render_directions
      if type(dirs) ~= 'table' or next(dirs) == nil then return nil end
      local faces = data.render_options and data.render_options.faces
      if type(faces) ~= 'table' then return nil end
      local keys = {}
      for dir in pairs(dirs) do
         if type(dir) ~= 'string' then return nil end
         keys[#keys + 1] = dir
      end
      table.sort(keys)
      local parts = { 'f' .. _scalar(self._facing), 'c' .. _scalar(data.casts_shadows), 'p' .. _pt(self._entity_node:get_position()) }
      local used = {}
      for _, dir in ipairs(keys) do
         parts[#parts + 1] = 'd' .. dir
         local which = (dir == 'y+' and 'top') or (dir == 'y-' and 'bottom') or 'side'
         if not used[which] then
            used[which] = true
            parts[#parts + 1] = which .. '=' .. _face(faces[which])
         end
      end
      return table.concat(parts, '\n')
   end)
   return ok and sig or nil
end

function V._wrap(orig)
   return function(self, ...)
      if not LiveSwitch.on('v1347_fix') then
         _c.live_off = _c.live_off + 1
         _sig[self] = nil
         return orig(self, ...)
      end
      _c.calls = _c.calls + 1
      local data = self._datastore and self._datastore:get_data()
      local sig = type(data) == 'table' and V._signature(self, data) or nil
      local last = _sig[self]
      if sig and last and last.sig == sig and last.nodes == self._vine_nodes and next(self._vine_nodes) ~= nil then
         -- ACE's other steps, with the same values: the group highlight trace and the node's AABB
         self:_update_group_highlight_trace(data.vine_group)
         local entity_node_pos = self._entity_node:get_position()
         self._entity_node:set_aabb(_radiant.csg.Cube3(_radiant.csg.Point3.zero + entity_node_pos, _radiant.csg.Point3.one + entity_node_pos))
         _c.kept = _c.kept + 1
         if _c.kept == 1 then
            pcall(function() log:always('V1347 DELIVERED #1 a vine kept its face models on an update that drew the same faces') end)
         end
         return
      end
      if not sig then _c.odd = _c.odd + 1 end
      local r = orig(self, ...)
      _c.built = _c.built + 1
      _sig[self] = sig and { sig = sig, nodes = self._vine_nodes } or nil
      return r
   end
end

-- exposed for the offline test
function V._install(C, pin)
   pin = pin or V.PIN
   assert(type(C) == 'table', 'VineRenderer missing')
   assert(rawget(C, '_aoc_v1347_installed') == nil, 'already patched')
   local orig = C._update_render
   local ok, why = require('patches.thought_icon_guard')._matches(orig, pin)
   assert(ok, '_update_render is not the pinned ACE body: ' .. tostring(why))
   rawset(C, '_aoc_v1347_installed', true)
   C._update_render = V._wrap(orig)
end

function V.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('v1347_fix', true) == false then
      log:always('PATCH v1347_fix SKIPPED (kill switch mods.aoc.v1347_fix=false)')
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.require('stonehearth_ace.renderers.vine.vine_renderer')) end)
   if ok then
      pcall(function() require('lib.perf_counters').register('v1347', _c) end)
      LiveSwitch.register('v1347_fix', true)
   end
   log:always('PATCH v1347_fix %s', ok and 'INSTALLED (a vine whose drawn faces did not change keeps its face models)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 764be067
