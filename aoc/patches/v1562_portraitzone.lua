--[[
   V-1562 A portrait of an entity that has nothing to draw is left empty instead of raising an engine error (gate
   v1562_fix, default on; kill switch mods.aoc.v1562_fix=false; client).

   The portrait route (/r/get_portrait/, citizens list, unit frame, workshop and mods that ask it) stages its entity
   through PortraitRendererService:_stage_scene (ACE's, ace_portrait_renderer_service.lua:25-136, or the game's,
   portrait_renderer_service.lua:64-131), whose _add_existing_entity (:34-41) calls ent:add_component('render_info').
   For an entity that has no render_info on the client -- a stockpile or a pasture zone (tools/cells/portraitprobe.ps1,
   cells_fix_20261214_215225: one error per ask for each, none for a hearthling, a sheep, the banner, a fresh or a
   destroyed log) -- the engine throws "data mode object N being registered twice" (error group 6d8f128d, 28 reports).

   Fix: when the entity is valid but has no render_info component on the client, the scene is left empty, as the
   game already does for a non-entity (:27-31): the request is answered with an empty picture. Every entity that has
   render_info is the game's (ACE's) path unchanged.
]]

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1562'))
local _installed = false
local _c = { staged = 0, skipped = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

local BODIES = {
   { 'stonehearth_ace/monkey_patches/ace_portrait_renderer_service.lua', 25, 136 },
   { 'stonehearth/services/client/portrait_renderer/portrait_renderer_service.lua', 64, 131 },
}

local function known(fn)
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('\\', '/')
   for _, b in ipairs(BODIES) do
      if src:find(b[1], 1, true) and d.linedefined == b[2] and d.lastlinedefined == b[3] then return b[1] end
   end
   return nil
end

function V._wrap(S)
   if type(S) ~= 'table' then error('PortraitRendererService missing', 0) end
   if rawget(S, '_aoc_v1562') ~= nil then error('already patched', 0) end
   local old = S._stage_scene
   if type(old) ~= 'function' then error('_stage_scene missing', 0) end
   local which = known(old)
   if not which then
      local d = debug.getinfo(old, 'S')
      error('_stage_scene is not a known body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined), 0)
   end
   S._aoc_v1562 = true
   V._old, V._which = old, which
   S._stage_scene = function(self, options, scene_root, camera, ...)
      local e = options and options.entity
      local ok, empty = pcall(function()
         return radiant.util.is_a(e, _radiant.om.Entity) and e:is_valid() and e:get_component('render_info') == nil
      end)
      if ok and empty then
         _c.skipped = _c.skipped + 1
         if not V._cell_active and _c.delivered == 0 then
            _c.delivered = 1
            log:always('V1562 DELIVERED #1 a portrait of an entity without render info was left empty')
         end
         return
      end
      _c.staged = _c.staged + 1
      return old(self, options, scene_root, camera, ...)
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('v1562_fix', true) == false then
      log:always('PATCH v1562_fix SKIPPED (kill switch mods.aoc.v1562_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V._wrap(radiant.mods.require('stonehearth.services.client.portrait_renderer.portrait_renderer_service'))
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1562', _c) end) end
   log:always('PATCH v1562_fix %s', ok and ('INSTALLED (a portrait of an entity without render info is left empty; body ' .. tostring(V._which) .. ')')
      or ('SKIPPED (' .. tostring(err) .. ')'))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7fff533b
