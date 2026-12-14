--[[
   V-1394 With the mod Ethereal Storage loaded, loot that spawns creatures spawns them again (gate v1394_fix, default
   on; kill switch mods.aoc.v1394_fix=false; server, MPGate first; only when Ethereal Storage is loaded).

   ACE 0.9.6.22's loot gives two results: items and spawns (ace_loot_table.lua roll_loot), and ACE's output_items hands
   the spawns to _output_loot_table_spawns on the next game loop (ace_entities.lua:537-541). Ethereal Storage
   (Workshop 2596418451) mixes its own copies of output_items (es_entities.lua:68-105) and of the loot drops'
   _on_kill_event (es_loot_drops_component.lua:16-79) over ACE's. Its output_items never looks at `spawns`, and its
   kill event keeps only the first result of the roll. So with the mod a mining roll's creatures, a transform's
   spawns and a stone golem's split into small golems (stone_golem.json:38) never appear; the items come as usual.

   Fix, two narrow wrappers while the bodies are the mod's (the items, the mod's storage route and the roll itself
   stay the mod's):
     output_items  a non-empty `spawns` in the options is handed to ACE's own _output_loot_table_spawns on the next
                   game loop, exactly as ACE's output_items does it; once per call
     kill event    while the mod's kill event runs, the spawns of its one loot roll (the outermost roll only) are
                   kept and given to its output_items call as `spawns`
   The mod mixes in on the same event AOC installs on, in an order that is not fixed: the wrappers are placed when the
   bodies are the mod's, at install or when the world is ready. V-1181's guard on output_items may sit in between and
   is recognised. MP keeps the mod's own.
]]

local MPGate = require 'lib.mp_gate'
local CT = require 'lib.carry_trace'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1394'))
local _installed = false
local _c = { outputs = 0, dispatched = 0, kills = 0, kill_spawns = 0, mp = 0, faults = 0, delivered = 0, deferred = 0, cell_dispatched = 0 }
V.counters = _c
V._cell_active = false
V.OUTPUT_PIN = { 'es_entities.lua', 68, 105, 'de9a72e3:1778' }
V.KILL_PIN = { 'es_loot_drops_component.lua', 16, 79, 'edd25f44:3336' }
V.SPAWNS_PIN = { 'stonehearth_ace/monkey_patches/ace_entities.lua', 559, 659, '191ad4cb:4786' }
V.LOOT_MODULE = 'stonehearth.lib.loot_table.loot_table'
V.DROPS_MODULE = 'stonehearth.components.loot_drops.loot_drops_component'
V._output_wrapper, V._output_inner, V._kill_wrapper = nil, nil, nil

