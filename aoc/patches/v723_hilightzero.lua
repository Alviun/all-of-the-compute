--[[
   V-723 (gate v723_fix, default on; kill switch mods.aoc.v723_fix=false; client-local; G1133 contract, Alviun 2026-10-30
   "yes gör alla 10"). The client HilightService counts hilight requests per entity id in _hilight_count
   (stonehearth/services/client/hilight/hilight_service.lua:19,118-144). The last release writes 0 (:142) instead of
   removing the key, so every entity ever hovered or hilighted keeps an entry for the session.

   Fix: hilight_entity replicated (stock :118-144) on a service whose count table this module admitted: the fresh one of a
   new initialize, or an existing service's table while it is still an empty plain table (no stock release can be pending
   on it). Its releases store nil instead of an exact 0, while the service and its table are still the admitted ones; a
   release that finds its own table's key gone counts from 0, as stock's stored 0 would. Everything else is stock:
   truthy-zero acquire, native calls and their order, the Destructor, the write after the native release, negative
   counts (ACE's patrol banner reset writes 0 into this table, patrol_banner_renderer.lua:103-110), false (stock's
   arithmetic error) and native errors (no write, the callback keeps its retry). A replaced count table suspends the
   pruning for good; new requests then go to the original. A non-empty table at install keeps stock for that service.
]]

local V723 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v723'))
local _installed = false
local _c = { acquired = 0, retired = 0, kept = 0, suspended = 0, admitted = 0, refused = 0, cell_retired = 0, delivered = 0 }
V723.counters = _c
V723._cell_active = false

