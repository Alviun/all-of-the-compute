--[[
   V-499 / V-500 host cell (route aoc:drive_v500 via call_handlers/cell_dispatch_handler.lua,
   gated by mods.aoc.drive_rpc; harness only, never armed in play).

   Roadmap asks for the REAL request -> spend -> Accept flow, not the source cell:
   this module builds the real Ent collection quest in the running world and
   leaves every "click" to the driver, which issues the same
   `radiant.call_obj(bulletin.callback_instance, method)` the dialog button does.
     setup    seed oak logs into a real public storage of player_1 (they enter the
              inventory trackers), then trigger the stock chain
              log_check -> ent_warning on the REAL game_events trigger arc through
              GameMaster:debug_trigger_encounter (a debug campaign would be destroyed
              by GameMaster:post_activate on the next load)
              with the item_threshold override {threshold = 1}; log_check fills
              ctx.matching_items, ent_warning computes a real tribute demand from it
              and posts the introduction bulletin (ent_warning.json: portrait view,
              skip_return_trip, script excess_resource_shakedown.lua).
     state    phase facts: bulletin id/callbacks, demand, tracker count for the
              demanded uri, the V-500 phase flag and the V-499 counters.
     set_have make the basic inventory tracker hold exactly `count` of the demanded
              uri by killing seeded items or seeding more (fixture only).
     teardown terminate running encounters of the debug arc, destroy the debug
              campaign, kill the remaining seeded items.
   The cell never calls the pay/cancel bodies itself. Rows are the driver's.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v500cell'))

local URI = 'stonehearth:resources:wood:oak_log'
local SEED = 16   -- tribute_value = rng(0.125 n, 0.25 n) -> a demand of 2..4 logs

local fx = { generation = 0, seeded = {}, gm = nil, cq = nil, encounter = nil, errors = 0 }

local function _inventory()
   return stonehearth.inventory:get_inventory('player_1')
end

local function _tracker_count(uri)
   local inv = _inventory()
   if not inv then return -1 end
   local ok, n = pcall(function()
      local data = inv:get_item_tracker('stonehearth:basic_inventory_tracker'):get_tracking_data()
      if data:contains(uri) then
         local e = data:get(uri)
         return e and e.count or 0
      end
      return 0
   end)
   return ok and n or -1
end

local function _first_public_storage()
   local inv = _inventory()
   for _, group in pairs((inv and inv._sv and inv._sv._storage) or {}) do
      for _, se in pairs(group) do
         local sc = se and se:is_valid() and se:get_component('stonehearth:storage')
         if sc and sc:is_public() and radiant.entities.get_world_location(se) then return se end
      end
   end
   return nil
end

local function _seed(count)
   local storage = _first_public_storage()
   assert(storage, 'no public storage with a world location')
   local sc = storage:get_component('stonehearth:storage')
   local inv = _inventory()
   local added = 0
   for _ = 1, count do
      local item = radiant.entities.create_entity(URI, { owner = 'player_1' })
      sc:add_item(item, true)
      pcall(function() inv:add_item(item, storage) end)
      fx.seeded[item:get_id()] = item
      added = added + 1
   end
   return added, storage:get_id()
end

local function _kill_seeded(count)
   local killed = 0
   for id, item in pairs(fx.seeded) do
      if killed >= count then break end
      fx.seeded[id] = nil
      if item and item:is_valid() then
         radiant.entities.kill_entity(item)
         killed = killed + 1
      end
   end
   return killed
end

