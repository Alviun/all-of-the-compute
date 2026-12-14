--[[
   V-502 read-only population census (route aoc:drive_v502 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only). Missions write raid_timeout_minutes on every party member (ACE mission.lua:212-224,
   stock :176-188); the only consumer found is RaidTimeoutObserver (raid_timeout_observer.lua:43-70), bound in few AI
   packs. A long save shows whether such members actually accumulate: every entity with an AI component that is not
   player_1's, counted by player and uri, and how many of them carry the raid timeout attribute. Nothing is changed.
     census {top}   counts; the top N (player, uri) groups and the timeout-carrying groups as rows
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v502_cell'))

function CELL.census(arg)
   local top = tonumber(arg and arg.top) or 24
   local groups, timed, players = {}, {}, {}
   local total, with_timeout = 0, 0
   for _, e in pairs(_radiant.sim.get_all_entities()) do
      if e and e:is_valid() and e:get_component('stonehearth:ai') then
         local pid = radiant.entities.get_player_id(e) or ''
         if pid ~= 'player_1' then
            total = total + 1
            players[pid] = (players[pid] or 0) + 1
            local key = pid .. '|' .. tostring(e:get_uri())
            groups[key] = (groups[key] or 0) + 1
            local ok, t = pcall(function()
               local a = e:get_component('stonehearth:attributes')
               return a and a:get_attribute('raid_timeout_minutes', false)
            end)
            if ok and t and t ~= false then
               with_timeout = with_timeout + 1
               timed[key] = (timed[key] or 0) + 1
            end
         end
      end
   end
   local function sorted(t)
      local list = {}
      for k, n in pairs(t) do list[#list + 1] = { k, n } end
      table.sort(list, function(a, b) return a[2] > b[2] end)
      return list
   end
   local day = -1
   pcall(function()
      local d = stonehearth.calendar:get_time_and_date()   -- the calendar has no get_date (tools/code_audit.py)
      day = (tonumber(d.year) or 0) * 1000 + (tonumber(d.month) or 0) * 100 + (tonumber(d.day) or 0)
   end)
   for i, g in ipairs(sorted(groups)) do
      if i > top then break end
      log:always('V502CENSUS group %s n=%d with_timeout=%d', g[1], g[2], timed[g[1]] or 0)
   end
   for _, g in ipairs(sorted(timed)) do
      log:always('V502CENSUS timed %s n=%d', g[1], g[2])
   end
   local parts = {}
   for _, p in ipairs(sorted(players)) do parts[#parts + 1] = p[1] .. '=' .. p[2] end
   log:always('V502CENSUS total npc_ai=%d with_timeout=%d date_ymd=%d by_player=%s', total, with_timeout, day, table.concat(parts, ' '))
   return { ok_n = 1, npc_ai = total, with_timeout = with_timeout, date_ymd = day, by_player = table.concat(parts, ' ') }
end

-- Carrier (2026-11-02, Alviun: trigger the carrier-blocked IDs). The Northern Alliance hunting campaign
-- (northern_alliance gm_index 'hunting', ACE overrides of its migratory_animals arc) only starts for the NA kingdom
-- (animal_campaign.json can_start kingdom_check). hunt_trigger starts one of its encounters in this world through the
-- game master's own debug path with only the kingdom requirement ignored (game_master.lua:244-333, node.lua:116-120);
-- hunt_track follows every new entity that carries the mission's raid timeout: alive or gone, bound to a
-- raid-timeout observer or not, and the game minutes since the first sighting.
local HT = { ids = {} }
local function _timed()
   local out = {}
   for _, e in pairs(_radiant.sim.get_all_entities()) do
      if e and e:is_valid() and e:get_component('stonehearth:ai') and radiant.entities.get_player_id(e) ~= 'player_1' then
         local ok, t = pcall(function()
            local a = e:get_component('stonehearth:attributes')
            return a and a:get_attribute('raid_timeout_minutes', false)
         end)
         if ok and t and t ~= false then out[e:get_id()] = e end
      end
   end
   return out
end
local function _game_s()
   local ok, t = pcall(function() return stonehearth.calendar:get_elapsed_time() end)
   return ok and tonumber(t) or -1
end
local function _has_timeout_observer(e)
   local found = false
   pcall(function()
      local obs = e:get_component('stonehearth:observers')
      local function scan(t, depth)
         if found or depth > 3 or type(t) ~= 'table' then return end
         for k, v in pairs(t) do
            if tostring(k):find('raid_timeout', 1, true) or (type(v) == 'string' and v:find('raid_timeout', 1, true)) then found = true; return end
            scan(v, depth + 1)
         end
      end
      scan(obs and obs._sv, 0)
   end)
   return found
end

-- every non-player entity with AI, to see a spawn even when it carries no timeout
local function _npc_ai()
   local out = {}
   for _, e in pairs(_radiant.sim.get_all_entities()) do
      if e and e:is_valid() and e:get_component('stonehearth:ai') and radiant.entities.get_player_id(e) ~= 'player_1' then
         out[e:get_id()] = e
      end
   end
   return out
end

function CELL.hunt_trigger(arg)
   local enc = (arg and arg.encounter) or 'duck_hunt'
   if not HT.before then HT.before = _timed(); HT.npc0 = _npc_ai(); HT.t0 = _game_s() end
   -- the V-502 fix books this fixture's bindings as cell traffic (no receipt)
   local okV, V502 = pcall(function() local m = require 'patches.v502_huntleave'; return m end)
   if okV and V502 then V502._cell_active = true; HT.v502 = V502 end
   local gm = stonehearth.game_master:get_game_master('player_1')
   assert(gm, 'no game master for player_1')
   gm:set_ignore_start_requirements('kingdom')
   -- the encounters search 50-100 blocks outside the town (create_mission_encounter.lua:34-44), beyond a harness
   -- world's edge; the debug override (encounter.lua:120-126) narrows only that range, as goblin_campaign_autotests do
   local smin, smax = tonumber(arg and arg.min) or 12, tonumber(arg and arg.max) or 40
   local ok, err = pcall(function()
      gm:debug_trigger_campaign_encounter({ campaign_name = 'hunting', encounter_name = enc, arc = 'trigger',
                                            override_info = { spawn_range = { min = smin, max = smax } } })
   end)
   local node = gm._debug_enc_node
   local started = (gm._debug_campaign_started == true) and 1 or 0
   log:always('V502HUNT trigger encounter=%s ok=%s started=%d enc_node=%s range=%d-%d err=%s', enc, tostring(ok), started,
      tostring(node ~= nil), smin, smax, tostring(err))
   return { ok_n = ok and 1 or 0, encounter = enc, started = started, enc_node = node and 1 or 0, err = ok and '' or tostring(err) }
end

function CELL.hunt_track()
   local now = _timed()
   local gs = _game_s()
   for id, e in pairs(now) do
      if not HT.before[id] and not HT.ids[id] then
         HT.ids[id] = { uri = tostring(e:get_uri()), player = tostring(radiant.entities.get_player_id(e)), seen = gs,
                        observer = _has_timeout_observer(e) }
         HT.first = HT.first or gs
      end
   end
   local out = { ok_n = 1, tracked = 0, alive = 0, gone = 0, observer = 0, game_min = -1, uris = '' }
   local uris = {}
   for id, rec in pairs(HT.ids) do
      out.tracked = out.tracked + 1
      local e = radiant.entities.get_entity(id)
      if e and e:is_valid() then out.alive = out.alive + 1 else out.gone = out.gone + 1 end
      if rec.observer then out.observer = out.observer + 1 end
      local k = rec.player .. '|' .. rec.uri
      uris[k] = (uris[k] or 0) + 1
   end
   local parts = {}
   for k, n in pairs(uris) do parts[#parts + 1] = k .. '=' .. n end
   table.sort(parts)
   out.uris = table.concat(parts, ' ')
   -- any new non-player AI since the first trigger, timeout or not
   local fresh, fp = 0, {}
   for id, e in pairs(_npc_ai()) do
      if HT.npc0 and not HT.npc0[id] then
         fresh = fresh + 1
         local k = tostring(radiant.entities.get_player_id(e)) .. '|' .. tostring(e:get_uri())
         fp[k] = (fp[k] or 0) + 1
      end
   end
   local fl = {}
   for k, n in pairs(fp) do fl[#fl + 1] = k .. '=' .. n end
   table.sort(fl)
   out.new_npc, out.new_npc_uris = fresh, table.concat(fl, ' ')
   if HT.marked then
      local m = radiant.entities.get_entity(HT.marked)
      out.marked_alive = (m and m:is_valid()) and 1 or 0
   end
   if HT.v502 then
      local vc = HT.v502.counters
      out.fix_cell_bound, out.fix_delayed, out.fix_departed, out.fix_receipts = vc.cell_bound, vc.delayed, vc.departed, vc.delivered
      out.fix_despawned = vc.despawned
   end
   -- from the first trigger: members may spawn later or carry no timeout
   if HT.t0 and HT.t0 >= 0 and gs >= 0 then out.game_min = math.floor((gs - HT.t0) / 60) end
   return out
end

-- one tracked animal requested as hunting game, exactly as the player's hunt command does (ACE resource_call_handler
-- hunt_entity :303-321); its id is kept so hunt_track reports it apart
function CELL.hunt_mark()
   for id in pairs(HT.ids) do
      local e = radiant.entities.get_entity(id)
      if e and e:is_valid() then
         local tt = e:add_component('stonehearth:task_tracker')
         if not tt:is_activity_requested('stonehearth_ace:hunt') and tt:request_task('player_1', 'hunt', 'stonehearth_ace:hunt', 'stonehearth:effects:attack_indicator_effect') then
            HT.marked = id
            return { ok_n = 1, marked = id, uri = tostring(e:get_uri()) }
         end
      end
   end
   return { ok_n = 0, err = 'no animal could be marked' }
end

-- the tracked animals are the fixture's own: destroyed at the end so the disposable world does not keep them
function CELL.hunt_cleanup()
   local n = 0
   for id in pairs(HT.ids) do
      local e = radiant.entities.get_entity(id)
      if e and e:is_valid() then pcall(radiant.entities.destroy_entity, e); n = n + 1 end
   end
   if HT.v502 then HT.v502._cell_active = false end
   HT = { ids = {} }
   return { ok_n = 1, destroyed = n }
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v502_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 03b44278
