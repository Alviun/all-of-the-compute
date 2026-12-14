--[[
   V-728 A cosmetic child renderer made before the terrain is ready waits for terrain_ready once and gives the wait up
   when it is destroyed (gate v728_fix, default on; kill switch mods.aoc.v728_fix=false; client-local).

   CosmeticChildEntityRenderer:initialize (cosmetic_child_entity_renderer.lua:4-14; ACE's large tree ghosts and the
   root of evil) spawns its child at once when the root entity exists; before that it registers a permanent listener
   on radiant for 'radiant:client:terrain_ready' (:10-12) and drops the handle. Nothing removes it: the engine's event
   map keeps the closure and the renderer for the session (G1148: only a destroyed handle, a once listener or an
   UNLISTEN return retires one), a renderer destroyed before the event still spawns a child that nothing destroys, and
   a later terrain_ready spawns a second child over the first.

   Fix: initialize is stock line for line except that the listener is listen_once, the form the landmark renderer
   uses for the same wait (landmark_renderer.lua:14), and that the renderer owns the handle. Delivery clears the owner
   field before the spawn; destroy retires the handle before the stock destroy and moves the renderer's generation on,
   so a callback that still arrives belongs to an earlier generation and spawns nothing. A handle whose destroy raised
   is still registered: it is kept as a debt, retried at the next renderer destroy or wait, and forgotten only when a
   retry succeeds or the engine delivers it. The spawn body (:16-61) and destroy (:63-72) are stock. With
   v728_census=true and the fix off, the same counters run on the stock bodies.
]]

local V728 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v728'))
local _installed = false
local _c = { inits = 0, early = 0, callbacks = 0, spawns = 0, dupes = 0, dead_skipped = 0, destroyed_early = 0,
             delivered = 0, retired = 0, release_failed = 0, debt_retired = 0 }
V728.counters = _c
V728.mode = 'off'
V728._cell_active = false   -- set by the harness cell: its traffic does not spend the receipt
local _pending = setmetatable({}, { __mode = 'k' })   -- renderer -> true while its listener waits
local _debt = {}   -- [handle] = true: one-shots whose destroy raised (still registered)

local CLASS = 'stonehearth.renderers.cosmetic_child_entity.cosmetic_child_entity_renderer'
local SRC = 'stonehearth/renderers/cosmetic_child_entity/cosmetic_child_entity_renderer.lua'
local PINS = {
   initialize = { SRC, 4, 14, 'a750b177:558' },
   spawn = { SRC, 16, 61, 'd5ca70c4:2578' },
   destroy = { SRC, 63, 72, '74d6f7f9:315' },
}
local EVENT = 'radiant:client:terrain_ready'

function V728.pending()
   local n = 0
   for _ in pairs(_pending) do n = n + 1 end
   return n
end

-- The waiting renderers themselves (weak keys), for the harness cell.
function V728._pending_set()
   return _pending
end

function V728.debt()
   local n = 0
   for _ in pairs(_debt) do n = n + 1 end
   return n
end

local function _retry_debt()
   for h in pairs(_debt) do
      if pcall(function() h:destroy() end) then
         _debt[h] = nil
         _c.debt_retired = _c.debt_retired + 1
      end
   end
end

local function _matches(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

local function _install(C, fix)
   assert(type(C) == 'table', 'CosmeticChildEntityRenderer missing')
   assert(rawget(C, '_aoc_v728') == nil, 'already patched')
   local init, spawn = rawget(C, 'initialize'), rawget(C, '_spawn_child_entity')
   local dslot = rawget(C, '__user_destroy') ~= nil and '__user_destroy' or 'destroy'
   local destroy = rawget(C, dslot)
   for name, f in pairs({ initialize = init, spawn = spawn, destroy = destroy }) do
      local ok, why = _matches(f, PINS[name])
      assert(ok, name .. ' is not the pinned stock body: ' .. tostring(why))
   end
   C._aoc_v728 = true
   C._spawn_child_entity = function(self, ...)
      _c.spawns = _c.spawns + 1
      if self._child_entity then _c.dupes = _c.dupes + 1 end
      return spawn(self, ...)
   end
   if fix then
      -- stock :4-14; listen -> an owned listen_once, and no spawn for a renderer destroyed while it waited
      C.initialize = function(self, render_entity, datastore)
         _c.inits = _c.inits + 1
         self._entity = render_entity:get_entity()

         if radiant._root_entity then
            self:_spawn_child_entity()
         else
            _c.early = _c.early + 1
            if next(_debt) ~= nil then _retry_debt() end
            _pending[self] = true
            local gen = (self._aoc_v728_gen or 0) + 1
            self._aoc_v728_gen = gen
            local handle
            handle = radiant.events.listen_once(radiant, EVENT, function()  -- Terrain might not be ready to spawn things on yet
                  _c.callbacks = _c.callbacks + 1
                  if handle ~= nil then _debt[handle] = nil end   -- delivered: the engine has retired this one-shot
                  if self._aoc_v728_listener == handle then self._aoc_v728_listener = nil end
                  if self._aoc_v728_gen ~= gen then
                     _c.dead_skipped = _c.dead_skipped + 1
                     return
                  end
                  _pending[self] = nil
                  if _c.delivered == 0 and not V728._cell_active then
                     _c.delivered = 1
                     log:always('V728 DELIVERED #1 a cosmetic child renderer made while loading listened for terrain_ready once')
                  end
                  self:_spawn_child_entity()
               end)
            self._aoc_v728_listener = handle
         end
      end
   else
      C.initialize = function(self, render_entity, datastore, ...)
         _c.inits = _c.inits + 1
         if not radiant._root_entity then
            _c.early = _c.early + 1
            _pending[self] = true
         end
         return init(self, render_entity, datastore, ...)
      end
   end
   C[dslot] = function(self, ...)
      if _pending[self] then
         _c.destroyed_early = _c.destroyed_early + 1
         if fix then _pending[self] = nil end
      end
      if fix then
         if next(_debt) ~= nil then _retry_debt() end
         -- Only a renderer that waited carries a generation; one made in a ready world is left as stock made it.
         if self._aoc_v728_gen ~= nil then
            self._aoc_v728_gen = self._aoc_v728_gen + 1
            local h = self._aoc_v728_listener
            if h ~= nil then
               self._aoc_v728_listener = nil
               if pcall(function() h:destroy() end) then
                  _c.retired = _c.retired + 1
               else
                  -- Not released: its callback is of an earlier generation and spawns nothing; the handle is owed a retry.
                  _c.release_failed = _c.release_failed + 1
                  _debt[h] = true
               end
            end
         end
      end
      return destroy(self, ...)
   end
end
V728._install = _install

function V728.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   local fix = radiant.util.get_config('v728_fix', true) == true
   local census = radiant.util.get_config('v728_census', false) == true
   if not fix and not census then
      log:always('PATCH v728_fix SKIPPED (kill switch mods.aoc.v728_fix=false)')
      return
   end
   local ok, err = pcall(function() _install(radiant.mods.require(CLASS), fix) end)
   if ok then V728.mode = fix and 'fix' or 'census' end
   if fix then
      log:always('PATCH v728_fix %s', ok and 'INSTALLED (a cosmetic child renderer made before the terrain is ready waits for terrain_ready once and gives the wait up when destroyed)'
         or ('SKIPPED err=' .. tostring(err)))
   else
      log:always('PATCH v728_fix SKIPPED (kill switch mods.aoc.v728_fix=false); v728_census %s', ok and 'INSTALLED (counters on the stock bodies)'
         or ('SKIPPED err=' .. tostring(err)))
   end
end

return V728
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 71dda3dc
