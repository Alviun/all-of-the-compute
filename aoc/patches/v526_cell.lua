--[[
   V-526 host cell (route aoc:drive_v526 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only). The carrier is the V-332 crate (patches/v332_cell.lua setup,
   saved by tools/cells/v332carrier.ps1): an access node whose SAVED storage still holds three oak
   logs. On load ACE's storage restore (ace_storage_component.lua:40-49) queues the logs for a
   destination that does not exist yet and empties the crate; in this world the inventory
   initializes BEFORE the node's activate registers it (batch94), so the shipped view is rebuilt
   without the source and the logs are owned by nobody -- the V-526 loss. The saved source journal
   (patches/v080_wins.lua, gate v526_fix) owns them from the queue call and serves them when the
   node registers.
     status   the journal record of the carrier crate (counts only), the controller's pending
              table, the V-526 counters, the group storage the node maps to now
     release  registers every registration the hold below deferred
   Harness hold (mods.aoc.v526_hold_registration, default off; installed after v080_wins so the
   journal's own register wrapper stays pinned): register_storage for the carrier crate is deferred
   until drive release, which is the window in which a save carries the destinationless journal
   (G-918: destinationless queue -> restore-clear -> save). Nothing else changes: queue, restore
   and transfer are ACE's / the replicas' own bodies.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v526cell'))
local CRATE = 'aoc:harness:v332_crate'
local _hold = { installed = false, active = false, held = {}, old = nil }
CELL._hold = _hold

local function _controller()
   return stonehearth_ace.universal_storage:get_universal_storage_controller('player_1')
end

function CELL.status(arg)
   local crate_id = tonumber(arg and arg.crate_id) or -1
   local out = { ok_n = 0, crate_id = crate_id, journaled_n = 0, items = -1, confirmed = -1, uncertain = -1, bound_n = 0,
                 generation = -1, reason = '', pending_entries = -1, pending_items = -1, held_n = #_hold.held,
                 hold_active_n = _hold.active and 1 or 0, fix_installed_n = 0, mapped_us_id = -1, node_registered_n = 0 }
   local okc, errc = pcall(function()
      local V080 = require 'patches.v080_wins'
      local ctrl = _controller()
      local st = V080._v526_status(ctrl, crate_id)
      if st then
         out.journaled_n = 1
         out.items, out.confirmed, out.uncertain = st.items, st.confirmed, st.uncertain
         out.bound_n = st.bound and 1 or 0
         out.generation = st.generation
         out.reason = tostring(st.reason or '')
      end
      local p, pi = 0, 0
      for _, e in pairs((ctrl._sv and ctrl._sv._aoc_v332_pending) or {}) do
         p = p + 1
         for _ in pairs(e.items or {}) do pi = pi + 1 end
      end
      out.pending_entries, out.pending_items = p, pi
      for k, v in pairs(V080._v526_counters or {}) do out['c_' .. k] = v end
      local US = require 'stonehearth_ace.services.server.universal_storage.universal_storage'
      out.fix_installed_n = rawget(US, '_aoc_v526') == true and 1 or 0
      local crate = radiant.entities.get_entity(crate_id)
      if crate and crate:is_valid() then
         out.node_registered_n = ctrl._access_nodes[crate_id] ~= nil and 1 or 0
         local mapped = stonehearth_ace.universal_storage:get_storage_from_access_node(crate)
         if mapped and mapped:is_valid() then out.mapped_us_id = mapped:get_id() end
      end
      out.ok_n = 1
   end)
   if not okc then out.err = tostring(errc) end
   log:always('V526CELL status crate=%d journaled=%d items=%d confirmed=%d uncertain=%d bound=%d gen=%d pending=%d/%d held=%d registered=%d mapped_us=%d fix=%d recovered=%s delivered=%s err=%s',
      crate_id, out.journaled_n, out.items, out.confirmed, out.uncertain, out.bound_n, out.generation, out.pending_entries, out.pending_items,
      out.held_n, out.node_registered_n, out.mapped_us_id, out.fix_installed_n, tostring(out.c_recovered), tostring(out.c_delivered), tostring(out.err))
   return out
end

function CELL.release()
   local out = { ok_n = 0, released = 0, invalid = 0 }
   _hold.active = false
   local okr, errr = pcall(function()
      local held = _hold.held
      _hold.held = {}
      for _, h in ipairs(held) do
         if h.entity:is_valid() and _hold.old then
            _hold.old(h.self, h.entity, h.category, h.group_id)
            out.released = out.released + 1
         else
            out.invalid = out.invalid + 1
         end
      end
      out.ok_n = 1
   end)
   if not okr then out.err = tostring(errr) end
   log:always('V526CELL release released=%d invalid=%d err=%s', out.released, out.invalid, tostring(out.err))
   return out
end

function CELL.drive(cmd, arg)
   assert(cmd == 'status' or cmd == 'release', 'unknown command')
   return CELL[cmd](arg)
end

function CELL.install(ctx)
   if _hold.installed or ctx ~= 'server' then return end
   _hold.installed = true
   if radiant.util.get_config('v526_hold_registration', false) ~= true then return end
   local ok, err = pcall(function()
      local US = require 'stonehearth_ace.services.server.universal_storage.universal_storage'
      assert(rawget(US, '_aoc_v526_hold') == nil, 'already hooked')
      local old = US.register_storage
      assert(type(old) == 'function', 'register_storage missing')
      US._aoc_v526_hold = true
      _hold.old = old
      _hold.active = true
      US.register_storage = function(self, entity, category, group_id)
         if _hold.active and entity and entity:is_valid() and entity:get_uri() == CRATE then
            _hold.held[#_hold.held + 1] = { self = self, entity = entity, category = category, group_id = group_id }
            log:always('V526HOLD registration of %d held (view=%s, can_transfer=%s)', entity:get_id(),
               tostring(self._queued_items[entity:get_id()] ~= nil), tostring(self._can_transfer_items))
            return nil
         end
         return old(self, entity, category, group_id)
      end
   end)
   log:always('PATCH v526_hold_registration %s', ok
      and 'INSTALLED (harness: the carrier crate registers only on drive release; a save in that window carries the destinationless journal)'
      or ('SKIPPED err=' .. tostring(err)))
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file fc67f141
