--[[
   V-1584 (server; kill switch mods.aoc.v1584_fix): a mission encounter's failed-search alert does not pile up.

   ACE's CreateMission:_start_mission (ace_create_mission_encounter.lua:56-106) posts a notification bulletin when the
   searcher fails ('abort', on_searcher_failure.notification) and, with retry, tries again later, but never keeps the
   bulletin in self._sv.alert_bulletin, which its stop (:30-37) and _on_bulletin_ok (:108-113) clean up. Each failed
   try (the Ogo raid's retry, ogo_army_raid.json) leaves one more unread alert on the board. The game's
   Bulletin:destroy only stops the bulletin's timers; the board drops a bulletin in remove_bulletin.

   Fix: while ACE's 'abort' branch runs, the board's post_bulletin is watched for this encounter's player and the
   bulletin it makes is kept in _sv.alert_bulletin; a previous alert this encounter kept is taken off the board first
   (the board's remove_bulletin, after its id and player were checked). stop takes the kept alert off the board before
   ACE's own stop. A success leaves the last alert as it is. Pinned bodies; MPGate.latched_for first.
]]

local MPGate = require 'lib.mp_gate'
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1584'))

local V = {}
local _installed = false
local _c = { posted = 0, replaced = 0, stopped = 0, faults = 0 }
V.counters = _c
V.on = false
V.CLASS = 'stonehearth.services.server.game_master.controllers.encounters.create_mission_encounter'
local SRC = 'monkey_patches/ace_create_mission_encounter.lua'
V.PIN_START = { SRC, 56, 106, '3b8df475:2051' }
V.PIN_STOP = { SRC, 30, 37, '8e70e005:239' }
V._deps = {
   body_hash = function(fn) return require('patches.thought_icon_guard').body_hash(fn) end,
   board = function() return stonehearth.bulletin_board end,
}

local function _pinned(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = V._deps.body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end
V._pinned = _pinned

-- take a bulletin this encounter kept off the board, when the board still holds it for that player
local function _drop(self, b)
   local board = V._deps.board()
   local id = b and b.get_id and b:get_id()
   local pid = self._sv.ctx and self._sv.ctx.player_id
   if id == nil or board == nil then return false end
   local map = board._sv and board._sv.bulletin_to_player_map
   if map ~= nil and pid ~= nil and map[id] ~= pid then return false end
   board:remove_bulletin(id)
   return true
end
V._drop = _drop

function V.wrap_start(orig)
   return function(self, op, location, ...)
      if op ~= 'abort' or not V.on or MPGate.latched_for('v1584_fix') then
         return orig(self, op, location, ...)
      end
      local board = V._deps.board()
      local pid = self._sv.ctx and self._sv.ctx.player_id
      local raw = board and rawget(board, 'post_bulletin')   -- nil: the service's class answers
      local method = board and board.post_bulletin
      local made = nil
      local watching = board ~= nil and pid ~= nil and type(method) == 'function'
      if watching then
         rawset(board, 'post_bulletin', function(b, player_id, ...)
            local bulletin = method(b, player_id, ...)
            if player_id == pid and made == nil then made = bulletin end
            return bulletin
         end)
      end
      local ok, a, b2 = pcall(orig, self, op, location, ...)
      if watching then rawset(board, 'post_bulletin', raw) end
      if made ~= nil then
         local okk, err = pcall(function()
            local prev = self._sv.alert_bulletin
            if prev ~= nil and not rawequal(prev, made) and _drop(self, prev) then _c.replaced = _c.replaced + 1 end
            self._sv.alert_bulletin = made
            self.__saved_variables:mark_changed()
            _c.posted = _c.posted + 1
         end)
         if not okk then
            _c.faults = _c.faults + 1
            pcall(function() log:always('V1584 fault %s', tostring(err)) end)
         end
      end
      if not ok then error(a, 0) end
      return a, b2
   end
end

function V.wrap_stop(orig)
   return function(self, ...)
      if V.on and not MPGate.latched_for('v1584_fix') then
         pcall(function()
            local kept = self._sv.alert_bulletin
            if kept ~= nil and _drop(self, kept) then _c.stopped = _c.stopped + 1 end
         end)
      end
      return orig(self, ...)
   end
end

function V._install(C)
   assert(type(C) == 'table' and rawget(C, '_aoc_v1584') == nil, 'CreateMission missing or already patched')
   local st, sp = rawget(C, '_start_mission'), rawget(C, 'stop')
   local ok1, w1 = _pinned(st, V.PIN_START)
   assert(ok1, '_start_mission is not ACE\'s pinned body: ' .. tostring(w1))
   local ok2, w2 = _pinned(sp, V.PIN_STOP)
   assert(ok2, 'stop is not ACE\'s pinned body: ' .. tostring(w2))
   C._aoc_v1584 = true
   C._start_mission = V.wrap_start(st)
   C.stop = V.wrap_stop(sp)
   V.on = true
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1584_fix', true) == false then
      log:always('PATCH v1584_fix SKIPPED (kill switch mods.aoc.v1584_fix=false)')
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.require(V.CLASS)) end)
   log:always('PATCH v1584_fix %s', ok and 'INSTALLED (a mission\'s failed-search alert replaces the one before it instead of piling up)' or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 52f37d3e
