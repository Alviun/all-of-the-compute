--[[
   V-1237 A destroyed crafting order lets go of its own associated-order list (gate v1237_fix, default on; kill switch
   mods.aoc.v1237_fix=false; server; ACE only; MP runs ACE's destroy via lib.mp_gate).

   ACE links an order with the orders it queued for missing ingredients: every participant gets its own shallow copy of
   one list of { order, parent_order, ingredient_per_craft } entries (ace_craft_order_list.lua:338-354).
   AceCraftOrder:destroy (ace_craft_order.lua:99-117) takes the order out of the other participants' copies but leaves
   its own copy on purpose (:672-674); that copy still names the order itself and the others. Destroyed orders then
   reference themselves and each other and are never released: every save carries them (G-1330 audit: Cyber
   2026-11-14 266 destroyed orders, 157 in a self-reference cycle, 0 referenced from a live controller, 800 KB of
   wrapper and saved data; Sumter 11; Ottoman 489).

   Fix: after ACE's whole destroy has run, the destroyed order's own associated_orders becomes nil (the value
   remove_associated_order_reference leaves for a list under two entries, :694-696) and its saved variables are
   marked changed. The entry tables are shared between the copies and are not touched; parent_order links in live
   orders' copies are left to ACE. Nothing reads a destroyed order's own copy: ACE's later calls on it
   (remove_associated_order_reference, :684-698) already accept a nil list.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1237'))

local CLASS = 'stonehearth.components.workshop.craft_order'
V.ACE_DESTROY_SRC = 'stonehearth_ace/monkey_patches/ace_craft_order.lua'

local _installed, _wrapped = false, false
local _c = { destroyed = 0, cleared = 0, mp = 0, faults = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

function V._wrap(orig)
   return function(self, ...)
      local r = { orig(self, ...) }
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return unpack(r, 1, table.maxn(r))
      end
      _c.destroyed = _c.destroyed + 1
      local ok, err = pcall(function()
         local sv = rawget(self, '_sv')
         if sv and sv.associated_orders ~= nil then
            sv.associated_orders = nil
            self.__saved_variables:mark_changed()
            _c.cleared = _c.cleared + 1
            if _c.delivered == 0 and not V._cell_active then
               _c.delivered = 1
               log:always('V1237 DELIVERED #1 a destroyed crafting order let go of its associated-order list')
            end
         end
      end)
      if not ok then
         _c.faults = _c.faults + 1
         if _c.faults <= 3 then pcall(function() log:always('V1237 clear fault (the order keeps its list as ACE leaves it): %s', tostring(err)) end) end
      end
      return unpack(r, 1, table.maxn(r))
   end
end

-- the live user destroy must be ACE's AceCraftOrder:destroy (unclasslib keeps it as __user_destroy)
function V._install(C)
   assert(type(C) == 'table', 'CraftOrder missing')
   assert(rawget(C, '_aoc_v1237') == nil, 'already patched')
   local fn = rawget(C, '__user_destroy')
   assert(type(fn) == 'function', '__user_destroy missing')
   local info = debug.getinfo(fn, 'S')
   local src = tostring(info and info.source or ''):lower():gsub('\\', '/')
   assert(src:find(V.ACE_DESTROY_SRC, 1, true), 'the user destroy is not ACE\'s: ' .. src)
   assert(type(rawget(C, 'remove_associated_order')) == 'function' and type(rawget(C, 'get_associated_orders')) == 'function',
      'ACE associated-order methods missing')
   C._aoc_v1237 = true
   C.__user_destroy = V._wrap(fn)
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
      log:always('PATCH v1237_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1237_fix', true) == false then
      log:always('PATCH v1237_fix SKIPPED (kill switch mods.aoc.v1237_fix=false)')
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.require(CLASS)) end)
   _wrapped = ok
   if not ok then
      log:always('PATCH v1237_fix SKIPPED err=%s', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v1237', _c) end)
   log:always('PATCH v1237_fix INSTALLED (a destroyed crafting order lets go of its own associated-order list; MP runs ACE\'s destroy)')
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a3fecd5c
