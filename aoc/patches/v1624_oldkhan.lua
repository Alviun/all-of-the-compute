--[[
   V-1624 The Orc War goes on in a save whose old_khan arc began before ACE 0.9.6.23b (gate v1624_fix, default on;
   kill switch mods.aoc.v1624_fix=false; server; MPGate first).

   ACE 0.9.6.23b rebuilt the old_khan arc around a looping generator: unlock_green_token_recipe starts
   orc_war_colors_generator, which starts each stage, and every stage end (set_stage_blue/red/purple/warchief_return
   and wait_for_town_wipe) runs clear_active_chain -> clear_quest, whose out edge destroys the tree below that
   generator ({type destroy_tree, root orc_war_colors_generator, destroy_root false}). The arc reloads its node list
   from the current files on load (Arc:post_activate), so a save whose chain began under an older ACE reaches the new
   clear_quest at its next stage end with no such generator above it: the game's game_master_lib.destroy_tree
   (lib/game_master/game_master_lib.lua:93-148) raises "root node orc_war_colors_generator not found" (field error
   0c03950f, 1.0.0.2 only), and since nothing else starts the next stage the campaign stops for good.

   Fix: when that exact call fails with that exact error from clear_quest, the arc has the generator node and does not
   run one, the generator is started from clear_quest as 23b's chain would have started it; the game then moves it up
   to clear_quest's parent when clear_quest is removed (destroy_node), and the stage counters set_stage_* and
   clear_active_chain already wrote let it start the right stage. There is no tree below a generator that never
   existed, so nothing is destroyed. Every other call, a found root, any other error and the debug path that the game
   itself silences run the game's function unchanged. Pinned to the game's body (span and body hash).
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1624'))
local _installed = false
local _c = { calls = 0, passed = 0, started = 0, cell_started = 0, rethrown = 0, mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V.ROOT = 'orc_war_colors_generator'
V.NODE = 'clear_quest'
V.PIN = { 'lib/game_master/game_master_lib.lua', 93, 148, '0004d6f6:2631' }   -- the game's body; ACE does not touch it (0.9.6.23b)

function V._pinned(fn)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   local p = V.PIN
   if src:sub(-#p[1]) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3] and h == p[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

-- true for exactly the game's "root node <ROOT> not found" (the walk found no such ancestor; nothing was destroyed)
function V._is_missing_root(err)
   if type(err) ~= 'string' then return false end
   local msg = err:match('^[^\n]*')
   return msg:find(':%d+: root node ' .. V.ROOT .. ' not found$') ~= nil or msg == 'root node ' .. V.ROOT .. ' not found'
end

-- the arc that runs clear_quest, when it holds the generator node and does not run one
function V._arc_for(ctx)
   local arc = ctx and ctx.arc
   local sv = arc and arc._sv
   if type(sv) ~= 'table' or type(sv.running_encounters) ~= 'table' or sv.encounters == nil then return nil end
   if sv.running_encounters[V.ROOT] ~= nil then return nil end
   local ok, node = pcall(function() return sv.encounters:get_node(V.ROOT) end)
   if not ok or node == nil then return nil end
   local ok2, edge = pcall(function() return node:get_in_edge() end)
   if not ok2 or edge ~= V.ROOT then return nil end
   if type(arc.spawn_encounter) ~= 'function' then return nil end
   return arc
end

function V._wrap(old)
   local CT = require('lib.carry_trace')
   return function(root_name, destroy_root, ctx, pattern_match, ...)
      if root_name ~= V.ROOT or destroy_root ~= false or pattern_match or ctx == nil
            or ctx.encounter_name ~= V.NODE then
         return old(root_name, destroy_root, ctx, pattern_match, ...)
      end
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return old(root_name, destroy_root, ctx, pattern_match, ...)
      end
      _c.calls = _c.calls + 1
      -- V301-EXEMPT: only the game's own "root node not found" is answered here; every other error is raised again
      -- with the place it was raised (lib/carry_trace).
      local r = CT.call(old, root_name, destroy_root, ctx, pattern_match, ...)
      if r[1] then
         _c.passed = _c.passed + 1
         return unpack(r, 2, r.n)
      end
      local arc = V._is_missing_root(r[2]) and V._arc_for(ctx) or nil
      if not arc then
         _c.rethrown = _c.rethrown + 1
         error(r[2], 0)
      end
      arc:spawn_encounter(ctx, V.ROOT)
      if V._cell_active then
         _c.cell_started = _c.cell_started + 1
      else
         _c.started = _c.started + 1
         if _c.delivered == 0 then
            _c.delivered = 1
            pcall(function() log:always('V1624 DELIVERED #1 an Orc War chain from before ACE 0.9.6.23b got its stage generator; the campaign goes on') end)
         end
      end
   end
end

-- exposed for the offline test
function V._install(gml)
   assert(type(gml) == 'table', 'game_master_lib missing')
   assert(rawget(gml, '_aoc_v1624_installed') == nil, 'already patched')
   local ok, why = V._pinned(rawget(gml, 'destroy_tree'))
   assert(ok, 'destroy_tree is not the game\'s pinned body: ' .. tostring(why))
   rawset(gml, '_aoc_v1624_installed', true)
   gml.destroy_tree = V._wrap(gml.destroy_tree)
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1624_fix', true) == false then
      log:always('PATCH v1624_fix SKIPPED (kill switch mods.aoc.v1624_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V._install(radiant.mods.require('stonehearth.lib.game_master.game_master_lib'))
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1624', _c) end) end
   log:always('PATCH v1624_fix %s', ok and 'INSTALLED (an Orc War chain from before ACE 0.9.6.23b gets its stage generator)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a1bac897
