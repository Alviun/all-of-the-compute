--[[
   V-802 census cell (route aoc:drive_v802 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only, read-only, the world is never saved). ACE gives an entity_forms item an interaction proxy entity
   (stonehearth_ace:manipulation:interaction_proxy) that destroys itself on its owner's pre_destroy; the listener is
   only installed when the owner is valid at activation, so a proxy whose owner is gone after a load would never be
   destroyed. 'census' counts the loaded world's proxies: owner missing or invalid, owner pointing at another proxy,
   and owners holding more than one proxy.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v802_cell'))

local PROXY_URI = 'stonehearth_ace:manipulation:interaction_proxy'

function CELL.drive(cmd, arg)
   local out = { ok_n = 0, cmd = tostring(cmd) }
   local ok, err = pcall(function()
      if cmd ~= 'census' then
         error('unknown cmd ' .. tostring(cmd))
      end
      local proxies, orphan, invalid_owner, mismatch, no_comp = 0, 0, 0, 0, 0
      local per_owner, samples = {}, {}
      for _, e in pairs(_radiant.sim.get_all_entities()) do
         if e and e:is_valid() and e:get_uri() == PROXY_URI then
            proxies = proxies + 1
            local c = e:get_component('stonehearth_ace:interaction_proxy')
            if not c then
               no_comp = no_comp + 1
            else
               local owner = c:get_entity()
               if owner == nil then
                  orphan = orphan + 1
                  if #samples < 5 then samples[#samples + 1] = 'nil_owner:' .. e:get_id() end
               elseif not owner:is_valid() then
                  invalid_owner = invalid_owner + 1
                  if #samples < 5 then samples[#samples + 1] = 'dead_owner:' .. e:get_id() end
               else
                  local oid = owner:get_id()
                  per_owner[oid] = (per_owner[oid] or 0) + 1
                  local ef = owner:get_component('stonehearth:entity_forms')
                  local back = ef and ef.get_interaction_proxy and ef:get_interaction_proxy()
                  if back == nil or not back:is_valid() or back:get_id() ~= e:get_id() then
                     mismatch = mismatch + 1
                     if #samples < 5 then samples[#samples + 1] = 'mismatch:' .. e:get_id() .. '>' .. tostring(owner:get_uri()) end
                  end
               end
            end
         end
      end
      local dup_owners, dup_extra = 0, 0
      for _, n in pairs(per_owner) do
         if n > 1 then
            dup_owners = dup_owners + 1
            dup_extra = dup_extra + n - 1
         end
      end
      out.proxies, out.orphan, out.invalid_owner, out.mismatch, out.no_comp = proxies, orphan, invalid_owner, mismatch, no_comp
      out.dup_owners, out.dup_extra = dup_owners, dup_extra
      out.samples = table.concat(samples, ',')
      out.ok_n = 1
   end)
   if not ok then
      out.err = tostring(err)
      log:always('V802CELL %s FAILED err=%s', tostring(cmd), out.err)
   end
   return out
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9dfa9f85
