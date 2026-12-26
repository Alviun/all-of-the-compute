--[[
   V-1677 The difficulty of a town that is already running can be changed (kill switch mods.aoc.v1677_fix=false; server;
   the window is ACE's town overview, ui/perf_probe/v1677_difficulty.js).
   Only in a town that nobody else plays or has played in: a guest who comes back has the game continue every step of
   their campaigns, held or not, and a new campaign could start while they are away (Codex CX-31).

   The game asks for the difficulty when the world is made and refuses it afterwards (GameCreationService:set_game_mode),
   although nearly everything reads it each time it is needed: new enemies, the strength a raid is measured against,
   loot, weather and healing. So the choice is written where the game keeps it, and what was read once is read again: the
   town's thought about having no soldiers, each hearthling's basic mood, which campaigns may run, the time between two
   attacks (GeneratorEncounter works it out when it starts and at every load; a running clock keeps its time) and how
   many traders come a day (ACE keeps the first value it read until the next load).

   Campaigns that say no to the new difficulty (raids, monsters, the dragon and the khan on Peaceful) are held with the
   game's own suspend, which it uses for a player who has left: a waiting step keeps the time it had left. Those already
   in the world stay. A step that starts while its campaign is held is held too, and after a load the steps that start
   their clock by themselves are held again. When the difficulty allows the campaign again, only the steps held here go
   on (the game's continue would also start finished ones), and campaigns that never ran are started as after every load.
   Everything is kept in the game's own fields: a save opened without AOC simply has the difficulty that was chosen.
]]

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1677'))
local MPGate = require 'lib.mp_gate'
local _installed = false
local _c = { changed = 0, held = 0, steps = 0, resumed = 0, late = 0, clocks = 0, faults = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V.NO_SOLDIERS = 'stonehearth:thoughts:town:safety:lack_of_safety'

V._deps = {
   creation = function() return stonehearth.game_creation end,
   index = function() return radiant.resources.load_json('stonehearth:game_mode:index').game_modes end,
   mode = function(uri) return radiant.resources.load_json(uri) end,
   masters = function() return stonehearth.game_master:get_all_game_masters() end,
   populations = function() return stonehearth.population:get_all_populations() end,
   town = function(pid) return stonehearth.town:get_town(pid) end,
   host = function() return _radiant.sim.get_host_player_id() end,
   open = function() return MPGate.is_mp_now() end,
   changed = function(o) if o.__saved_variables then o.__saved_variables:mark_changed() end end,
}

local function _try(fn, ...)
   local ok, r = pcall(fn, ...)
   if ok then return r end
   _c.faults = _c.faults + 1
   if _c.faults <= 3 then log:always('V1677 one part was left as it was: %s', tostring(r)) end
   return nil
end

-- ---- the steps of a campaign ---------------------------------------------------------------------------------------
-- something that a suspend would stop: a running clock, a raid, or a script that can be suspended itself
function V.waits(script)
   local sv = rawget(script, '_sv') or {}
   return (rawget(script, '_timer') or sv.timer or sv.search_timer or sv.abort_timer or sv.missions
      or (type(sv.script) == 'table' and type(sv.script.suspend) == 'function')) and true or false
end

function V.hold_step(encounter)
   local script = type(encounter) == 'table' and encounter._sv and encounter._sv.script
   if type(script) ~= 'table' or type(script.suspend) ~= 'function' or type(script.continue) ~= 'function' then return false end
   if not V.waits(script) then return false end
   script:suspend()
   script._sv._aoc_held = true
   V._deps.changed(script)
   _c.steps = _c.steps + 1
   return true
end

function V.resume_step(encounter)
   local script = type(encounter) == 'table' and encounter._sv and encounter._sv.script
   if type(script) ~= 'table' or not (script._sv and script._sv._aoc_held) then return false end
   script._sv._aoc_held = nil
   script:continue()
   V._deps.changed(script)
   _c.resumed = _c.resumed + 1
   return true
end

-- every step under the campaign once; a step hangs under the one that started it (game_master_lib.create_context)
function V.each_step(campaign, fn)
   local seen = {}
   local function walk(node, depth)
      if type(node) ~= 'table' or seen[node] or depth > 200 then return end
      seen[node] = true
      local sv = node._sv
      if not sv then return end
      if sv.script then _try(fn, node) end
      if depth < 200 then
         local kids = {}
         for _, k in ipairs(sv.child_nodes or {}) do table.insert(kids, k) end
         for _, k in pairs(sv.running_encounters or {}) do table.insert(kids, k) end
         for _, k in ipairs(kids) do walk(k, depth + 1) end
      end
   end
   walk(campaign, 0)
end

function V.hold(campaign)
   if not campaign._sv._aoc_held then
      campaign._sv._aoc_held = true
      V._deps.changed(campaign)
      _c.held = _c.held + 1
   end
   V.each_step(campaign, V.hold_step)
end

function V.resume(campaign)
   campaign._sv._aoc_held = nil
   V._deps.changed(campaign)
   V.each_step(campaign, V.resume_step)
end

-- the time between two attacks, worked out again the way a load does it; the clock that runs now is left alone
function V.renew_clock(encounter)
   local script = encounter._sv.script
   if type(script) ~= 'table' or type(script._update_generator_info) ~= 'function' then return end
   script:_update_generator_info()
   _c.clocks = _c.clocks + 1
end

-- the running campaigns and whether each may start as things are
function V.campaigns()
   local out = {}
   for _, gm in pairs(V._deps.masters()) do
      local mgr = gm._sv._campaign_mgr
      for _, campaign in pairs(mgr and mgr._sv.running_campaigns or {}) do
         if campaign._sv then
            table.insert(out, { campaign = campaign, may = _try(function() return campaign:can_start(gm._sv.ctx) and true or false end) })
         end
      end
   end
   return out
end

-- ---- the choice ----------------------------------------------------------------------------------------------------
function V.modes()
   local list = {}
   for _, uri in pairs(V._deps.index()) do
      local m = _try(V._deps.mode, uri)
      if m and m.display_name then
         table.insert(list, { uri = uri, name = m.display_name, description = m.description, ordinal = tonumber(m.ordinal) or 99 })
      end
   end
   table.sort(list, function(a, b) if a.ordinal ~= b.ordinal then return a.ordinal < b.ordinal end return a.uri < b.uri end)
   return list
end

function V.alone()
   if V._deps.open() then return false end
   local players = 0
   for _, pop in pairs(V._deps.populations()) do
      if not pop:is_npc() then players = players + 1 end
   end
   return players <= 1
end

function V.may_change(player_id) return not V.off and player_id == V._deps.host() and V.alone() end

function V.set(uri)
   local known = false
   for _, m in ipairs(V.modes()) do known = known or m.uri == uri end
   local gc = V._deps.creation()
   if not known then return false, 'no such difficulty' end
   if gc._sv.game_mode == uri then return true end
   local before = V.campaigns()
   local json = V._deps.mode(uri)

   gc._sv.game_mode = uri
   gc._game_mode_json = json
   V._deps.changed(gc)
   _c.changed = _c.changed + 1

   for pid, pop in pairs(V._deps.populations()) do
      if not pop:is_npc() then
         _try(function()
            local town = V._deps.town(pid)
            if not town then return end
            town:_check_game_mode()
            if json.combat_safety_thought then town:check_for_combat_job_presence() else town:remove_thought_from_town(V.NO_SOLDIERS) end
         end)
         for _, citizen in pop:get_citizens():each() do
            _try(function()
               local happiness = citizen:is_valid() and citizen:get_component('stonehearth:happiness')
               if happiness then happiness:_on_baseline_changed() end
            end)
         end
      end
   end

   local after = {}
   for _, x in ipairs(V.campaigns()) do after[x.campaign] = x.may end
   for _, x in ipairs(before) do
      if x.campaign._sv._aoc_held then
         if after[x.campaign] then _try(V.resume, x.campaign) end
      elseif x.may and after[x.campaign] == false then
         _try(V.hold, x.campaign)
      end
   end
   -- the ones the old difficulty kept from starting, the way the game does it after a load
   for _, gm in pairs(V._deps.masters()) do
      local mgr = gm._sv._campaign_mgr
      if mgr and mgr:has_running_campaigns() then _try(function() gm:_start_all_campaigns() end) end
   end
   for _, x in ipairs(V.campaigns()) do V.each_step(x.campaign, V.renew_clock) end
   if _c.delivered == 0 and not V._cell_active then
      _c.delivered = 1
      log:always('V1677 DELIVERED #1 the difficulty of a running town was changed (campaigns held %d)', _c.held)
   end
   return true
end

-- ---- install -------------------------------------------------------------------------------------------------------
function V._wrap_arc(Arc)
   assert(type(Arc) == 'table' and type(Arc._start_encounter) == 'function', 'Arc._start_encounter missing')
   assert(rawget(Arc, '_aoc_v1677') == nil, 'already patched')
   rawset(Arc, '_aoc_v1677', true)
   local old = Arc._start_encounter
   Arc._start_encounter = function(self, name, encounter, ...)
      local r = old(self, name, encounter, ...)
      local ctx = self._sv.ctx
      local campaign = ctx and ctx.campaign
      if campaign and campaign._sv and campaign._sv._aoc_held and _try(V.hold_step, encounter) then _c.late = _c.late + 1 end
      return r
   end
end

-- ACE's count of the day's traders holds the multiplier of the difficulty it met first in a file local: afterwards the
-- answer is brought to today's multiplier (the whole number is drawn again only then)
function V._wrap_traders(P)
   local count = type(P) == 'table' and rawget(P, '_calculate_num_merchants')
   assert(type(count) == 'function', 'PlayerMercantile._calculate_num_merchants missing')
   local first
   P._calculate_num_merchants = function(self, ...)
      local n, exact = count(self, ...)
      if type(exact) ~= 'number' then return n, exact end
      local now = V._deps.creation():get_game_mode_json().merchant_chance_multiplier or 1
      first = first or now
      if now == first or first <= 0 then return n, exact end
      exact = math.min(stonehearth.constants.mercantile.MAX_DAILY_MERCHANTS or 12, exact * now / first)
      local whole, rest = math.modf(exact)
      if _radiant.math.get_default_rng():get_real(0, 1) <= rest then whole = whole + 1 end
      return whole, exact
   end
end

function V.after_load()
   for _, x in ipairs(V.campaigns()) do
      if x.campaign._sv._aoc_held then _try(V.hold, x.campaign) end
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   -- the arc is wrapped also with the switch off: a save with held campaigns keeps its difficulty either way
   V.off = radiant.util.get_config('v1677_fix', true) == false
   local ok, err = pcall(function()
      V._wrap_arc(radiant.mods.require('stonehearth.services.server.game_master.controllers.arc'))
      V._loaded = radiant.events.listen_once(radiant, 'radiant:game_loaded', function()
         V._loaded = nil
         _try(V.after_load)
      end)
   end)
   if V.off then
      log:always('PATCH v1677_fix SKIPPED (kill switch mods.aoc.v1677_fix=false)')
      return
   end
   if not ok then V.off = true end
   local traders, why = pcall(function() V._wrap_traders(radiant.mods.require('stonehearth_ace.services.server.mercantile.player_mercantile_controller')) end)
   if ok then pcall(function() require('lib.perf_counters').register('v1677', _c) end) end
   log:always('PATCH v1677_fix %s', ok and 'INSTALLED (the difficulty of a running town can be changed in the town overview; ' .. (traders and 'traders too' or 'traders from the next load: ' .. tostring(why)) .. ')' or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 59a00777
