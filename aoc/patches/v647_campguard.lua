--[[
   V-647 (gate v647_fix, default ON after its fix/control cells; kill switch mods.aoc.v647_fix; SP-only via lib.mp_gate).

   ACE mixes `can_start.test_1.number_active_check = { value = 2 }` into stock
   create_raider_camp.json and create_thief_camp.json (ambient_threats encounters, ACE manifest
   mixintos :5455-5456). The stock create nodes carry no number_active rule, so the effective rule
   has no item/type/end_node. ACE Node:check_requirement_met (node.lua:105-130, file SHA256
   CB49BDC7...5272) logs 'missing item field in can_start check.' at :112 and returns true for it on
   every camp start attempt (Arc:_trigger_edge -> Encounter:can_start -> Node.can_start).
   The complete number_active rules sit on the WAIT nodes goblin_raider_camp/goblin_thief_camp
   (value 1, end_node destroy_*_stockpiles) and ACE leaves them untouched; ACE's own
   kobold_scout_camp.json applies the same {value=2} shape to a WAIT node that carries the full rule.

   Fix: the abandoned partial override is treated as absent. Only the exact effective shape (rule
   name number_active_check, a table whose only key is value=2) on a create_camp encounter whose
   in_edge is create_raider_camp or create_thief_camp answers true without the error row -- the
   result ACE already returns, so camp admission, RNG and arc counters are unchanged. No cap is
   introduced or moved; moving value=2 to the WAIT nodes would be a gameplay decision. Every other
   rule, node or shape runs ACE's body. The wrapper sits on the live Encounter class: radiant.mixin
   copied Node's function there, so wrapping Node itself would not reach encounters.
]]

local MPGate = require 'lib.mp_gate'

local V647 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v647'))

local _installed = false
local _c = { neutralized = 0, delegated = 0, delegated_mp = 0, cell_neutralized = 0, delivered = 0 }
V647.counters = _c
V647._cell_active = false

-- ACE node.lua check_requirement_met: span + string.dump body hash (same scheme as V355).
V647.PIN = { 'node.lua', 105, 130, '539dc171:1047' }
V647.RULE_NAME = 'number_active_check'
V647.VALUE = 2
local ENC_DIR = '/stonehearth/data/gm/campaigns/ambient_threats/arcs/trigger/ambient_threats/encounters/'
V647.NODES = {
   create_raider_camp = ENC_DIR .. 'create_raider_camp.json',
   create_thief_camp = ENC_DIR .. 'create_thief_camp.json',
}
V647._active = {}   -- in_edge -> true for the nodes whose effective JSON passed the data guard

