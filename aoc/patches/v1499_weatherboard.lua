--[[
   V-1499 ACE's whiteout and meteor shower warnings leave every player's board when the weather stops (gate v1499_fix,
   default on; kill switch mods.aoc.v1499_fix=false; server, with ACE).

   Both weather scripts post one sticky bulletin per human player and keep the handle in one saved field that every
   post overwrites (data/weather/whiteout/whiteout.lua:21-37 into alert_bulletin, event_meteor_shower.lua:22-36 into
   notification_bulletin). At the end they destroy that last handle directly (whiteout :39-48 when the weather state
   is destroyed one switch later, meteor shower :45-54 at the stop), not through the bulletin board
   (stock bulletin_board_service.lua:101-129). With two players every board keeps its warning; with one player the
   board keeps a destroyed bulletin in its maps.

   Fix: before ACE's body runs at the stop (and at the whiteout's destroy), every bulletin still on a board that this
   controller posted is removed through the board: the saved handle itself, and every bulletin whose callback
   instance is exactly this controller with the script's title, the sticky flag and its alert class. The saved handle
   is then cleared, so ACE's body does not destroy a removed bulletin again. Nothing is posted, so a warning a player
   already dismissed stays gone; another controller's warnings and other bulletins are not touched. No new saved
   field. A fault in the removal leaves ACE's body to run as before.
]]

