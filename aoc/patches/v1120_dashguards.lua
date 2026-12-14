--[[
   Four game errors from the voluntary diagnostics (2026-11-13, 0.96.8 players), each ended by a narrow guard with its
   own kill switch (default on; MPGate first, stock in a latched multiplayer session):

   V-1120 v1120_fix  build_ladder_adjacent_action.lua:48 "attempt to index local 'location' (a nil value)": the
          builder has no place in the world when the action runs (stock reads get_world_grid_location and uses it
          unchecked). Guard on the pinned stock run (:29-76): no place -> ai:abort, the way the same function aborts
          for a builder that does not stand at the ladder.
   V-1121 v1121_fix  pasture_animal/eat_feed_adjacent_action.lua:19 "attempt to index field '_animal_feed_data' (a
          nil value)": the food has no stonehearth:animal_feed entity data. Guard on the pinned stock run (:11-21;
          ACE replaces only stop): no data -> ai:abort; stock's and ACE's stop already handle the missing data.
   V-1122 v1122_fix  effect_tracks.lua:41 "attempt to index local 'effect' (a nil value)" after an effect file the
          entity's rig does not have (combat_1h_slash on a human and combat_1h_heal on an entling and an ACE pet, from
          a mod's weapon or ability): three error rows per start, the caller's action broken, and the entry stock
          already added to effect_list (effect_tracks.lua:20) left there for good. Guard on the live
          EffectManager:_add_effect (pinned :156-168 or another AOC wrapper on it): a path that does not load
          (checked the quiet way stock's own has_effect does, remembered per path) gets a stand-in with EffectTracks'
          public surface that plays nothing, adds nothing to effect_list and finishes after MISSING_MS, the time
          stock itself gives an effect whose animation is missing (effect_tracks.lua:58-63). One log row per path.
   V-1123 v1123_fix  conversation/conversation_initiate_action.lua:50 "attempt to compare nil with number": an
          entity with a social or animal_social component but no social_satisfaction value (a modded animal). Guard
          outside stock's _on_social_attr_changed (pinned :33-80) or V-971's wrapper on it: without a number for the
          value or the threshold the action stays not ready, as for an entity without a social component.
]]

local MPGate = require 'lib.mp_gate'

local G = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1120'))
local _installed = false
local _c = { ladder_aborts = 0, feed_aborts = 0, missing_effects = 0, missing_paths = 0, social_skips = 0, faults = 0 }
G.counters = _c

G.MISSING_MS = 1000
G.PIN_LADDER = { 'stonehearth/ai/actions/build_ladder_adjacent_action.lua', 29, 76, 'a1decad9:1995' }
G.PIN_FEED = { 'stonehearth/ai/actions/pasture_animal/eat_feed_adjacent_action.lua', 11, 21, '06dad79e:697' }
G.PIN_SOCIAL = { 'stonehearth/ai/actions/conversation/conversation_initiate_action.lua', 33, 80, '27ebd4a7:2323' }
G.PIN_ADD = { 'modules/effects/effect_manager.lua', 156, 168, '1a00a65c:415' }

G._deps = {
   body_hash = function(fn) return require('patches.thought_icon_guard').body_hash(fn) end,
   location = function(e) return radiant.entities.get_world_grid_location(e) end,
   entity_data = function(e, key) return radiant.entities.get_entity_data(e, key) end,
   load_quiet = function(path) return radiant.resources.load_json(path, true, false) end,
   set_timer = function(name, ms, fn) return radiant.gamestate.set_timer(name, ms, fn) end,
   zero = function() return _radiant.csg.Point3(0, 0, 0) end,
}

local function _src(fn)
   local d = debug.getinfo(fn, 'S')
   return tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower(), d
end

