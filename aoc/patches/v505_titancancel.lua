--[[
   V-505 (gate v505_fix, default ON, SP-only via lib.mp_gate; kill switch
   mods.aoc.v505_fix=false).

   Stock WaitForRequirementsMetEncounter:_create_cancellation_listener
   (wait_for_requirements_met_encounter.lua:76-86) registers the node's
   cancellation_event on the player's PopulationFaction. The real Titan
   summon (TownCallHandler.summon_titan :86-87) triggers
   'stonehearth:summon_titan' on the player's GameMaster, and radiant event
   dispatch is sender-bound, so the two Titan waiters (OldKhan
   wait_for_titan_summoner_placed, Amberstone 56_wait_for_titan_arbalest_placed)
   never see the cancel: a summon before the next 5-minute poll leaves the
   waiter alive and a later placement check can still show its instruction.

   Form: exact replica of :76-86 whose ONLY change is the sender for that
   one known event -- the same player's GameMaster. Every other
   cancellation_event (three tier-2 cancellers) stays on PopulationFaction.
   Callback body and cleanup are unchanged.

   A load runs the same helper from restore() (:34-36). When the player has no GameMaster at that moment the helper
   keeps the stock sender and marks the instance (a runtime field, never saved); the wrapper on activate() (:28-32)
   then moves the listener to the GameMaster before the stock body starts the interval. The stock handle is destroyed
   first; if that fails it stays the only listener. Still no GameMaster at activate: the stock listener stays and
   nothing is claimed for that waiter.

   The bounded receipt is written when a listener on the GameMaster has ended a waiter and its node is removed, not
   when the listener is bound. A cell's waiters (the cell's own calls, or a waiter saved with the cell's marker) are
   booked in the cell_ counters and never spend it.
]]

local V505 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v505'))
local _installed = false
local _c = { listeners = 0, titan_bound = 0, stock_bound = 0, no_gm = 0, rebound = 0, unresolved = 0, cancelled = 0,
             cell_listeners = 0, cell_titan_bound = 0, cell_stock_bound = 0, cell_no_gm = 0, cell_rebound = 0,
             cell_unresolved = 0, cell_cancelled = 0, err = 0 }
V505.counters = _c
-- Raised by a cell around its own calls.
V505._in_cell = false

local TITAN_EVENT = 'stonehearth:summon_titan'
local WRM_PATH = 'stonehearth.services.server.game_master.controllers.encounters.wait_for_requirements_met_encounter'
local WRM_FILE = 'encounters/wait_for_requirements_met_encounter.lua'

-- { file tail, first line, last line, body hash }: the helper and activate are replaced or wrapped, the rest is what
-- the replica and the rebind call into.
V505.PINS = {
   { '_create_cancellation_listener', { WRM_FILE, 76, 86, 'cbe480f8:958' } },
   { 'activate', { WRM_FILE, 28, 32, '205fcf6a:175' } },
   { 'restore', { WRM_FILE, 34, 36, 'bb96e83e:120' } },
   { '_start_interval', { WRM_FILE, 68, 74, 'c95a0a91:478' } },
   { 'stop', { WRM_FILE, 88, 94, '8b3116a5:208' } },
   { '_destroy_node', { WRM_FILE, 140, 144, 'bff2f04b:382' } },
}
V505.PIN_GET_GAME_MASTER = { 'game_master/game_master_service.lua', 55, 57, '6e053865:158' }
-- the producer: it triggers the event on the GameMaster (:86-87)
V505.PIN_SUMMON = { 'call_handlers/town_call_handler.lua', 72, 103, '62784e77:2184' }

-- Seam for the cell: sender resolution.
V505._deps = {
   game_master = function(player_id) return stonehearth.game_master:get_game_master(player_id) end,
   population = function(player_id) return stonehearth.population:get_population(player_id) end,
}

