--[[
   V-793 building fixture footprints are not created on the world root (kill switch mods.aoc.v793_fix=false; census
   mods.aoc.v793_census).

   FootprintWidget:_recreate_render_node (stonehearth/services/client/selection/footprint_widget.lua:108-199) parents
   its outline+arrow mesh node to the render node of its parent entity, and when that entity has no render entity it
   falls back to RenderRootNode (:185-191), where set_transform(-offset) (:196-198) puts it next to the world origin.
   FixtureWidget:update_data (fixture_widget.lua:190-229) shows the footprint of every Build2 fixture unconditionally
   (:216), and set_hidden(false) shows it again (:123), while the fixture widget entities have no render entity. A
   RenderDoc capture of peaceful Ottoman (benchmarks/evidence/v233/v233_20261022_120553_1_S.rdc) holds 1428 of these
   nodes: each a separate skinned draw in the Translucent stage that uploads the bones array, all outside the view
   (clip x about -2.5 w).

   The wrapper keeps the stock body for every call except exactly that fallback: a footprint with a parent entity whose
   render entity does not exist gets no node (its previous node is destroyed first, as the stock body does). The
   widget's state (region, rotation, offset, hidden) is unchanged, so the next show()/set_data() after the parent has a
   render entity builds the node under it exactly as stock does then. A footprint without a parent (the placement
   tools) is untouched. The only output that disappears is the footprints stacked at the world origin.
   Client-local, no MPGate branch.
]]

local V793 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v793'))
local FILE = 'stonehearth/services/client/selection/footprint_widget.lua'
V793.PIN_RECREATE = { 108, 199, 'aad4e7e0:3166' }
local _c = { calls = 0, at_root_skipped = 0, with_parent_node = 0, without_parent = 0 }
V793.counters = _c
local _installed = false
local _delivered = false

local function body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil end
   local len = 0
   for k = sizet, 1, -1 do len = len * 256 + d:byte(12 + k) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil end
   local h = 5381
   for k = 1, #body do h = (h * 33 + body:byte(k)) % 4294967296 end
   return string.format('%08x:%d', h, #body)
end
V793.body_hash = body_hash

function V793.report(tag)
   if radiant.util.get_config('v793_census', false) == true then
      log:always('V793CENSUS %s calls=%d at_root_skipped=%d with_parent_node=%d without_parent=%d', tostring(tag), _c.calls,
                 _c.at_root_skipped, _c.with_parent_node, _c.without_parent)
   elseif _c.at_root_skipped > 0 and not _delivered then
      _delivered = true
      log:always('V793 DELIVERED #1 %d fixture footprints not created at the world root (their fixture had no render entity)', _c.at_root_skipped)
   end
end

-- Wraps the live class; exposed for the offline suite.
function V793._wrap(FW, orig)
   assert(rawget(FW, '__v793') == nil, 'already patched')
   FW._recreate_render_node = function(self, ...)
      _c.calls = _c.calls + 1
      local parent = self._parent
      if parent and not self._hidden and self._region and _radiant.client.get_render_entity(parent) == nil then
         -- stock would build the node on RenderRootNode next to the world origin
         self:_destroy_render_nodes()
         _c.at_root_skipped = _c.at_root_skipped + 1
         if _c.at_root_skipped % 500 == 0 then V793.report('running') end
         return
      end
      if parent then _c.with_parent_node = _c.with_parent_node + 1 else _c.without_parent = _c.without_parent + 1 end
      return orig(self, ...)
   end
   rawset(FW, '__v793', { original = orig, mod = V793 })
end

local function _install()
   local census = radiant.util.get_config('v793_census', false) == true
   if radiant.util.get_config('v793_fix', true) == false then
      log:always('PATCH v793_fix SKIPPED (kill switch mods.aoc.v793_fix=false)')
      return
   end
   local FW = radiant.mods.require('stonehearth.services.client.selection.footprint_widget')
   assert(type(FW) == 'table', 'FootprintWidget missing')
   if rawget(FW, '__v793') ~= nil then return end
   local orig = rawget(FW, '_recreate_render_node')
   local d = type(orig) == 'function' and debug.getinfo(orig, 'S')
   local src = d and tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower() or ''
   if not (d and src:sub(-#FILE) == FILE and d.linedefined == V793.PIN_RECREATE[1] and d.lastlinedefined == V793.PIN_RECREATE[2]
           and body_hash(orig) == V793.PIN_RECREATE[3] and type(rawget(FW, '_destroy_render_nodes')) == 'function') then
      log:always('PATCH v793_fix SKIPPED (FootprintWidget:_recreate_render_node drifted from stock)')
      return
   end
   V793._wrap(FW, orig)
   _installed = true
   log:always('PATCH v793_fix INSTALLED (fixture footprints without a render entity are not created at the world root)%s',
              census and ' census' or '')
   -- one receipt (or census row) once the session's buildings have restored
   radiant.events.listen_once(radiant, 'radiant:client:data_restored', function()
      radiant.set_realtime_timer('v793 report', 30000, function() pcall(V793.report, 'restored+30s') end)
   end)
end

function V793.install(ctx)
   if _installed or ctx ~= 'client' then return end
   local ok, err = pcall(_install)
   if not ok then
      pcall(function()
         local FW = radiant.mods.require('stonehearth.services.client.selection.footprint_widget')
         local reg = type(FW) == 'table' and rawget(FW, '__v793')
         if type(reg) == 'table' and reg.mod == V793 then
            FW._recreate_render_node = reg.original
            rawset(FW, '__v793', nil)
         end
      end)
      log:always('PATCH v793_fix SKIPPED (fault: %s)', tostring(err))
   end
end

return V793
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 0d713d5d
