--[[
   V-1078 (gate v1078_fix, default on; kill switch false; server, ACE only): a workshop that hands back its ingredients
   no longer reads its world position once for nothing.

   ACE's WorkshopComponent:_redistribute_ingredients (ace_workshop_component.lua:81-118) starts with
   `local location = radiant.entities.get_world_grid_location(self._entity)`, a value nothing reads: every use is in the
   later block that declares its own `location`. The replica is ACE's body without that first statement; the later
   read stays where it is, and a fault in the removed read surfaces at the same entity's get_component call either way.
   Offline on ACE's real body (tools/tests/v1078_workshopdead.test.lua). Pinned body; multiplayer latch first.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1078'))

local _installed = false
local _c = { calls = 0 }
V.counters = _c

V.PIN = { 'stonehearth_ace/monkey_patches/ace_workshop_component.lua', 81, 118, 'aeb5f3f2:1698' }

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
-- ('workshop'); its rows carry AOC's module name.
V._deps.logger = function() return require('lib.quiet_log').wrap(radiant.log.create_logger('workshop')) end

-- ace_workshop_component.lua:81-118 without line 82
function V.wrap(orig, wlog)
   return function(self)
      if MPGate.latched() then
         return orig(self)
      end
      _c.calls = _c.calls + 1
      local ec_children = {}
      local entity_container = self._entity:get_component('entity_container')
      if entity_container then
         for id, child in entity_container:each_child() do
            if child and child:is_valid() then
               ec_children[id] = child
               local render_info = child:get_component('render_info')
               if render_info then
                  render_info:set_visible(true)
               else
                  wlog:warning('child %s in entity container %s has no render_info component', child, entity_container)
               end
            end
         end

         if next(ec_children) then
            local location = radiant.entities.get_world_grid_location(self._entity)
            local player_id = radiant.entities.get_player_id(self._entity)
            local default_storage
            if not location then
               local town = stonehearth.town:get_town(player_id)
               if town then
                  default_storage = town:get_default_storage()
                  location = town:get_landing_location()
               end
            end
            local options = {
               inputs = default_storage,
               spill_fail_items = true,
               require_matching_filter_override = true,
            }
            radiant.entities.output_spawned_items(ec_children, location, 1, 4, options)
         end
      end
   end
end

-- W: the live workshop component class (ACE's methods on it)
function V.install_on(W)
   assert(type(W) == 'table' and rawget(W, '_aoc_v1078') == nil, 'class missing or already patched')
   local orig = W._redistribute_ingredients
   local ok, why = _pinned(orig, V.PIN)
   assert(ok, '_redistribute_ingredients is not the pinned ACE body: ' .. tostring(why))
   local wlog = V._deps.logger()
   assert(wlog, 'logger missing')
   rawset(W, '_aoc_v1078', true)
   W._redistribute_ingredients = V.wrap(orig, wlog)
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
      log:always('PATCH v1078_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1078_fix', true) == false then
      log:always('PATCH v1078_fix SKIPPED (kill switch mods.aoc.v1078_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V.install_on(radiant.mods.require('stonehearth.components.workshop.workshop_component'))
   end)
   if ok then
      log:always('PATCH v1078_fix INSTALLED (a workshop handing back ingredients skips one unused position read)')
   else
      log:always('PATCH v1078_fix SKIPPED err=%s', tostring(err))
   end
   pcall(function() require('lib.perf_counters').register('v1078', _c) end)
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 75906891
