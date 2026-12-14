--[[
   V-1493 an inventory lookup with a player id string reads the inventory table at once (v1493_fix, default on; kill
   switch mods.aoc.v1493_fix=false; server). Alviun 2026-12-13 (CR-877 reopened it, then «gör 5 idn lösta»).

   InventoryService:get_inventory (stonehearth/services/server/inventory/inventory_service.lua:73-78) asks
   radiant.entities.is_entity (radiant.util.is_a and util.is_instance: three calls that end in false for a string)
   before it reads the file-local INVENTORIES_BY_PLAYER_ID, and most of its callers pass the player id string. About
   0.13 us per lookup (Codex G-1395, research/server_cpu_20261130).

   Fix: the pinned body is replaced by a function that, for a string, reads the service's own saved map
   self._sv.inventories and calls the body for anything else. The game's VM has no debug.getupvalue, so the file-local
   table cannot be read, but the service keeps both tables equal: initialize copies the saved map into the local one
   (:31-34), add_inventory and remove_inventory write both in two statements with nothing in between (:57-58, :67-68);
   those three bodies are pinned. At install the pinned body is asked for every saved key and must give the same
   inventory. Every answer is therefore the body's. The first string lookup outside a cell logs `V1493 DELIVERED #1`
   and puts the lean function in the slot; the hot path has no counter and no gate. Pure computation, the same for any
   number of players: a latched MP gate (mods.aoc.mp_all_fixes=false) puts the body back. A wrapped or moved body or
   writer, a map the body does not agree with, or a service instance with its own method: SKIPPED.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1493'))
local type, rawget = type, rawget

local _installed = false
local _c = { delivered = 0, restored = 0 }
V.counters = _c
V._cell_active = false

V.CLASS = 'stonehearth.services.server.inventory.inventory_service'
V.PIN = { 'stonehearth/services/server/inventory/inventory_service.lua', 73, 78, 'c839c6fd:361' }
V.WRITER_PINS = {
   initialize = { 'stonehearth/services/server/inventory/inventory_service.lua', 25, 40, 'c4a65b66:851' },
   add_inventory = { 'stonehearth/services/server/inventory/inventory_service.lua', 49, 61, 'ca050024:582' },
   remove_inventory = { 'stonehearth/services/server/inventory/inventory_service.lua', 63, 71, '4ad03616:371' },
}

V._deps = {
   body_hash = function(fn) return require('patches.thought_icon_guard').body_hash(fn) end,
   live = function() return rawget(_G, 'stonehearth') and stonehearth.inventory end,
}

local function _pinned(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = V._deps.body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end
V._pinned = _pinned

-- the service's saved map of inventories, or nil (then the body answers)
local function _map(self)
   local sv = rawget(self, '_sv')
   local m = sv and sv.inventories
   if type(m) == 'table' then return m end
   return nil
end
V._map = _map

function V.lean(body)
   return function(self, player_id)
      if type(player_id) == 'string' then
         local m = _map(self)
         if m then return rawget(m, player_id) end
      end
      return body(self, player_id)
   end
end

-- the slot's first function: the first string lookup outside a cell books the receipt and hands the slot to lean
function V.first(S, body)
   local lean = V.lean(body)
   local first
   first = function(self, player_id)
      if type(player_id) == 'string' then
         local m = _map(self)
         if m then
            if not V._cell_active and rawequal(rawget(S, 'get_inventory'), first) then
               _c.delivered = 1
               rawset(S, 'get_inventory', lean)
               pcall(function() log:always('V1493 DELIVERED #1 an inventory lookup by player id read the inventory table without the entity test') end)
            end
            return rawget(m, player_id)
         end
      end
      return body(self, player_id)
   end
   return first, lean
end

function V._install(S)
   assert(type(S) == 'table' and rawget(S, '_aoc_v1493') == nil, 'InventoryService missing or already patched')
   local body = rawget(S, 'get_inventory')
   local ok, why = _pinned(body, V.PIN)
   assert(ok, 'get_inventory is not the pinned body: ' .. tostring(why))
   for name, pin in pairs(V.WRITER_PINS) do
      local okw, whyw = _pinned(rawget(S, name), pin)
      assert(okw, name .. ' is not the pinned body: ' .. tostring(whyw))
   end
   local live = V._deps.live()
   assert(live == nil or rawget(live, 'get_inventory') == nil, 'the live inventory service holds its own get_inventory')
   if live ~= nil then
      -- the body's table and the saved map agree on every saved key and on a key nobody has
      local m = _map(live)
      assert(m, 'the live service has no saved map of inventories')
      for k, v in pairs(m) do
         assert(type(k) == 'string' and rawequal(body(live, k), v), 'the body and the saved map disagree on ' .. tostring(k))
      end
      assert(body(live, 'aoc v1493 nobody') == nil, 'the body answers for a key nobody has')
   end
   local first = V.first(S, body)
   rawset(S, '_aoc_v1493', { body = body })
   rawset(S, 'get_inventory', first)
   pcall(function()
      MPGate.subscribe('v1493', function()
         if rawget(S, '_aoc_v1493') then
            rawset(S, 'get_inventory', body)
            _c.restored = 1
         end
      end)
   end)
end

function V.state()
   local s = {}
   for k, v in pairs(_c) do s[k] = v end
   return s
end

function V._reset()
   _installed = false
   for k in pairs(_c) do _c[k] = 0 end
   V._cell_active = false
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1493_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1493_fix', true) == false then
      log:always('PATCH v1493_fix SKIPPED (kill switch mods.aoc.v1493_fix=false)')
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.require(V.CLASS)) end)
   if ok then
      log:always('PATCH v1493_fix INSTALLED (an inventory lookup by player id reads the inventory table without the entity test)')
   else
      log:always('PATCH v1493_fix SKIPPED (%s)', tostring(err))
   end
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f3bd6dde
