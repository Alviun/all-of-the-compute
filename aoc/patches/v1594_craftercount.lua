--[[
   V-1594 A crafting order whose saved crafter count outlived its crafter list gets the count of its list back (gate
   v1594_fix, default on; kill switch mods.aoc.v1594_fix=false; server; ACE only; lib.mp_gate first: a session latched
   as multiplayer keeps ACE's count).

   ACE keeps, per order, a list of the crafters working on it (curr_crafters) and their number (curr_crafter_count);
   _add_curr_crafter and _remove_curr_crafter change both together (ace_craft_order.lua:127-155). On activate the
   list is rebuilt from the saved one but the count is kept as saved (:41-80). An order whose list comes back shorter
   than its count, for example empty with a count of 1, counts as taken: conditions_fulfilled (:550-570) subtracts the
   phantom crafter from what is still to make, and the order list moves on to the next order before it even checks the
   ingredients (ace_craft_order_list.lua:759-791). A Make 1 or Maintain 1 order then waits for good (Codex G-1447:
   100/100 passed over with ACE's real methods and that state; no local save carries it).

   Fix: after ACE's activate an order whose count is larger than its list is noted (only phantom crafters are taken
   away; a count below its list is left as ACE has it); after the load (radiant:game_loaded,
   and a check every CHECK_S seconds while one is noted) the count becomes the list's length, but only when no crafter
   of the order's player outside the list names the order as its current one (stonehearth:crafter's curr_order):
   such a crafter may still be working, and then the order stays as ACE has it. Crafters are compared by entity id (the
   game hands out a new Entity object for the same entity). One bounded `V1594 DELIVERED #1`.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1594'))
local _installed = false
local _pending = setmetatable({}, { __mode = 'k' })   -- order -> true while its count waits for the check
local _timer = nil
local _c = { noted = 0, fixed = 0, kept = 0, checks = 0, faults = 0, mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V.CHECK_S = 10
V.CLASS = 'stonehearth.components.workshop.craft_order'

V._deps = {
   citizens = function(player_id)
      local pop = stonehearth.population:get_population(player_id)
      local out = {}
      if pop then
         for _, c in pop:get_citizens():each() do out[#out + 1] = c end
      end
      return out
   end,
   timer = function(name, ms, fn) return radiant.set_realtime_interval(name, ms, fn) end,
}

local function _consistent(sv)
   return type(sv) == 'table' and type(sv.curr_crafters) == 'table' and type(sv.curr_crafter_count) == 'number'
end

-- an order whose count is larger than its list (phantom crafters), noted after ACE's activate
function V.note(order)
   local sv = order and order._sv
   if not _consistent(sv) then return end
   if sv.curr_crafter_count <= #sv.curr_crafters then return end
   if not _pending[order] then
      _pending[order] = true
      _c.noted = _c.noted + 1
   end
   if not _timer then
      _timer = V._deps.timer('aoc v1594 check', V.CHECK_S * 1000, function() pcall(V.check) end)
   end
end

-- every noted order: the count of its list, unless a crafter outside the list names it as its current order
function V.check()
   _c.checks = _c.checks + 1
   if MPGate.latched() then
      _c.mp = _c.mp + 1
      for order in pairs(_pending) do _pending[order] = nil end
      return
   end
   for order in pairs(_pending) do
      _pending[order] = nil
      local ok = pcall(function()
         local sv = order._sv
         if not _consistent(sv) or sv.curr_crafter_count <= #sv.curr_crafters then return end
         local listed = {}
         for _, crafter in ipairs(sv.curr_crafters) do
            if crafter and crafter.is_valid and crafter:is_valid() then listed[crafter:get_id()] = true end
         end
         local outside = false
         for _, citizen in ipairs(V._deps.citizens(sv.player_id)) do
            if citizen and citizen:is_valid() and not listed[citizen:get_id()] then
               local cc = citizen:get_component('stonehearth:crafter')
               local cur = cc and cc._sv and cc._sv.curr_order
               if cur ~= nil and rawequal(cur, order) then
                  outside = true
                  break
               end
            end
         end
         if outside then
            _c.kept = _c.kept + 1
            return
         end
         sv.curr_crafter_count = #sv.curr_crafters
         order.__saved_variables:mark_changed()
         _c.fixed = _c.fixed + 1
         if _c.delivered == 0 and not V._cell_active then
            _c.delivered = 1
            pcall(function() log:always('V1594 DELIVERED #1 a crafting order got the crafter count of its list back') end)
         end
      end)
      if not ok then _c.faults = _c.faults + 1 end
   end
   if next(_pending) == nil and _timer then
      pcall(function() _timer:destroy() end)
      _timer = nil
   end
end

function V._wrap(orig)
   return function(self, ...)
      local r = { orig(self, ...) }
      if not MPGate.latched() and not pcall(V.note, self) then _c.faults = _c.faults + 1 end
      return unpack(r, 1, table.maxn(r))
   end
end

function V.state()
   local n = 0
   for _ in pairs(_pending) do n = n + 1 end
   return { noted = _c.noted, fixed = _c.fixed, kept = _c.kept, checks = _c.checks, faults = _c.faults, mp = _c.mp,
            pending = n, delivered = _c.delivered }
end

function V._install(C)
   assert(type(C) == 'table', 'CraftOrder missing')
   assert(rawget(C, '_aoc_v1594') == nil, 'already patched')
   assert(type(C.activate) == 'function' and type(C._add_curr_crafter) == 'function' and type(C._remove_curr_crafter) == 'function',
      'not ACE\'s multi-crafter order (activate, _add_curr_crafter, _remove_curr_crafter)')
   C._aoc_v1594 = true
   C.activate = V._wrap(C.activate)
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1594_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1594_fix', true) == false then
      log:always('PATCH v1594_fix SKIPPED (kill switch mods.aoc.v1594_fix=false)')
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.require(V.CLASS)) end)
   if not ok then
      log:always('PATCH v1594_fix SKIPPED (%s)', tostring(err))
      return
   end
   radiant.events.listen(radiant, 'radiant:game_loaded', function() pcall(V.check) end)
   pcall(function() require('lib.perf_counters').register('v1594', _c) end)
   log:always('PATCH v1594_fix INSTALLED (a crafting order whose saved crafter count outlived its list gets the count of its list back after the load, unless a crafter outside the list still names it)')
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 706a8c5e