local MPG = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1499'))
local _installed = false
local _c = { stops = 0, removed = 0, handle_removed = 0, same_by_id = 0, faults = 0, delegated_mp = 0,
             cell_removed = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

local ACE = 'stonehearth_ace/data/weather/'
local BOARD = 'stonehearth/services/server/bulletin_board/bulletin_board_service.lua'
V.KINDS = {
   whiteout = { class = 'stonehearth_ace.data.weather.whiteout.whiteout', field = 'alert_bulletin', alert = true,
                title = 'i18n(stonehearth_ace:data.weather.whiteout.bulletin_name)', wrap = { 'stop', '__user_destroy' } },
   meteor = { class = 'stonehearth_ace.data.weather.event_meteor_shower.event_meteor_shower', field = 'notification_bulletin',
              alert = false, title = 'i18n(stonehearth_ace:data.weather.event.meteor_shower.bulletin_name)', wrap = { 'stop' } },
}
V.PINS = {
   whiteout = {
      stop = { 'WhiteoutWeather', 'stop', { ACE .. 'whiteout/whiteout.lua' }, 14, 19, '1708e891:198' },
      _start_whiteout = { 'WhiteoutWeather', '_start_whiteout', { ACE .. 'whiteout/whiteout.lua' }, 21, 37, '49e47ac0:920' },
      __user_destroy = { 'WhiteoutWeather', 'destroy', { ACE .. 'whiteout/whiteout.lua' }, 39, 48, 'f50d598a:302' },
   },
   meteor = {
      stop = { 'EventMeteorShowerWeather', 'stop', { ACE .. 'event_meteor_shower/event_meteor_shower.lua' }, 45, 54, '51cb842e:313' },
      start = { 'EventMeteorShowerWeather', 'start', { ACE .. 'event_meteor_shower/event_meteor_shower.lua' }, 22, 36, 'f39511fb:1094' },
      __user_destroy = { 'EventMeteorShowerWeather', 'destroy', { ACE .. 'event_meteor_shower/event_meteor_shower.lua' }, 18, 20, 'cb3320f7:95' },
   },
   board = {
      remove_bulletin = { 'BulletinBoardService', 'remove_bulletin', { BOARD }, 101, 129, '2f19fb58:984' },
      get_bulletin = { 'BulletinBoardService', 'get_bulletin', { BOARD }, 131, 139, 'f2654301:413' },
   },
}

local function _sv_id(o)
   local ok, id = pcall(function() return o.__saved_variables:get_id() end)
   if ok then return id end
   return nil
end

-- The same controller: the same object, or (after a load that handed out two objects) the same saved datastore.
local function _same(a, b)
   if a == nil or b == nil then return false end
   if rawequal(a, b) then return true end
   if type(a) ~= 'table' or type(b) ~= 'table' then return false end
   local ia = _sv_id(a)
   if ia ~= nil and ia == _sv_id(b) then
      _c.same_by_id = _c.same_by_id + 1
      return true
   end
   return false
end
V._same = _same

function V._is_own(bulletin, controller, kind)
   local sv = type(bulletin) == 'table' and bulletin._sv or nil
   if type(sv) ~= 'table' or not _same(sv.callback_instance, controller) then return false end
   local data = sv.data
   if type(data) ~= 'table' or data.title ~= kind.title or not sv.sticky then return false end
   return (not not bulletin:is_alert_bulletin()) == kind.alert
end

-- Ids of this controller's bulletins still on a board. Reads the existing id map only: no datastore is created.
function V._owned(board, controller, kind)
   local ids = {}
   local map = board._sv.bulletin_to_player_map
   if type(map) ~= 'table' then return ids end
   local stores = board._sv.datastores
   for id, pid in pairs(map) do
      if type(stores) == 'table' and stores[pid] ~= nil then
         local b = board:get_bulletin(id)
         if b ~= nil and V._is_own(b, controller, kind) then ids[#ids + 1] = id end
      end
   end
   return ids
end

function V._clear(controller, kind, board)
   local sv = controller._sv
   local n = 0
   local handle = sv[kind.field]
   if handle ~= nil then
      -- ACE's own saved handle: on a board it goes through the board; off the boards it is already gone.
      local ok, id = pcall(function() return handle:get_id() end)
      if ok and id ~= nil and rawequal(board:get_bulletin(id), handle) then
         board:remove_bulletin(id)
         n = n + 1
         _c.handle_removed = _c.handle_removed + 1
      end
   end
   for _, id in ipairs(V._owned(board, controller, kind)) do
      board:remove_bulletin(id)
      n = n + 1
   end
   if handle ~= nil then
      sv[kind.field] = nil
      controller.__saved_variables:mark_changed()
   end
   return n
end

function V._make(old, kind, name)
   return function(self, ...)
      if MPG.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(self, ...)
      end
      _c.stops = _c.stops + 1
      local ok, n = pcall(V._clear, self, kind, stonehearth.bulletin_board)
      if not ok then
         _c.faults = _c.faults + 1
         if _c.faults == 1 then log:error('V1499 the %s warnings were left to ACE: %s', name, tostring(n)) end
      elseif n > 0 then
         if V._cell_active then
            _c.cell_removed = _c.cell_removed + n
         else
            _c.removed = _c.removed + n
            if _c.delivered == 0 then
               _c.delivered = 1
               log:always('V1499 DELIVERED #1 %d %s warning(s) left the boards when the weather stopped', n, name)
            end
         end
      end
      return old(self, ...)
   end
end

function V._install(classes, board_class, matches)
   for name, pins in pairs(V.PINS) do
      local C = name == 'board' and board_class or classes[name]
      if type(C) ~= 'table' then error(name .. ' class missing', 0) end
      if rawget(C, '_aoc_v1499') ~= nil then error('already patched', 0) end
      for slot, pin in pairs(pins) do
         local ok, got = matches(rawget(C, slot), pin)
         if not ok then error(pin[1] .. '.' .. pin[2] .. ' is not the pinned body: ' .. tostring(got), 0) end
      end
      if name ~= 'board' and type(C.destroy) ~= 'function' then error(name .. ' has no destroy dispatcher', 0) end
   end
   for name, kind in pairs(V.KINDS) do
      local C = classes[name]
      rawset(C, '_aoc_v1499', true)
      for _, slot in ipairs(kind.wrap) do
         rawset(C, slot, V._make(rawget(C, slot), kind, name))
      end
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1499_fix', true) == false then
      log:always('PATCH v1499_fix SKIPPED (kill switch mods.aoc.v1499_fix=false)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v1499_fix SKIPPED (ACE not present)')
      return
   end
   local ok, err = pcall(function()
      V._install({
         whiteout = radiant.mods.require(V.KINDS.whiteout.class),
         meteor = radiant.mods.require(V.KINDS.meteor.class),
      }, radiant.mods.require('stonehearth.services.server.bulletin_board.bulletin_board_service'),
         require('patches.v098_lazy_matmap').matches)
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1499', _c) end) end
   log:always('PATCH v1499_fix %s', ok and 'INSTALLED (whiteout and meteor shower warnings leave every player\'s board when the weather stops)'
      or ('SKIPPED (' .. tostring(err) .. ')'))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 35ad1653
