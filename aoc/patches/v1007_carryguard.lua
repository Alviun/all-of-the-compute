--[[
   V-1007 (gate v1007_fix, default on; kill switch false; server, ACE only): a harvest think for a renewable resource
   or a herbalist planter does not set up its search while the hearthling carries something.

   ACE's HarvestRenewableResource:start_thinking (harvest_renewable_resource.lua:45-65) and
   HarvestHerbalistPlanter:start_thinking (harvest_herbalist_planter.lua:38-57) build the filter key, register or look
   up the filter, fetch the inventory's desires and make two closures, and then publish nothing when ai.CURRENT.carrying
   is set. Measured (CR-346, Sumter): 346 of 3 511 thinks carried something. While carrying, the guard runs only the
   steps of the original that can raise (the key text, the inventory and its desires; a planter's nil key goes the
   original way to keep its error) and returns; every other think is the original. filter_from_key stores only the first
   function per key and the stored closures capture exactly what the key names, so a filter registered later answers
   the same. Offline on ACE's real files (tools/tests/v1007_carryguard.test.lua). Guard outside the pinned bodies;
   multiplayer latch first.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1007'))

local _installed = false
local _c = { renew = 0, planter = 0, renew_skipped = 0, planter_skipped = 0 }
V.counters = _c

V.PIN_RENEW = { 'stonehearth_ace/ai/actions/harvest_renewable_resource.lua', 45, 65, '1f951d69:1387' }
V.PIN_PLANTER = { 'stonehearth_ace/ai/actions/herbalist/harvest_herbalist_planter.lua', 38, 57, '7a449ecc:1252' }

V._deps = {
   body_hash = function(fn) return require('patches.thought_icon_guard').body_hash(fn) end,
}

local function _pinned(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = V._deps.body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

-- harvest_renewable_resource.lua:46-47, 49 (key text) and 53 (inventory, desires)
function V.wrap_renew(orig)
   return function(self, ai, entity, args)
      if MPGate.latched() or not (ai and ai.CURRENT and ai.CURRENT.carrying) then
         return orig(self, ai, entity, args)
      end
      _c.renew = _c.renew + 1
      local work_player_id = radiant.entities.get_work_player_id(entity)
      local category = args.category
      local _ = work_player_id .. ':' .. category
      stonehearth.inventory:get_inventory(work_player_id):get_desires()
      _c.renew_skipped = _c.renew_skipped + 1
   end
end

-- harvest_herbalist_planter.lua:39 and 45 (inventory, desires); a nil key keeps the original's error
function V.wrap_planter(orig)
   return function(self, ai, entity, args)
      if MPGate.latched() or not (ai and ai.CURRENT and ai.CURRENT.carrying) then
         return orig(self, ai, entity, args)
      end
      _c.planter = _c.planter + 1
      local player_id = radiant.entities.get_player_id(entity)
      if player_id == nil then
         return orig(self, ai, entity, args)
      end
      stonehearth.inventory:get_inventory(player_id):get_desires()
      _c.planter_skipped = _c.planter_skipped + 1
   end
end

-- R, P: the two classes (the compound factories' _base_action)
function V.install_on(R, P)
   assert(type(R) == 'table' and type(P) == 'table', 'classes missing')
   assert(rawget(R, '_aoc_v1007') == nil and rawget(P, '_aoc_v1007') == nil, 'already patched')
   local ok, why = _pinned(rawget(R, 'start_thinking'), V.PIN_RENEW)
   assert(ok, 'HarvestRenewableResource:start_thinking is not the pinned ACE body: ' .. tostring(why))
   ok, why = _pinned(rawget(P, 'start_thinking'), V.PIN_PLANTER)
   assert(ok, 'HarvestHerbalistPlanter:start_thinking is not the pinned ACE body: ' .. tostring(why))
   rawset(R, '_aoc_v1007', true)
   rawset(P, '_aoc_v1007', true)
   R.start_thinking = V.wrap_renew(rawget(R, 'start_thinking'))
   P.start_thinking = V.wrap_planter(rawget(P, 'start_thinking'))
end

function V.state()
   local s = {}
   for k, v in pairs(_c) do s[k] = v end
   return s
end

function V._reset()
   _installed = false
   for k in pairs(_c) do _c[k] = 0 end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1007_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1007_fix', true) == false then
      log:always('PATCH v1007_fix SKIPPED (kill switch mods.aoc.v1007_fix=false)')
      return
   end
   local ok, err = pcall(function()
      local fr = radiant.mods.require('stonehearth_ace.ai.actions.harvest_renewable_resource')
      local fp = radiant.mods.require('stonehearth_ace.ai.actions.herbalist.harvest_herbalist_planter')
      V.install_on(fr and fr._base_action, fp and fp._base_action)
   end)
   if ok then
      log:always('PATCH v1007_fix INSTALLED (a harvest think while carrying skips its unused search setup)')
   else
      log:always('PATCH v1007_fix SKIPPED err=%s', tostring(err))
   end
   pcall(function() require('lib.perf_counters').register('v1007', _c) end)
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b148eaf7
