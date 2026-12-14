--[[
   V-1033 (gate v1033_fix, default on; kill switch false; server, ACE only): a pasture's maintain check counts the
   surviving queued slaughters in its cleanup pass instead of a second radiant.size pass.

   ACE's ShepherdPastureComponent:_consider_maintain_animals (ace_shepherd_pasture_component.lua:338-376) first removes
   queued slaughters whose critter is no longer tracked, then counts what is left with radiant.size. The cleanup pass
   inserts nothing, so the keys it keeps are exactly the ones radiant.size would count (false values included). The
   rest is ACE's body: the debug row, the slaughter calls and the cancel loop. Offline on ACE's real body, the full 2 560
   case grid (tools/tests/v1033_pasturecount.test.lua). Pinned body; multiplayer latch first. V-493 only calls this
   method through self.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1033'))

local _installed = false
local _c = { calls = 0 }
V.counters = _c

V.PIN = { 'stonehearth_ace/monkey_patches/ace_shepherd_pasture_component.lua', 338, 376, '89cbb0b5:1601' }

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

-- The game VM has no debug.getupvalue, so ACE's file logger is not read: the replica logs under the same category
-- ('shepherd_pasture'); its rows carry AOC's module name.
V._deps.logger = function() return require('lib.quiet_log').wrap(radiant.log.create_logger('shepherd_pasture')) end

-- ace_shepherd_pasture_component.lua:338-376 with the survivors counted in the cleanup pass
function V.wrap(orig, plog)
   return function(self)
      if MPGate.latched() then
         return orig(self)
      end
      _c.calls = _c.calls + 1
      local num_queued = 0
      for id, _ in pairs(self._sv._queued_slaughters) do
         if not self._sv.tracked_critters[id] then
            self._sv._queued_slaughters[id] = nil
         else
            num_queued = num_queued + 1
         end
      end

      local num_animals = self:get_num_animals()
      local num_to_slaughter = num_animals - (self._sv.maintain_animals + num_queued)

      plog:debug('_consider_maintain_animals: %s queued, %s to slaughter', num_queued, num_to_slaughter)
      if num_to_slaughter > 0 then
         num_to_slaughter = self:_try_slaughter(num_to_slaughter, true, true)
         num_to_slaughter = self:_try_slaughter(num_to_slaughter, true, false)
      elseif num_to_slaughter < 0 then
         for id, _ in pairs(self._sv._queued_slaughters) do
            self._sv._queued_slaughters[id] = nil
            local critter = self._sv.tracked_critters[id]
            if critter and critter.entity and critter.entity:is_valid() then
               local resource_component = critter.entity:get_component('stonehearth:resource_node')
               if resource_component and resource_component:cancel_harvest_request() then
                  num_to_slaughter = num_to_slaughter + 1
                  if num_to_slaughter > -1 then
                     break
                  end
               end
            end
         end
      else
         return
      end
   end
end

function V.install_on(SP)
   assert(type(SP) == 'table' and rawget(SP, '_aoc_v1033') == nil, 'class missing or already patched')
   local orig = SP._consider_maintain_animals
   local ok, why = _pinned(orig, V.PIN)
   assert(ok, '_consider_maintain_animals is not the pinned ACE body: ' .. tostring(why))
   local plog = V._deps.logger()
   assert(plog, 'logger missing')
   rawset(SP, '_aoc_v1033', true)
   SP._consider_maintain_animals = V.wrap(orig, plog)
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
      log:always('PATCH v1033_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1033_fix', true) == false then
      log:always('PATCH v1033_fix SKIPPED (kill switch mods.aoc.v1033_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V.install_on(radiant.mods.require('stonehearth.components.shepherd_pasture.shepherd_pasture_component'))
   end)
   if ok then
      log:always('PATCH v1033_fix INSTALLED (a pasture counts its queued slaughters in the cleanup pass)')
   else
      log:always('PATCH v1033_fix SKIPPED err=%s', tostring(err))
   end
   pcall(function() require('lib.perf_counters').register('v1033', _c) end)
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 543214ba
