--[[
   V-1381 cell probe (tools/cells/restockloop.ps1; route aoc:drive_v1960 command 'v1381' with { op = ... }; the
   dispatcher refuses it without mods.aoc.drive_rpc, and this test module is not read in a player's game). Server.

   The player report: an item restocked into an input bin (coal in a blacksmith's fuel storage, a weapon on ACE's
   gear rack) is taken straight back out. The probe wraps the live StorageComponent add_item and remove_item: every
   item added to a storage that is not a plain crate, stockpile, output crate or a hearthling's backpack is stamped
   with the game time; a
   removal of a stamped item within WINDOW_MS counts as taken back out, or as consumed when the storage removes it
   because the item is being destroyed (inventory_predestroy: fuel burnt at the workbench). Reads only, apart from
   its own two wrappers, which disarm restores.
     arm      install the wrappers and zero the counts
     report   the counts (per storage type), up to 8 examples, and V-1104/V-1381's own counters
     disarm   put the original methods back (only when the class still holds the probe's wrappers)
]]

local CELL = {}

local WINDOW_MS = 60000
-- plain storages and the hearthlings' own backpacks (carrying is not the loop)
local PLAIN = { crate = true, stockpile = true, output_crate = true, backpack = true, crafter_backpack = true }
local S = { armed = false, C = nil, add = nil, remove = nil, my_add = nil, my_remove = nil, added = {}, c = nil }

local function _now()
   return radiant.gamestate.now()
end

local function _reset()
   S.added = {}
   S.c = { adds = 0, takeouts = 0, consumed = 0, later = 0, by_type = {}, examples = {} }
end

local function _type_of(sc)
   local ok, t = pcall(sc.get_type, sc)
   return ok and tostring(t) or '?'
end

local function _note_add(self, item)
   if not item or not item:is_valid() then return end
   local t = _type_of(self)
   if PLAIN[t] then return end
   S.c.adds = S.c.adds + 1
   local ok, uri = pcall(item.get_uri, item)
   S.added[item:get_id()] = { t = _now(), type = t, uri = ok and uri or '?', storage = self._entity and self._entity:get_id() or -1 }
end

local function _note_remove(id, inventory_predestroy)
   local a = S.added[id]
   if not a then return end
   S.added[id] = nil
   if _now() - a.t > WINDOW_MS then
      S.c.later = S.c.later + 1
      return
   end
   if inventory_predestroy then
      S.c.consumed = S.c.consumed + 1
      return
   end
   S.c.takeouts = S.c.takeouts + 1
   S.c.by_type[a.type] = (S.c.by_type[a.type] or 0) + 1
   if #S.c.examples < 8 then
      S.c.examples[#S.c.examples + 1] = string.format('%s %s in %s storage %d after %d ms', tostring(id), tostring(a.uri),
         tostring(a.type), a.storage, _now() - a.t)
   end
end

function CELL.arm()
   if S.armed then return { ok = 1, already = 1 } end
   local C = radiant.mods.require('stonehearth.components.storage.storage_component')
   assert(type(C) == 'table' and type(C.add_item) == 'function' and type(C.remove_item) == 'function', 'storage class missing')
   _reset()
   local add, remove = C.add_item, C.remove_item
   S.C, S.add, S.remove = C, add, remove
   S.my_add = function(self, item, ...)
      local r = { add(self, item, ...) }
      pcall(_note_add, self, item)
      return unpack(r)
   end
   S.my_remove = function(self, id, inventory_predestroy, ...)
      pcall(_note_remove, id, inventory_predestroy)
      return remove(self, id, inventory_predestroy, ...)
   end
   C.add_item, C.remove_item = S.my_add, S.my_remove
   S.armed = true
   return { ok = 1, armed = 1 }
end

function CELL.report()
   local c = S.c or {}
   local types = {}
   for t, n in pairs(c.by_type or {}) do types[#types + 1] = t .. '=' .. n end
   table.sort(types)
   local out = { ok = 1, armed = S.armed and 1 or 0, adds = c.adds or 0, takeouts = c.takeouts or 0,
                 consumed = c.consumed or 0, later = c.later or 0, by_type = table.concat(types, ','),
                 examples = table.concat(c.examples or {}, ' | ') }
   local ok, V = pcall(function()
      local M = require 'patches.v1104_validwindow'   -- not a tail call: env.lua resolves the mod from this frame
      return M
   end)
   if ok and type(V) == 'table' and V.counters then
      local k, s = V.counters, V.state or {}
      out.v1104_fix = s.fix and 1 or 0
      out.v1381_on = s.recheck and 1 or 0
      out.hits, out.stale, out.full = k.hits or 0, k.stale or 0, k.full or 0
   end
   return out
end

function CELL.disarm()
   if not S.armed then return { ok = 1, armed = 0 } end
   if S.C.add_item == S.my_add then S.C.add_item = S.add end
   if S.C.remove_item == S.my_remove then S.C.remove_item = S.remove end
   S.armed = false
   return { ok = 1, disarmed = 1 }
end

function CELL.drive(arg)
   local op = type(arg) == 'table' and arg.op or tostring(arg)
   local f = CELL[op]
   assert(type(f) == 'function' and op ~= 'drive', 'v1381_cell: unknown op ' .. tostring(op))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e6032df7
