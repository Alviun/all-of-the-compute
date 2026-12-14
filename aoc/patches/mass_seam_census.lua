--[[
   Mass seam census (gate mods.aoc.mass_census, default OFF; the play-session
   mass-test lane, Alviun 2026-09-03: "a majority of the open IDs must be
   counted or logged in one session").

   A data-driven list of (ID -> live class/module, method) seams named by the
   open dossiers that have NO instrumentation of their own. Each seam is
   wrapped with a call counter and a wall clock (realtime microseconds);
   nothing else changes: arguments, returns and errors pass through
   untouched (errors propagate exactly as stock after the counter is
   updated). The counters are registered with lib.perf_counters (they show
   up as lua:aoc:mass_<id>_calls / _us in PERFCOUNTERS) and printed by
   report() (PLAY REPORT). A seam whose class or method is missing, or
   whose function is not defined in the expected stock/ACE file, is skipped
   loudly and individually; nothing else is affected.

   Evidence class: work counters only (workload/mix), never a performance
   claim (benchmarks/SPEC.md).
]]

local M = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('mass'))
local _installed = { server = false, client = false }
local _c = {}
_c.passthrough_errors = 0   -- stock/ACE errors rethrown unchanged through a seam wrapper
M.counters = _c
M.seams = {}

-- ctx: which VM owns the class. file: basename the live function must be
-- defined in (stock) -- the ACE monkey patch 'ace_<file>' is accepted too.
local SEAMS = {
   { id = 'v114', ctx = 'server', path = 'stonehearth.services.server.hydrology.hydrology_service', method = '_check_for_channel_merge', file = 'hydrology_service.lua' },
   { id = 'v201', ctx = 'server', path = 'stonehearth.ai.actions.patrol_helpers', method = 'get_next_path_point', file = 'patrol_helpers.lua' },
   { id = 'v372', ctx = 'server', path = 'stonehearth.components.attributes.attributes_component', method = 'get_attribute', file = 'attributes_component.lua' },
   { id = 'v381', ctx = 'server', path = 'stonehearth.ai.actions.combat.attack_ranged_action', method = '_shoot', file = 'attack_ranged_action.lua' },
   { id = 'v409', ctx = 'server', path = 'stonehearth_ace.components.fish_trap.fish_trap_component', method = '_update_water_region', file = 'fish_trap_component.lua' },
   { id = 'v443', ctx = 'server', path = 'stonehearth.ai.observers.food_available_observer', method = '_wakeup', file = 'food_available_observer.lua' },
   { id = 'v454', ctx = 'server', path = 'stonehearth_ace.ai.actions.consider_unequipping_action', method = '_consider_unequipping', file = 'consider_unequipping_action.lua' },
   { id = 'v456', ctx = 'server', path = 'stonehearth.components.item_finder.item_search', method = '_call_found_cbs', file = 'item_search.lua' },
   { id = 'v463', ctx = 'server', path = 'stonehearth_ace.services.server.inventory.restock_director', method = '_get_next_restockable_item', file = 'restock_director.lua' },
   { id = 'v464', ctx = 'server', path = 'stonehearth.ai.actions.combat.hit_stun_action', method = '_start_new_effect', file = 'hit_stun_action.lua' },
   { id = 'v477', ctx = 'server', path = 'stonehearth.components.trapping.trapping_grounds_component', method = '_try_spawn', file = 'trapping_grounds_component.lua' },
   { id = 'v477b', ctx = 'server', path = 'stonehearth.components.trapping.trapping_grounds_component', method = '_is_threatening_to_critter', file = 'trapping_grounds_component.lua' },
   { id = 'v094a', ctx = 'server', path = 'stonehearth.data.buffs.scripts.aura_buff', method = '_on_pulse', file = 'aura_buff.lua' },
   { id = 'v094b', ctx = 'server', path = 'stonehearth.data.buffs.scripts.periodic_health_modification', method = '_on_pulse', file = 'periodic_health_modification.lua' },
   { id = 'v094c', ctx = 'server', path = 'stonehearth.data.buffs.scripts.periodic_attribute_modification', method = '_on_pulse', file = 'periodic_attribute_modification.lua' },
   { id = 'v449', ctx = 'server', path = 'stonehearth.components.ghost_form.ghost_form_component', method = '_add_to_town', file = 'ghost_form_component.lua' },
   { id = 'v153', ctx = 'server', path = 'stonehearth.lib.building.mutation_utils', method = 'displace_fixture', file = 'mutation_utils.lua' },
   { id = 'v153c', ctx = 'client', path = 'stonehearth.services.client.building.building_client_service', method = 'displace_fixture', file = 'building_client_service.lua' },
   { id = 'v178', ctx = 'server', path = 'stonehearth_ace.services.server.mercantile.mercantile_service', method = 'get_all_mercantile_data_command', file = 'mercantile_service.lua' },
   { id = 'v178b', ctx = 'server', path = 'stonehearth_ace.services.server.mercantile.mercantile_service', method = '_load_merchant_data', file = 'mercantile_service.lua' },
   { id = 'v284', ctx = 'server', path = 'stonehearth.components.pathfinder.astar_search', method = 'remove_destination', file = 'astar_search.lua' },
   { id = 'v119', ctx = 'server', path = 'stonehearth.services.server.client_state.client_state', method = 'set_gameplay_settings', file = 'client_state.lua' },
   { id = 'v276', ctx = 'server', path = 'stonehearth.ai.observers.find_target_observer', method = '_find_target', file = 'find_target_observer.lua' },
   { id = 'v146', ctx = 'server', path = 'stonehearth.ai.actions.sleeping.sleep_on_ground_adjacent_action', method = 'run', file = 'sleep_on_ground_adjacent_action.lua' },
   { id = 'v358', ctx = 'server', path = 'stonehearth.components.fabricator.fabricator_component', method = '_trace_terrain', file = 'fabricator_component.lua' },
   { id = 'v453', ctx = 'server', path = 'stonehearth.ai.actions.combat.get_primary_target_action', method = 'start_thinking', file = 'get_primary_target_action.lua' },
   { id = 'v420', ctx = 'server', path = 'stonehearth.services.server.ai.compound_action_factory', method = 'instantiate_action', file = 'compound_action_factory.lua' },
   -- player-interaction wave (Alviun 2026-09-03): fired by the player's own actions
   { id = 'v329', ctx = 'server', path = 'stonehearth.services.server.game_speed.game_speed_service', method = 'set_game_speed', file = 'game_speed_service.lua' },
   -- The RPC entry points, not the setters: v268_fix line-locks and wraps
   -- toggle_xray_mode/set_clip_enabled (client_weather.lua) and a counter
   -- on those slots made it skip (R305). The *_command functions are what
   -- the player's button clicks call, so the receipt is the same.
   { id = 'v377', ctx = 'client', path = 'stonehearth.services.client.subterranean_view.subterranean_view_service', method = 'toggle_xray_mode_command', file = 'subterranean_view_service.lua' },
   { id = 'v377b', ctx = 'client', path = 'stonehearth.services.client.subterranean_view.subterranean_view_service', method = 'set_clip_enabled_command', file = 'subterranean_view_service.lua' },
   -- V-283 is NOT listed here: v283_census owns ItemPlacer._location_filter
   -- with a body lock and would skip if this counter wrapped the slot first
   -- (R301). One owner per seam.
   { id = 'v365', ctx = 'server', path = 'stonehearth.services.server.building.building_service', method = 'rotate_command', file = 'building_service.lua' },
   { id = 'v365b', ctx = 'client', path = 'stonehearth.services.client.building.building_client_service', method = 'rotate', file = 'building_client_service.lua' },
   { id = 'v070b', ctx = 'client', path = 'stonehearth.services.client.selection.xz_region_selector', method = '_on_mouse_event', file = 'xz_region_selector.lua' },
   { id = 'v286b', ctx = 'client', path = 'stonehearth_ace.services.client.selection.range_selector', method = '_on_mouse_event', file = 'range_selector.lua' },
   -- V-177 full-template load on selection/placement (the init-time header
   -- parse runs before AOC installs and cannot be counted); V-348 shares the
   -- carrier: load_building_command -> ACE load_template_as_temp.
   { id = 'v177b', ctx = 'client', path = 'stonehearth.services.client.building.building_client_service', method = 'load_building_command', file = 'building_client_service.lua' },
   { id = 'v348', ctx = 'client', path = 'stonehearth_ace.lib.building.template_utils', method = 'load_template_as_temp', file = 'template_utils.lua' },
   { id = 'v177c', ctx = 'client', path = 'stonehearth.services.client.building.template_placement_tool', method = '_place_template', file = 'template_placement_tool.lua' },
   -- census-to-BOM wave (closure campaign 2026-09-03): seams whose entries carry
   -- a pre-registered below-floor clause.
   -- V-425: the point query is a Cube3 wrapper over get_entities_in_cube
   -- (terrain.lua:278-281); the clause is "< 10 000 calls in stress".
   -- `global` resolves a radiant module table instead of radiant.mods.require.
   { id = 'v425', ctx = 'server', global = 'radiant.terrain', method = 'get_entities_at_point', file = 'terrain.lua' },
   { id = 'v425c', ctx = 'client', global = 'radiant.terrain', method = 'get_entities_at_point', file = 'terrain.lua' },
   -- V-290: the presence client polls at 33 ms but only emits these four RPCs
   -- when something changed (presence_client_service.lua:44-65); the server
   -- entry points give the real dirty/RPC rate and wall.
   -- (R326: the *_command entry points live on the ClientStateService,
   -- client_state_service.lua:141/264, not on the ClientState controller.)
   { id = 'v290a', ctx = 'server', path = 'stonehearth.services.server.client_state.client_state_service', method = 'set_cursor_command', file = 'client_state_service.lua' },
   { id = 'v290b', ctx = 'server', path = 'stonehearth.services.server.client_state.client_state_service', method = 'set_camera_state_command', file = 'client_state_service.lua' },
   { id = 'v290c', ctx = 'server', path = 'stonehearth.services.server.client_state.client_state_service', method = 'set_xz_selection_command', file = 'client_state_service.lua' },
   { id = 'v290d', ctx = 'server', path = 'stonehearth.services.server.client_state.client_state_service', method = 'set_placement_ghost_command', file = 'client_state_service.lua' },
   -- V-212: every WildernessSignal component owns a world-entity trace whose
   -- add/remove callbacks fan out per component (wilderness_signal_component.lua:
   -- 101-109, 186-198); the clause is "N <= 2 components at ~6.5 calls/s".
   -- The n-statistic below counts distinct live components seen.
   { id = 'v212a', ctx = 'server', path = 'stonehearth_ace.components.signals.wilderness_signal_component', method = '_on_entity_added', file = 'wilderness_signal_component.lua' },
   { id = 'v212b', ctx = 'server', path = 'stonehearth_ace.components.signals.wilderness_signal_component', method = '_on_entity_removed', file = 'wilderness_signal_component.lua' },
   -- V-468: the client zone renderer destroys and recreates every ghost
   -- storage node on each datastore change (quest_storage_zone_renderer.lua:
   -- 78-118); the clause is "< 0.25 ms/s without a reproducible > 2 ms burst".
   { id = 'v468r', ctx = 'client', path = 'stonehearth_ace.renderers.quest_storage_zone.quest_storage_zone_renderer', method = '_update', file = 'quest_storage_zone_renderer.lua' },
   -- V-705: a vine's growth attempt and each neighbour it evaluates (ACE vine_component.lua:360-474, 556-603); the
   -- claim is that overlapping cells are evaluated several times per attempt, so the per-attempt neighbour count and
   -- wall bound what a dedup could save.
   { id = 'v705', ctx = 'server', path = 'stonehearth_ace.components.vine.vine_component', method = '_try_grow', file = 'vine_component.lua' },
   { id = 'v705n', ctx = 'server', path = 'stonehearth_ace.components.vine.vine_component', method = '_eval_neighbor_at', file = 'vine_component.lua' },
   -- V-706: the repair filter's per-job job_can_craft(root uri) (ACE repair_entity_action.lua:47); counted on the job
   -- info controller, so every caller is included and the wall is an upper bound for the repair filter's share.
   { id = 'v706', ctx = 'server', path = 'stonehearth.services.server.job.job_info_controller', method = 'job_can_craft', file = 'job_info_controller.lua' },
}

