--[[
   V-697 census cell (route aoc:drive_v697 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only). Needs the v697 census installed; 'alias' also needs its document mode (v697_doc).

   'probe'  read-only: census state and counters, calls that did not return, and the Commands-on-storage carrier of
            one player's inventory (storage entities by capacity bucket, how many carry a Commands component with
            the undeploy command and how many of those are enabled now).
   'alias'  the mutated-event_data counter-arm of the Verified gate on ONE disposable entity (default the stock
            carpenter workbench, whose Workshop:create writes event_data through the add_command alias), in one
            synchronous call, every step's census delta recorded:
              base     an equal undeploy setter right after creation (same tick as the creation marks)
              clean    the same equal setter again (nothing changed since the last mark)
              carry    another command's nested event_data changed through the live alias, then the equal
                       setter (the mark a tuple-only skip would drop)
              changed  the setter with the opposite value
              locked   set_command_enabled_lock(false), then the setter with true
              unlock   unset_command_enabled_lock (its nested setter)
              missing  the setter on a URI the component does not have (no mark)
              replaced remove_command + add_command of the move command
            The entity is destroyed at the end on every path.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v697_cell'))

local MOVE = 'stonehearth:commands:move_item'
local SHOW = 'stonehearth:commands:show_workshop'
local KEYS = { 'setter', 'setter_missing', 'setter_equal', 'setter_changed', 'setter_locked', 'marks_setter',
               'marks_lock', 'marks_add', 'marks_remove', 'add_ok', 'replaced', 'doc_equal_clean', 'doc_equal_carry',
               'doc_equal_unknown', 'doc_settled_clean', 'doc_settled_carry', 'doc_settled_unknown' }
CELL.KEYS = KEYS

local function V()
   local m = require 'patches.v697_census'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

local function snap(c)
   local s = {}
   for _, k in ipairs(KEYS) do s[k] = c[k] or 0 end
   return s
end

local function delta(a, b)
   local d, parts = {}, {}
   for _, k in ipairs(KEYS) do
      d[k] = (b[k] or 0) - (a[k] or 0)
      if d[k] ~= 0 then parts[#parts + 1] = k .. '=' .. d[k] end
   end
   return d, table.concat(parts, ',')
end

function CELL.probe(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local Vm = V()
      out.nonce = tostring(radiant.util.get_config('v697_nonce', 'none'))
      out.census_live_n = Vm.is_armed() and 1 or 0
      out.doc_n = Vm.doc_mode() and 1 or 0
      out.unreturned = Vm.unreturned()
      for k, v in pairs(Vm.counters) do out['c_' .. k] = v end
      local pid = type(arg) == 'string' and arg or 'player_1'
      local inv = stonehearth.inventory:get_inventory(pid)
      assert(inv, 'no inventory for ' .. pid)
      local stor = inv._sv and inv._sv._storage
      assert(type(stor) == 'table', 'inventory storage map missing')
      local total, with_cmd, with_undeploy, undeploy_enabled = 0, 0, 0, 0
      local b8, b16, b32, b64, bmore, items = 0, 0, 0, 0, 0, 0
      for _, map in pairs(stor) do
         for _, e in pairs(map) do
            if e and e:is_valid() then
               local s = e:get_component('stonehearth:storage')
               if s then
                  total = total + 1
                  local cap = tonumber(s._sv and s._sv.capacity) or 0
                  items = items + (tonumber(s._sv and s._sv.num_items) or 0)
                  if cap <= 8 then b8 = b8 + 1 elseif cap <= 16 then b16 = b16 + 1 elseif cap <= 32 then b32 = b32 + 1
                  elseif cap <= 64 then b64 = b64 + 1 else bmore = bmore + 1 end
                  local cc = e:get_component('stonehearth:commands')
                  if cc then
                     with_cmd = with_cmd + 1
                     local cmd = cc._sv and cc._sv.commands and cc._sv.commands[Vm.UNDEPLOY]
                     if cmd then
                        with_undeploy = with_undeploy + 1
                        if cmd.enabled then undeploy_enabled = undeploy_enabled + 1 end
                     end
                  end
               end
            end
         end
      end
      out.storage_total, out.storage_with_commands, out.storage_with_undeploy, out.undeploy_enabled = total, with_cmd, with_undeploy, undeploy_enabled
      out.cap_le8, out.cap_le16, out.cap_le32, out.cap_le64, out.cap_gt64, out.items_stored = b8, b16, b32, b64, bmore, items
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V697CELL probe ok=%d nonce=%s live=%s doc=%s storage[total=%s cmd=%s undeploy=%s enabled=%s le64=%s gt64=%s] setter[all=%s equal=%s storage_equal=%s] unreturned=%s err=%s',
      out.ok_n, tostring(out.nonce), tostring(out.census_live_n), tostring(out.doc_n), tostring(out.storage_total),
      tostring(out.storage_with_commands), tostring(out.storage_with_undeploy), tostring(out.undeploy_enabled),
      tostring(out.cap_le64), tostring(out.cap_gt64), tostring(out.c_setter), tostring(out.c_setter_equal),
      tostring(out.c_storage_equal), tostring(out.unreturned), out.err)
   return out
end

function CELL.alias(arg)
   local out = { ok_n = 0, err = '' }
   local entity = nil
   local ok, err = pcall(function()
      local Vm = V()
      assert(Vm.is_armed(), 'v697 census not installed')
      assert(Vm.doc_mode(), 'v697 document mode off (v697_doc=true required)')
      local nonce = tostring(radiant.util.get_config('v697_nonce', 'none'))
      local uri = type(arg) == 'string' and arg or 'stonehearth:carpenter:workbench'
      entity = radiant.entities.create_entity(uri, { owner = 'player_1' })
      local C = entity:get_component('stonehearth:commands')
      assert(C, uri .. ' has no commands component')
      local show = C._sv.commands[SHOW]
      out.show_present_n = show and 1 or 0
      out.show_event_data_n = (show and type(show.event_data) == 'table') and 1 or 0
      out.added_undeploy_n = 0
      if not C:has_command(Vm.UNDEPLOY) then
         C:add_command(Vm.UNDEPLOY)
         out.added_undeploy_n = 1
      end
      local cur = C._sv.commands[Vm.UNDEPLOY].enabled and true or false
      local c = Vm.counters
      local function run(name, fn)
         local a = snap(c)
         fn()
         local d, txt = delta(a, snap(c))
         for _, k in ipairs(KEYS) do out[name .. '_' .. k] = d[k] end
         out[name .. '_delta'] = txt
      end
      run('base', function() C:set_command_enabled(Vm.UNDEPLOY, cur) end)
      run('clean', function() C:set_command_enabled(Vm.UNDEPLOY, cur) end)
      -- another command's nested event_data through the live alias; no mark of its own
      local other = show or C._sv.commands[MOVE]
      assert(other, 'no second command to alias')
      out.alias_target = show and SHOW or MOVE
      local d0 = Vm.doc_digest(C)
      if type(other.event_data) ~= 'table' then other.event_data = {} end
      other.event_data.aoc_v697 = nonce
      out.alias_changed_doc_n = (Vm.doc_digest(C) ~= d0) and 1 or 0
      run('carry', function() C:set_command_enabled(Vm.UNDEPLOY, cur) end)
      run('changed', function() C:set_command_enabled(Vm.UNDEPLOY, not cur) end)
      run('locked', function()
         C:set_command_enabled_lock(Vm.UNDEPLOY, false)
         C:set_command_enabled(Vm.UNDEPLOY, true)
      end)
      run('unlock', function() C:unset_command_enabled_lock(Vm.UNDEPLOY) end)
      run('missing', function() C:set_command_enabled('aoc:v697:none', true) end)
      out.move_present_n = C:has_command(MOVE) and 1 or 0
      run('replaced', function()
         if not C:has_command(MOVE) then C:add_command(MOVE) end
         C:remove_command(MOVE)
         C:add_command(MOVE)
      end)
      out.unreturned = Vm.unreturned()
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   if entity then
      local okd, errd = pcall(function() radiant.entities.destroy_entity(entity) end)
      out.destroyed_n = (okd and not entity:is_valid()) and 1 or 0
      if not okd then out.err = out.err .. ' destroy: ' .. tostring(errd) end
   else
      out.destroyed_n = 0
   end
   log:always('V697CELL alias ok=%d base=[%s] clean=[%s] carry=[%s] changed=[%s] locked=[%s] unlock=[%s] missing=[%s] replaced=[%s] destroyed=%s err=%s',
      out.ok_n, tostring(out.base_delta), tostring(out.clean_delta), tostring(out.carry_delta), tostring(out.changed_delta),
      tostring(out.locked_delta), tostring(out.unlock_delta), tostring(out.missing_delta), tostring(out.replaced_delta),
      tostring(out.destroyed_n), out.err)
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v697_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c446e560
