--[[
   V-1507 Undergrowth raids and V-1508 the pause between random raids: two player choices (Alviun 2026-11-30, Codex
   G-1399), both off by default, so ACE's raids stay as they are. Server, with ACE; each town keeps its own state in
   its own ambient threats arc. Not a general nerf: monster, net and combat values are not touched.

   ACE 0.9.6.22 puts nine Undergrowth raids (encounters undergrowth_raid_1..9) in the ambient threats arc's raid
   tables. The raid generator picks a table, the table picks one raid among its out edges (stock
   Arc:_convert_trigger_one_to_out_edges: weighted, filtered by can_start) and Arc:_trigger_edge starts the encounter
   whose in edge it names. A raid runs its mission, waits 24 game hours (wait_to_destroy_raiding_party) and its tree
   is then destroyed. So the choice is changed here, after the draw: a ban before it would hand the slot to another
   enemy instead of a rest.

   The settings (ACE's modded settings list, host's): undergrowth_raids 'ace' (default), 'lighter' or 'off', and
   raid_pause_longer (default false). Kill switch v1507_fix.

   lighter: of the Undergrowth raids the game has chosen, half become the arc's own skip_raid (the rest the
   tables already hold: no new draw, no other enemy in its place). A raid that goes through comes one numbered step
   smaller (ACE's own groups: 2 -> 1 ... 9 -> 8, 1 stays 1; the largest then has one Broodmother instead of two) and
   starts a pause of three full game days after its end (its 24 h wait), saved in the arc when its mission really
   starts (a placement that fails starts no pause); a choice inside the pause is skipped and does not restart it. When the group that came holds a Broodmother, its sighted notice says so and
   how to deal with her (no warning for a group without one).
   off: every Undergrowth raid the game chooses becomes skip_raid; raids already running are left alone.
   raid_pause_longer: the raid generator's base interval 24h+24h (ACE 0.9.6.22) or 24h+36h (0.9.6.23b) goes back to 28h+40h (as in 0.9.6.21b); the
   game mode's tuning still applies on top. Only the ambient raid generator; story, boss and mining timers are not
   touched. It applies to the next timer the generator books (a running one is left alone), on and off alike.

   With both raid choices off nothing here draws a number or changes a choice. Unknown shapes leave the game as it is.
]]
local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1507'))
local _installed = false
local _c = { chosen = 0, off = 0, half = 0, paused = 0, through = 0, started = 0, lowered = 0, warned = 0, interval = 0, rebooked = 0, faults = 0 }
V.counters = _c

V.SKIP = 'skip_raid'
V.RAID = '^undergrowth_raid_(%d+)$'
V.PAUSE = '96h'          -- the raid's own 24 h wait plus three full game days
V.SKIP_SHARE = 0.5
V.FAST = '24h+24h'
V.FAST_23B = '24h+36h'
V.SLOW = '28h+40h'
V.GENERATOR = 'generate_random_raiding_party'
V.BROODMOTHER = 'stonehearth_ace:monsters:undergrowth:broodmother'
V.SIGHTED = 'i18n(stonehearth_ace:data.gm.campaigns.ambient_threats.undergrowth_raid.mission.sighted_bulletin.title)'
V.WARNING = 'i18n(aoc:raids.undergrowth_broodmother)'

local rng = _radiant.math.get_default_rng()

V._deps = {
   setting = function() return radiant.util.get_global_config('mods.aoc.undergrowth_raids', 'ace') end,
   lighter = function() return V._deps.setting() == 'lighter' end,
   off = function() return V._deps.setting() == 'off' end,
   slower = function() return radiant.util.get_global_config('mods.aoc.raid_pause_longer', false) == true end,
   roll = function() return rng:get_real(0, 1) end,
   now = function() return stonehearth.calendar:get_elapsed_time() end,
   duration = function(s) return stonehearth.calendar:parse_duration(s) end,
}

