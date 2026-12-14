--[[
   V-201 census (gate mods.aoc.v201_census, default OFF; harness only, read-only).
   Stock WalkInFormation (ai/actions/walk_in_formation_action.lua, compound factory -> _base_action) reads the patrol
   leader's next path point in start_thinking (:25), resolves the follower's member point through the party (:26) and
   goes there (:113-117); on every follower grid step it aborts when the leader's next path point changed and the
   follower is more than 2 blocks from its member point (:52-61), and the next think resolves a new member point and
   starts a new goto. The finding's open question (G1147): how often a restart resolves exactly the same member point
   it just abandoned -- only those restarts are redundant path work.
   Per follower the wrapper keeps the previous think's leader point and member point. It counts thinks, thinks after a
   leader-point change, and among those the ones whose new member point equals the previous one; start/stop count the
   gotos actually begun and ended. Bounded detail rows for the same-point cases; nothing is changed.
]]

local V201 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v201census'))
local _installed = false
local _c = { thinks = 0, no_party = 0, leader_changed = 0, same_member_point = 0, moved_member_point = 0, starts = 0,
             stops = 0, followers = 0, rows = 0, err = 0 }
V201.counters = _c
local MAX_ROWS = 24
local _last = {}   -- follower id -> { leader = 'x,y,z', member = 'x,y,z' }

local function _k(p)
   if not p then return 'nil' end
   return string.format('%d,%d,%d', math.floor(p.x + 0.5), math.floor(p.y + 0.5), math.floor(p.z + 0.5))
end

local function _install()
   local F = radiant.mods.require('stonehearth.ai.actions.walk_in_formation_action')
   local W = type(F) == 'table' and rawget(F, '_base_action') or nil
   assert(type(W) == 'table' and type(W.start_thinking) == 'function' and type(W.start) == 'function' and type(W.stop) == 'function',
          'WalkInFormation base action missing')
   assert(rawget(W, '_aoc_v201') == nil, 'already censused')
   W._aoc_v201 = true
   local o_think, o_start, o_stop = W.start_thinking, W.start, W.stop
   W.start_thinking = function(self, ai, entity, args)
      local r = o_think(self, ai, entity, args)
      local ok = pcall(function()
         _c.thinks = _c.thinks + 1
         if self._leader_waypoint == nil or self._member_waypoint == nil then _c.no_party = _c.no_party + 1; return end
         local id = entity:get_id()
         local cur = { leader = _k(self._leader_waypoint), member = _k(self._member_waypoint) }
         local prev = _last[id]
         if not prev then _c.followers = _c.followers + 1 end
         if prev and prev.leader ~= cur.leader then
            _c.leader_changed = _c.leader_changed + 1
            if prev.member == cur.member then
               _c.same_member_point = _c.same_member_point + 1
               if _c.rows < MAX_ROWS then
                  _c.rows = _c.rows + 1
                  log:always('V201CENSUS same follower=%d leader %s -> %s member %s at=%s', id, prev.leader, cur.leader, cur.member,
                             _k(radiant.entities.get_world_grid_location(entity)))
               end
            else
               _c.moved_member_point = _c.moved_member_point + 1
            end
         end
         _last[id] = cur
      end)
      if not ok then _c.err = _c.err + 1 end
      return r
   end
   W.start = function(self, ai, entity, args)
      _c.starts = _c.starts + 1
      return o_start(self, ai, entity, args)
   end
   W.stop = function(self, ai, entity, args)
      _c.stops = _c.stops + 1
      return o_stop(self, ai, entity, args)
   end
end

local function _summary(tag)
   log:always('V201CENSUS %s followers=%d thinks=%d no_party=%d leader_changed=%d same_member_point=%d moved_member_point=%d starts=%d stops=%d rows=%d err=%d',
              tag, _c.followers, _c.thinks, _c.no_party, _c.leader_changed, _c.same_member_point, _c.moved_member_point, _c.starts,
              _c.stops, _c.rows, _c.err)
end
V201.summary = _summary

function V201.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v201_census', false) ~= true then
      log:always('PATCH v201_census SKIPPED (default off)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v201_census %s', ok and 'INSTALLED (walk-in-formation restart census)' or ('SKIPPED err=' .. tostring(err)))
   if not ok then return end
   local iv = radiant.set_realtime_interval('aoc v201 census summary', 60000, function() pcall(_summary, 'SUMMARY') end)
   radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
      pcall(_summary, 'FINAL')
      if iv then iv:destroy(); iv = nil end
   end)
end

return V201
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 929c1fc6