-- Optional per-seam pre-call statistic (sum/max), read-only. V-284: the
-- removal branch counts `dst_info.solved_cbs` linearly inside a detail-log
-- argument (astar_search.lua:81); n per call is the whole claim.
local function _distinct_self_counter()
   local seen = setmetatable({}, { __mode = 'k' })
   return function(self)
      if type(self) ~= 'table' then return 0 end
      seen[self] = true
      local n = 0
      for _ in pairs(seen) do n = n + 1 end
      return n
   end
end
local STATS = {
   v284 = function(self, id)
      local d = self and self._destinations and self._destinations[id]
      if not d or type(d.solved_cbs) ~= 'table' then return 0 end
      local n = 0
      for _ in pairs(d.solved_cbs) do n = n + 1 end
      return n
   end,
   v212a = _distinct_self_counter(),   -- nmax = distinct live WildernessSignal components
}

local function _resolve_global(path)
   local t = _G
   for part in tostring(path):gmatch('[^.]+') do
      t = type(t) == 'table' and t[part] or nil
      if t == nil then return nil end
   end
   return t
end

local function _now_us()
   local h = rawget(_G, '_host')
   if h and type(h.get_realtime_us) == 'function' then
      local ok, v = pcall(h.get_realtime_us, h)
      if ok and type(v) == 'number' then return v end
   end
   return nil
