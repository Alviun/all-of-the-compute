--[[
   V-647 cell (route aoc:drive_v647 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc; harness
   only). Legs: fix (v647_fix=true) and control (v647_fix=false). The live Encounter class slot check_requirement_met
   (ACE node.lua:105-130 mixed into Encounter) is called on create_camp encounter shells with the rule read from the
   EFFECTIVE (mixed-in) create_raider_camp / create_thief_camp JSON:
     probe   which body owns the slot (the V-647 wrapper or the pinned ACE body), whether both effective JSONs still
             carry exactly the abandoned {value=2} rule
     run     fix -> each node answers true and books cell_neutralized (no 'missing item field' row);
             control -> each node answers true and ACE writes its 'missing item field in can_start check.' row
             (the driver counts the rows: the positive control).
             Both legs: a complete number_active rule on a WAIT shell gives the same answers through the live slot as
             through the pinned ACE body (1 active admits, 2 deny); zero product receipts.
]]

local CELL = {}

local function V() local m = require 'patches.v647_campguard'; return m end
local function b(v) return v and 1 or 0 end

local function classes()
   local Node = radiant.mods.require('stonehearth.services.server.game_master.controllers.node')
   local Encounter = radiant.mods.require('stonehearth.services.server.game_master.controllers.encounter')
   return Node, Encounter
end

local function shell(Encounter, in_edge, etype)
   return setmetatable({ _sv = { _info = { in_edge = in_edge, encounter_type = etype or 'create_camp' },
                                 game_master = { get_ignore_start_requirements = function() return false end } },
                         _log = require('lib.quiet_log').wrap(radiant.log.create_logger('game_master')) }, { __index = Encounter })
end

local function effective_rule(path)
   local info = radiant.resources.load_json(path, true, false)
   local t1 = type(info) == 'table' and type(info.can_start) == 'table' and info.can_start.test_1
   return type(t1) == 'table' and t1.number_active_check or nil
end

function CELL.probe()
   local m = V()
   local Node, Encounter = classes()
   local slot = Encounter.check_requirement_met
   local ace = rawget(Encounter, '_aoc_v647_old') or Node.check_requirement_met
   local h = m.body_hash(ace)
   local shapes = 0
   for _, path in pairs(m.NODES) do
      if m.is_abandoned_shape(m.RULE_NAME, effective_rule(path)) then shapes = shapes + 1 end
   end
   return { slot_is_fix_n = b(rawget(Encounter, '_aoc_v647') == true and not rawequal(slot, ace)),
            slot_is_ace_n = b(rawequal(slot, Node.check_requirement_met) and h == m.PIN[4]),
            ace_pinned_n = b(h == m.PIN[4]), abandoned_shapes = shapes, delivered = m.counters.delivered }
end

function CELL.run()
   local out = { ok_n = 0, err = '', calls = 0, true_answers = 0, cell_neutralized_delta = 0, delivered_delta = 0 }
   local m = V()
   local d0, n0 = m.counters.delivered, m.counters.cell_neutralized
   local ok, err = pcall(function()
      local Node, Encounter = classes()
      local ace = rawget(Encounter, '_aoc_v647_old') or Node.check_requirement_met
      assert(m.body_hash(ace) == m.PIN[4], 'ACE body is not the pinned one')
      m._cell_active = true
      for in_edge, path in pairs(m.NODES) do
         local rule = effective_rule(path)
         assert(m.is_abandoned_shape(m.RULE_NAME, rule), in_edge .. ': effective rule is not the abandoned shape')
         out.calls = out.calls + 1
         if shell(Encounter, in_edge):check_requirement_met({}, m.RULE_NAME, rule) == true then
            out.true_answers = out.true_answers + 1
         end
      end
      -- complete rule on the WAIT node: live slot == pinned ACE body
      local function arc(spawned, done)
         return { arc = { _sv = { ctx = { arc_encounters = { create_raider_camp = spawned, destroy_raider_stockpiles = done } } } } }
      end
      local full = { item = 'number_active', type = 'deny_if_greater_than', value = 1, start_node = 'create_raider_camp',
                     end_node = 'destroy_raider_stockpiles' }
      local wait = shell(Encounter, 'goblin_raider_camp', 'wait')
      local a1, a2 = wait:check_requirement_met(arc(1, 0), m.RULE_NAME, full), wait:check_requirement_met(arc(2, 0), m.RULE_NAME, full)
      local o1, o2 = ace(wait, arc(1, 0), m.RULE_NAME, full), ace(wait, arc(2, 0), m.RULE_NAME, full)
      out.full_admit_n = b(a1 == true and o1 == true)
      out.full_deny_n = b(a2 == false and o2 == false)
      out.ok_n = 1
   end)
   m._cell_active = false
   if not ok then out.err = tostring(err) end
   out.cell_neutralized_delta = m.counters.cell_neutralized - n0
   out.delivered_delta = m.counters.delivered - d0
   return out
end

function CELL.drive(cmd, arg)
   if cmd == 'probe' then return CELL.probe() end
   if cmd == 'run' then return CELL.run() end
   error('unknown cmd ' .. tostring(cmd))
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2854419d
