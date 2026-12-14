--[[
   V-518 harness fixture (route aoc:drive_v518 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only). The REAL Amberstones timed donation on the REAL amberstone campaign's discovery arc: the
   donation_dialog encounter 12_heirbloom_outro_repeated (6h expiry, out edge add_reputation_1 -> campaign counter
   `reputation` x + 1 -> quest_finish). The harness village never starts the game master's campaigns, so setup
   creates the manager if absent and starts ONLY amberstone through the game master's own path, then triggers the
   encounter on that arc (debug_trigger_edge bypasses can_start; no override info). The real campaign and its
   running encounters persist with the game master, so the same donation comes back after a load.
     setup {cell}  trigger the donation; `cell = true` marks the donation's journal (cell provenance, saved)
     state         the donation, its bulletin/timer/listener/journal, the arc's edge counts, reputation, counters
     speed {speed} set the game speed (0 pauses the simulation; RPCs still run)
     teardown      stop only this cell's encounters on the arc and restore the speed
   Nothing here clicks the dialog or fires the timer: expiry is the real persistent timer.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v518cell'))

local NAME = '12_heirbloom_outro_repeated'
local NEXT = 'add_reputation_1'
local AFTER = 'quest_finish'
local DONATION = 'stonehearth.services.server.game_master.controllers.encounters.donation_dialog_encounter'
local fx = { generation = 0, speed0 = nil, bulletin_id = -1 }

local function _gm() return stonehearth.game_master:get_game_master('player_1') end

local function _campaign(gm)
   local mgr = gm and gm._sv and gm._sv._campaign_mgr
   local camp = mgr and mgr:get_running('amberstone')
   return camp, camp and camp._sv and camp._sv['trigger']
end

local function _set_speed(speed)
   local ok, err = pcall(function() stonehearth.game_speed:set_game_speed(speed, true) end)
   if not ok then log:always('V518CELL set_game_speed(%s) failed: %s', tostring(speed), tostring(err)) end
   return ok
end

local function _donation(arc)
   local running = arc and arc._sv and arc._sv.running_encounters
   local enc = running and running[NAME]
   return enc and enc._sv and enc._sv.script, enc
end

local function _items_digest(items)
   local keys = {}
   for uri, detail in pairs(items or {}) do
      local n = 0
      if type(detail) == 'table' then for _, q in pairs(detail) do n = n + (tonumber(q) or 0) end else n = tonumber(detail) or 0 end
      keys[#keys + 1] = tostring(uri) .. '=' .. n
   end
   table.sort(keys)
   return table.concat(keys, ',')
end

local function _facts(out)
   local gm = _gm()
   local camp, arc = _campaign(gm)
   out.campaign = camp ~= nil
   out.arc = arc ~= nil
   local ctx = arc and arc.get_ctx and arc:get_ctx()
   local runs = ctx and ctx.arc_encounters or {}
   out.donation_runs = tonumber(runs[NAME]) or 0
   out.next_runs = tonumber(runs[NEXT]) or 0       -- every start of the out edge's encounter
   out.after_runs = tonumber(runs[AFTER]) or 0
   local running = arc and arc._sv and arc._sv.running_encounters or {}
   out.donation_running = running[NAME] ~= nil
   out.after_running = running[AFTER] ~= nil
   pcall(function() out.reputation = tonumber(camp:get_counter_value('reputation')) or -1 end)
   local d = _donation(arc)
   out.found = d ~= nil
   if d then
      local D = radiant.mods.require(DONATION)
      out.owner_class_ok = rawequal(getmetatable(d), D)
      out.listener = d._active_duration_listener ~= nil
      local b = d._sv.bulletin
      out.has_bulletin = b ~= nil
      if b then
         pcall(function() out.bulletin_id = b:get_id() end)
         out.callback_is_owner = rawequal(b._sv and b._sv.callback_instance, d)
         local t = b._sv and b._sv.active_duration_timer
         out.timer = t ~= nil
         if t then
            pcall(function() out.expire_time = tonumber(t:get_expire_time()) or -1 end)
            pcall(function() out.remaining = tonumber(stonehearth.calendar:get_remaining_time(t)) or -1 end)
         end
      end
      out.items = _items_digest(d._sv.items)
      out.gold = tonumber(d._sv.gold) or 0
      local j = d._sv._aoc_v518_terminal
      out.journal = type(j) == 'table'
      if type(j) == 'table' then
         out.journal_id = tonumber(j.id) or -1
         out.journal_state = tostring(j.state or '')
         out.journal_cell = j.cell == true
      end
   end
   local bid = (out.bulletin_id and out.bulletin_id > 0) and out.bulletin_id or fx.bulletin_id
   out.watched_bulletin = bid
   out.on_board = bid > 0 and stonehearth.bulletin_board:get_bulletin(bid) ~= nil
   local okV, V = pcall(function() local m = require('patches.v518_donationexpiry'); return m end)
   if okV and type(V) == 'table' then
      for k, v in pairs(V.counters or {}) do
         if type(v) == 'number' then out['c_' .. k] = v end
      end
   end
   return out
end

function CELL.setup(arg)
   fx.generation = fx.generation + 1
   local out = { generation = fx.generation, manager_created = false, campaign_started = false, triggered = false }
   local gm = _gm()
   assert(gm, 'no game master for player_1')
   if not (gm._sv and gm._sv._campaign_mgr) then
      gm._sv._campaign_mgr = radiant.create_controller('stonehearth:game_master:util:campaign_manager', gm)
      gm.__saved_variables:mark_changed()
      out.manager_created = true
   end
   local _, arc = _campaign(gm)
   if not arc then
      out.campaign_started = gm:_start_campaign('amberstone') == true
      _, arc = _campaign(gm)
   end
   assert(arc, 'amberstone discovery arc not running for player_1')
   assert(not _donation(arc), NAME .. ' already running')
   gm:debug_trigger_encounter(arc, NAME, arc, nil)
   gm._override_info = nil
   local d = _donation(arc)
   out.triggered = d ~= nil
   if d and type(arg) == 'table' and arg.cell then
      local j = d._sv._aoc_v518_terminal
      if type(j) == 'table' then j.cell = true; d.__saved_variables:mark_changed() end
      out.cell_marked = type(j) == 'table'
   end
   if d and d._sv.bulletin then pcall(function() fx.bulletin_id = d._sv.bulletin:get_id() end) end
   _facts(out)
   log:always('V518CELL setup generation=%d campaign_started=%s triggered=%s bulletin=%d listener=%s journal=%s',
      out.generation, tostring(out.campaign_started), tostring(out.triggered), tonumber(out.bulletin_id) or -1, tostring(out.listener), tostring(out.journal))
   return out
end

function CELL.state()
   return _facts({ generation = fx.generation })
end

function CELL.speed(arg)
   local s = type(arg) == 'table' and tonumber(arg.speed) or 1
   if fx.speed0 == nil then pcall(function() fx.speed0 = stonehearth.game_speed:get_game_speed() end) end
   return { speed = s, ok = _set_speed(s) }
end

function CELL.teardown()
   local stopped, errors = 0, 0
   local _, arc = _campaign(_gm())
   for _, name in ipairs({ NAME, NEXT, AFTER }) do
      local enc = arc and arc._sv and arc._sv.running_encounters[name]
      if enc then
         local ok = pcall(function() arc:_stop_encounter(name, enc) end)
         if ok then stopped = stopped + 1 else errors = errors + 1 end
      end
   end
   if fx.speed0 ~= nil and not _set_speed(fx.speed0) then errors = errors + 1 end
   log:always('V518CELL teardown generation=%d stopped=%d errors=%d', fx.generation, stopped, errors)
   return { generation = fx.generation, stopped = stopped, errors = errors }
end

function CELL.drive(cmd, arg)
   if cmd == 'setup' then return CELL.setup(arg) end
   if cmd == 'state' then return CELL.state() end
   if cmd == 'speed' then return CELL.speed(arg) end
   if cmd == 'teardown' then return CELL.teardown() end
   error('unknown V-518 command ' .. tostring(cmd))
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a69a7129