end

local function _defined_in(fn, file)
   local d = debug.getinfo(fn, 'S')
   if type(d) ~= 'table' then return false, 'no debug info' end
   local src = tostring(d.source or ''):gsub('\\', '/')
   local base = src:match('([^/]+)$') or src
   if base == file or base == ('ace_' .. file) then return true end
   return false, 'defined in ' .. src
end

local function _wrap(seam)
   local C = seam.global and _resolve_global(seam.global) or radiant.mods.require(seam.path)
   assert(type(C) == 'table', 'module missing')
   local orig = rawget(C, seam.method)
   assert(type(orig) == 'function', 'method missing')
   -- A counter wraps the LIVE slot: when a default-on AOC module already
   -- owns the seam (e.g. v510/v520/v326 wrappers) the calls still pass
   -- through it, so count anyway and record the owner instead of skipping.
   local okf, why = _defined_in(orig, seam.file)
   local owner = 'stock'
   if not okf then
      owner = tostring(why):gsub('^defined in ', '')
      if not owner:find('/aoc/', 1, true) and not owner:find('^@aoc/') and not owner:find('aoc/patches', 1, true) then
         error(why)
      end
      log:always('MASSCENSUS %s wraps an AOC-owned slot (%s)', seam.id, owner)
   end
   local e = { calls = 0, us = 0 }
   _c[seam.id .. '_calls'] = 0
   _c[seam.id .. '_us'] = 0
   local key_calls, key_us = seam.id .. '_calls', seam.id .. '_us'
   local stat = STATS[seam.id]
   local key_sum, key_max = seam.id .. '_nsum', seam.id .. '_nmax'
   if stat then _c[key_sum] = 0; _c[key_max] = 0 end
   C[seam.method] = function(...)
      _c[key_calls] = _c[key_calls] + 1
      if stat then
         local okS, n = pcall(stat, ...)
         if okS and type(n) == 'number' then
            _c[key_sum] = _c[key_sum] + n
            if n > _c[key_max] then _c[key_max] = n end
         end
      end
      local t0 = _now_us()
      -- Pass every return value and every error through untouched; the
      -- clock is charged in both cases. The original traceback is captured
      -- at the throw site and logged (bounded) BEFORE the rethrow, because a
      -- plain pcall/error(…, 0) rethrow would otherwise make this wrapper the
      -- top frame of the engine's error block and hide the real owner
      -- (session 4: a template pack's missing `bantonia` alias surfaced as an
      -- aoc/patches frame).
      local n = select('#', ...)
      local args = { ... }
      local r = { xpcall(function() return orig(unpack(args, 1, n)) end, function(err)
         if _c.passthrough_errors < 10 then
            log:always('MASSCENSUS PASSTHROUGH ERROR seam=%s (stock/ACE error rethrown unchanged): %s | %s',
               seam.id, tostring(err), (tostring(debug.traceback('', 2)):gsub('\n', ' // ')))
         end
         _c.passthrough_errors = _c.passthrough_errors + 1
         return err
      end) }
      if t0 then
         local t1 = _now_us()
         if t1 then _c[key_us] = _c[key_us] + (t1 - t0) end
      end
      if not r[1] then error(r[2], 0) end
      return unpack(r, 2, #r)
   end
   M.seams[seam.id] = { path = seam.path or seam.global, method = seam.method, orig = orig, owner = owner }
   return e
end
M._wrap = _wrap   -- exposed for the offline cell

function M.install(ctx)
   if ctx ~= 'server' and ctx ~= 'client' then return end
   if _installed[ctx] then return end
   _installed[ctx] = true
   if radiant.util.get_config('mass_census', false) ~= true then
      return
   end
   local n_ok, n_skip = 0, 0
   for _, seam in ipairs(SEAMS) do
      if seam.ctx == ctx then
         local ok, err = pcall(_wrap, seam)
         if ok then n_ok = n_ok + 1
         else
            n_skip = n_skip + 1
            log:always('MASSCENSUS %s SKIPPED %s.%s: %s', seam.id, tostring(seam.path or seam.global), seam.method, tostring(err))
         end
      end
   end
   pcall(function() require('lib.perf_counters').register('mass', _c) end)
   log:always('MASSCENSUS INSTALLED ctx=%s seams=%d skipped=%d', ctx, n_ok, n_skip)
   -- The PERFCOUNTERS stream is published by the server VM only, so the
   -- client VM prints its own rows: 90 s after install, then every 2 min
   -- (last row wins in the harvest), plus on demand via the
   -- aoc:mass_client_report client RPC.
   if ctx == 'client' and n_ok > 0 and type(radiant.set_realtime_timer) == 'function' then
      pcall(radiant.set_realtime_timer, 'aoc mass census client first report', 90000, function() M.report('client') end)
      pcall(radiant.set_realtime_interval, 'aoc mass census client report', 120000, function() M.report('client') end)
   end
end

function M.report(ctx)
   local parts = {}
   local ids = {}
   for k in pairs(_c) do
      local id = k:match('^(v%d+%a?)_calls$')
      if id then ids[#ids + 1] = id end
   end
   table.sort(ids)
   for _, id in ipairs(ids) do
      parts[#parts + 1] = string.format('%s=%d/%dus', id, _c[id .. '_calls'], _c[id .. '_us'])
      if _c[id .. '_nmax'] ~= nil then
         parts[#parts + 1] = string.format('%s_n=%d/%dmax', id, _c[id .. '_nsum'], _c[id .. '_nmax'])
      end
   end
   log:always('MASSCENSUS counters ctx=%s %s', tostring(ctx or 'server'), table.concat(parts, ' '))
end

return M
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c5a4e5b9
