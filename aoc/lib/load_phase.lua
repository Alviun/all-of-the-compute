--[[
   Whether radiant:game_loaded has fired in this server session.

   A module that walks every entity when it is switched on, and again at radiant:game_loaded, walks a loaded world
   twice: once at install, where the entities of the save already exist, and once a moment later when the load is
   complete. With this flag the install can leave the walk to the game_loaded handler and still walk at once when
   it is installed after that event. A session without a load (the title screen, a new game) has nothing to walk at
   install; its entities arrive through radiant:entity:post_create.

   Must be required before the event can fire: the modules that use it are required from aoc_server's top level.
]]

local L = {}
local _fired = false

pcall(function()
   radiant.events.listen_once(radiant, 'radiant:game_loaded', function() _fired = true end)
end)

function L.fired()
   return _fired
end

-- V-1622 (kill switch mods.aoc.v1622_fix=false; Codex G-1533): the world walks of radiant:game_loaded (V-1116, V-1140,
-- V-1119, each its own handler) share one entity list. The first walk in the event's frame takes it; the next walks in
-- that frame reuse it; it is dropped when the frame ends (or at the next call in another frame). Entities a handler in
-- between creates reach those modules through their post_create listeners; ones it destroys are invalid, and every
-- walker skips an invalid entity. With the switch off every walk takes its own list, as before.
local _list, _list_at, _sw = nil, nil, nil
L.counters = { taken = 0, shared = 0, fresh = 0, delivered = 0 }
local function _row(fmt, ...)
   local a = { ... }
   pcall(function() require('lib.quiet_log').wrap(radiant.log.create_logger('v1622')):always(fmt, unpack(a)) end)
end
L._deps = {
   all = function() return _radiant.sim.get_all_entities() end,
   frame = function() return radiant.get_realtime() end,
   on = function() return radiant.util.get_config('v1622_fix', true) ~= false end,
   at_frame_end = function(fn) radiant.events.listen_once(radiant, 'radiant:gameloop:end', fn) end,
}
function L.drop() _list, _list_at = nil, nil end
-- all: the caller's own list function (its _deps.all); the shared list is the first caller's
function L.load_entities(all)
   all = all or L._deps.all
   if _sw == nil then
      local ok, on = pcall(L._deps.on)
      _sw = not ok or on == true
      _row('PATCH v1622_fix %s', _sw and 'INSTALLED (the world walks of radiant:game_loaded share one entity list)'
         or 'SKIPPED (kill switch mods.aoc.v1622_fix=false)')
   end
   if not _sw then
      L.counters.fresh = L.counters.fresh + 1
      return all()
   end
   local now = L._deps.frame()
   if _list ~= nil and _list_at == now then
      L.counters.shared = L.counters.shared + 1
      if L.counters.delivered == 0 then
         L.counters.delivered = 1
         _row('V1622 DELIVERED #1 a load walk reused the entity list of the walk before it')
      end
      return _list
   end
   _list, _list_at = all(), now
   L.counters.taken = L.counters.taken + 1
   pcall(L._deps.at_frame_end, L.drop)
   return _list
end

-- tests
function L._set(v)
   _fired = v == true
end
function L._reset_list()
   _list, _list_at, _sw = nil, nil, nil
   for k in pairs(L.counters) do L.counters[k] = 0 end
end

return L
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file d81405b6