-- 'off', 'lighter' or nil (ACE's behaviour); off wins when both are set
function V.mode()
   if V._deps.off() then return 'off' end
   if V._deps.lighter() then return 'lighter' end
   return nil
end

local function _has_edge(arc, edge)
   local map = type(arc) == 'table' and type(rawget(arc, '_sv')) == 'table' and arc._sv.in_edges
   return type(map) == 'table' and map[edge] ~= nil
end

-- the edge to start instead of an Undergrowth raid the game chose, or nil for the game's own choice
function V.decide(arc, edge_name)
   if type(edge_name) ~= 'string' then return nil end
   local n = tonumber(edge_name:match(V.RAID))
   if not n then return nil end
   local mode = V.mode()
   if not mode or not _has_edge(arc, V.SKIP) then return nil end
   _c.chosen = _c.chosen + 1
   if mode == 'off' then
      _c.off = _c.off + 1
      return V.SKIP
   end
   local now = V._deps.now()
   local until_t = tonumber(arc._sv.aoc_v1507_until)
   if until_t and now < until_t then
      _c.paused = _c.paused + 1
      return V.SKIP
   end
   if V._deps.roll() < V.SKIP_SHARE then
      _c.half = _c.half + 1
      return V.SKIP
   end
   -- the pause starts only when the raid's mission really starts (V._started), not at this draw (Codex G-1400)
   _c.through = _c.through + 1
   local smaller = 'undergrowth_raid_' .. math.max(1, n - 1)
   if smaller ~= edge_name and _has_edge(arc, smaller) then
      _c.lowered = _c.lowered + 1
      return smaller
   end
   return edge_name
end

function V._wrap_arc(Arc)
   local orig = Arc._trigger_edge
   if type(orig) ~= 'function' then return 'no _trigger_edge' end
   Arc._trigger_edge = function(self, edge_name, parent_node, options)
      local ok, edge = pcall(V.decide, self, edge_name)
      if not ok then
         _c.faults = _c.faults + 1
         edge = nil
      end
      return orig(self, edge or edge_name, parent_node, options)
   end
   return nil
end

-- An Undergrowth raid whose mission really started (its searcher found a place; a failed placement starts nothing):
-- the episode ends 24 h later (wait_to_destroy_raiding_party follows the start at once), and three full game days
-- after that end the next one may come. Lighter only.
function V._started(cm, op)
   if op == 'abort' or V.mode() ~= 'lighter' then return end
   local ctx = type(cm) == 'table' and type(rawget(cm, '_sv')) == 'table' and cm._sv.ctx
   local name = ctx and ctx.encounter_name
   if type(name) ~= 'string' or not name:match(V.RAID) then return end
   local arc = ctx.arc
   if type(arc) ~= 'table' or type(rawget(arc, '_sv')) ~= 'table' then return end
   arc._sv.aoc_v1507_until = V._deps.now() + V._deps.duration(V.PAUSE)
   arc.__saved_variables:mark_changed()
   _c.started = _c.started + 1
end

function V._wrap_mission(CM)
   local orig = CM._start_mission
   if type(orig) ~= 'function' then return 'no _start_mission' end
   CM._start_mission = function(self, op, location, ...)
      local r = orig(self, op, location, ...)
      local ok = pcall(V._started, self, op)
      if not ok then _c.faults = _c.faults + 1 end
      return r
   end
   return nil
end

-- the ambient raid generator's base interval; every other generator keeps its own
function V.delay_info(gen, info)
   if type(info) ~= 'table' or (info.delay ~= V.FAST and info.delay ~= V.FAST_23B) or not V._deps.slower() then return info end
   local ctx = type(gen) == 'table' and type(rawget(gen, '_sv')) == 'table' and gen._sv.ctx
   if not ctx or ctx.encounter_name ~= V.GENERATOR then return info end
   local copy = {}
   for k, v in pairs(info) do copy[k] = v end
   copy.delay = V.SLOW
   _c.interval = _c.interval + 1
   return copy
end

function V._wrap_generator(Gen)
   local orig = Gen._calculate_delay
   if type(orig) ~= 'function' then return 'no _calculate_delay' end
   Gen._calculate_delay = function(self, info)
      local ok, use = pcall(V.delay_info, self, info)
      return orig(self, ok and use or info)
   end
   -- The generator keeps the delay it computed at start and at load (_sv.delay) and books every next timer with it,
   -- so a changed choice waited for the next load (Codex G-1400). Before the raid generator books a timer, its delay
   -- is computed again from the game's own input (the encounter's generator_info, as _update_generator_info reads it
   -- at load); a running timer is left as it is.
   local start = Gen._start_timer
   if type(start) == 'function' then
      Gen._start_timer = function(self, ...)
         pcall(function()
            local ctx = self._sv and self._sv.ctx
            if not ctx or ctx.encounter_name ~= V.GENERATOR then return end
            local enc = ctx._sv and ctx._sv.encounter
            local gi = enc and enc._sv and enc._sv._info and enc._sv._info.generator_info
            if type(gi) == 'table' and gi.delay then
               self:_calculate_delay(gi)
               _c.rebooked = _c.rebooked + 1
            end
         end)
         return start(self, ...)
      end
   end
   return nil
