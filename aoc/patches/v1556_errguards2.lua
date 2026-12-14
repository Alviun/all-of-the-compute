--[[
   Four more game and ACE errors from the voluntary diagnostics (error review 2026-12-11, batch 2), each ended by a
   narrow guard outside a pinned body with its own kill switch (default on); server, MPGate first. Every other call
   reaches the body unchanged; a pin that does not match leaves that body alone (SKIPPED with the reason).

   V-1556 v1556_fix  ACE's healing_lib.heal_target (ai/lib/healing_lib.lua:93-106) heals health whenever the patient's
          health is above 0, and heals guts only when it is 0. radiant.entities.modify_health asserts that guts are
          full before a heal (ace_entities.lua:134), so a patient with health left and guts below full stops the healer
          at the assert (c5250741) after the item was used. The healer picks such a patient for its missing guts
          (get_filter_guts_health_missing), so that case now takes the body's own guts branch (:101-104); every other
          call goes to the body.
   V-1559 v1559_fix  lib/building/mutation_utils.lua:1098-1106 add_hole asks the building service for the data of every
          structure the hole cuts (_get_datum :212-218); a structure deleted while the hole tool was open has none and
          building_service.lua:144 asserts "no data for bid" (9c565174). The hole is cut in the structures that still
          have data; when none has, nothing happens.
   V-1560 v1560_fix  components/building2/scaffolding/scaffolding_region.lua:54-69 activate(loading) asserts the
          region's building chunk (:61). A save whose chunk was gone before it was saved stops there on every load
          (6696f968). Such a region now activates without the chunk listeners (it has no chunk to follow); a region with
          its chunk goes to the body.
   V-1563 v1563_fix  ACE's game master Node (node.lua :335-360, mixed into Campaign, Arc, Encounter and GameMaster):
          can_start asserts the node's info (:336); a node whose file is gone (a removed mod's campaign) has none until
          the node list reaps it, and the campaign election stops (5cdef364). Such a node now cannot start.
          The other group (6ff5014a, node.lua:363 under arc.lua:352) comes from the game's WaitForNetWorthEncounter
          (:55-62): continue() makes a new persistent timer without destroying the running one when the encounter was
          not suspended (_remaining_time is 0), so an orphan keeps firing after the encounter is gone (V-762 is the same
          defect in WaitEncounter). continue() keeps a running timer; a check fired for an encounter node that is already
          destroyed (its _sv.ctx is nil) is ignored and reports done, instead of triggering the arc's next edge from a
          dead node. Unknown shapes go to the body.
]]

local MPGate = require 'lib.mp_gate'

local G = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1556'))

local _installed = false
local _c = { heal_guts = 0, hole_dropped = 0, hole_none = 0, scaffold_no_chunk = 0, node_no_info = 0,
             networth_kept = 0, networth_stale = 0, mp = 0, faults = 0,
             delivered_1556 = 0, delivered_1559 = 0, delivered_1560 = 0, delivered_1563 = 0 }
G.counters = _c
G._cell_active = false

G.PIN = {
   v1556 = { 'stonehearth_ace/ai/lib/healing_lib.lua', 93, 106, '10dd93b8:667' },
   v1559 = { 'stonehearth/lib/building/mutation_utils.lua', 1098, 1106, '6b773e2f:256' },
   v1560 = { 'stonehearth/components/building2/scaffolding/scaffolding_region.lua', 54, 69, '758a8bda:912' },
   v1563_can_start = { 'stonehearth_ace/services/server/game_master/controllers/node.lua', 335, 360, '4eeec641:990' },
   v1563_continue = { 'stonehearth/services/server/game_master/controllers/encounters/wait_for_net_worth_encounter.lua', 55, 62, 'a9993187:560' },
   v1563_check_ace = { 'stonehearth_ace/monkey_patches/ace_wait_for_net_worth_encounter.lua', 18, 28, '107ac2c8:548' },
   v1563_check_stock = { 'stonehearth/services/server/game_master/controllers/encounters/wait_for_net_worth_encounter.lua', 82, 91, '195af703:532' },
}

G._deps = {
   body_hash = function(fn) return require('patches.thought_icon_guard').body_hash(fn) end,
}

