--[[
   V-970 ACE's herbalist tending no longer waits for the town item cap (gate v970_fix, default on since its fix/control
   cells c122; kill switch mods.aoc.v970_fix=false; server, MPGate first). Alviun's gameplay decision 2026-11-04
   (CR-278): the herbalist tends planters while the town is at its item cap.

   ACE's tend_herbalist_planter compound (tend_herbalist_planter.lua:73-106) runs stonehearth:wait_for_town_inventory_space
   (:83) before it searches for a planter. That wait blocks while Inventory:is_full (wait_for_town_inventory_space_action
   .lua:12-46; inventory.lua:1291-1296, 3 000 items by default). Tending itself (tend_herbalist_planter_adjacent.lua:18-38,
   HerbalistPlanter:tend_to_crop) changes quality, cooldown and XP and creates no item.

   Fix: the compound factory keeps its stock sequence; its instantiate_action builds the node with step 3 replaced by
   aoc:v970:tend_ready (always ready, mixed into stonehearth_ace:ai_pack:planters:tend), so every later step and its
   ai.BACK offset stay as they are. MP, an entity without the step and the kill switch get the stock node. Harvest,
   planting, crafting and the town cap itself are untouched.
]]

local MPGate = require 'lib.mp_gate'

local V970 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v970'))
local _installed = false
local _c = { nodes = 0, nodes_stock = 0, ready = 0, at_cap = 0, mp = 0, err = 0, delivered = 0 }
V970.counters = _c
V970._cell_active = false
V970.FACTORY = 'stonehearth_ace:actions:herbalist:tend_herbalist_planter'
V970.READY = 'aoc:actions:v970:tend_ready'
V970.STEP = 'aoc:v970:tend_ready'
V970.PACK = 'stonehearth_ace:ai_pack:planters:tend'

-- the exact ACE sequence (tend_herbalist_planter.lua:74-106)
local WANT = { 'stonehearth:abort_on_event_triggered', 'stonehearth:abort_on_event_triggered',
               'stonehearth:wait_for_town_inventory_space', 'stonehearth:find_best_reachable_entity_by_type',
               'stonehearth:abort_on_reconsider_rejected', 'stonehearth:reserve_entity',
               'stonehearth:find_path_to_reachable_entity', 'stonehearth:follow_path',
               'stonehearth_ace:tend_herbalist_planter_adjacent' }
local CAP_STEP = 3

-- the step's start_thinking: counts the passes the stock wait would have held (the town at its cap)
function V970.on_ready(entity)
   _c.ready = _c.ready + 1
   local full = false
   local ok = pcall(function()
      local inv = stonehearth.inventory:get_inventory(radiant.entities.get_player_id(entity))
      full = inv ~= nil and inv:is_full()
   end)
   if not ok then _c.err = _c.err + 1 end
   if not full then return end
   _c.at_cap = _c.at_cap + 1
   if V970._cell_active or _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function() log:always('V970 DELIVERED #1 a herbalist went on tending planters while the town was at its item cap') end)
end

local function _has_step(entity)
   local aic = entity and entity:get_component('stonehearth:ai')
   local rc = aic and rawget(aic, '_ref_counts')
   return rc ~= nil and rc:get_ref_count(V970.READY) > 0
end
V970._has_step = _has_step

local function _keys(t)
   local k = {}
   for name in pairs(t or {}) do k[#k + 1] = name end
   table.sort(k)
   return table.concat(k, ',')
end

local function _check(seq)
   assert(#seq == #WANT, 'tend_herbalist_planter sequence has ' .. tostring(#seq) .. ' steps')
   for i, name in ipairs(WANT) do
      assert(seq[i].name == name, 'tend_herbalist_planter step ' .. i .. ' is ' .. tostring(seq[i].name))
   end
   assert(_keys(seq[CAP_STEP].args) == '', 'the inventory wait has arguments')
end

function V970._install()
   local svc = stonehearth.ai
   assert(type(svc) == 'table' and type(svc.create_activity) == 'function' and type(svc.create_compound_action_node) == 'function',
      'AiService surface missing')
   local f = radiant.mods.load_script(V970.FACTORY)
   assert(type(f) == 'table' and type(rawget(f, '_activity_sequence')) == 'table', V970.FACTORY .. ' is not a compound factory')
   local base = rawget(f, '_base_action')
   assert(type(base) == 'table' and base.does == 'stonehearth_ace:tend_herbalist_planter', V970.FACTORY .. ' does ' .. tostring(base and base.does))
   assert(rawget(f, 'instantiate_action') == nil and rawget(f, '_aoc_v970') == nil, V970.FACTORY .. ' already patched')
   local d = debug.getinfo(f.instantiate_action, 'S')
   assert(tostring(d.short_src):find('compound_action_factory', 1, true) and d.linedefined == 68 and d.lastlinedefined == 76,
      'instantiate_action is not the stock body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined))
   local seq = rawget(f, '_activity_sequence')
   _check(seq)
   local pack = radiant.resources.load_json(V970.PACK)
   local have = false
   for _, a in ipairs(type(pack) == 'table' and pack.actions or {}) do if a == V970.READY then have = true end end
   assert(have, V970.READY .. ' not in ' .. V970.PACK .. ' (mixinto missing)')
   local ready = radiant.mods.load_script(V970.READY)
   assert(type(ready) == 'table' and ready.does == V970.STEP, 'step action missing')
   local seq2 = {}
   for i = 1, #seq do seq2[i] = seq[i] end
   seq2[CAP_STEP] = svc:create_activity(V970.STEP, {})
   rawset(ready, '_aoc_v970', V970)
   local orig = f.instantiate_action
   rawset(f, '_aoc_v970', true)
   rawset(f, 'instantiate_action', function(self, entity, debug_route, parent_node)
      local latched = MPGate.latched()
      if latched or not _has_step(entity) then
         if latched then _c.mp = _c.mp + 1 end
         _c.nodes_stock = _c.nodes_stock + 1
         return orig(self, entity, debug_route, parent_node)
      end
      _c.nodes = _c.nodes + 1
      return stonehearth.ai.create_compound_action_node(entity, debug_route, rawget(self, '_base_action'), seq2,
         rawget(self, '_think_output_placeholders'), parent_node, rawget(self, '_disable_preemption'))
   end)
end

function V970.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v970_fix', true) == false then
      log:always('PATCH v970_fix SKIPPED (kill switch mods.aoc.v970_fix=false)')
      return
   end
   local ok, err = pcall(function()
      assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
      V970._install()
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v970', _c) end) end
   log:always('PATCH v970_fix %s', ok and 'INSTALLED (the herbalist tends planters while the town is at its item cap)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V970
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9337134b