function V._pinned(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

local _kill = nil   -- the running kill event's scope

local function _dispatch(spawns, origin, owner)
   local fn = radiant.entities._output_loot_table_spawns
   radiant.on_game_loop_once('handling spawns', function()
      fn(spawns, origin, owner)
   end)
   if V._cell_active then
      _c.cell_dispatched = _c.cell_dispatched + 1
   else
      _c.dispatched = _c.dispatched + 1
      if _c.delivered == 0 then
         _c.delivered = 1
         pcall(function() log:always('V1394 DELIVERED #1 loot with spawns was handed to ACE\'s spawning while Ethereal Storage owns the output') end)
      end
   end
end

function V._wrap_output(old)
   return function(uris, origin, min_radius, max_radius, options)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return old(uris, origin, min_radius, max_radius, options)
      end
      _c.outputs = _c.outputs + 1
      if type(options) == 'table' then
         if options.spawns == nil and _kill and _kill.spawns ~= nil then
            options.spawns = _kill.spawns
            _kill.spawns = nil
            _c.kill_spawns = _c.kill_spawns + 1
         end
         local spawns = options.spawns
         -- ACE's output_items (ace_entities.lua:537-541) does this before its items
         if type(spawns) == 'table' and next(spawns) then
            local ok, err = pcall(_dispatch, spawns, origin, options.owner)
            if not ok then _c.faults = _c.faults + 1 end
         end
      end
      return old(uris, origin, min_radius, max_radius, options)
   end
end

local function _pack(...) return { n = select('#', ...), ... } end

function V._wrap_kill(old, LootTable)
   return function(self, e, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return old(self, e, ...)
      end
      _c.kills = _c.kills + 1
      local prev = _kill
      local scope = { depth = 0, taken = false, spawns = nil }
      _kill = scope
      local real = LootTable.roll_loot
      local mine
      mine = function(...)
         scope.depth = scope.depth + 1
         -- CT.call keeps where a failing roll raised its error (lib/carry_trace.lua)
         local r = CT.call(real, ...)
         scope.depth = scope.depth - 1
         if not r[1] then error(r[2], 0) end
         if scope.depth == 0 and not scope.taken then
            scope.taken = true
            scope.spawns = r[3]
         end
         return unpack(r, 2, r.n)
      end
      LootTable.roll_loot = mine
      local r = CT.call(old, self, e, ...)
      if LootTable.roll_loot == mine then LootTable.roll_loot = real end
      _kill = prev
      if not r[1] then error(r[2], 0) end
   end
end

-- whether output_items is the mod's body, directly or under V-1181's guard
function V._mods_output(fn)
   if V._pinned(fn, V.OUTPUT_PIN) then return true end
   local ok, V1181 = pcall(function() local m = require('patches.v1181_etherealsource'); return m end)
   return ok and type(V1181) == 'table' and V1181._wrapper ~= nil and fn == V1181._wrapper
end

-- places what can be placed now; returns a short state
function V._try_wrap(Drops, LootTable)
   local placed = {}
   local cur = radiant.entities.output_items
   if V._output_wrapper and cur == V._output_wrapper then
      placed.output = 'already'
   elseif V._mods_output(cur) then
      assert(V._pinned(radiant.entities._output_loot_table_spawns, V.SPAWNS_PIN), 'ACE\'s _output_loot_table_spawns is not the pinned body')
      V._output_inner = cur
      V._output_wrapper = V._wrap_output(cur)
      radiant.entities.output_items = V._output_wrapper
      placed.output = 'wrapped'
   end
   if type(Drops) == 'table' and type(LootTable) == 'table' then
      local k = rawget(Drops, '_on_kill_event')
      if V._kill_wrapper and k == V._kill_wrapper then
         placed.kill = 'already'
      elseif V._pinned(k, V.KILL_PIN) then
         V._kill_wrapper = V._wrap_kill(k, LootTable)
         Drops._on_kill_event = V._kill_wrapper
         placed.kill = 'wrapped'
      end
   end
   return placed
end

local function _state(p)
   return string.format('output_items %s, kill event %s', tostring(p.output or 'not the mod\'s'), tostring(p.kill or 'not the mod\'s'))
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1394_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1394_fix', true) == false then
      log:always('PATCH v1394_fix SKIPPED (kill switch mods.aoc.v1394_fix=false)')
      return
   end
   if type(rawget(_G, 'ethereal_storage')) ~= 'table' then
      log:always('PATCH v1394_fix SKIPPED (Ethereal Storage not loaded)')
      return
   end
   pcall(function() require('lib.perf_counters').register('v1394', _c) end)
   local Drops, LootTable
   pcall(function()
      Drops = radiant.mods.require(V.DROPS_MODULE)
      LootTable = radiant.mods.require(V.LOOT_MODULE)
   end)
   local ok, p = pcall(V._try_wrap, Drops, LootTable)
   if ok and p.output and p.kill then
      log:always('PATCH v1394_fix INSTALLED (Ethereal Storage\'s loot output hands spawns to ACE\'s spawning: %s)', _state(p))
      return
   end
   -- the mod mixes in after this hook: place the rest when the world is ready
   local function later(reason)
      _c.deferred = _c.deferred + 1
      local ok2, p2 = pcall(V._try_wrap, Drops, LootTable)
      if ok2 and p2.output and p2.kill then
         log:always('PATCH v1394_fix INSTALLED (at %s: %s)', reason, _state(p2))
      else
         log:always('PATCH v1394_fix SKIPPED (at %s: %s)', reason, ok2 and _state(p2) or ('err=' .. tostring(p2)))
      end
   end
   local okl, err = pcall(function()
      radiant.events.listen_once(radiant, 'radiant:game_loaded', function() later('game_loaded') end)
      radiant.events.listen_once(stonehearth.game_creation, 'stonehearth:world_generation_complete', function() later('world_generation_complete') end)
   end)
   log:always('PATCH v1394_fix %s', okl and ('INSTALLED (waits for Ethereal Storage to mix in; ' .. (ok and _state(p) or 'nothing placed yet') .. ')') or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f32967b2