local function _pinned(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = G._deps.body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end
G._pinned = _pinned

local function _delivered(n, text, ...)
   if G._cell_active or _c['delivered_' .. n] ~= 0 then return end
   _c['delivered_' .. n] = 1
   local args = { ... }
   pcall(function() log:always('V' .. n .. ' DELIVERED #1 ' .. text, unpack(args)) end)
end

local function _mp()
   if MPGate.latched() then
      _c.mp = _c.mp + 1
      return true
   end
   return false
end

local function _either(fn, a, b)
   local ok, why = _pinned(fn, a)
   if ok then return 'ace' end
   if b and _pinned(fn, b) then return 'stock' end
   error('not the pinned body: ' .. tostring(why), 0)
end

------------------------------------------------------------------------------------------------------------ V-1556
function G.wrap_heal_target(orig)
   return function(healer, target, health, guts, ...)
      if not _mp() then
         local ok, down = pcall(function()
            return radiant.entities.get_health(target) > 0 and (radiant.entities.get_resource_percentage(target, 'guts') or 1) < 1
         end)
         if ok and down then
            _c.heal_guts = _c.heal_guts + 1
            _delivered(1556, 'a patient with health left and guts below full had its guts healed instead of the assert at ace_entities.lua:134')
            -- the body's guts branch (healing_lib.lua:101-104)
            local guts_healed = guts or 1
            if guts_healed ~= 0 then
               radiant.entities.modify_resource(target, 'guts', guts_healed)
            end
            return
         end
      end
      return orig(healer, target, health, guts, ...)
   end
end

function G.install_heal(L)
   assert(type(L) == 'table' and rawget(L, '_aoc_v1556') == nil, 'healing_lib missing or already patched')
   local ok, why = _pinned(rawget(L, 'heal_target'), G.PIN.v1556)
   assert(ok, 'heal_target is not the pinned body: ' .. tostring(why))
   rawset(L, '_aoc_v1556', true)
   L.heal_target = G.wrap_heal_target(rawget(L, 'heal_target'))
end

------------------------------------------------------------------------------------------------------------ V-1559
function G.wrap_add_hole(orig, has_data)
   return function(bids, hole_w, ...)
      if type(bids) == 'table' and not _mp() then
         local kept, dropped = {}, 0
         for bid, v in pairs(bids) do
            if has_data(bid) then kept[bid] = v else dropped = dropped + 1 end
         end
         if dropped > 0 then
            _c.hole_dropped = _c.hole_dropped + dropped
            _delivered(1559, 'a hole for %d structure(s) whose data was gone was left out instead of the assert "no data for bid"', dropped)
            if next(kept) == nil then
               _c.hole_none = _c.hole_none + 1
               return
            end
            return orig(kept, hole_w, ...)
         end
      end
      return orig(bids, hole_w, ...)
   end
end

function G.install_add_hole(M)
   assert(type(M) == 'table' and rawget(M, '_aoc_v1559') == nil, 'mutation_utils missing or already patched')
   local ok, why = _pinned(M.add_hole, G.PIN.v1559)
   assert(ok, 'add_hole is not the pinned body: ' .. tostring(why))
   rawset(M, '_aoc_v1559', true)
   M.add_hole = G.wrap_add_hole(M.add_hole, function(bid) return stonehearth.building:has_data(bid) end)
end

------------------------------------------------------------------------------------------------------------ V-1560
function G.wrap_scaffold_activate(orig)
   return function(self, loading, ...)
      if loading and type(self._sv) == 'table' and self._sv._building_chunk_entity == nil and not _mp() then
         _c.scaffold_no_chunk = _c.scaffold_no_chunk + 1
         _delivered(1560, 'a saved scaffolding region without its building chunk loaded without the chunk listeners instead of the assert at scaffolding_region.lua:61')
         -- the body's lines before the assert (:55-56)
         self._dst = self._entity:get_component('destination')
         self._chunk_c = self._entity:get_component('stonehearth:build2:chunk')
         return
      end
      return orig(self, loading, ...)
   end
end

function G.install_scaffold(C)
   assert(type(C) == 'table' and rawget(C, '_aoc_v1560') == nil, 'ScaffoldingRegion missing or already patched')
   local ok, why = _pinned(rawget(C, 'activate'), G.PIN.v1560)
   assert(ok, 'activate is not the pinned body: ' .. tostring(why))
   rawset(C, '_aoc_v1560', true)
   C.activate = G.wrap_scaffold_activate(rawget(C, 'activate'))
end

------------------------------------------------------------------------------------------------------------ V-1563
function G.wrap_can_start(orig)
   return function(self, ctx, ...)
      if type(self._sv) == 'table' and self._sv._info == nil and not _mp() then
         _c.node_no_info = _c.node_no_info + 1
         _delivered(1563, 'a game master node whose file is gone could not start instead of the assert at node.lua:336')
         return false
      end
      return orig(self, ctx, ...)
   end
end

-- 'live' | 'destroyed' | 'unknown' for the encounter node a script belongs to; never calls the asserting get_ctx
function G._encounter_state(script)
   local ok, state = pcall(function()
      local ctx = script._sv.ctx
      if type(ctx) ~= 'table' then return 'unknown' end
      local enc = ctx.encounter
      if enc == nil then return 'unknown' end
      local esv = enc._sv
      if type(esv) ~= 'table' then return 'unknown' end
      return esv.ctx == nil and 'destroyed' or 'live'
   end)
   return ok and state or 'unknown'
end

function G.wrap_networth_continue(orig)
   return function(self, ...)
      if type(self._sv) == 'table' and self._sv.timer ~= nil and not _mp() then
         _c.networth_kept = _c.networth_kept + 1
         _delivered(1563, 'a net worth wait that was not suspended kept its running timer instead of making an orphan')
         return
      end
      return orig(self, ...)
   end
end

function G.wrap_networth_check(orig)
   return function(self, ...)
      if not _mp() and G._encounter_state(self) == 'destroyed' then
         _c.networth_stale = _c.networth_stale + 1
         _delivered(1563, 'a net worth check fired for an encounter that was already gone was ignored instead of the assert at node.lua:363')
         return true
      end
      return orig(self, ...)
   end
end

-- Node itself (Encounter:can_start calls Node.can_start through the module table, encounter.lua:94-106) and the classes
-- radiant.mixin copied Node's can_start into; a class with a can_start of its own keeps it
local NODE_PATH = 'stonehearth.services.server.game_master.controllers.node'
local NODE_CLASSES = {
   'stonehearth.services.server.game_master.controllers.campaign',
   'stonehearth.services.server.game_master.controllers.arc',
   'stonehearth.services.server.game_master.controllers.encounter',
   'stonehearth.services.server.game_master.controllers.game_master',
}

function G.install_node(node, classes)
   assert(type(node) == 'table', 'Node missing')
   local done, own = 0, 0
   if rawget(node, '_aoc_v1563') == nil then
      local ok, why = _pinned(rawget(node, 'can_start'), G.PIN.v1563_can_start)
      assert(ok, 'Node.can_start is not the pinned body: ' .. tostring(why))
      rawset(node, '_aoc_v1563', true)
      node.can_start = G.wrap_can_start(rawget(node, 'can_start'))
      done = done + 1
   end
   for _, C in ipairs(classes) do
      assert(type(C) == 'table', 'node class missing')
      if rawget(C, '_aoc_v1563') == nil then
         rawset(C, '_aoc_v1563', true)
         if _pinned(rawget(C, 'can_start'), G.PIN.v1563_can_start) then
            C.can_start = G.wrap_can_start(rawget(C, 'can_start'))
            done = done + 1
         else
            own = own + 1
         end
      end
   end
   return done, own
end

function G.install_networth(W)
   assert(type(W) == 'table' and rawget(W, '_aoc_v1563') == nil, 'WaitForNetWorthEncounter missing or already patched')
   local ok, why = _pinned(rawget(W, 'continue'), G.PIN.v1563_continue)
   assert(ok, 'continue is not the pinned body: ' .. tostring(why))
   local which = _either(rawget(W, '_check_net_worth'), G.PIN.v1563_check_ace, G.PIN.v1563_check_stock)
   rawset(W, '_aoc_v1563', true)
   W.continue = G.wrap_networth_continue(rawget(W, 'continue'))
   W._check_net_worth = G.wrap_networth_check(rawget(W, '_check_net_worth'))
   return which
end

---------------------------------------------------------------------------------------------------------- install
local KEYS = { 'v1556_fix', 'v1559_fix', 'v1560_fix', 'v1563_fix' }

local function _one(key, what, fn)
   if radiant.util.get_config(key, true) == false then
      log:always('PATCH %s SKIPPED (kill switch mods.aoc.%s=false)', key, key)
      return
   end
   local ok, err = pcall(fn)
   if ok then
      log:always('PATCH %s INSTALLED (%s%s)', key, what, err and ('; ' .. tostring(err)) or '')
   else
      log:always('PATCH %s SKIPPED err=%s', key, tostring(err))
   end
end

local function _req(path) return radiant.mods.require(path) end

function G.state()
   local s = {}
   for k, v in pairs(_c) do s[k] = v end
   return s
end

function G._reset()
   _installed = false
   for k in pairs(_c) do _c[k] = 0 end
end

function G.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      for _, key in ipairs(KEYS) do log:always('PATCH %s SKIPPED (patches disabled -- baseline mode)', key) end
      return
   end
   if radiant.util.get_config('v1556_fix', true) ~= false and rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v1556_fix SKIPPED (ACE not present)')   -- the game's own heals never call modify_health this way
   else
      _one('v1556_fix', 'a patient with health left and guts below full has its guts healed instead of an assert', function()
         G.install_heal(_req('stonehearth_ace.ai.lib.healing_lib'))
      end)
   end
   _one('v1559_fix', 'a hole is not cut in a structure whose data is gone instead of an assert', function()
      G.install_add_hole(_req('stonehearth.lib.building.mutation_utils'))
   end)
   _one('v1560_fix', 'a saved scaffolding region without its building chunk loads without an assert', function()
      G.install_scaffold(_req('stonehearth.components.building2.scaffolding.scaffolding_region'))
   end)
   if radiant.util.get_config('v1563_fix', true) ~= false and rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v1563_fix SKIPPED (ACE not present)')   -- the game's own node has no info copy to miss
   else
      _one('v1563_fix', 'a game master node without its file cannot start, and a net worth wait keeps one timer', function()
         local classes = {}
         for _, p in ipairs(NODE_CLASSES) do classes[#classes + 1] = _req(p) end
         local n, own = G.install_node(_req(NODE_PATH), classes)
         local which = G.install_networth(_req('stonehearth.services.server.game_master.controllers.encounters.wait_for_net_worth_encounter'))
         return string.format('Node and %d class copies, %d class(es) with their own can_start; net worth check body: %s', n - 1, own, which)
      end)
   end
   pcall(function() require('lib.perf_counters').register('v1556', _c) end)
end

return G
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7595211d
