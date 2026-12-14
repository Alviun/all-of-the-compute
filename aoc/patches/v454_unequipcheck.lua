--[[
   V-454 Negative equipment is checked when it can have changed (kill switch v454_fix, default on; server, ACE;
   MPGate first; live switch). Alviun 2026-11-25 (CR-639): «Ja, bygg fixen» -- the check runs when equipment, job or
   season changes and after load; the unequipping itself is unchanged.
   ACE's ConsiderUnequipping:start_thinking (ai/actions/consider_unequipping_action.lua:10-19) checks the worn gear only
   from a season listener and a '2h+20m' calendar interval, and makes no first check. The action restarts its thinking
   far more often than that (Cyber's town, 107 citizens: 34 starts, longest generation 106 game seconds against the
   7 200 of the interval), so the interval never fires and gear whose value turned negative (a sunstroke hat in
   winter, a new job's preferences) is never taken off. This wrapper runs ACE's own _consider_unequipping (:25-50)
   once right after ACE's start_thinking while the hearthling's gear is unchecked: at the first think after load, after
   its equipment or job changed (stonehearth:equipment_changed, stonehearth:job_changed) and after a season change. A
   check that finds nothing negative marks the gear checked; one that finds something sets the think output as ACE's
   own check does, and run (:67-88) unequips, replaces, drops or destroys exactly as before. The listener and the
   interval stay as ACE makes them. Per hearthling one pair of listeners, dropped when the entity is destroyed.
]]
local MPGate = require 'lib.mp_gate'
local LiveSwitch = require 'lib.live_switch'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v454'))
local _installed = false
local _c = { starts = 0, checks = 0, clean = 0, found = 0, skipped = 0, seasons = 0, watched = 0, dropped = 0, mp = 0,
             live_off = 0, delivered = 0 }
V.counters = _c

local CLASS = 'stonehearth_ace.ai.actions.consider_unequipping_action'
local FILE = 'stonehearth_ace/ai/actions/consider_unequipping_action.lua'
V.PINS = {
   start_thinking = { FILE, 10, 19, '9c39f1f2:763' },
   consider = { FILE, 25, 50, '1b146346:1003' },
}

local _gen = 1          -- bumped at every season change
local _checked = {}     -- entity id -> the season generation its gear was last checked clean in
local _watch = {}       -- entity id -> { equipment listener, job listener }
local _globals = nil    -- the season and destroy listeners, made at the first think

V._deps = {
   listen = function(obj, event, fn) return radiant.events.listen(obj, event, fn) end,
   seasons = function() return stonehearth.seasons end,
}

local function _drop(id)
   local w = _watch[id]
   if w then
      _watch[id] = nil
      for _, l in ipairs(w) do pcall(function() l:destroy() end) end
      _c.dropped = _c.dropped + 1
   end
   _checked[id] = nil
end

local function _ensure_globals()
   if _globals then return end
   _globals = {}
   local seasons = V._deps.seasons()
   if seasons then
      _globals[#_globals + 1] = V._deps.listen(seasons, 'stonehearth:seasons:changed', function()
         _gen = _gen + 1
         _c.seasons = _c.seasons + 1
      end)
   end
   _globals[#_globals + 1] = V._deps.listen(radiant, 'radiant:entity:post_destroy', function(e)
      if e and e.entity_id and _watch[e.entity_id] then _drop(e.entity_id) end
   end)
end

local function _watch_entity(entity, id)
   if _watch[id] then return end
   local dirty = function() _checked[id] = nil end
   _watch[id] = { V._deps.listen(entity, 'stonehearth:equipment_changed', dirty),
                  V._deps.listen(entity, 'stonehearth:job_changed', dirty) }
   _c.watched = _c.watched + 1
end

-- after ACE's start_thinking: one check while this hearthling's gear is unchecked
function V._after_start(self, entity)
   _ensure_globals()
   local id = entity:get_id()
   _watch_entity(entity, id)
   if _checked[id] == _gen then
      _c.skipped = _c.skipped + 1
      return
   end
   _c.checks = _c.checks + 1
   self:_consider_unequipping()
   if self._ready then
      _c.found = _c.found + 1
      if _c.delivered == 0 then
         _c.delivered = 1
         pcall(function() log:always('V454 DELIVERED #1 negative equipment found at a think after it could change') end)
      end
   else
      _checked[id] = _gen
      _c.clean = _c.clean + 1
   end
end

function V._wrap(orig)
   return function(self, ai, entity, args, ...)
      local r = orig(self, ai, entity, args, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return r
      end
      if not LiveSwitch.on('v454_fix') then
         _c.live_off = _c.live_off + 1
         return r
      end
      _c.starts = _c.starts + 1
      if entity and entity:is_valid() and self._ai == ai and self._entity == entity then
         V._after_start(self, entity)
      end
      return r
   end
end

-- exposed for the offline test
function V._state() return { gen = _gen, checked = _checked, watch = _watch } end
function V._reset()
   for id in pairs(_watch) do _drop(id) end
   _gen, _checked, _watch, _globals = 1, {}, {}, nil
end

function V._install(C, pins)
   pins = pins or V.PINS
   assert(type(C) == 'table', 'ConsiderUnequipping missing')
   assert(rawget(C, '_aoc_v454_installed') == nil, 'already patched')
   local TIG = require('patches.thought_icon_guard')
   local ok, why = TIG._matches(C.start_thinking, pins.start_thinking)
   assert(ok, 'start_thinking is not the pinned ACE body: ' .. tostring(why))
   ok, why = TIG._matches(C._consider_unequipping, pins.consider)
   assert(ok, '_consider_unequipping is not the pinned ACE body: ' .. tostring(why))
   rawset(C, '_aoc_v454_installed', true)
   C.start_thinking = V._wrap(C.start_thinking)
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v454_fix', true) == false then
      log:always('PATCH v454_fix SKIPPED (kill switch mods.aoc.v454_fix=false)')
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.require(CLASS)) end)
   if ok then
      pcall(function() require('lib.perf_counters').register('v454', _c) end)
      LiveSwitch.register('v454_fix', true)
   end
   log:always('PATCH v454_fix %s', ok and 'INSTALLED (negative equipment is checked at the first think after load and after an equipment, job or season change)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 36c29b62