local function _matches(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

local function _book(name, cell)
   local k = cell and ('cell_' .. name) or name
   _c[k] = _c[k] + 1
end

-- A waiter's traffic is the cell's when the cell is calling, or when the waiter carries the cell's saved marker.
local function _is_cell(self)
   return V505._in_cell or (type(self._sv) == 'table' and self._sv._aoc_v505_cell == true)
end

local function _cancelled_on_gm(cell)
   _book('cancelled', cell)
   if not cell and _c.cancelled == 1 then
      log:always('V505 DELIVERED #1 a Titan summon ended the waiter for the summoner\'s placement instruction (stock listened on PopulationFaction and kept it waiting)')
   end
end

-- activate() of a waiter whose restore found no GameMaster: one more lookup before the interval starts.
local function _rebind(self, stock_helper)
   local sv = self._sv
   local info = sv and sv._info
   if not (info and info.cancellation_event == TITAN_EVENT and sv.ctx) then
      self._aoc_v505_pending = nil
      return
   end
   local cell = _is_cell(self)
   if V505._deps.game_master(sv.ctx.player_id) == nil then
      _book('unresolved', cell)
      return
   end
   local handle = self._cancellation_listener
   if handle then
      -- a throw leaves the stock handle as the only listener
      handle:destroy()
      self._cancellation_listener = nil
   end
   local ok, err = pcall(self._create_cancellation_listener, self)
   if not ok then
      -- never without a listener: the stock body binds the stock sender again
      if self._cancellation_listener == nil then pcall(stock_helper, self) end
      error(err, 0)
   end
   _book('rebound', cell)
end

local function _install()
   local WRM = radiant.mods.require(WRM_PATH)
   assert(type(WRM) == 'table', 'WaitForRequirementsMetEncounter missing')
   assert(rawget(WRM, '_aoc_v505') == nil, 'already patched')
   for _, p in ipairs(V505.PINS) do
      local ok, why = _matches(WRM[p[1]], p[2])
      assert(ok, p[1] .. ' is not the pinned stock body: ' .. tostring(why))
   end
   assert(type(stonehearth.game_master) == 'table', 'game_master service missing')
   local okg, whyg = _matches(stonehearth.game_master.get_game_master, V505.PIN_GET_GAME_MASTER)
   assert(okg, 'get_game_master is not the pinned stock body: ' .. tostring(whyg))
   local TCH = radiant.mods.require('stonehearth.call_handlers.town_call_handler')
   local oks, whys = _matches(type(TCH) == 'table' and TCH.summon_titan or nil, V505.PIN_SUMMON)
   assert(oks, 'TownCallHandler.summon_titan is not the pinned stock body: ' .. tostring(whys))
   local old = WRM._create_cancellation_listener
   local old_activate = WRM.activate
   local MPG = require 'lib.mp_gate'
   WRM._aoc_v505 = true
   WRM._aoc_v505_old = old
   WRM._aoc_v505_old_activate = old_activate

   -- Exact replica of :76-86; the ONLY change is the sender for the Titan event.
   WRM._create_cancellation_listener = function(self)
      if MPG.latched() then return old(self) end   -- SP-only
      if self._sv._info and self._sv._info.cancellation_event then
         local event = self._sv._info.cancellation_event
         local cell = _is_cell(self)
         local sender
         local on_gm = false
         if event == TITAN_EVENT then
            sender = V505._deps.game_master(self._sv.ctx.player_id)
            if sender ~= nil then
               on_gm = true
               self._aoc_v505_pending = nil
               _book('titan_bound', cell)
            else
               -- No game master for this player: stock sender, stock outcome; activate looks once more.
               self._aoc_v505_pending = true
               _book('no_gm', cell)
               sender = V505._deps.population(self._sv.ctx.player_id)
            end
         else
            _book('stock_bound', cell)
            sender = V505._deps.population(self._sv.ctx.player_id)
         end
         _book('listeners', cell)
         self._cancellation_listener = radiant.events.listen_once(sender, event, function(e)
            -- read before the node goes: its saved fields do not outlive it
            local as_cell = cell or V505._in_cell
            self._sv._cancellation_event_happened = true
            log:info('WaitForRequirementsMetEncounter has ben cancelled via event')
            self._cancellation_listener = nil
            self:_destroy_node()
            if on_gm then _cancelled_on_gm(as_cell) end
         end)
      end
   end

   WRM.activate = function(self, ...)
      if MPG.latched() then return old_activate(self, ...) end   -- SP-only
      if self._aoc_v505_pending then
         local ok, err = pcall(_rebind, self, old)
         if not ok then
            _c.err = _c.err + 1
            if _c.err == 1 then
               log:always('V505 the listener of a restored Titan waiter could not be moved to the GameMaster: %s', tostring(err))
            end
         end
      end
      return old_activate(self, ...)
   end
end

-- V505CELL (gate v505_cell), in either leg; the fix leg runs the installed replica, the control leg (kill switch)
-- the stock body through the same class slot. The senders are the village's real GameMaster and PopulationFaction
-- (the stock body resolves the population itself, so a stand-in sender would never reach it).
--   V505CELL    stand-in waiters (a table carrying the class, _destroy_node counted) through the live
--               _create_cancellation_listener, real radiant events on the real senders.
--   V505REAL    the real OldKhan Titan waiter: a real Encounter node made from its shipped JSON, its own script
--               controller, a real node context and the encounter's own start; the summon event is triggered on the
--               GameMaster exactly as TownCallHandler.summon_titan :86-87 does.
--   V505REBIND  the same real waiter through the load lifecycle: its runtime handles are dropped the way a load
--               drops them (its own stop), then the class's own restore and activate run on the same controller.
--               a: the GameMaster answers at restore. Fix leg only, with the lookup (the module's seam) staged for
--               the call: b: no GameMaster at restore, one at activate; c: none at either.
local PLAYER = 'player_1'
local OTHER_EVENT = 'aoc:v505:cell_other_cancel'
local TITAN_WAITER = '/stonehearth/data/gm/campaigns/orc_war/arcs/trigger/old_khan/encounters/wait_for_titan_summoner_placed.json'
-- the node name of the waiter tools/cells/v505save.ps1 leaves in its save (aoc:drive_v1960 v505_save_setup)
local SAVED_NODE = 'aoc_v505_saved'

local function _pinned(fn, file, lo, hi)
   if type(fn) ~= 'function' then return false end
   local d = debug.getinfo(fn, 'S')
   return d.short_src:find(file, 1, true) ~= nil and d.linedefined == lo and d.lastlinedefined == hi
end

-- Runs the cell's own calls with the cell flag up; the module books them in the cell_ counters. Returns what moved.
local function _with_cell(fn)
   local snap = {}
   for k, v in pairs(_c) do snap[k] = v end
   V505._in_cell = true
   local ok, err = pcall(fn)
   V505._in_cell = false
   local moved = {}
   for k, v in pairs(snap) do moved[k] = _c[k] - v end
   return ok, err, moved
end

local function _product_moved(moved)
   return moved.listeners + moved.titan_bound + moved.stock_bound + moved.no_gm + moved.rebound + moved.unresolved + moved.cancelled
end

-- The cell fires the real summon event on the real GameMaster: only in a world whose game master never started a
-- campaign (the harness village), where no real waiter can hear it, and not in a world that holds the save cell's
-- waiter (tools/cells/v505load.ps1 judges that one).
local function _senders()
   local gm = stonehearth.game_master:get_game_master(PLAYER)
   local pop = stonehearth.population:get_population(PLAYER)
   assert(gm ~= nil and pop ~= nil, 'no game master or population for ' .. PLAYER)
   assert(gm._sv._campaign_mgr == nil, 'the game master has campaigns: a real waiter could hear the summon event')
   for _, n in ipairs(gm._sv.child_nodes or {}) do
      assert(not (type(n) == 'table' and type(n._sv) == 'table' and n._sv.node_name == SAVED_NODE),
         'the save cell\'s waiter is in this world: the summon event would end it')
   end
   return gm, pop
end

local function _run_cell(fix)
   local WRM = radiant.mods.require(WRM_PATH)
   if fix then
      assert(rawget(WRM, '_aoc_v505') == true, 'cell requires the fix installed')
   end
   local fails = {}
   local function check(cond, name) if not cond then fails[#fails + 1] = name end end
   local saved = V505._deps
   local ok, err, moved = _with_cell(function()
      local gm, pop = _senders()
      local function mk(event)
         local s = setmetatable({ _sv = { _info = { cancellation_event = event }, ctx = { player_id = PLAYER } }, destroyed = 0 }, { __index = WRM })
         s._destroy_node = function(self) self.destroyed = self.destroyed + 1 end
         return s
      end
      if not fix then
         -- Control: the same waiters through the stock body (:76-86 listens on PopulationFaction for every event).
         check(rawget(WRM, '_aoc_v505') == nil and _pinned(WRM._create_cancellation_listener, 'wait_for_requirements_met_encounter', 76, 86),
            'c0: the class slot is the stock body, no replica')
         local a = mk(TITAN_EVENT)
         a:_create_cancellation_listener()
         radiant.events.trigger(gm, TITAN_EVENT)
         check(a.destroyed == 0 and a._cancellation_listener ~= nil,
            'c1a: a summon on the GameMaster (the real producer\'s sender) does not cancel the titan waiter -- the defect')
         radiant.events.trigger(pop, TITAN_EVENT)
         check(a.destroyed == 1 and a._sv._cancellation_event_happened == true and a._cancellation_listener == nil,
            'c1b: the stock listener sits on PopulationFaction (positive control)')
         local b = mk(OTHER_EVENT)
         b:_create_cancellation_listener()
         radiant.events.trigger(gm, OTHER_EVENT)
         check(b.destroyed == 0, 'c2a: other events are not heard on the GameMaster')
         radiant.events.trigger(pop, OTHER_EVENT)
         check(b.destroyed == 1, 'c2b: other events cancel on PopulationFaction')
         local c = mk(nil)
         c:_create_cancellation_listener()
         check(c._cancellation_listener == nil, 'c3: no cancellation_event -> no listener')
         local d = mk(TITAN_EVENT)
         d:_create_cancellation_listener()
         d:stop()
         radiant.events.trigger(pop, TITAN_EVENT)
         check(d.destroyed == 0 and d._cancellation_listener == nil, 'c4: stop removes the listener before any cancel')
         return
      end
      -- Arm 1: titan event binds to the game master and fires there.
      local a = mk(TITAN_EVENT)
      a:_create_cancellation_listener()
      radiant.events.trigger(pop, TITAN_EVENT)
      check(a.destroyed == 0, 'arm1a: a summon on PopulationFaction does not cancel the titan waiter')
      radiant.events.trigger(gm, TITAN_EVENT)
      check(a.destroyed == 1 and a._sv._cancellation_event_happened == true and a._cancellation_listener == nil,
         'arm1b: a summon on the GameMaster cancels exactly once')
      -- Arm 2: any other event stays on PopulationFaction.
      local b = mk(OTHER_EVENT)
      b:_create_cancellation_listener()
      radiant.events.trigger(gm, OTHER_EVENT)
      check(b.destroyed == 0, 'arm2a: other events do not move to the GameMaster')
      radiant.events.trigger(pop, OTHER_EVENT)
      check(b.destroyed == 1, 'arm2b: other events still cancel on PopulationFaction')
      -- Arm 3: no cancellation_event -> no listener (stock).
      local c = mk(nil)
      c:_create_cancellation_listener()
      check(c._cancellation_listener == nil, 'arm3: no cancellation_event -> no listener')
      -- Arm 4: stop destroys the live listener (stock stop untouched).
      local d = mk(TITAN_EVENT)
      d:_create_cancellation_listener()
      d:stop()
      radiant.events.trigger(gm, TITAN_EVENT)
      check(d.destroyed == 0 and d._cancellation_listener == nil, 'arm4: stop removes the listener before any cancel')
      -- Arm 5: missing game master -> stock sender (the lookup is the module's seam; the population is real).
      V505._deps = { game_master = function() return nil end, population = saved.population }
      local e = mk(TITAN_EVENT)
      e:_create_cancellation_listener()
      V505._deps = saved
      radiant.events.trigger(pop, TITAN_EVENT)
      check(e.destroyed == 1, 'arm5: without a GameMaster the stock sender is used')
   end)
   V505._deps = saved
   if not ok then fails[#fails + 1] = 'kast: ' .. tostring(err) end
   if fix then
      -- Arm 6: the cell's two titan bindings and its one cancel on the GameMaster are booked as its own; the product
      -- counters and the bounded receipt stay untouched.
      check(_product_moved(moved) == 0 and moved.cell_titan_bound == 2 and moved.cell_cancelled == 1,
         string.format('arm6: cell traffic off the product receipt (titan_bound=+%d cell_titan_bound=+%d)', moved.titan_bound or -1, moved.cell_titan_bound or -1))
   end
   log:always('V505CELL %s arms=%d mode=%s listeners=+%d cell_titan_bound=+%d stock_bound=+%d no_gm=+%d%s',
      #fails == 0 and 'PASS' or 'FAIL', fix and 6 or 5, fix and 'fix' or 'control',
      moved.cell_listeners or 0, moved.cell_titan_bound or 0, moved.cell_stock_bound or 0, moved.cell_no_gm or 0,
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

local function _run_real(fix)
   local f = { wrapped = -1, script = -1, listening = -1, interval = -1, gm_cancelled = -1, pop_cancelled = -1, node_gone = -1 }
   local node, GML
   local ok, err, moved = _with_cell(function()
      local WRM = radiant.mods.require(WRM_PATH)
      GML = radiant.mods.require('stonehearth.lib.game_master.game_master_lib')
      f.wrapped = rawget(WRM, '_aoc_v505') == true and 1 or 0
      local gm, pop = _senders()
      -- The shipped node: Encounter:create loads the JSON and makes the script controller its encounter_type names.
      node = radiant.create_controller('stonehearth:game_master:encounter', TITAN_WAITER, gm)
      local info = node._sv._info and node._sv._info.wait_for_requirements_met_info
      assert(type(info) == 'table' and info.cancellation_event == TITAN_EVENT, 'the encounter data is not the Titan waiter')
      local script = node._sv.script
      assert(type(script) == 'table' and type(script.start) == 'function', 'the encounter made no script controller')
      -- 1 when the live controller resolves the class slot the fix owns
      f.script = (script._create_cancellation_listener == WRM._create_cancellation_listener) and 1 or 0
      -- What Arc:_start_encounter does (arc.lua:389-407), without an arc: the arc on the context is a stand-in
      -- reached by raw lookup, so nothing unserializable enters the context's saved fields.
      local ctx = GML.create_context('aoc_v505_cell', node, nil)
      ctx.player_id = PLAYER
      ctx.encounter = node
      ctx.encounter_name = 'aoc_v505_cell'
      rawset(ctx, 'arc', { trigger_next_encounter = function() end })
      node:start(ctx)
      f.listening = script._cancellation_listener ~= nil and 1 or 0
      f.interval = script._timer ~= nil and 1 or 0
      radiant.events.trigger(gm, TITAN_EVENT)
      f.gm_cancelled = (script._cancellation_listener == nil and script._timer == nil) and 1 or 0
      if f.gm_cancelled == 0 then
         radiant.events.trigger(pop, TITAN_EVENT)
         f.pop_cancelled = (script._cancellation_listener == nil and script._timer == nil) and 1 or 0
      end
      f.node_gone = (node._sv.ctx == nil) and 1 or 0
   end)
   -- A waiter that is still alive is taken down the way its own cancel would.
   if node then
      pcall(function()
         if node._sv.ctx ~= nil or node._sv.script ~= nil then GML.destroy_node(node, nil) end
      end)
   end
   local pass
   if not ok then
      pass = false
   elseif fix then
      -- the producer's event cancels the waiter: listener and 5-minute interval gone, node destroyed
      pass = f.wrapped == 1 and f.listening == 1 and f.interval == 1 and f.gm_cancelled == 1 and f.node_gone == 1
         and _product_moved(moved) == 0 and moved.cell_titan_bound == 1 and moved.cell_cancelled == 1
   else
      -- stock: the producer's event leaves the waiter alive (the defect); the same event on PopulationFaction ends it
      pass = f.wrapped == 0 and f.listening == 1 and f.interval == 1 and f.gm_cancelled == 0 and f.pop_cancelled == 1
         and f.node_gone == 1
   end
   log:always('V505REAL %s mode=%s listening=%d interval=%d gm_cancelled=%d pop_cancelled=%d node_gone=%d wrapped=%d script=%d titan_bound=+%d cell_titan_bound=+%d err=[%s]',
      pass and 'PASS' or 'FAIL', fix and 'fix' or 'control', f.listening, f.interval, f.gm_cancelled, f.pop_cancelled,
      f.node_gone, f.wrapped, f.script, moved.titan_bound or 0, moved.cell_titan_bound or 0, ok and '' or tostring(err))
end

local function _run_rebind(fix)
   local f = { wrapped = -1, direct = -1, pop_ended = -1, pending = -1, moved = -1, pop_dead = -1, rebound = -1, kept = -1, stock = -1, gone = 0 }
   local nodes, GML = {}, nil
   local saved = V505._deps
   local ok, err, moved = _with_cell(function()
      local WRM = radiant.mods.require(WRM_PATH)
      GML = radiant.mods.require('stonehearth.lib.game_master.game_master_lib')
      f.wrapped = rawget(WRM, '_aoc_v505') == true and 1 or 0
      local gm, pop = _senders()
      local no_gm = { game_master = function() return nil end, population = saved.population }
      -- a started waiter (as V505REAL makes it) with its listener and interval dropped: what a load hands to restore
      local function loaded_waiter()
         local node = radiant.create_controller('stonehearth:game_master:encounter', TITAN_WAITER, gm)
         nodes[#nodes + 1] = node
         local info = node._sv._info and node._sv._info.wait_for_requirements_met_info
         assert(type(info) == 'table' and info.cancellation_event == TITAN_EVENT, 'the encounter data is not the Titan waiter')
         local script = node._sv.script
         assert(type(script) == 'table' and type(script.restore) == 'function' and type(script.activate) == 'function',
            'the encounter made no script controller')
         local ctx = GML.create_context('aoc_v505_cell', node, nil)
         ctx.player_id = PLAYER
         ctx.encounter = node
         ctx.encounter_name = 'aoc_v505_cell'
         rawset(ctx, 'arc', { trigger_next_encounter = function() end })
         node:start(ctx)
         script:stop()
         assert(script._cancellation_listener == nil and script._timer == nil, 'stop left a listener or an interval')
         return node, script
      end
      local function ended(script) return script._cancellation_listener == nil and script._timer == nil end
      local function running(script) return script._cancellation_listener ~= nil and script._timer ~= nil end
      local function count_gone(node) if node._sv.ctx == nil then f.gone = f.gone + 1 end end

      -- a: the GameMaster answers at restore
      local node, script = loaded_waiter()
      script:restore()
      script:activate()
      assert(running(script), 'restore and activate left no listener or no interval')
      radiant.events.trigger(gm, TITAN_EVENT)
      f.direct = ended(script) and 1 or 0
      if f.direct == 0 then
         radiant.events.trigger(pop, TITAN_EVENT)
         f.pop_ended = ended(script) and 1 or 0
      end
      count_gone(node)
      if not fix then return end

      -- b: no GameMaster at restore, one at activate
      node, script = loaded_waiter()
      V505._deps = no_gm
      script:restore()
      V505._deps = saved
      f.pending = (script._aoc_v505_pending == true and script._cancellation_listener ~= nil) and 1 or 0
      script:activate()
      f.moved = (script._aoc_v505_pending == nil and running(script)) and 1 or 0
      radiant.events.trigger(pop, TITAN_EVENT)
      -- the stock handle was destroyed: PopulationFaction no longer ends the waiter
      f.pop_dead = running(script) and 1 or 0
      radiant.events.trigger(gm, TITAN_EVENT)
      f.rebound = ended(script) and 1 or 0
      count_gone(node)

      -- c: no GameMaster at restore or at activate: the stock listener stays
      node, script = loaded_waiter()
      V505._deps = no_gm
      script:restore()
      script:activate()
      V505._deps = saved
      f.kept = (script._aoc_v505_pending == true and running(script)) and 1 or 0
      radiant.events.trigger(gm, TITAN_EVENT)
      local survived = running(script)
      radiant.events.trigger(pop, TITAN_EVENT)
      f.stock = (survived and ended(script)) and 1 or 0
      count_gone(node)
   end)
   V505._deps = saved
   for _, node in ipairs(nodes) do
      pcall(function()
         if node._sv.ctx ~= nil or node._sv.script ~= nil then GML.destroy_node(node, nil) end
      end)
   end
   local pass
   if not ok then
      pass = false
   elseif fix then
      pass = f.wrapped == 1 and f.direct == 1 and f.pending == 1 and f.moved == 1 and f.pop_dead == 1 and f.rebound == 1
         and f.kept == 1 and f.stock == 1 and f.gone == 3 and _product_moved(moved) == 0
         and moved.cell_no_gm == 2 and moved.cell_rebound == 1 and moved.cell_unresolved == 1 and moved.cell_cancelled == 2
   else
      -- stock: a restored waiter listens on PopulationFaction again
      pass = f.wrapped == 0 and f.direct == 0 and f.pop_ended == 1 and f.gone == 1
   end
   log:always('V505REBIND %s mode=%s direct=%d pop_ended=%d pending=%d moved=%d pop_dead=%d rebound=%d kept=%d stock=%d nodes_gone=%d wrapped=%d cell_no_gm=+%d cell_rebound=+%d cell_unresolved=+%d cell_cancelled=+%d product=+%d err=[%s]',
      pass and 'PASS' or 'FAIL', fix and 'fix' or 'control', f.direct, f.pop_ended, f.pending, f.moved, f.pop_dead, f.rebound,
      f.kept, f.stock, f.gone, f.wrapped, moved.cell_no_gm or 0, moved.cell_rebound or 0, moved.cell_unresolved or 0,
      moved.cell_cancelled or 0, _product_moved(moved), ok and '' or tostring(err))
end

-- Exposed for the offline test.
V505._cell = { run = _run_cell, real = _run_real, rebind = _run_rebind }

local function _arm_cell(fix)
   local fired = false
   local function arm()
      if fired then return end
      fired = true
      -- world_ready is dispatched at trigger depth 2, where new listens land in
      -- the side table and a synchronous trigger sees nothing (events.lua:242-265);
      -- the cell listens and triggers, so it hops to depth 1 first.
      radiant.events.listen_once(radiant, 'radiant:gameloop', function()
         local okc, errc = pcall(_run_cell, fix)
         if not okc then log:always('V505CELL FAIL err=%s', tostring(errc)) end
         local okr, errr = pcall(_run_real, fix)
         if not okr then log:always('V505REAL FAIL mode=%s err=[%s]', fix and 'fix' or 'control', tostring(errr)) end
         local okb, errb = pcall(_run_rebind, fix)
         if not okb then log:always('V505REBIND FAIL mode=%s err=[%s]', fix and 'fix' or 'control', tostring(errb)) end
      end)
   end
   radiant.events.listen_once(radiant, 'aoc:benchmark:world_ready', arm)
   radiant.events.listen_once(radiant, 'radiant:new_game', arm)
   radiant.events.listen_once(radiant, 'radiant:game_loaded', arm)
end

local function _want_cell()
   local want_cell = radiant.util.get_config('v505_cell', false)
   return want_cell == true or want_cell == 'true'
end

function V505.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v505_fix', true) ~= true then
      log:always('PATCH v505_fix SKIPPED (kill switch mods.aoc.v505_fix=false)')
      -- Control leg: the same cell against the stock body.
      if _want_cell() then
         _arm_cell(false)
      end
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v505_fix SKIPPED err=%s', tostring(err))
      return
   end
   log:always('PATCH v505_fix INSTALLED (titan cancellation_event bound on the player GameMaster; other events stock)')
   pcall(function() require('lib.perf_counters').register('v505', _c) end)
   if _want_cell() then
      _arm_cell(true)
   end
end

return V505
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 53df0197