local function _pinned(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local src, d = _src(fn)
   local h = G._deps.body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

local function _aoc_owned(fn)
   return type(fn) == 'function' and _src(fn):find('aoc/patches/', 1, true) ~= nil
end

------------------------------------------------------------------------------------------------------------ V-1120
function G.wrap_ladder(orig)
   return function(self, ai, entity, args)
      if not MPGate.latched() then
         local ok, loc = pcall(G._deps.location, entity)
         if ok and loc == nil then
            _c.ladder_aborts = _c.ladder_aborts + 1
            ai:abort('aoc v1120: the builder has no place in the world')
            return
         end
      end
      return orig(self, ai, entity, args)
   end
end

function G.install_ladder(C)
   assert(type(C) == 'table' and rawget(C, '_aoc_v1120') == nil, 'class missing or already patched')
   local orig = rawget(C, 'run')
   local ok, why = _pinned(orig, G.PIN_LADDER)
   assert(ok, 'run is not the pinned stock body: ' .. tostring(why))
   rawset(C, '_aoc_v1120', true)
   C.run = G.wrap_ladder(orig)
end

------------------------------------------------------------------------------------------------------------ V-1121
function G.wrap_feed(orig)
   return function(self, ai, entity, args)
      if not MPGate.latched() then
         local ok, data = pcall(G._deps.entity_data, args and args.food, 'stonehearth:animal_feed')
         if not ok or data == nil then
            _c.feed_aborts = _c.feed_aborts + 1
            ai:abort('aoc v1121: the food has no animal feed data')
            return
         end
      end
      return orig(self, ai, entity, args)
   end
end

function G.install_feed(C)
   assert(type(C) == 'table' and rawget(C, '_aoc_v1121') == nil, 'class missing or already patched')
   local orig = rawget(C, 'run')
   local ok, why = _pinned(orig, G.PIN_FEED)
   assert(ok, 'run is not the pinned stock body: ' .. tostring(why))
   rawset(C, '_aoc_v1121', true)
   C.run = G.wrap_feed(orig)
end

------------------------------------------------------------------------------------------------------------ V-1122
local _path_missing = {}

function G._missing(path)
   local known = _path_missing[path]
   if known ~= nil then return known end
   local ok, json = pcall(G._deps.load_quiet, path)
   -- only a clean "nothing there" counts; a loader that throws keeps stock's own path
   known = ok and json == nil
   _path_missing[path] = known
   if known then
      _c.missing_paths = _c.missing_paths + 1
      pcall(function() log:always('V1122 an effect the rig does not have is skipped for %d ms a start: %s', G.MISSING_MS, tostring(path)) end)
   end
   return known
end

-- EffectTracks' public surface (effect_tracks.lua:193-250) for an effect that does not exist: plays nothing, is not
-- in effect_list, finishes after MISSING_MS
local Stand = {}
Stand.__index = Stand
function Stand:get_name() return self._name end
function Stand:set_cleanup_on_finish(val) self._cleanup_on_finish = val; return self end
function Stand:is_finished() return not self._running end
function Stand:set_trigger_cb(cb) self._trigger_cb = cb; return self end
function Stand:set_finished_cb(cb) self._finished_cb = cb; return self end
function Stand:stop() self:_cleanup(); return self end
function Stand:get_reposition() return G._deps.zero() end
function Stand:_cleanup()
   if self._finish_timer ~= nil then
      self._finish_timer:destroy()
      self._finish_timer = nil
   end
   self._mgr:_remove_effect(self)
end

function G._stand_in(mgr, name, path)
   local s = setmetatable({ _mgr = mgr, _name = name, _effect_path = path, _running = true, _cleanup_on_finish = true,
                            _aoc_missing = true }, Stand)
   mgr._effects[s] = true
   s._finish_timer = G._deps.set_timer(name, G.MISSING_MS, function()
      s._finish_timer = nil
      if s._running then
         s._running = false
         if s._cleanup_on_finish then s:_cleanup() end
         local cb = s._finished_cb
         if cb then cb() end
      end
   end)
   _c.missing_effects = _c.missing_effects + 1
   return s
end

function G.wrap_add(orig)
   return function(self, name, when, trigger_handler, args)
      if not MPGate.latched() then
         local okp, path = pcall(self._get_effect_path, self, name)
         if okp and type(path) == 'string' and G._missing(path) then
            return G._stand_in(self, name, path)
         end
      end
      return orig(self, name, when, trigger_handler, args)
   end
end

-- the live class (radiant.effects keeps it in a local): reached through an instance
function G.install_add(mgr)
   local cls = getmetatable(mgr)
   if type(cls) == 'table' and type(cls._add_effect) ~= 'function' and type(cls.__index) == 'table' then cls = cls.__index end
   assert(type(cls) == 'table' and rawget(cls, '_aoc_v1122') == nil, 'class missing or already patched')
   local orig = cls._add_effect
   local ok, why = _pinned(orig, G.PIN_ADD)
   assert(ok or _aoc_owned(orig), '_add_effect is neither the pinned stock body nor an AOC wrapper: ' .. tostring(why))
   assert(type(cls._get_effect_path) == 'function' and type(cls._remove_effect) == 'function', 'EffectManager shape')
   rawset(cls, '_aoc_v1122', true)
   cls._add_effect = G.wrap_add(orig)
end

------------------------------------------------------------------------------------------------------------ V-1123
-- true when stock's comparison (conversation_initiate_action.lua:44-50) has no two numbers to compare
function G._no_social_value(entity)
   local social = entity:get_component('stonehearth:social') or entity:get_component('stonehearth:animal_social')
   if not social then return false end
   local resources = entity:get_component('stonehearth:expendable_resources')
   if not resources then return true end
   return type(resources:get_value('social_satisfaction')) ~= 'number' or type(social:get_talk_threshold()) ~= 'number'
end

function G.wrap_social(orig)
   return function(self, ai, entity, args)
      if not MPGate.latched() then
         local ok, none = pcall(G._no_social_value, entity)
         if ok and none then
            _c.social_skips = _c.social_skips + 1
            pcall(function() ai:set_debug_progress('dead: entity has no social satisfaction value to compare.') end)
            return
         end
      end
      return orig(self, ai, entity, args)
   end
end

function G.install_social(C)
   assert(type(C) == 'table' and rawget(C, '_aoc_v1123') == nil, 'class missing or already patched')
   local orig = rawget(C, '_on_social_attr_changed')
   local ok, why = _pinned(orig, G.PIN_SOCIAL)
   assert(ok or _aoc_owned(orig), '_on_social_attr_changed is neither the pinned stock body nor an AOC wrapper: ' .. tostring(why))
   rawset(C, '_aoc_v1123', true)
   C._on_social_attr_changed = G.wrap_social(orig)
end

---------------------------------------------------------------------------------------------------------- install
local function _one(key, what, fn)
   if radiant.util.get_config(key, true) == false then
      log:always('PATCH %s SKIPPED (kill switch mods.aoc.%s=false)', key, key)
      return
   end
   local ok, err = pcall(fn)
   log:always('PATCH %s %s', key, ok and ('INSTALLED (' .. what .. ')') or ('SKIPPED err=' .. tostring(err)))
end

function G.state()
   return { ladder_aborts = _c.ladder_aborts, feed_aborts = _c.feed_aborts, missing_effects = _c.missing_effects,
            missing_paths = _c.missing_paths, social_skips = _c.social_skips, faults = _c.faults }
end

function G._reset()
   _installed = false
   _path_missing = {}
   for k in pairs(_c) do _c[k] = 0 end
end

function G.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      for _, key in ipairs({ 'v1120_fix', 'v1121_fix', 'v1122_fix', 'v1123_fix' }) do
         log:always('PATCH %s SKIPPED (patches disabled -- baseline mode)', key)
      end
      return
   end
   _one('v1120_fix', 'a ladder builder without a place in the world aborts instead of raising an error', function()
      G.install_ladder(radiant.mods.require('stonehearth.ai.actions.build_ladder_adjacent_action'))
   end)
   _one('v1121_fix', 'a pasture animal aborts eating food that has no animal feed data instead of raising an error', function()
      G.install_feed(radiant.mods.require('stonehearth.ai.actions.pasture_animal.eat_feed_adjacent_action'))
   end)
   _one('v1123_fix', 'an entity without a social satisfaction value is not asked to start a conversation', function()
      G.install_social(radiant.mods.require('stonehearth.ai.actions.conversation.conversation_initiate_action'))
   end)
   _one('v1122_fix', 'an effect the rig does not have is skipped for a second instead of three errors and a dead list entry; armed at the first effect', function()
      -- the live EffectManager class is reached through the first manager the game makes
      local V638 = require 'patches.v638_rabbitchop'
      assert(type(V638.discover) == 'function', 'no class discovery')
      V638.discover(radiant.effects, function(C)
         local ok, err = pcall(G.install_add, setmetatable({}, C))
         if not ok then
            _c.faults = _c.faults + 1
            log:always('V1122 not armed: %s', tostring(err))
         end
      end)
   end)
   pcall(function() require('lib.perf_counters').register('v1120', _c) end)
end

return G
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e44af53f