local SRC = 'services/client/hilight/hilight_service.lua'
-- stonehearth release-949 hilight_service.lua (6D0BEB44): span and string.dump body hash (V-630's body_hash form)
local PINS = {
   initialize = { 15, 38, '271407f8:1308' },
   hilight_entity = { 118, 144, '9a4e2bb1:1008' },
   _hilight_entity = { 146, 175, '1a7cdaae:1519' },
}
V723.PINS = PINS
local _orig_hilight, _orig_init = nil, nil
local ADMITTED = setmetatable({}, { __mode = 'k' })   -- service -> the count table it was admitted with
local _suspended = false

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

local function _plain_empty(t) return type(t) == 'table' and getmetatable(t) == nil and next(t) == nil end

local function _admitted(self)
   if _suspended then return nil end
   local a = ADMITTED[self]
   if a == nil then return nil end
   if not rawequal(rawget(self, '_hilight_count'), a) then
      _suspended = true
      _c.suspended = _c.suspended + 1
      log:always('V723 the hilight count table was replaced: pruning suspended, requests go to the original')
      return nil
   end
   return a
end

-- stonehearth hilight_service.lua:118-144; only the final store differs
local function _replica(self, entity)
   local countTable = _admitted(self)
   if not countTable then return _orig_hilight(self, entity) end
   -- turn on the hilight if this is the first request
   local id = entity:get_id()
   local hilight_count = self._hilight_count[id] or 0
   if hilight_count then
      if not self:_hilight_entity(entity, true) then
         -- If we couldn't actually hilight the entity, don't even bother
         return nil
      end
   end
   hilight_count = hilight_count + 1
   self._hilight_count[id] = hilight_count
   _c.acquired = _c.acquired + 1

   return radiant.lib.Destructor(function()
               -- turn off the hilight if this is the last outstanding request
               local current = self._hilight_count
               local hilight_count = current[id]
               if hilight_count == nil and rawequal(current, countTable) then
                  hilight_count = 0   -- the key this module removed: stock would have stored 0
               end
               hilight_count = hilight_count - 1
               if hilight_count == 0 then
                  if entity and entity:is_valid() then
                     self:_hilight_entity(entity, false)
                  else
                     _radiant.client.unhilight_entity(id)
                  end
               end
               if hilight_count == 0 and not _suspended and rawequal(self._hilight_count, countTable) and ADMITTED[self] == countTable then
                  self._hilight_count[id] = nil
                  if V723._cell_active then
                     _c.cell_retired = _c.cell_retired + 1
                  else
                     _c.retired = _c.retired + 1
                     if _c.delivered == 0 then
                        _c.delivered = 1
                        log:always('V723 DELIVERED #1 the last hilight request of an entity removed its count instead of keeping a 0')
                     end
                  end
               else
                  self._hilight_count[id] = hilight_count
                  _c.kept = _c.kept + 1
               end
            end)
end
V723._replica = _replica

local function _initialize(self, ...)
   local r = _orig_init(self, ...)
   local t = rawget(self, '_hilight_count')
   if not _suspended and _plain_empty(t) then
      ADMITTED[self] = t
      _c.admitted = _c.admitted + 1
   end
   return r
end
V723._initialize = _initialize
function V723.is_admitted(s) return ADMITTED[s] ~= nil and not _suspended end

function V723.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('v723_fix', true) == false then
      log:always('PATCH v723_fix SKIPPED (kill switch mods.aoc.v723_fix=false)')
      return
   end
   local okR, HS = pcall(function() return radiant.mods.require('stonehearth.services.client.hilight.hilight_service') end)
   if not okR or type(HS) ~= 'table' then
      log:always('PATCH v723_fix SKIPPED (HilightService class missing)')
      return
   end
   if rawget(HS, '_aoc_v723') ~= nil then
      log:always('PATCH v723_fix SKIPPED (already applied)')
      return
   end
   for name, pin in pairs(PINS) do
      local fn = rawget(HS, name)
      -- V-137's pass-through on _hilight_entity (it only notes which entity the hover touched, then calls the original):
      -- the pin applies to the original under it
      if name == '_hilight_entity' and rawget(HS, '_sperf_v137_hover') == true then
         local okv, V137 = pcall(function() local m = require('patches.v137_heatmap'); return m end)
         if okv and type(V137) == 'table' and V137._hover_wrapper ~= nil and rawequal(fn, V137._hover_wrapper) then
            fn = V137._hover_orig
         end
      end
      local ok, why = _pinned(fn, pin)
      if not ok then
         log:always('PATCH v723_fix SKIPPED (%s differs: %s)', name, tostring(why))
         return
      end
   end
   if type(radiant.lib) ~= 'table' or type(radiant.lib.Destructor) ~= 'function' and type(radiant.lib.Destructor) ~= 'table' then
      log:always('PATCH v723_fix SKIPPED (radiant.lib.Destructor missing)')
      return
   end
   -- the live service: admitted only while its count table is still an empty plain table
   local svc = rawget(_G, 'stonehearth') and stonehearth.hilight
   local live_note = 'no live service yet'
   if type(svc) == 'table' then
      if rawget(svc, 'hilight_entity') ~= nil or rawget(svc, 'initialize') ~= nil then
         log:always('PATCH v723_fix SKIPPED (the live service holds its own methods)')
         return
      end
      if _plain_empty(rawget(svc, '_hilight_count')) then
         ADMITTED[svc] = rawget(svc, '_hilight_count')
         _c.admitted = _c.admitted + 1
         live_note = 'live service admitted'
      else
         _c.refused = _c.refused + 1
         live_note = 'live service already counted entities: stock for it'
      end
   end
   _orig_hilight, _orig_init = rawget(HS, 'hilight_entity'), rawget(HS, 'initialize')
   rawset(HS, '_aoc_v723', { hilight_entity = _orig_hilight, initialize = _orig_init })
   rawset(HS, 'hilight_entity', _replica)
   rawset(HS, 'initialize', _initialize)
   pcall(function() require('lib.perf_counters').register('v723', _c) end)
   log:always('PATCH v723_fix INSTALLED (the last hilight release removes the entity\'s count instead of storing 0; %s; client-local)', live_note)
end

return V723
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5531241e
