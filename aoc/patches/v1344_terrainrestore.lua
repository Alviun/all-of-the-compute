--[[
   V-1344 A goblin camp's dirt pile gets its Restore Terrain button back when its restoration project is gone (gate
   v1344_fix, default on; kill switch mods.aoc.v1344_fix=false; server, stock and ACE, MPGate first).

   Building2's restore_terrain_command (services/server/building/building_service.lua:290-321) marks the pile
   restoring, which removes its commands (terrain_restoration.lua:65-79), and only listens for the project's
   completion. Unlike the legacy command (build_service.lua:1741) it never hands the project to the pile, so the pile's
   own pre-destroy trace (:97-110), the only thing that clears the flag, has nothing to watch: a project the player
   cancels (or one destroyed in any other way) leaves the pile restoring for good, without its button, also over saves
   (three Steam threads, Codex G-1349).

   Fix: after Building2's command the pile keeps the project's id (_sv._aoc_v1344_project) and watches the project's
   pre-destroy, as the legacy link did, but without the legacy ownership (destroying the pile does not destroy the
   project). When the project goes, the pile's own set_restoring(false) gives the button back. After a load the watch
   is set again from the saved id. A pile stuck by this in an older save (restoring, no legacy project, no id) is
   released at load only while no restoration project is alive at all; otherwise it is left as it is. MP runs stock.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1344'))
local _installed = false
local _c = { linked = 0, released = 0, rewatched = 0, rescued = 0, kept_unlinked = 0, faults = 0, delegated_mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V._watches = {}   -- pile id -> { listener, project id }

local function _pin(fn, name, path, lo, hi)
   if type(fn) ~= 'function' then error(name .. ' missing', 0) end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('\\', '/')
   if not (src:find(path, 1, true) and d.linedefined == lo and d.lastlinedefined == hi) then
      error(name .. ' is not the expected body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined), 0)
   end
   return fn
end

local function _delivered(what)
   if not V._cell_active and _c.delivered == 0 then
      _c.delivered = 1
      log:always('V1344 DELIVERED #1 %s', what)
   end
end

local function _unwatch(pile_id)
   local w = V._watches[pile_id]
   V._watches[pile_id] = nil
   if w and w.listener then w.listener:destroy() end
end

-- the project went: the pile's own path gives its commands back
function V.on_project_gone(pile, tr, project_id)
   local pid = pile:get_id()
   _unwatch(pid)
   if not (pile:is_valid() and tr._sv._aoc_v1344_project == project_id) then return end
   tr._sv._aoc_v1344_project = nil
   tr:set_restoring(false)
   tr.__saved_variables:mark_changed()
   _c.released = _c.released + 1
   _delivered('a dirt pile got its Restore Terrain command back when its project was gone')
end

-- watch the project's pre-destroy (no ownership: the pile never destroys it)
function V.watch(service, pile, tr, project_id)
   _unwatch(pile:get_id())
   local project = service:get_building(project_id)
   if not project then
      V.on_project_gone(pile, tr, project_id)
      return
   end
   V._watches[pile:get_id()] = {
      project = project_id,
      listener = radiant.events.listen(project, 'radiant:entity:pre_destroy', function()
         local ok, err = pcall(V.on_project_gone, pile, tr, project_id)
         if not ok then _c.faults = _c.faults + 1; log:always('V1344 fault releasing a pile: %s', tostring(err)) end
      end),
   }
end

-- any restoration project alive (Building2 keeps their ids, also stale ones of cancelled projects)
function V.any_live_project(service)
   for id in pairs(service._sv._self_destruct_buildings or {}) do
      if service:get_building(id) then return true end
   end
   return false
end

-- at load: the saved link again, or an older save's stuck pile released when nothing is restoring
function V.on_loaded(tr)
   local pile = tr._entity
   if not (pile and pile:is_valid() and tr._sv._restoring) then return end
   local service = stonehearth.building
   if not service then return end
   local id = tr._sv._aoc_v1344_project
   if id ~= nil then
      _c.rewatched = _c.rewatched + 1
      V.watch(service, pile, tr, id)
   elseif next(tr._sv._buildings or {}) == nil then
      if V.any_live_project(service) then
         _c.kept_unlinked = _c.kept_unlinked + 1
      else
         tr:set_restoring(false)
         _c.rescued = _c.rescued + 1
         _delivered('a dirt pile stuck without its Restore Terrain command got it back at load')
      end
   end
end

function V._wrap(BS, TR, entity_forms)
   if type(BS) ~= 'table' or type(TR) ~= 'table' then error('BuildingService or TerrainRestoration missing', 0) end
   if rawget(BS, '_aoc_v1344') ~= nil then error('already patched', 0) end
   local cmd = _pin(BS.restore_terrain_command, 'restore_terrain_command', 'services/server/building/building_service', 290, 321)
   local restore = _pin(TR.restore, 'TerrainRestoration.restore', 'components/terrain_restoration/terrain_restoration', 22, 29)
   _pin(TR.set_restoring, 'TerrainRestoration.set_restoring', 'components/terrain_restoration/terrain_restoration', 65, 79)
   BS._aoc_v1344 = true
   BS.restore_terrain_command = function(self, session, response, entity, ...)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return cmd(self, session, response, entity, ...)
      end
      local pile, tr, was, before
      pcall(function()
         pile = entity_forms.get_root_entity(entity)
         tr = pile and pile:get_component('stonehearth:terrain_restoration')
         was = tr and tr:is_restoring()
         before = {}
         for id in pairs(self._sv._self_destruct_buildings or {}) do before[id] = true end
      end)
      local res = { cmd(self, session, response, entity, ...) }
      if tr and not was and before then
         local ok, err = pcall(function()
            if not tr:is_restoring() then return end
            local new_id
            for id in pairs(self._sv._self_destruct_buildings or {}) do
               if not before[id] then new_id = id end
            end
            if new_id == nil then return end
            tr._sv._aoc_v1344_project = new_id
            tr.__saved_variables:mark_changed()
            _c.linked = _c.linked + 1
            V.watch(self, pile, tr, new_id)
         end)
         if not ok then _c.faults = _c.faults + 1; log:always('V1344 fault linking a pile to its project: %s', tostring(err)) end
      end
      return unpack(res, 1, table.maxn(res))
   end
   TR.restore = function(self, ...)
      local res = { restore(self, ...) }
      if not MPGate.latched() then
         local tr = self
         radiant.events.listen_once(radiant, 'radiant:game_loaded', function()
            local ok, err = pcall(V.on_loaded, tr)
            if not ok then _c.faults = _c.faults + 1; log:always('V1344 fault at load: %s', tostring(err)) end
         end)
      end
      return unpack(res, 1, table.maxn(res))
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1344_fix', true) == false then
      log:always('PATCH v1344_fix SKIPPED (kill switch mods.aoc.v1344_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V._wrap(radiant.mods.require('stonehearth.services.server.building.building_service'),
         radiant.mods.require('stonehearth.components.terrain_restoration.terrain_restoration'),
         radiant.mods.require('stonehearth.lib.entity_forms.entity_forms_lib'))
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1344', _c) end) end
   log:always('PATCH v1344_fix %s', ok and 'INSTALLED (a dirt pile gets its Restore Terrain command back when its project is gone; MP runs stock)'
      or ('SKIPPED (' .. tostring(err) .. ')'))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b10fc157