end

-- true when the party the sighted member belongs to holds a Broodmother
function V.has_broodmother(entity)
   local pm = entity and entity.is_valid and entity:is_valid() and entity:get_component('stonehearth:party_member')
   local party = pm and pm:get_party()
   local pc = party and party.is_valid and party:is_valid() and party:get_component('stonehearth:party')
   local members = pc and pc:get_members()
   if type(members) ~= 'table' then return false end
   for _, m in pairs(members) do
      local e = type(m) == 'table' and m.entity or m
      if e and e.is_valid and e:is_valid() and e:get_uri() == V.BROODMOTHER then return true end
   end
   return false
end

function V.bulletin_data(entity, data)
   if type(data) ~= 'table' or data.title ~= V.SIGHTED or V.mode() ~= 'lighter' then return data end
   if not V.has_broodmother(entity) then return data end
   local copy = {}
   for k, v in pairs(data) do copy[k] = v end
   copy.title = V.WARNING
   _c.warned = _c.warned + 1
   return copy
end

function V._wrap_bulletins(gml)
   local orig = rawget(gml, 'create_zoom_bulletin')
   if type(orig) ~= 'function' then return 'no create_zoom_bulletin' end
   rawset(gml, 'create_zoom_bulletin', function(entity, player_id, bulletin_data)
      local ok, use = pcall(V.bulletin_data, entity, bulletin_data)
      return orig(entity, player_id, ok and use or bulletin_data)
   end)
   return nil
end

V._deps.classes = function()
   return radiant.mods.require('stonehearth.services.server.game_master.controllers.arc'),
      radiant.mods.require('stonehearth.services.server.game_master.controllers.encounters.generator_encounter'),
      require('stonehearth.lib.game_master.game_master_lib'),
      radiant.mods.require('stonehearth.services.server.game_master.controllers.encounters.create_mission_encounter')
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1507_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   -- not a tail call: get_config names the mod from this frame
   local ks = radiant.util.get_config('v1507_fix', true)
   if ks == false then
      log:always('PATCH v1507_fix SKIPPED (kill switch mods.aoc.v1507_fix=false)')
      return
   end
   local ok, Arc, Gen, gml, CM = pcall(V._deps.classes)
   if not ok or type(Arc) ~= 'table' or type(Gen) ~= 'table' or type(gml) ~= 'table' or type(CM) ~= 'table' then
      log:always('PATCH v1507_fix SKIPPED (game master classes not found: %s)', tostring(Arc))
      return
   end
   -- every seam is checked before any is wrapped: the three are installed together or not at all
   local why = (type(Arc._trigger_edge) ~= 'function' and 'no Arc._trigger_edge')
      or (type(Gen._calculate_delay) ~= 'function' and 'no GeneratorEncounter._calculate_delay')
      or (type(rawget(gml, 'create_zoom_bulletin')) ~= 'function' and 'no game_master_lib.create_zoom_bulletin')
      or (type(CM._start_mission) ~= 'function' and 'no CreateMission._start_mission')
      or (type(Gen._start_timer) ~= 'function' and 'no GeneratorEncounter._start_timer')
   if why then
      log:always('PATCH v1507_fix SKIPPED (%s)', why)
      return
   end
   V._wrap_arc(Arc)
   V._wrap_generator(Gen)
   V._wrap_mission(CM)
   V._wrap_bulletins(gml)
   pcall(function() require('lib.perf_counters').register('v1507', _c) end)
   log:always('PATCH v1507_fix INSTALLED (settings undergrowth_raids=%s, raid_pause_longer=%s)', tostring(V._deps.setting()),
      tostring(V._deps.slower()))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1099b0b5
