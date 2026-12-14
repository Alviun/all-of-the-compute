--[[
   V-556 harness fixture (route aoc:drive_v556 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only). Three disposable traitless player_1 citizens get the REAL Empathetic trait through
   TraitsComponent:add_trait. Instance shims on each script controller count the native deliveries (the player-id
   trace's _create_town_happiness_trace calls, the town trace's _update_thoughts calls) and delegate to the live class
   slot, so the fix leg runs the wrappers and the control leg the shipped bodies:
     c1  carrier: PopulationFaction:remove_citizen (player_1 -> ''); before it the happy empathetic thought is seeded
         when the citizen has none
     c2  sentinel: stays bound to player_1; its town update proves a poke reached player_1's traces; destroyed later
     c3  player_1 -> human_npcs (the neutral npc player) through radiant.entities.set_player_id
   Steps, advanced by a cell-owned radiant:gameloop listener and by every 'advance' RPC, each on the native deliveries:
     detach  c1's '' and c3's human_npcs delivery -> snapshot, poke player_1
     poke1   c2's town update -> snapshot, c1 and c3 back to player_1 through radiant.entities.set_player_id
     rejoin  both player_1 deliveries -> snapshot, destroy c2, poke player_1
     poke2   c1's and c3's town updates -> snapshot, done
   A poke marks player_1's score datastore changed (one delivery to every live player_1 town trace). V556._cell_active
   stays raised from setup to cleanup (deliveries arrive between RPCs); every fixture id is in V556.cell_ids and each
   controller's saved variables carry _aoc_v556_cell, so no fixture outcome reaches the product receipt. cleanup
   releases the listener, the shims and every fixture citizen still valid; the flag goes down last.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v556_cell'))
local Point3 = _radiant.csg.Point3
local CLASS = 'stonehearth.data.traits.empathetic.empathetic_trait'
local EMP = 'stonehearth:traits:empathetic'
local A, B = 'player_1', 'human_npcs'
local KEYS = { 'binds', 'bind_faults', 'bind_moved', 'retired', 'retire_faults', 'empty_noop', 'empty_updates', 'stale_owner',
               'cleanups', 'cleanup_faults', 'unbound', 'updates', 'fenced', 'reentrant_noop', 'dead_noop', 'undefined',
               'nil_median', 'destroys', 'foreign_stock', 'delegated_mp', 'cell_retired', 'cell_unbound', 'delivered' }

local F = nil   -- the live fixture

local function V()
   local m = require 'patches.v556_emptyowner'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

local function b(v) return v and 1 or 0 end
local function snapc(cn) local t = {}; for _, k in ipairs(KEYS) do t[k] = cn[k] or 0 end; return t end
local function deltac(cn, t0) local d = {}; for _, k in ipairs(KEYS) do d[k] = (cn[k] or 0) - (t0[k] or 0) end; return d end
local function count(list, v, from)
   local c = 0
   for i = (from or 0) + 1, #list do if list[i] == v then c = c + 1 end end
   return c
end
local function owner(e)
   local ok, p = pcall(function() return e:is_valid() and radiant.entities.get_player_id(e) or '?' end)
   return ok and tostring(p) or '?'
end
-- a player's score data without creating it
local function scores(pid) return stonehearth.score._sv.player_scores[pid] end
local function sd(pid)
   local ps = scores(pid)
   return ps and ps:get_score_data()
end

local function thought(f)
   local s = f.s
   local okH, h = pcall(function() return radiant.entities.has_thought(f.c, s._happy_thought.thought_key) end)
   local okS, sa = pcall(function() return radiant.entities.has_thought(f.c, s._sad_thought.thought_key) end)
   return b(okH and h), b(okS and sa)
end

local function snap(f)
   local s, r = f.s, f.r
   local a, bb = sd(A), sd(B)
   local happy, sad = thought(f)
   return {
      valid_n = b(f.c:is_valid()),
      owner = owner(f.c),
      trace_n = b(s._town_happiness_trace ~= nil),
      sd_a_n = b(a ~= nil and rawequal(s._score_data, a)),
      sd_b_n = b(bb ~= nil and rawequal(s._score_data, bb)),
      sd_nil_n = b(s._score_data == nil),
      empty_calls = count(r.creates, ''),
      b_calls = count(r.creates, B),
      a_calls = count(r.creates, A),
      a_after_rejoin = count(r.creates, A, r.rejoin_base),
      creates = #r.creates,
      upd = r.upd,
      upd_bind = r.upd_bind,
      upd_stale = r.upd_stale,
      upd_since_poke = r.upd - r.base,
      stale_since_poke = r.upd_stale - r.stale_base,
      happy_n = happy,
      sad_n = sad,
      create_errs = r.create_errs,
      last_err = r.last_err,
   }
end
local function snaps()
   local t = {}
   for _, f in ipairs(F.list) do t['c' .. f.k] = snap(f) end
   return t
end

-- instance shims: count the native deliveries, then the live class slot (wrapper in the fix leg, shipped body otherwise)
local function shim(f, C)
   local r = f.r
   rawset(f.s, '_create_town_happiness_trace', function(self, pid, ...)
      r.creates[#r.creates + 1] = tostring(pid)
      r.depth = r.depth + 1
      local ok, err = pcall(rawget(C, '_create_town_happiness_trace'), self, pid, ...)
      r.depth = r.depth - 1
      if not ok then
         r.create_errs = r.create_errs + 1
         r.last_err = tostring(err)
         error(err, 0)
      end
   end)
   rawset(f.s, '_update_thoughts', function(self, ...)
      if r.depth > 0 then
         r.upd_bind = r.upd_bind + 1
      else
         r.upd = r.upd + 1
         local a = sd(A)
         if a ~= nil and rawequal(self._score_data, a) and owner(self._sv._entity) ~= A then r.upd_stale = r.upd_stale + 1 end
      end
      return rawget(C, '_update_thoughts')(self, ...)
   end)
end
local function unshim(f)
   pcall(function()
      rawset(f.s, '_create_town_happiness_trace', nil)
      rawset(f.s, '_update_thoughts', nil)
   end)
end

local function poke()
   for _, f in ipairs(F.list) do
      f.r.base = f.r.upd
      f.r.stale_base = f.r.upd_stale
   end
   scores(A).__saved_variables:mark_changed()
   F.pokes = F.pokes + 1
end

local function step()
   if not F then return end
   local c1, c2, c3 = F.list[1], F.list[2], F.list[3]
   F.steps = F.steps + 1
   if F.phase == 'detach' then
      if count(c1.r.creates, '') >= 1 and count(c3.r.creates, B) >= 1 then
         F.snap.detach = snaps()
         poke()
         F.phase = 'poke1'
      end
   elseif F.phase == 'poke1' then
      if c2.r.upd > c2.r.base then
         F.snap.poke1 = snaps()
         c1.r.rejoin_base = #c1.r.creates
         c3.r.rejoin_base = #c3.r.creates
         radiant.entities.set_player_id(c1.c, A)
         radiant.entities.set_player_id(c3.c, A)
         F.phase = 'rejoin'
      end
   elseif F.phase == 'rejoin' then
      if count(c1.r.creates, A, c1.r.rejoin_base) >= 1 and count(c3.r.creates, A, c3.r.rejoin_base) >= 1 then
         F.snap.rejoin = snaps()
         radiant.entities.destroy_entity(c2.c)
         poke()
         F.phase = 'poke2'
      end
   elseif F.phase == 'poke2' then
      if c1.r.upd > c1.r.base and c3.r.upd > c3.r.base then
         F.snap.poke2 = snaps()
         F.phase = 'done'
      end
   end
end

local function release_loop()
   if F and F.loop then
      pcall(function() F.loop:destroy() end)
      F.loop = nil
   end
end

local function guarded_step()
   if not F or F.phase == 'done' or F.phase == 'error' or F.phase == 'setup' then return end
   local ok, err = pcall(step)
   if not ok then
      F.step_err = tostring(err)
      F.phase = 'error'
   end
   if F.phase == 'done' or F.phase == 'error' then release_loop() end
end

function CELL.setup()
   local out = { ok_n = 0 }
   local Vm = V()
   local C = radiant.mods.require(CLASS)
   out.fix_live_n = b(type(C) == 'table' and rawget(C, '_aoc_v556') == true)
   out.mp_n = b(require('lib.mp_gate').latched())
   out.delivered0 = Vm.counters.delivered
   local ok, err = pcall(function()
      assert(F == nil, 'a fixture is live: cleanup first')
      assert(type(C) == 'table', 'EmpatheticTrait class missing')
      local pop = stonehearth.population:get_population(A)
      assert(pop and type(pop.remove_citizen) == 'function' and type(pop.create_new_citizen_traitless) == 'function', 'player_1 population missing')
      assert(scores(A) ~= nil, 'player_1 score data missing')
      assert(stonehearth.population:get_population(B) ~= nil, 'human_npcs population missing')
      out.b_scores_existed_n = b(scores(B) ~= nil)
      local t = stonehearth.town:get_town(A)
      local o = t and t:get_landing_location()
      assert(o, 'no landing location')
      -- every precondition held: the fixture starts here
      F = { list = {}, snap = {}, phase = 'setup', pokes = 0, steps = 0, c0 = snapc(Vm.counters) }
      Vm._cell_active = true
      for k = 1, 3 do
         local c = pop:create_new_citizen_traitless()
         local f = { k = k, c = c, r = { creates = {}, upd = 0, upd_bind = 0, upd_stale = 0, depth = 0, base = 0, stale_base = 0,
                                         create_errs = 0, last_err = '', rejoin_base = 0 } }
         F.list[k] = f
         Vm.cell_ids[c:get_id()] = true
         radiant.terrain.place_entity(c, radiant.terrain.get_point_on_terrain(Point3(o.x + 6 + 2 * k, o.y, o.z + 16)))
         local trait = c:add_component('stonehearth:traits'):add_trait(EMP)
         f.s = trait and trait._sv._script_controller
         assert(f.s and rawequal(f.s.__class, C), 'empathetic script controller missing')
         f.s._sv._aoc_v556_cell = true
         shim(f, C)
      end
      out.bound = snaps()
   end)
   if ok then out.ok_n = 1 else out.err = tostring(err) end
   log:always('V556CELL setup ok=%d fix_live=%d citizens=%d err=%s', out.ok_n, out.fix_live_n, F and #F.list or 0, tostring(out.err))
   return out
end

function CELL.transition()
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(F and F.phase == 'setup' and #F.list == 3, 'no fixture')
      local c1, c3 = F.list[1], F.list[3]
      local happy, sad = thought(c1)
      out.seeded_n = 0
      if happy == 0 and sad == 0 then
         radiant.entities.add_thought(c1.c, c1.s._happy_thought.thought_key)
         out.seeded_n = 1
      end
      out.pre = snaps()
      stonehearth.population:get_population(A):remove_citizen(c1.c)
      radiant.entities.set_player_id(c3.c, B)
      out.sync = snaps()   -- a synchronous delivery shows up here
      F.phase = 'detach'
      F.loop = radiant.events.listen(radiant, 'radiant:gameloop', function() guarded_step() end)
   end)
   if ok then out.ok_n = 1 else out.err = tostring(err) end
   log:always('V556CELL transition ok=%d err=%s', out.ok_n, tostring(out.err))
   return out
end

function CELL.advance()
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(F, 'no fixture')
      guarded_step()
      out.phase = F.phase
      out.steps = F.steps
      out.pokes = F.pokes
      out.step_err = F.step_err or ''
      out.loop_n = b(F.loop ~= nil)
      out.snap = F.snap
      out.now = snaps()
      out.arms = deltac(V().counters, F.c0)
   end)
   if ok then out.ok_n = 1 else out.err = tostring(err) end
   return out
end

function CELL.cleanup()
   local out = { ok_n = 0, citizens = 0, destroyed = 0 }
   local Vm = V()
   local ok, err = pcall(function()
      if not F then return end
      release_loop()
      local t0 = snapc(Vm.counters)
      for _, f in ipairs(F.list) do
         out.citizens = out.citizens + 1
         if f.s then unshim(f) end
         pcall(function() if f.c:is_valid() then radiant.entities.destroy_entity(f.c) end end)
         if not f.c:is_valid() then out.destroyed = out.destroyed + 1 end
      end
      out.teardown = deltac(Vm.counters, t0)
      out.arms_total = deltac(Vm.counters, F.c0)
   end)
   Vm._cell_active = false
   F = nil
   out.delivered = Vm.counters.delivered
   if ok then out.ok_n = 1 else out.err = tostring(err) end
   log:always('V556CELL cleanup ok=%d citizens=%d destroyed=%d err=%s', out.ok_n, out.citizens, out.destroyed, tostring(out.err))
   return out
end

function CELL.drive(cmd, arg)
   local fn = CELL[tostring(cmd)]
   assert(type(fn) == 'function' and cmd ~= 'drive', 'v556_cell: unknown command ' .. tostring(cmd))
   return fn(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7520e8cb
