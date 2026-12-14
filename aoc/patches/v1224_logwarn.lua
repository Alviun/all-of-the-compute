--[[
   V-1224 The town desires tracker's warnings (gate v1224_fix, default on; kill switch mods.aoc.v1224_fix=false;
   server; MP runs stock via lib.mp_gate).

   DesiresTracker:unrequest_item and :unrequest_material (desires_tracker.lua:63-76, 80-94) end with log:warn(...),
   but a radiant logger has no `warn` (radiant/modules/log.lua: always, error, warning, info, debug, detail, spam).
   Unrequesting more than was requested therefore raises "attempt to call method 'warn' (a nil value)" in the caller
   instead of writing the warning (diagnostics; found by tools/code_audit.py).

   Fix: a wrapper on each pinned function. Stock reaches the warn line exactly when nothing is requested or less than
   `count`, and then does nothing else; the wrapper tests the same condition, calls stock when it holds and otherwise
   writes stock's warning at warning level. (The game's Lua has no debug.getupvalue, so the module's own logger cannot
   be given a `warn`.)
]]

local MPGate = require 'lib.mp_gate'
local TIG = require 'patches.thought_icon_guard'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1224'))
local wlog = require('lib.quiet_log').wrap(radiant.log.create_logger('town_desires'))   -- stock's warning rows (kept by quiet_log)

local CLASS = 'stonehearth.services.server.inventory.desires_tracker'
local SRC = 'stonehearth/services/server/inventory/desires_tracker.lua'
V.PINS = {
   unrequest_item = { SRC, 63, 76, '7cf1a786:533' },
   unrequest_material = { SRC, 80, 94, '9f0ca38c:712' },
}

local _installed, _wrapped = false, false
local _c = { warnings = 0, mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

local function _warned()
   _c.warnings = _c.warnings + 1
   if _c.delivered == 0 and not V._cell_active then
      _c.delivered = 1
      log:always('V1224 DELIVERED #1 the town desires tracker wrote its warning instead of raising an error')
   end
end

function V._wrap_item(orig)
   return function(self, item_uri, count)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, item_uri, count)
      end
      local have = self._item_desires[item_uri]
      if have and have >= (count or 1) then
         return orig(self, item_uri, count)
      end
      _warned()
      wlog:warning('Tried to unrequest item %s even though none are requested.', item_uri)
   end
end

function V._wrap_material(orig)
   return function(self, material, count)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, material, count)
      end
      local material_id = stonehearth.catalog:get_material_object(material):get_id()
      local have = self._material_desires[material_id]
      if have and have >= (count or 1) then
         return orig(self, material, count)
      end
      _warned()
      wlog:warning('Tried to unrequest material %s even though none are requested.', material)
   end
end

function V._install(DT)
   assert(type(DT) == 'table', 'DesiresTracker missing')
   assert(rawget(DT, '_aoc_v1224') == nil, 'already patched')
   for name, pin in pairs(V.PINS) do
      local ok, why = TIG._matches(rawget(DT, name), pin)
      assert(ok, name .. ' is not the pinned stock body: ' .. tostring(why))
   end
   local item, material = rawget(DT, 'unrequest_item'), rawget(DT, 'unrequest_material')
   DT._aoc_v1224 = true
   DT.unrequest_item = V._wrap_item(item)
   DT.unrequest_material = V._wrap_material(material)
end

function V.state()
   local out = { installed = _wrapped and 1 or 0 }
   for k, v in pairs(_c) do out[k] = v end
   return out
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1224_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1224_fix', true) == false then
      log:always('PATCH v1224_fix SKIPPED (kill switch mods.aoc.v1224_fix=false)')
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.require(CLASS)) end)
   _wrapped = ok
   if not ok then
      log:always('PATCH v1224_fix SKIPPED err=%s', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v1224', _c) end)
   log:always('PATCH v1224_fix INSTALLED (the town desires tracker writes its two warnings instead of raising an error; MP runs stock)')
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 67048609
