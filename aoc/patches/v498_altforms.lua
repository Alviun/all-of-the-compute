--[[
   V-498 (gate v498_fix, default on; kill switch mods.aoc.v498_fix=false; SP only via lib.mp_gate; Alviun 2026-10-29
   put it in 0.95). Inventory:_remove_alternate_forms (services/server/inventory/inventory.lua:1046-1067) is the
   defensive cleanup that, when an item joins the inventory, drops its other form (root or iconic) if that is still
   listed. It calls remove_item(iconic) / remove_item(root) with the entity, but remove_item (:615-616) looks the item up
   by its numeric id, so the stale form is never removed (contains_item, :1002-1006, converts with get_id()). The
   normal form swap removes the old id first, so this only matters for an inventory that is already inconsistent.

   Fix: _remove_alternate_forms (pinned span and body hash) is replaced by a replica whose two remove_item calls pass
   the form's id. Everything else (the forms lookup, the root/iconic test, contains_item) is stock's.
]]

local MPGate = require 'lib.mp_gate'

local V498 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v498'))
local _installed = false
local _c = { calls = 0, removed = 0, mp = 0, delivered = 0 }
V498.counters = _c
V498._cell_active = false

local CLASS = 'stonehearth.services.server.inventory.inventory'
local SRC = 'services/server/inventory/inventory.lua'
-- stonehearth release-949 inventory.lua: span and string.dump body hash (V-630's body_hash form)
local PIN = { 1046, 1067, '1c638de2:466' }

local function _removed(form)
   _c.removed = _c.removed + 1
   if _c.delivered == 0 and not V498._cell_active then
      _c.delivered = 1
      pcall(function() log:always('V498 DELIVERED #1 a stale alternate form %s left the inventory', tostring(form)) end)
   end
end

function V498._wrap(orig, entity_forms_lib)
   return function(self, item)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, item)
      end
      _c.calls = _c.calls + 1
      -- stock :1047-1066; remove_item takes the form's id
      local root, iconic = entity_forms_lib.get_forms(item)
      if not root then
         return
      end

      if item == root then
         if iconic and self:contains_item(iconic) then
            self:remove_item(iconic:get_id())
            _removed(iconic)
         end
         return
      end

      if item == iconic then
         if self:contains_item(root) then
            self:remove_item(root:get_id())
            _removed(root)
         end
         return
      end
   end
end

local function _install()
   local C = radiant.mods.require(CLASS)
   assert(type(C) == 'table', 'Inventory missing')
   assert(rawget(C, '_aoc_v498') == nil, 'already patched')
   local orig = rawget(C, '_remove_alternate_forms')
   assert(type(orig) == 'function', '_remove_alternate_forms missing')
   local d = debug.getinfo(orig, 'S')
   local src = tostring(d.source):gsub('\\', '/')
   assert(src:sub(-#SRC) == SRC and d.linedefined == PIN[1] and d.lastlinedefined == PIN[2],
      '_remove_alternate_forms drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = require('patches.v630_legacylist').body_hash(orig)
   assert(h == PIN[3], '_remove_alternate_forms body differs: read ' .. tostring(h or why) .. ' pinned ' .. PIN[3])
   local efl = radiant.mods.require('stonehearth.lib.entity_forms.entity_forms_lib')
   assert(type(efl) == 'table' and type(efl.get_forms) == 'function', 'entity_forms_lib.get_forms missing')
   rawset(C, '_aoc_v498', true)
   rawset(C, '_remove_alternate_forms', V498._wrap(orig, efl))
end

function V498.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v498_fix', true) == false then
      log:always('PATCH v498_fix SKIPPED (kill switch mods.aoc.v498_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v498_fix SKIPPED (fault: %s)', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v498', _c) end)
   log:always('PATCH v498_fix INSTALLED (a stale alternate form is removed from the inventory by its id; MP keeps stock)')
end

return V498
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file bd260e99
