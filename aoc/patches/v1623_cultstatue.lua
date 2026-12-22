--[[
   V-1623 (CPU/AI; default on, kill switch mods.aoc.v1623_fix=false; server; MPGate first; Codex G-1533 proposal 3).

   A cultist (the game's cultist trait, data/traits/cultist/cultist_trait.lua) whose need is full looks for its statue
   every 50 to 70 game minutes through the night: _get_statues_nearby (:127-135) asks the terrain for every entity in a
   cube of radius 100 whose uri is the statue's (stonehearth:rabbit:statue) and that it can reach. In a town without
   such a statue the answer is always empty: Rhekholm's profiles name the cube and its filter in 116 of 58 093 active
   samples.

   This module answers that question without the cube while no entity with the statue's uri has existed since the
   load: the uris of the loaded world are read once at radiant:game_loaded (the shared list of V-1622) and every
   entity made after that is added through the shared radiant:entity:post_create listener (lib/post_create), which the
   engine raises inside the creation, so a statue made (also by the geomancer's 0 m evolve) is known before the next
   search. Until that walk has run, once the statue's uri has been seen (even after the statue is gone), for another
   trait class, an unknown shape or an MP latch, the game's own search runs. Diagnosis bit mods.aoc.v1623_verify
   (cells only): a skipped search runs the game's search too and counts a non-empty answer.
]]

local MPGate = require 'lib.mp_gate'
local LoadPhase = require 'lib.load_phase'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1623'))

local TRAIT_FILE = 'stonehearth/data/traits/cultist/cultist_trait.lua'
V.PINS = {
   nearby = { TRAIT_FILE, 127, 135, 'be55ac8f:537' },
   filter = { TRAIT_FILE, 137, 152, '2bd3b2f6:603' },
   consider = { TRAIT_FILE, 81, 125, '4382268c:1666' },
}

local _installed, _on, _ready = false, false, false
local _seen = {}                -- uri -> true for every uri that has existed since the load
local _orig = nil
local _c = { searches = 0, skipped = 0, searched = 0, mp = 0, faults = 0, uris = 0, verified = 0, mismatch = 0, delivered = 0 }
V.counters = _c
V.verify = false
V._cell_active = false

V._deps = {
   all = function() return _radiant.sim.get_all_entities() end,
}

function V._matches(fn, p)
   if type(fn) ~= 'function' then return false end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower()
   local cut = #src - #p[1]
   if src:sub(-#p[1]) ~= p[1] or (cut > 0 and src:sub(cut, cut) ~= '/') then return false end
   if d.linedefined ~= p[2] or d.lastlinedefined ~= p[3] then return false end
   return require('patches.v691_qualityoptout').body_hash(fn) == p[4]
end

local function _note(e)
   if e and e:is_valid() then
      local uri = e:get_uri()
      if type(uri) == 'string' and not _seen[uri] then
         _seen[uri] = true
         _c.uris = _c.uris + 1
      end
   end
end

-- every entity made after the load (the shared post_create listener)
function V.on_post_create(ev)
   if _on then pcall(_note, ev and ev.entity) end
end

-- the loaded world's uris, once
function V.on_game_loaded()
   if not _on then return end
   for _, e in pairs(LoadPhase.load_entities(V._deps.all)) do
      pcall(_note, e)
   end
   _ready = true
end

function V.seen(uri) return _seen[uri] == true end
-- V-1622's load counters as the modules' own lib/load_phase holds them (read by tools/probe_lua/g1533.lua)
function V.load_counters() return LoadPhase.counters end
function V.ready() return _ready end

function V._wrap(orig)
   return function(self, ...)
      if _on and _ready then
         if MPGate.latched() then
            _c.mp = _c.mp + 1
         else
            local data = rawget(self, '_data')
            local statue = type(data) == 'table' and data.statue
            if type(statue) == 'string' then
               _c.searches = _c.searches + 1
               if not _seen[statue] then
                  _c.skipped = _c.skipped + 1
                  if V.verify then
                     local ok, r = pcall(orig, self, ...)
                     _c.verified = _c.verified + 1
                     if not ok or type(r) ~= 'table' or next(r) ~= nil then _c.mismatch = _c.mismatch + 1 end
                  end
                  if _c.delivered == 0 and not V._cell_active then
                     _c.delivered = 1
                     pcall(function() log:always('V1623 DELIVERED #1 a cultist skipped its statue search in a world without the statue') end)
                  end
                  return {}
               end
               _c.searched = _c.searched + 1
            end
         end
      end
      return orig(self, ...)
   end
end

local function _install()
   local CT = radiant.mods.require('stonehearth.data.traits.cultist.cultist_trait')
   assert(type(CT) == 'table', 'CultistTrait missing')
   local orig = rawget(CT, '_get_statues_nearby')
   assert(V._matches(orig, V.PINS.nearby), '_get_statues_nearby drifted or wrapped')
   assert(V._matches(rawget(CT, '_get_statue_filter_fn'), V.PINS.filter), '_get_statue_filter_fn drifted')
   assert(V._matches(rawget(CT, '_consider_praying'), V.PINS.consider), '_consider_praying drifted')
   require('lib.post_create').add('v1623', V.on_post_create)
   radiant.events.listen(radiant, 'radiant:game_loaded', function() pcall(V.on_game_loaded) end)
   rawset(CT, '_get_statues_nearby', V._wrap(orig))
   _orig = orig
   _on = true
   -- installed after the load (a late install): walk now
   if LoadPhase.fired() then V.on_game_loaded() end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1623_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1623_fix', true) == false then
      log:always('PATCH v1623_fix SKIPPED (kill switch mods.aoc.v1623_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      _on = false
      log:always('PATCH v1623_fix SKIPPED err=%s', tostring(err))
      return
   end
   V.verify = radiant.util.get_config('v1623_verify', false) == true
   pcall(function() require('lib.perf_counters').register('v1623', _c) end)
   log:always('PATCH v1623_fix INSTALLED (a cultist skips its statue search while no entity with the statue\'s uri has existed since the load; MP keeps the search)')
end

function V.on() return _on end

function V._reset()
   _installed, _on, _ready, _orig = false, false, false, nil
   _seen = {}
   for k in pairs(_c) do _c[k] = 0 end
   V.verify, V._cell_active = false, false
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ec560b23