function V647.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil, 'no dump' end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil, 'dump failed' end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil, 'unexpected size_t ' .. tostring(sizet) end
   local len = 0
   for k = sizet, 1, -1 do len = len * 256 + d:byte(12 + k) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil, 'empty body' end
   local h = 5381
   for k = 1, #body do
      h = (h * 33 + body:byte(k)) % 4294967296
   end
   return string.format('%08x:%d', h, #body)
end

local function _basename(short_src)
   local s = tostring(short_src):gsub('\\', '/')
   return (s:match('([^/]+)%.lua$') or s) .. '.lua'
end

-- The exact abandoned rule: a table whose only key is value == 2.
function V647.is_abandoned_shape(name, rule)
   if name ~= V647.RULE_NAME or type(rule) ~= 'table' or rule.value ~= V647.VALUE then
      return false
   end
   for k in pairs(rule) do
      if k ~= 'value' then return false end
   end
   return true
end

function V647.is_target(node, name, rule)
   if not V647.is_abandoned_shape(name, rule) then return false end
   local sv = type(node) == 'table' and node._sv
   local info = type(sv) == 'table' and sv._info
   return type(info) == 'table' and info.encounter_type == 'create_camp' and V647._active[info.in_edge] == true
end

-- Data guard: the effective (mixed-in) JSON must still carry exactly the abandoned rule.
function V647.data_guard(in_edge, path)
   local info = radiant.resources.load_json(path, true, false)
   if type(info) ~= 'table' then return false, 'json missing' end
   if info.in_edge ~= in_edge or info.encounter_type ~= 'create_camp' then return false, 'node shape' end
   local cs = info.can_start
   local t1 = type(cs) == 'table' and cs.test_1
   if type(t1) ~= 'table' or next(cs, next(cs)) ~= nil then return false, 'can_start shape' end
   local rule = t1[V647.RULE_NAME]
   if not V647.is_abandoned_shape(V647.RULE_NAME, rule) then return false, 'rule no longer abandoned' end
   return true
end

local function _install()
   local Node = radiant.mods.require('stonehearth.services.server.game_master.controllers.node')
   local Encounter = radiant.mods.require('stonehearth.services.server.game_master.controllers.encounter')
   assert(type(Node) == 'table' and type(Encounter) == 'table', 'Node/Encounter missing')
   assert(rawget(Encounter, '_aoc_v647') == nil, 'already patched')
   local old = Node.check_requirement_met
   assert(type(old) == 'function', 'check_requirement_met missing')
   local d = debug.getinfo(old, 'S')
   local p = V647.PIN
   assert(_basename(d.short_src) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3],
      'check_requirement_met drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = V647.body_hash(old)
   assert(h == p[4], 'check_requirement_met body differs: read ' .. tostring(h or why) .. ' pinned ' .. tostring(p[4]))
   -- The encounter slot must still be the mixin copy of exactly that body.
   assert(rawequal(Encounter.check_requirement_met, old), 'Encounter.check_requirement_met is not the ACE Node body')

   local active, n, notes = {}, 0, {}
   for in_edge, path in pairs(V647.NODES) do
      local ok, reason = V647.data_guard(in_edge, path)
      if ok then
         active[in_edge] = true
         n = n + 1
      else
         notes[#notes + 1] = in_edge .. ':' .. tostring(reason)
      end
   end
   table.sort(notes)
   assert(n > 0, 'no node carries the abandoned rule (' .. table.concat(notes, ', ') .. ')')
   V647._active = active

   Encounter._aoc_v647 = true
   Encounter._aoc_v647_old = old
   Encounter.check_requirement_met = function(self, ctx, name, rule)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(self, ctx, name, rule)
      end
      if V647.is_target(self, name, rule) then
         -- ACE returns true here after logging the missing-item error; same answer, no row.
         if V647._cell_active then
            _c.cell_neutralized = _c.cell_neutralized + 1
         else
            _c.neutralized = _c.neutralized + 1
            if _c.delivered == 0 then
               _c.delivered = 1
               log:always('V647 DELIVERED #1 abandoned ACE number_active_check on %s answered true without the missing-item error (ACE result unchanged)',
                  tostring(self._sv._info.in_edge))
            end
         end
         return true
      end
      _c.delegated = _c.delegated + 1
      return old(self, ctx, name, rule)
   end
   return n, notes
end

-- V647CELL (gate v647_cell): synthetic encounters through the live Encounter class.
local function _run_cell()
   local Encounter = radiant.mods.require('stonehearth.services.server.game_master.controllers.encounter')
   assert(rawget(Encounter, '_aoc_v647') == true, 'cell requires the fix installed')
   local fails = {}
   local function check(cond, name) if not cond then fails[#fails + 1] = name end end
   local function mk(in_edge, etype)
      return setmetatable({ _sv = { _info = { in_edge = in_edge, encounter_type = etype or 'create_camp' }, game_master = {
         get_ignore_start_requirements = function() return false end } },
         _log = require('lib.quiet_log').wrap(radiant.log.create_logger('v647cell')) }, { __index = Encounter })
   end
   local d0, n0 = _c.delivered, _c.cell_neutralized
   V647._cell_active = true
   local ok, err = pcall(function()
      for in_edge in pairs(V647._active) do
         check(mk(in_edge):check_requirement_met({}, 'number_active_check', { value = 2 }) == true, 'arm1 ' .. in_edge .. ': abandoned rule answers true')
      end
      check(_c.cell_neutralized > n0, 'arm1b: neutralized under cell provenance')
      -- A complete number_active rule is ACE's: 1 active admits, 2 active denies at value 1.
      local wait = mk('goblin_raider_camp', 'wait')
      local function arc(spawned, done)
         return { arc = { _sv = { ctx = { arc_encounters = { create_raider_camp = spawned, destroy_raider_stockpiles = done } } } } }
      end
      local full = { item = 'number_active', type = 'deny_if_greater_than', value = 1, start_node = 'create_raider_camp', end_node = 'destroy_raider_stockpiles' }
      check(wait:check_requirement_met(arc(1, 0), 'number_active_check', full) == true, 'arm2: complete rule admits 1 active')
      check(wait:check_requirement_met(arc(2, 0), 'number_active_check', full) == false, 'arm2b: complete rule denies 2 active')
      -- The abandoned shape on another node is not ours ('none' keeps the delegated path silent).
      check(mk('create_kobold_scout_camp'):check_requirement_met({}, 'number_active_check', { item = 'none', value = 2 }) == true, 'arm3: foreign node delegates')
   end)
   V647._cell_active = false
   check(ok, 'cell body: ' .. tostring(err))
   check(_c.delivered == d0, 'provenance: the cell never takes the receipt')
   log:always('V647CELL %s arms=6%s', #fails == 0 and 'PASS' or 'FAIL', #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end
V647._run_cell = _run_cell

function V647.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v647_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v647_fix', true) == false then
      log:always('PATCH v647_fix SKIPPED (kill switch mods.aoc.v647_fix=false)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v647_fix SKIPPED (ACE not present; the abandoned rule is an ACE mixinto)')
      return
   end
   local ok, n, notes = pcall(_install)
   if not ok then
      log:always('PATCH v647_fix SKIPPED err=%s', tostring(n))
      return
   end
   log:always('PATCH v647_fix INSTALLED (abandoned ACE number_active_check treated as absent on %d create_camp node(s)%s; ACE result unchanged; MP delegates to ACE)',
      n, (#notes > 0) and (' skipped=[' .. table.concat(notes, ', ') .. ']') or '')
   pcall(function() require('lib.perf_counters').register('v647', _c) end)
   if radiant.util.get_config('v647_cell', false) == true then
      local fired = false
      local function arm()
         if fired then return end
         fired = true
         local cok, cerr = pcall(_run_cell)
         V647._cell_active = false
         if not cok then log:always('V647CELL FAIL err=%s', tostring(cerr)) end
      end
      radiant.events.listen_once(radiant, 'aoc:benchmark:world_ready', arm)
      radiant.events.listen_once(radiant, 'radiant:new_game', arm)
      radiant.events.listen_once(radiant, 'radiant:game_loaded', arm)
   end
end

return V647
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 10efd25d