-- Kill up to `count` items of `uri` as the basic inventory tracker lists them
-- (seeded or the village's own): the microworld village already holds ~180
-- logs (batch88 v88a: tracker=195 after seeding 16, demand 44), so staging a
-- short demand cannot rely on the seeded set alone.
local function _kill_tracked(uri, count)
   local inv = _inventory()
   if not inv or count <= 0 then return 0 end
   local victims = {}
   pcall(function()
      local data = inv:get_item_tracker('stonehearth:basic_inventory_tracker'):get_tracking_data()
      if data:contains(uri) then
         for id, item in pairs(data:get(uri).items or {}) do
            if #victims >= count then break end
            victims[#victims + 1] = item
         end
      end
   end)
   local killed = 0
   for _, item in ipairs(victims) do
      if item and item:is_valid() then
         fx.seeded[item:get_id()] = nil
         radiant.entities.kill_entity(item)
         killed = killed + 1
      end
   end
   return killed
end

-- The village keeps hauling logs into storage while the cell runs (v88a: 161
-- -> 192 between two reads), so the sim is paused for the cell's duration and
-- the speed restored at teardown.
local function _set_speed(speed)
   local ok, err = pcall(function() stonehearth.game_speed:set_game_speed(speed, true) end)
   if not ok then log:always('V500CELL set_game_speed(%s) failed: %s', tostring(speed), tostring(err)) end
   return ok
end

-- The REAL game_events campaign's trigger arc. The chain runs there, not in a
-- debug campaign: GameMaster:post_activate (game_master.lua:30-40) destroys
-- the debug campaign on every restore (batch97/98), while the real campaign
-- and its running encounters are persisted normally.
local function _arc(gm)
   local mgr = gm and gm._sv and gm._sv._campaign_mgr
   local camp = mgr and mgr:get_running('game_events')
   return camp and camp._sv and camp._sv['trigger'], camp
end

-- The CollectionQuest controller behind the running ent_warning encounter.
local function _find_cq()
   local gm = fx.gm
   local arc = _arc(gm)
   local running = arc and arc._sv and arc._sv.running_encounters
   local enc = running and running['ent_warning']
   local cq = enc and enc._sv and enc._sv.script
   return cq, enc
end

local function _bulletin_facts(cq)
   local b = cq and cq._sv and cq._sv.bulletin
   local facts = { bulletin = b ~= nil, bulletin_id = -1, next_callback = '', accepted_callback = '',
                   declined_callback = '', ok_callback = '' }
   if b then
      pcall(function() facts.bulletin_id = b:get_id() end)
      local d = cq._sv.bulletin_data or {}
      facts.next_callback = tostring(d.next_callback or '')
      facts.accepted_callback = tostring(d.accepted_callback or '')
      facts.declined_callback = tostring(d.declined_callback or '')
      facts.ok_callback = tostring(d.ok_callback or '')
   end
   return facts
end

local function _demand_facts(cq)
   local uri, count, kinds = '', 0, 0
   for u, info in pairs((cq and cq._sv and cq._sv.demand) or {}) do
      kinds = kinds + 1
      if uri == '' then uri = tostring(u); count = tonumber(info.count) or 0 end
   end
   return uri, count, kinds
end

function CELL.setup(arg)
   fx.generation = fx.generation + 1
   fx.errors = 0
   local out = { generation = fx.generation, seeded = 0, storage_id = -1, tracker_count = -1, pre_killed = 0,
                 paused = false, encounter_found = false, bulletin_id = -1, demand_uri = '', demand_count = 0, demand_kinds = 0,
                 next_callback = '', manager_created = false, campaign_started = false }
   -- Freeze the economy and start from zero logs so the tribute is computed
   -- from the seeded set only (rng(2, 4) of 16) and counts stay exact.
   pcall(function() fx.speed0 = stonehearth.game_speed:get_game_speed() end)
   out.paused = _set_speed(0)
   out.pre_killed = _kill_tracked(URI, 100000)
   out.seeded, out.storage_id = _seed(SEED)
   out.tracker_count = _tracker_count(URI)
   local gm = stonehearth.game_master:get_game_master('player_1')
   assert(gm, 'no game master for player_1')
   fx.gm = gm
   -- Trigger the stock chain on the real campaign's trigger arc (parent node =
   -- the arc; can_start is bypassed by debug_trigger_edge). The override lands
   -- on every encounter started while it is set, so it is cleared right after
   -- the synchronous chain (log_check passes -> ent_warning posts its intro).
   -- The harness village never starts the game master's campaigns (batch99:
   -- no game_events campaign at world-ready). Create the manager if absent and
   -- start ONLY game_events through the game master's own path; a later load
   -- starts the rest itself (GameMaster:post_activate -> _start_all_campaigns).
   if not (gm._sv and gm._sv._campaign_mgr) then
      gm._sv._campaign_mgr = radiant.create_controller('stonehearth:game_master:util:campaign_manager', gm)
      gm.__saved_variables:mark_changed()
      out.manager_created = true
   end
   if not _arc(gm) then
      gm:_start_campaign('game_events')
      out.campaign_started = true
   end
   local arc = _arc(gm)
   assert(arc, 'game_events trigger arc not running for player_1')
   gm:debug_trigger_encounter(arc, 'log_check', arc, { threshold = 1, check = 'greater_than', materials = { 'wood', 'resource' } })
   gm._override_info = nil
   local cq, enc = _find_cq()
   fx.cq, fx.encounter = cq, enc
   out.encounter_found = cq ~= nil
   if cq then
      local bf = _bulletin_facts(cq)
      out.bulletin_id, out.next_callback = bf.bulletin_id, bf.next_callback
      out.demand_uri, out.demand_count, out.demand_kinds = _demand_facts(cq)
   end
   log:always('V500CELL setup generation=%d paused=%s pre_killed=%d seeded=%d tracker=%d encounter=%s bulletin=%d demand=%s x%d',
      out.generation, tostring(out.paused), out.pre_killed, out.seeded, out.tracker_count, tostring(out.encounter_found), out.bulletin_id, out.demand_uri, out.demand_count)
   return out
