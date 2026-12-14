--[[
   V-729 (gate v729_fix, default on; kill switch mods.aoc.v729_fix=false; client-local). Stock PartyRenderer:destroy
   (services/client/party_editor/party_renderer.lua:20-26) only destroys its trace: the hilight requests it owns in
   _hilighted_members (:49-74) stay live. PartyEditorService:_update_parties (party_editor_service.lua:41-54) destroys
   the renderer of a party that left the unit controller but keeps it as _selected. Disbanding a selected party therefore
   left both living members highlighted and the editor pointing at the dead renderer (CR-233, cells_fix_20261103_064602;
   the members' removal never reached the renderer before it was torn down).

   Fix, two pass-through wrappers on the live classes (no body replica):
     - the renderer's destroy releases exactly its own requests first; a request whose release raises stays in the table
       (nothing records an unconfirmed release), then stock's destroy runs;
     - after stock's _update_parties, a _selected renderer that the editor no longer holds is forgotten.
   Other hilight owners, the normal diff path (deselect, member removal) and select_party are stock. Unknown source
   shapes keep stock. One bounded DELIVERED receipt when a real destroy released requests.
]]

local V729 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v729'))
local _installed = false
local _c = { destroys = 0, released = 0, failed = 0, cleared = 0, delivered = 0, idle_skips = 0 }
V729.counters = _c
V729._cell_active = false

-- stonehearth release-949: file and line span of each wrapped function
local PINS = {
   renderer_destroy = { 'services/client/party_editor/party_renderer.lua', 20, 26 },
   update_parties = { 'services/client/party_editor/party_editor_service.lua', 41, 54 },
   update_hilights = { 'services/client/party_editor/party_renderer.lua', 49, 74 },
}
V729.PINS = PINS

local function _shape(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('\\', '/')
   if src:sub(-#pin[1]) ~= pin[1] or d.linedefined ~= pin[2] or d.lastlinedefined ~= pin[3] then
      return false, tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
   end
   return true
end

-- releases the renderer's own requests; a request whose release raises is kept
function V729._release_own(self)
   local held = rawget(self, '_hilighted_members')
   if type(held) ~= 'table' then return 0 end
   local ids = {}
   for id in pairs(held) do ids[#ids + 1] = id end
   local n = 0
   for _, id in ipairs(ids) do
      local req = held[id]
      local ok = req ~= nil and pcall(function() req:destroy() end)
      if ok then
         held[id] = nil
         n = n + 1
      else
         _c.failed = _c.failed + 1
      end
   end
   return n
end

function V729._wrap_destroy(orig)
   return function(self, ...)
      local n = 0
      pcall(function() n = V729._release_own(self) end)
      _c.destroys = _c.destroys + 1
      _c.released = _c.released + n
      if n > 0 and not V729._cell_active and _c.delivered < 1 then
         _c.delivered = _c.delivered + 1
         log:always('V729 DELIVERED #%d a destroyed party renderer released %d hilight request(s) it still held', _c.delivered, n)
      end
      return orig(self, ...)
   end
end

function V729._wrap_update(orig)
   return function(self, ...)
      local res = { orig(self, ...) }
      pcall(function()
         local sel = rawget(self, '_selected')
         if sel == nil then return end
         for _, r in pairs(rawget(self, '_party_renderers') or {}) do
            if r == sel then return end
         end
         self._selected = nil
         _c.cleared = _c.cleared + 1
      end)
      return unpack(res)
   end
end

-- V-1043: an unselected renderer holding no request has nothing to add or release; stock's two loops would be empty
function V729._wrap_hilights(orig)
   return function(self, ...)
      local party = self._party_data
      if party and not self._selected and type(party.members) == 'table' then
         local held = self._hilighted_members
         if type(held) == 'table' and next(held) == nil then
            _c.idle_skips = _c.idle_skips + 1
            return
         end
      end
      return orig(self, ...)
   end
end

function V729.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('v729_fix', true) == false then
      log:always('PATCH v729_fix SKIPPED (kill switch mods.aoc.v729_fix=false)')
      return
   end
   local okR, PR, PES = pcall(function()
      return radiant.mods.require('stonehearth.services.client.party_editor.party_renderer'),
             radiant.mods.require('stonehearth.services.client.party_editor.party_editor_service')
   end)
   if not okR or type(PR) ~= 'table' or type(PES) ~= 'table' then
      log:always('PATCH v729_fix SKIPPED (party editor classes missing)')
      return
   end
   if rawget(PR, '_aoc_v729') ~= nil then
      log:always('PATCH v729_fix SKIPPED (already applied)')
      return
   end
   -- class() moves a user destroy to __user_destroy behind its dispatcher
   local slot = type(rawget(PR, '__user_destroy')) == 'function' and '__user_destroy' or 'destroy'
   local ok1, why1 = _shape(rawget(PR, slot), PINS.renderer_destroy)
   local ok2, why2 = _shape(rawget(PES, '_update_parties'), PINS.update_parties)
   if not ok1 or not ok2 then
      log:always('PATCH v729_fix SKIPPED (source differs: destroy %s, _update_parties %s)', ok1 and 'ok' or tostring(why1), ok2 and 'ok' or tostring(why2))
      return
   end
   local svc = rawget(_G, 'stonehearth') and stonehearth.party_editor
   if type(svc) == 'table' and rawget(svc, '_update_parties') ~= nil then
      log:always('PATCH v729_fix SKIPPED (the live editor holds its own _update_parties)')
      return
   end
   local orig_destroy, orig_update = rawget(PR, slot), rawget(PES, '_update_parties')
   rawset(PR, '_aoc_v729', { slot = slot, destroy = orig_destroy, update_parties = orig_update })
   rawset(PR, slot, V729._wrap_destroy(orig_destroy))
   rawset(PES, '_update_parties', V729._wrap_update(orig_update))
   local ok3 = _shape(rawget(PR, '_update_hilights'), PINS.update_hilights)
   if ok3 then
      rawset(PR, '_update_hilights', V729._wrap_hilights(rawget(PR, '_update_hilights')))
   end
   pcall(function() require('lib.perf_counters').register('v729', _c) end)
   log:always('PATCH v729_fix INSTALLED (a destroyed party renderer releases its own hilights; the editor forgets a removed selection; slot %s; client-local)', slot)
end

return V729
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2b64d142
