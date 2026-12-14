--[[
   V-950 (gate v950_fix, default on; kill switch mods.aoc.v950_fix=false; SP/MP via lib.mp_gate): a campaign added to
   the game master index after a save was made can never finish in that save. The campaign manager maps each campaign
   node to its subtype only when it is created (campaign_category_manager.lua:16-30), never on load (:12-14), so an
   older save has no entry for, e.g., ACE's Firstbloom. When the campaign finishes, GameMaster:set_campaign_completed
   (game_master.lua:158-168) finds no subtype, records no completion, and remove_campaign indexes running_campaigns
   with nil: a script error, and the finished campaign stays listed as running.
   Fix: after the stock activate has loaded the index, each node of index.campaigns that the saved map lacks is added
   under its index subtype. An existing entry is never changed (a different one is counted as a conflict); campaigns,
   running lists and completion data are untouched.
]]

local MPGate = require 'lib.mp_gate'
local RF = require 'lib.runtime_fault'

local V950 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v950'))
local _installed = false
local _c = { managers = 0, added = 0, conflicts = 0, mp = 0, delivered = 0 }
V950.counters = _c

-- Adds the missing node -> subtype entries of the manager's index; returns the number added.
function V950.repair(mgr)
   local map = mgr._sv and mgr._sv.node_name_to_subtype_map
   local idx = mgr._index
   if type(map) ~= 'table' or type(idx) ~= 'table' or type(idx.campaigns) ~= 'table' then return 0 end
   local added = {}
   for subtype, nodes in pairs(idx.campaigns) do
      if type(nodes) == 'table' then
         for node in pairs(nodes) do
            local cur = map[node]
            if cur == nil then
               map[node] = subtype
               added[#added + 1] = node .. '->' .. tostring(subtype)
            elseif cur ~= subtype then
               _c.conflicts = _c.conflicts + 1
            end
         end
      end
   end
   _c.managers = _c.managers + 1
   if #added > 0 then
      mgr.__saved_variables:mark_changed()
      _c.added = _c.added + #added
      if _c.delivered == 0 then
         _c.delivered = 1
         table.sort(added)
         log:always('V950 DELIVERED #1 a loaded game master learned %d campaign(s) added since the save: %s', #added, table.concat(added, ', '))
      end
   end
   return #added
end

local function _install()
   local CCM = radiant.mods.require('stonehearth.services.server.game_master.controllers.util.campaign_category_manager')
   assert(type(CCM) == 'table', 'CampaignCategoryManager missing')
   assert(rawget(CCM, '_aoc_v950') == nil, 'already patched')
   local old = CCM.activate
   assert(type(old) == 'function', 'activate missing')
   local d = debug.getinfo(old, 'S')
   local src = tostring(d.source or d.short_src):gsub('\\', '/')
   assert(src:find('util/campaign_category_manager.lua', 1, true) and d.linedefined == 12 and d.lastlinedefined == 14,
      'activate moved: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   CCM._aoc_v950 = true
   CCM.activate = function(self, ...)
      local r = old(self, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return r
      end
      local ok, err = pcall(V950.repair, self)
      if not ok then
         RF.once('v950.repair', err)
      end
      return r
   end
end

function V950.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v950_fix', true) == false then
      log:always('PATCH v950_fix SKIPPED (kill switch mods.aoc.v950_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v950_fix SKIPPED err=%s', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v950', _c) end)
   log:always('PATCH v950_fix INSTALLED (a loaded game master learns the campaigns added to the index since the save; existing entries kept)')
end

return V950
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 6f8bda02