end

function CELL.state()
   local cq = fx.cq
   local V499 = require 'patches.v499_collectioncommit'
   local c = V499.counters or {}
   local uri = _demand_facts(cq)
   local out = { generation = fx.generation, encounter_found = cq ~= nil, have = _tracker_count(uri ~= '' and uri or URI),
                 paid_flag = (cq and cq._sv and cq._sv._aoc_v500_paid == true) or false,
                 resolved_out_edge = tostring((cq and cq._sv and cq._sv.resolved_out_edge) or ''),
                 pays = c.pays or 0, rejected = c.rejected or 0, committed = c.committed or 0,
                 repeat_pay_blocked = c.repeat_pay_blocked or 0, stale_cancel_blocked = c.stale_cancel_blocked or 0,
                 pay_after_cancel_blocked = c.pay_after_cancel_blocked or 0, cancels = c.cancels or 0,
                 phase = tostring((cq and cq._sv and cq._sv._aoc_v500_phase) or ''),
                 fix_err = c.err or 0 }
   for k, v in pairs(_bulletin_facts(cq)) do out[k] = v end
   out.demand_uri, out.demand_count, out.demand_kinds = _demand_facts(cq)
   return out
end

function CELL.set_have(arg)
   local want = tonumber(arg and arg.count) or 0
   local uri = _demand_facts(fx.cq)
   if uri == '' then uri = URI end
   assert(uri == URI, 'demand uri is not the seeded uri: ' .. tostring(uri))
   local have = _tracker_count(uri)
   local killed, added = 0, 0
   if have > want then
      killed = _kill_tracked(uri, have - want)
   elseif have < want then
      added = _seed(want - have)
   end
   -- The tracker updates through entity events in the same call chain.
   return { generation = fx.generation, want = want, before = have, killed = killed, added = added, have = _tracker_count(uri) }
end

-- Only the cell's own encounters on the real arc are terminated; the campaign
-- and every other running encounter stay untouched.
local OWN_ENCOUNTERS = { ent_warning = true, log_check = true, ent_donation_dialog = true }

function CELL.teardown()
   local stopped, errors = 0, 0
   local gm = fx.gm
   local arc = _arc(gm)
   local running = arc and arc._sv and arc._sv.running_encounters
   for name, enc in pairs(running or {}) do
      if OWN_ENCOUNTERS[name] then
         local ok = pcall(function()
            local ctx = enc._sv and enc._sv.ctx
            if ctx and ctx.arc then ctx.arc:terminate(ctx) else arc:_stop_encounter(name, enc) end
         end)
         if ok then stopped = stopped + 1 else errors = errors + 1 end
      end
   end
   if gm then gm._override_info = nil end
   local killed = _kill_seeded(1e9)
   fx.cq, fx.encounter, fx.gm = nil, nil, nil
   local speed_restored = _set_speed(fx.speed0 or 1)
   if not speed_restored then errors = errors + 1 end
   log:always('V500CELL teardown generation=%d stopped=%d killed=%d speed_restored=%s errors=%d', fx.generation, stopped, killed, tostring(speed_restored), errors)
   return { generation = fx.generation, stopped = stopped, killed = killed, speed_restored = speed_restored, errors = errors }
