--[[
   V-1181 The mod Ethereal Storage hands out a dead creature's loot when its killer is already gone (gate v1181_fix,
   default on; kill switch mods.aoc.v1181_fix=false; server, MPGate first; only when Ethereal Storage is loaded).

   From the voluntary diagnostics (2026-11-16): "std::logic_error: 'invalid reference in native get_id'" at
   ethereal_storage/monkey_patches/es_entities.lua:77. Ethereal Storage (Workshop 2596418451) mixes its own copy of
   ACE's radiant.entities.output_items into radiant.entities at ACE's required_loaded (ethereal_storage_server.lua:5-20,
   :184). Its loot drop on a kill (es_loot_drops_component.lua:56-62) passes the killer, kill_data.source, as `inputs`,
   and its output_items (es_entities.lua:68-105) turns a non-table `inputs` into {[inputs:get_id()] = inputs} without
   asking whether the entity still exists. A killer that is already gone (an arrow, a trap, a foe that died at the same
   moment) raises there, and the dead creature's loot is never handed out. ACE's own body (ace_entities.lua:513-541)
   asks radiant.entities.is_entity(inputs) and inputs:is_valid() first and otherwise sets inputs to nil.

   Fix: an outermost pass-through on radiant.entities.output_items while it is Ethereal Storage's body: a non-table
   `inputs` that is not a valid entity becomes nil before the body runs, as in ACE's body (which also logs an error;
   this guard does not). Everything else runs the mod's body unchanged. The mod mixes in on the same event AOC installs
   on, in an order that is not fixed: when output_items is not the mod's body yet at install, the guard is placed when
   the world is ready (radiant:game_loaded or stonehearth:world_generation_complete). Nothing is saved.
]]

local MPGate = require 'lib.mp_gate'

local V1181 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1181'))
local _installed = false
local _c = { calls = 0, cleared = 0, mp = 0, delivered = 0, cell_cleared = 0, deferred = 0 }
V1181.counters = _c
V1181._cell_active = false
V1181._wrapper = nil
-- the mod's output_items at Workshop 2596418451 as downloaded 2026-11-16
V1181.PIN = { 'es_entities.lua', 68, 105 }

function V1181._wrap(old)
   return function(uris, origin, min_radius, max_radius, options)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return old(uris, origin, min_radius, max_radius, options)
      end
      _c.calls = _c.calls + 1
      local inputs = type(options) == 'table' and options.inputs or nil
      if inputs ~= nil and type(inputs) ~= 'table' then
         local valid = false
         pcall(function() valid = radiant.entities.is_entity(inputs) and inputs:is_valid() end)
         if not valid then
            options.inputs = nil
            if V1181._cell_active then
               _c.cell_cleared = _c.cell_cleared + 1
            else
               _c.cleared = _c.cleared + 1
               if _c.delivered == 0 then
                  _c.delivered = 1
                  pcall(function()
                     log:always('V1181 DELIVERED #1 Ethereal Storage output_items: a source that is no longer valid was left out, as ACE does (it raised "invalid reference in native get_id" and the loot was lost)')
                  end)
               end
            end
         end
      end
      return old(uris, origin, min_radius, max_radius, options)
   end
end

-- whether output_items is the mod's body at its known lines
function V1181._shape(fn)
   if type(fn) ~= 'function' then return false, type(fn) end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower()
   local p = V1181.PIN
   if src:sub(-#p[1]) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
end

-- places the guard when output_items is the mod's body; 'wrapped', 'already', or nil and why not
function V1181._try_wrap()
   local cur = radiant.entities.output_items
   if V1181._wrapper and cur == V1181._wrapper then return 'already' end
   local ok, where = V1181._shape(cur)
   if not ok then
      -- V-1394's wrapper over the mod's body (the two are placed in either order when the world is ready)
      local okm, V1394 = pcall(function() local m = require('patches.v1394_esspawns'); return m end)
      if okm and type(V1394) == 'table' and V1394._output_wrapper ~= nil and cur == V1394._output_wrapper and V1181._shape(V1394._output_inner) then
         ok = true
      end
   end
   if not ok then return nil, where end
   V1181._wrapper = V1181._wrap(cur)
   radiant.entities.output_items = V1181._wrapper
   return 'wrapped'
end

local function _later(reason)
   _c.deferred = _c.deferred + 1
   local r, why = V1181._try_wrap()
   if r == 'wrapped' then
      log:always('PATCH v1181_fix INSTALLED (at %s: Ethereal Storage\'s output_items leaves out a source that is no longer valid, as ACE does; MP keeps the mod)', reason)
   elseif not r then
      log:always('PATCH v1181_fix SKIPPED (at %s: output_items is not Ethereal Storage\'s known body: %s)', reason, tostring(why))
   end
end

function V1181.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1181_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1181_fix', true) == false then
      log:always('PATCH v1181_fix SKIPPED (kill switch mods.aoc.v1181_fix=false)')
      return
   end
   if type(rawget(_G, 'ethereal_storage')) ~= 'table' then
      log:always('PATCH v1181_fix SKIPPED (Ethereal Storage not loaded)')
      return
   end
   pcall(function() require('lib.perf_counters').register('v1181', _c) end)
   local r = V1181._try_wrap()
   if r then
      log:always('PATCH v1181_fix INSTALLED (Ethereal Storage\'s output_items leaves out a source that is no longer valid, as ACE does; MP keeps the mod)')
      return
   end
   -- the mod mixes in after this hook: place the guard when the world is ready
   local ok, err = pcall(function()
      radiant.events.listen_once(radiant, 'radiant:game_loaded', function() _later('game_loaded') end)
      radiant.events.listen_once(stonehearth.game_creation, 'stonehearth:world_generation_complete', function() _later('world_generation_complete') end)
   end)
   log:always('PATCH v1181_fix %s', ok and 'INSTALLED (waits for Ethereal Storage to mix in; placed when the world is ready)' or ('SKIPPED err=' .. tostring(err)))
end

return V1181
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f528a20c
