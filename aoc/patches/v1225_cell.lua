--[[
   V-1225 cell on demand (route aoc:drive_v1225 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only). Each probe runs the live method (replaced or not) under pcall on a minimal
   object that reaches the faulty line, with real game objects where the line touches them:
     globals     the two library globals the ACE/stock readers expect
     storage     UniversalStorage:_transfer_all_queued_items with one queued transfer whose destination is a real
                 crate: resets that crate's filter caches (control: "attempt to index global 'desination'")
     connection  ConnectionComponent:set_connected_stats with a graph id and no threshold
     donation    DonationDialogEncounter:start up to the portrait choice (choose_ctx_portrait = { 'a', 'b' })
     cleanup     destroys the crate
   A control leg runs with v1225_fix=false.
]]

local CELL = {}
local fx = {}

local function _module()
   local ok, M = pcall(function()
      local m = require('patches.v1225_acelatent')
      return m
   end)
   return ok and M or nil
end

local function _run(fn)
   local ok, err = pcall(fn)
   return ok and 1 or 0, ok and '' or tostring(err):sub(1, 200)
end

function CELL.globals()
   local M = _module()
   return { item_quality_lib = type(rawget(_G, 'item_quality_lib')), entity_forms_lib = type(rawget(_G, 'entity_forms_lib')),
            parts = M and M.state() or {} }
end

function CELL.storage()
   local M = _module()
   if M then M._cell_active = true end
   local C = radiant.mods.require('stonehearth_ace.services.server.universal_storage.universal_storage')
   fx.crate = fx.crate or radiant.entities.create_entity('stonehearth:containers:small_crate', { owner = 'player_1' })
   local crate = fx.crate
   local self = { _queued_items = { [1] = {} }, _queued_destination_storage = {} }
   function self:_transfer_queued_items() return crate end
   local before = M and M.counters.storage_resets or -1
   local ok, err = _run(function() C._transfer_all_queued_items(self) end)
   if M then M._cell_active = false end
   return { call_ok_n = ok, err = err, resets = M and (M.counters.storage_resets - before) or -1,
            cleared_n = (next(self._queued_items) == nil) and 1 or 0 }
end

function CELL.cleanup()
   if fx.crate and fx.crate:is_valid() then radiant.entities.destroy_entity(fx.crate) end
   fx = {}
   return {}
end

-- probes of the agents' parts are added to CELL by patches/v1225_cellparts.lua when present
pcall(function()
   local P = require('patches.v1225_cellparts')
   for k, f in pairs(P) do CELL[k] = f end
end)

function CELL.drive(cmd, arg)
   local f = CELL[cmd]
   assert(type(f) == 'function' and cmd ~= 'drive', 'unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a4af2c6a