end

-- After a load (G-851 / G803 "billig relevant restorecell"): the debug campaign
-- and its running ent_warning encounter are persisted with the game master, so
-- the same CollectionQuest controller -- with `_sv._aoc_v500_paid` /
-- `_sv._aoc_v500_phase` -- comes back. Locate it without a new trigger.
function CELL.find()
   local out = { found = false, bulletin_id = -1, paid_flag = false, phase = '', have = -1, demand_count = 0, campaign = false, arc = false,
                 has_mgr = false, running_keys = '', campaign_keys = '', scanned = 0, via = '' }
   local gm = stonehearth.game_master:get_game_master('player_1')
   if not gm then return out end
   fx.gm = gm
   local mgr = gm._sv and gm._sv._campaign_mgr
   out.has_mgr = mgr ~= nil
   local rk, ck = {}, {}
   for k in pairs((mgr and mgr._sv and mgr._sv.running_campaigns) or {}) do rk[#rk + 1] = tostring(k) end
   for k in pairs((mgr and mgr._sv and mgr._sv.campaigns) or {}) do ck[#ck + 1] = tostring(k) end
   out.running_keys, out.campaign_keys = table.concat(rk, ','), table.concat(ck, ',')
   local arc, campaign = _arc(gm)
   out.campaign = campaign ~= nil
   out.arc = arc ~= nil
   local running = arc and arc._sv and arc._sv.running_encounters
   local enc = running and running['ent_warning']
   local cq = enc and enc._sv and enc._sv.script
   if cq then out.via = 'game_events/trigger/ent_warning' end
   if not cq and mgr and mgr._sv then
      -- Diagnostic fallback (batch97: get_running('debug') was nil after the
      -- load): scan every running campaign and arc for the ent_warning
      -- encounter whose quest carries the persisted phase.
      for key, camp in pairs(mgr._sv.running_campaigns or {}) do
         for _, arc_key in ipairs({ 'trigger', 'challenge', 'climax' }) do
            local a = camp and camp._sv and camp._sv[arc_key]
            local re = a and a._sv and a._sv.running_encounters
            for name, e in pairs(re or {}) do
               out.scanned = out.scanned + 1
               local s = e and e._sv and e._sv.script
               if s and s._sv and (s._sv._aoc_v500_paid ~= nil or s._sv._aoc_v500_phase ~= nil) then
                  cq, enc, arc = s, e, a
                  out.via = tostring(key) .. '/' .. arc_key .. '/' .. tostring(name)
               end
            end
         end
      end
   end
   if cq then
      fx.cq, fx.encounter = cq, enc
      out.found = true
      local bf = _bulletin_facts(cq)
      out.bulletin_id = bf.bulletin_id
      out.paid_flag = cq._sv._aoc_v500_paid == true
      out.phase = tostring(cq._sv._aoc_v500_phase or '')
      local uri, count = _demand_facts(cq)
      out.demand_count = count
      out.have = _tracker_count(uri ~= '' and uri or URI)
      -- The save leg froze the sim; keep it frozen for exact counts.
      pcall(function() fx.speed0 = stonehearth.game_speed:get_game_speed() end)
      _set_speed(0)
   end
   log:always('V500CELL find mgr=%s running=[%s] campaigns=[%s] debug_campaign=%s arc=%s scanned=%d via=%s found=%s bulletin=%d paid=%s phase=%s have=%d demand=%d',
      tostring(out.has_mgr), out.running_keys, out.campaign_keys, tostring(out.campaign), tostring(out.arc), out.scanned, out.via,
      tostring(out.found), out.bulletin_id, tostring(out.paid_flag), out.phase, out.have, out.demand_count)
   return out
end

function CELL.drive(cmd, arg)
   assert(cmd == 'setup' or cmd == 'state' or cmd == 'set_have' or cmd == 'teardown' or cmd == 'find', 'unknown command')
   return CELL[cmd](arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 702b8320
