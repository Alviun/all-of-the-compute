--[[
   V-547: four first-party dispatch quests (Amberstone 30 geomancy, 40 recipe sharing, 50 titan weapon and ACE's
   11 shook_down_quest_c) show an Abandon button although their definitions carry no abandon_out_edge. Stock
   DispatchQuest:_on_abandon (dispatch_quest_encounter.lua:124-131) removes the bulletin and only triggers the next
   encounter when that edge exists, so for these four the quest disappears without any progression.

   Fix (default on, kill switch mods.aoc.v547_fix=false; SP only, MPGate.latched() -> the stock body): for exactly
   these four definitions (matched by their text key) without an abandon_out_edge, the abandon request returns {}
   before any mutation. The bulletin stays and the quest can still be dispatched later; no edge, outcome, citizen or
   timer is touched. Every other dispatch quest, and any definition that does carry an abandon edge, runs the stock
   body. ACE does not override _on_abandon. The client half (ui/perf_probe/v547_dispatch_abandon.js) hides the button
   for the same quests.
]]

local V547 = {}

local MPGate = require 'lib.mp_gate'
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v547'))
local DQ_PATH = 'stonehearth.services.server.game_master.controllers.encounters.dispatch_quest_encounter'
local _installed = false
local _c = { kept = 0, passed = 0 }
V547.counters = _c
V547._in_cell = false

V547.KNOWN_TEXT = {
   ['i18n(stonehearth:data.gm.campaigns.amberstone.arcs.trigger.discovery.encounters.30_geomancy.30_geomancy_quest.text)'] = true,
   ['i18n(stonehearth:data.gm.campaigns.amberstone.arcs.trigger.discovery.encounters.40_recipe_sharing.40_recipe_sharing_quest.text)'] = true,
   ['i18n(stonehearth:data.gm.campaigns.amberstone.arcs.trigger.discovery.encounters.50_titan.50_titan_weapon_quest.text)'] = true,
   ['i18n(stonehearth_ace:data.gm.campaigns.amberstone.arcs.trigger.discovery.encounters.11_shook_down.11_shook_down_quest_c.text)'] = true,
}

-- true for a known definition whose abandon has no edge to follow
function V547.keeps(info)
   return type(info) == 'table' and info.abandon_out_edge == nil and V547.KNOWN_TEXT[info.text] == true
end

function V547.wrap(stock)
   return function(self, session, request)
      if MPGate.latched() then return stock(self, session, request) end
      local info = self._sv and self._sv._info
      if V547.keeps(info) then
         _c.kept = _c.kept + 1
         if not V547._in_cell and not V547._delivered then
            V547._delivered = true
            log:always('V547 DELIVERED #1 abandon of a dispatch quest without an abandon edge kept the quest (%s)', tostring(info.text))
         end
         return {}
      end
      _c.passed = _c.passed + 1
      return stock(self, session, request)
   end
end

-- V-546's published abandon wrapper (it installs before this module), or nil
local function _v546_wrapper()
   local ok, m = pcall(function()
      local mod = require('patches.v546_onceonly')
      return mod
   end)
   return ok and type(m) == 'table' and m.abandon_wrapper or nil
end

local function _install()
   local DQ = radiant.mods.require(DQ_PATH)
   assert(type(DQ) == 'table', 'DispatchQuest missing')
   assert(rawget(DQ, '_aoc_v547') == nil, 'already patched')
   local fn = DQ._on_abandon
   assert(type(fn) == 'function', '_on_abandon missing')
   -- the inner body is either stock (:124-131) or exactly V-546's wrapper, which keeps the stock body for a quest
   -- without an abandon edge -- the case this module answers before it
   local d = debug.getinfo(fn, 'S')
   local stock_shape = d.short_src:find('dispatch_quest_encounter', 1, true) and d.linedefined == 124 and d.lastlinedefined == 131
   local over546 = fn == _v546_wrapper()
   assert(stock_shape or over546,
      'body moved/wrapped: ' .. tostring(d.short_src) .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   V547.inner = over546 and 'v546' or 'stock'
   V547.stock = fn
   DQ._on_abandon = V547.wrap(fn)
   DQ._aoc_v547 = true
   V547._live = DQ._on_abandon
end

function V547.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v547_fix', true) == false then
      log:always('PATCH v547_fix SKIPPED (kill switch mods.aoc.v547_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v547_fix %s%s', ok and ('INSTALLED (abandon of the four dispatch quests without an abandon edge keeps the quest; inner '
      .. tostring(V547.inner) .. ')') or 'SKIPPED', ok and '' or (' err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v547', _c) end)
   end
end

return V547
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 26a4dfb4
