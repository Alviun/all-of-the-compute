--[[
   V-1610 Pasture poyos far away rest in turns (player option v1610_fix, default OFF: fewer walks change where the
   animals stand and the shared random draws; needs V-856 (v856_fix); single player: V-856 wakes every animal in MP).

   V-856 rests pasture animals out of view, but at a town overview every animal is in view: in a town with four
   pastures of 26 poyos (Rhekholm, 2026-12-16) 0 of 2 752 judgements rested one, and pasture animals made 60-67 % of
   the server's idle loops (Codex G-1514). With the option on, V-856 asks this module about each animal it sees
   (V856.in_view_rest): a small poyo (stonehearth:poyo, stonehearth:poyo:young) at least FAR blocks from the camera
   rests during half of every PERIOD_S, at a phase of its own so the switches spread out, and is seen breathing (its
   looping idle_breathe, which V-856 plays and stops). It wakes when the camera comes within NEAR blocks, when the
   player selects it (the client's selection, aoc:v1610_selected), when a shepherd asks it to follow, when the
   camera's report is stale, and in multiplayer (all three V-856's). Eating, grazing, sleeping, fighting and dying
   stand above the rest action as before. Nothing is saved.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1610'))
local _installed = { server = false, client = false }
local _c = { asked = 0, rest_turns = 0, selected = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

V.URIS = { ['stonehearth:poyo'] = true, ['stonehearth:poyo:young'] = true }
V.FAR = 60          -- blocks from the camera from which a poyo may rest
V.NEAR = 50         -- a resting poyo wakes closer than this (no flicker at the edge)
V.PERIOD_S = 30     -- each poyo rests half of every period

V._deps = {
   realtime = function() return radiant.get_realtime() end,
   uri = function(e) return e:get_uri() end,
   v856 = function()
      local m = require 'patches.v856_herdrest'   -- not a tail call: env.lua resolves the mod from this frame
      return m
   end,
}

local _selected = nil   -- the entity id the player has selected, or nil

-- V-856's question for an animal in view: true rests it there
function V.rule(c, p, cam)
   _c.asked = _c.asked + 1
   -- an open multiplayer session never gets here: V-856.poll asks it before any judge (G-1570)
   if MPGate.latched() then return false end
   local e = c.e
   if c.v1610_poyo == nil then
      local ok, uri = pcall(V._deps.uri, e)
      c.v1610_poyo = (ok and V.URIS[uri]) == true
      c.v1610_phase = ((e:get_id() or 0) * 7919) % V.PERIOD_S
   end
   if not c.v1610_poyo then return false end
   if _selected ~= nil and e:get_id() == _selected then return false end
   local dx, dy, dz = p.x - cam.x, p.y - cam.y, p.z - cam.z
   local lim = c.resting and V.NEAR or V.FAR
   if dx * dx + dy * dy + dz * dz < lim * lim then return false end
   local t = (V._deps.realtime() + c.v1610_phase) % V.PERIOD_S
   local rest = t < V.PERIOD_S / 2
   if rest then
      _c.rest_turns = _c.rest_turns + 1
      if _c.delivered == 0 and not V._cell_active then
         _c.delivered = 1
         pcall(function() log:always('V1610 DELIVERED #1 a poyo far away rests its turn, breathing') end)
      end
   end
   return rest
end

-- the client's selection (aoc:v1610_selected): the selected poyo stays awake; 0 or nil clears it
function V.select(id)
   _c.selected = _c.selected + 1
   _selected = (type(id) == 'number' and id > 0) and id or nil
   return _selected
end

function V.state()
   return { on = _installed.server and 1 or 0, selected = _selected or 0, asked = _c.asked, rest_turns = _c.rest_turns, delivered = _c.delivered }
end

local function _option_on()
   return radiant.util.get_config('patches_enabled', true) ~= false and radiant.util.get_config('v1610_fix', false) == true
end

local function _install_server()
   local V856 = V._deps.v856()
   assert(type(V856) == 'table' and V856.in_view_rest == nil, 'V-856 is not there or already has an in-view rule')
   V856.in_view_rest = V.rule
end

-- the client half: the player's selection goes to the server while the option is on
local function _install_client()
   radiant.events.listen(radiant, 'stonehearth:selection_changed', function()
      pcall(function()
         local s = stonehearth.selection and stonehearth.selection:get_selected()
         local id = (s and s:is_valid()) and s:get_id() or 0
         _radiant.call('aoc:v1610_selected', id)
      end)
   end)
end

function V.install(ctx)
   if ctx ~= 'server' and ctx ~= 'client' then return end
   if _installed[ctx] then return end
   _installed[ctx] = true
   if not _option_on() then
      if ctx == 'server' then log:always('PATCH v1610_fix SKIPPED (off by default: a player\'s option, mods.aoc.v1610_fix=true turns it on)') end
      _installed[ctx] = false
      return
   end
   local ok, err = pcall(ctx == 'server' and _install_server or _install_client)
   if not ok then
      _installed[ctx] = false
      log:always('PATCH v1610_fix SKIPPED (%s) err=%s', ctx, tostring(err))
      return
   end
   if ctx == 'server' then
      pcall(function() require('lib.perf_counters').register('v1610', _c) end)
      log:always('PATCH v1610_fix INSTALLED (pasture poyos %d blocks or more from the camera rest half of every %d s, breathing; awake within %d blocks, when selected or followed, in multiplayer and without a camera report)',
         V.FAR, V.PERIOD_S, V.NEAR)
   end
end

function V._reset()
   _installed = { server = false, client = false }
   _selected = nil
   for k in pairs(_c) do _c[k] = 0 end
   V._cell_active = false
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9afe8398
