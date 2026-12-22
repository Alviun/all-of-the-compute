--[[
   V-1611 (gate v1611_fix, default on; kill switch mods.aoc.v1611_fix=false; server; MP runs the game's chain).

   The game's WanderWhenBored (stonehearth/ai/actions/wander_when_bored.lua) runs one activity,
   stonehearth:wander_within_leash { radius 5, radius_min 2 }. Its only implementation (wander_within_leash_action.lua)
   runs choose_point_around_leash { ARGS.radius, ARGS.radius_min } and stonehearth:go_toward_location
   { destination = PREV.location }, whose only implementation (run_toward_location_action.lua) runs
   find_direct_path_to_location { ARGS.destination, allow_incomplete_path, reversible_path } and follow_path
   { PREV.path, ARGS.grid_location_changed_cb }. The two middle compounds only pass the walk along, yet every wander
   builds their execution frames: 0.72 % of the server thread's samples in a 40-hearthling town with ~110 pasture
   animals (Codex G-1514, which reopened this from R-1171's half-percent rule).

   With the gate on, WanderWhenBored's factory instantiates the three leaf activities in its own compound:
   choose_point_around_leash { 5, 2 } -> find_direct_path_to_location { PREV.location, true, true } -> follow_path
   { PREV.path }. Same calls, same order, same arguments and random draws; the callback nobody passes is left out, as
   the game's chain evaluates it to nil. Only while each middle verb has exactly the game's implementation: any other
   action seen for either verb (another mod's, or a custom action) turns this off for the session. The three
   factories must have exactly the shapes above, checked at install; anything else keeps the game's chain.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1611'))
local _installed = false
local _c = { flat = 0, stock = 0, foreign = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

-- the game's only implementation of each middle verb, by its action key (the alias its AI pack adds)
V.STOCK_KEYS = {
   ['stonehearth:wander_within_leash'] = 'stonehearth:actions:wander_within_leash',
   ['stonehearth:go_toward_location'] = 'stonehearth:actions:run_toward_location',
}
V.ALIASES = {
   bored = 'stonehearth:actions:wander_when_bored',
   leash = 'stonehearth:actions:wander_within_leash',
   toward = 'stonehearth:actions:run_toward_location',
}
-- name and exact args of each activity (a string: the placeholder's printed form)
V.SHAPES = {
   bored = { does = 'stonehearth:idle:bored', seq = {
      { 'stonehearth:wander_within_leash', { radius = 5, radius_min = 2 } } } },
   leash = { does = 'stonehearth:wander_within_leash', seq = {
      { 'stonehearth:choose_point_around_leash', { radius = 'ARGS.radius', radius_min = 'ARGS.radius_min' } },
      { 'stonehearth:go_toward_location', { destination = 'PREV.location' } } } },
   toward = { does = 'stonehearth:go_toward_location', seq = {
      { 'stonehearth:find_direct_path_to_location', { destination = 'ARGS.destination', allow_incomplete_path = true, reversible_path = true } },
      { 'stonehearth:follow_path', { path = 'PREV.path', grid_location_changed_cb = 'ARGS.grid_location_changed_cb' } } } },
}

V._deps = {
   load_script = function(uri) return radiant.mods.load_script(uri) end,
   ai_component = function() return radiant.mods.require('stonehearth.components.ai.ai_component') end,
}

local _on = false
local _flat = nil          -- the three leaf activities, built once at install
local _foreign = nil       -- the first other action seen for a middle verb

-- a placeholder's path: the Lua ones (placeholders.lua) are tables printing 'PREV.location', the engine's
-- (enable_cpp_placeholders, the default) are userdata printing 'Placeholder (00000283A2737BB0 : PREV.location)'
-- (cells_fix_20261216_200048)
local function _ph(v)
   local t = type(v)
   if t == 'table' and rawget(v, '__placeholder') ~= nil then return tostring(v) end
   if t == 'userdata' then
      local ok, s = pcall(tostring, v)
      if ok and type(s) == 'string' then return s:match('^Placeholder %(.- : (.-)%)$') end
   end
   return nil
end
V._ph = _ph

local function _args_are(args, want)
   if type(args) ~= 'table' then return false end
   for k, v in pairs(args) do
      local w = want[k]
      if w == nil then return false end
      if type(w) == 'string' then
         if _ph(v) ~= w then return false end
      elseif v ~= w then
         return false
      end
   end
   for k in pairs(want) do
      if args[k] == nil then return false end
   end
   return true
end

function V.shape_ok(f, shape)
   if type(f) ~= 'table' or f.does ~= shape.does or f._think_output_placeholders ~= nil then return false end
   local s = f._activity_sequence
   if type(s) ~= 'table' or #s ~= #shape.seq then return false end
   for i, a in ipairs(shape.seq) do
      if type(s[i]) ~= 'table' or s[i].name ~= a[1] or not _args_are(s[i].args, a[2]) then return false end
   end
   return true
end

local function _note_foreign(key, does)
   if _foreign then return end
   _foreign = tostring(key)
   _c.foreign = _c.foreign + 1
   log:always('V1611 OFF for this session: %s also does %s; bored wanders keep the game\'s chain', _foreign, tostring(does))
end

-- an action added to any entity's index: another implementation of a middle verb turns the flat chain off
function V.seen(key, ctor)
   local does = type(ctor) == 'table' and ctor.does
   local stock = does and V.STOCK_KEYS[does]
   if stock and key ~= stock then _note_foreign(key, does) end
end

function V.flat_sequence() return _flat end
function V.foreign() return _foreign end

-- the factory's instantiate_action with the flat chain (the game's own when off, foreign or in MP)
function V._wrap_instantiate(orig)
   return function(self, entity, debug_route, parent_node)
      if not _on or _foreign or MPGate.latched() then
         _c.stock = _c.stock + 1
         return orig(self, entity, debug_route, parent_node)
      end
      _c.flat = _c.flat + 1
      if _c.delivered == 0 and not V._cell_active then
         _c.delivered = 1
         pcall(function() log:always('V1611 DELIVERED #1 a bored wander ran its walk without the two passing compounds') end)
      end
      return stonehearth.ai.create_compound_action_node(entity, debug_route, self._base_action, _flat,
         self._think_output_placeholders, parent_node, self._disable_preemption)
   end
end

local function _install()
   local f = {}
   for k, uri in pairs(V.ALIASES) do
      f[k] = V._deps.load_script(uri)
      assert(V.shape_ok(f[k], V.SHAPES[k]), uri .. ' is not the game\'s shape')
   end
   local bored = f.bored
   assert(rawget(bored, 'instantiate_action') == nil, 'the wander factory already carries its own instantiate_action')
   assert(type(bored.instantiate_action) == 'function', 'the wander factory has no instantiate_action')
   assert(type(stonehearth.ai.create_compound_action_node) == 'function', 'the AI service has no create_compound_action_node')
   local AIC = V._deps.ai_component()
   local add = AIC and AIC._add_action_to_index
   assert(type(add) == 'function', 'the AI component has no _add_action_to_index')
   -- actions added before this install (the component's own record of every key and its verb), where the VM has
   -- debug.getupvalue: the game's server VM does not (cells_fix_20261216_200754), and AOC installs before any entity
   -- adds its actions, so the wrapper below sees them all there
   local gu = type(debug) == 'table' and debug.getupvalue
   if type(gu) == 'function' then
      local i = 1
      while true do
         local name, t = gu(add, i)
         if not name then break end
         if name == 'action_key_to_activity' and type(t) == 'table' then
            for key, does in pairs(t) do
               local stock = V.STOCK_KEYS[does]
               if stock and key ~= stock then _note_foreign(key, does) end
            end
         end
         i = i + 1
      end
   end
   local ai = stonehearth.ai
   _flat = {
      ai:create_activity('stonehearth:choose_point_around_leash', { radius = 5, radius_min = 2 }),
      ai:create_activity('stonehearth:find_direct_path_to_location', { destination = ai.PREV.location, allow_incomplete_path = true, reversible_path = true }),
      ai:create_activity('stonehearth:follow_path', { path = ai.PREV.path }),
   }
   AIC._add_action_to_index = function(self, key, ctor)
      pcall(V.seen, key, ctor)
      return add(self, key, ctor)
   end
   bored.instantiate_action = V._wrap_instantiate(bored.instantiate_action)
   _on = true
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1611_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1611_fix', true) == false then
      log:always('PATCH v1611_fix SKIPPED (kill switch mods.aoc.v1611_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v1611_fix SKIPPED err=%s', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v1611', _c) end)
   log:always('PATCH v1611_fix INSTALLED (a bored wander runs choose_point_around_leash, find_direct_path_to_location and follow_path in one compound while the two middle verbs have only the game\'s actions; MP runs the game\'s chain)%s',
      _foreign and (' -- off already: ' .. _foreign) or '')
end

function V._reset()
   _installed, _on, _flat, _foreign = false, false, nil, nil
   for k in pairs(_c) do _c[k] = 0 end
   V._cell_active = false
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 48e75b95
