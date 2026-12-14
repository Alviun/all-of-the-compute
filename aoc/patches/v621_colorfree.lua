--[[
   V-621 (gate v621_fix, default on; kill switch mods.aoc.v621_fix=false; server; MP-purpose, also under MPGate).
   Stock ClientStateService:add_player (client_state_service.lua:96-109) reserves a player colour
   (_sv._colors[color_name] = player_id) but creates the client state with the colour only, so its color_name stays ''
   (client_state.lua:41-53); remove_player (:111-122) then frees _colors[''] instead of the reservation. Every player who
   joins and is removed keeps a colour; with the eight colours of colors.json used up, the next add_player indexes
   _colors[nil] and stops with a script error.
   Fix (both bodies pinned, originals kept and run first): after add_player the new state learns the name of the colour
   reserved for it (the one entry naming exactly this player); after remove_player every reservation that still names
   the removed player is freed (also for states saved before the fix, whose name is ''). Other players' colours, the
   colour choice and set_color_command are unchanged.
]]

local RF = require 'lib.runtime_fault'

local V621 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v621'))
local _installed = false
local _c = { named = 0, freed = 0, faults = 0 }
V621.counters = _c
V621.PINS = { add_player = { 96, 109 }, remove_player = { 111, 122 } }

local function _pin(fn, name)
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('\\', '/')
   local p = V621.PINS[name]
   assert(src:find('services/server/client_state/client_state_service.lua', 1, true) and d.linedefined == p[1] and d.lastlinedefined == p[2],
      name .. ' is not the stock body: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
end

function V621.name_new(self, player_id)
   local state = self._sv.client_states[player_id]
   if not state or (state.get_color_name and state:get_color_name() ~= '' and state:get_color_name() ~= nil) then return end
   for name, owner in pairs(self._sv._colors) do
      if owner == player_id and name ~= '' then
         state:set_color(state:get_color(), name)
         _c.named = _c.named + 1
         return
      end
   end
end

function V621.free_owned(self, player_id)
   local names = {}
   for name, owner in pairs(self._sv._colors) do
      if owner == player_id then names[#names + 1] = name end
   end
   for i = 1, #names do self._sv._colors[names[i]] = nil end
   if #names > 0 then
      _c.freed = _c.freed + #names
      self.__saved_variables:mark_changed()
   end
   return #names
end

function V621.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v621_fix', true) == false then
      log:always('PATCH v621_fix SKIPPED (kill switch mods.aoc.v621_fix=false)')
      return
   end
   local ok, err = pcall(function()
      local CSS = radiant.mods.require('stonehearth.services.server.client_state.client_state_service')
      assert(type(CSS) == 'table' and rawget(CSS, '_aoc_v621') == nil, 'ClientStateService missing or already patched')
      _pin(CSS.add_player, 'add_player')
      _pin(CSS.remove_player, 'remove_player')
      local old_add, old_remove = CSS.add_player, CSS.remove_player
      CSS._aoc_v621 = true
      CSS.add_player = function(self, player_id, ...)
         local r = { old_add(self, player_id, ...) }
         local okn, e = pcall(V621.name_new, self, player_id)
         if not okn then
            _c.faults = _c.faults + 1
            RF.once('v621.name', e)
         end
         return unpack(r)
      end
      CSS.remove_player = function(self, player_id, ...)
         local r = { old_remove(self, player_id, ...) }
         local okf, e = pcall(V621.free_owned, self, player_id)
         if not okf then
            _c.faults = _c.faults + 1
            RF.once('v621.free', e)
         end
         return unpack(r)
      end
   end)
   if not ok then
      log:always('PATCH v621_fix SKIPPED err=%s', tostring(err))
      return
   end
   log:always('PATCH v621_fix INSTALLED (a removed player frees its colour; a new client state knows its colour name)')
end

return V621
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 139e5cdc
