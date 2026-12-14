--[[
   V-605 natural delivery fixture (route aoc:drive_v1605, pseudo-id 1605, via call_handlers/cell_dispatch_handler.lua;
   gated by mods.aoc.drive_rpc; harness only, disposable village world). Default composition: V605._cell_active is
   never raised, nothing in the product path is wrapped, and the cell never calls start_thinking/run.

     deliver_setup    one rabbit laid out exactly as TrappingGroundsComponent:_create_critter does
                      (trapping_grounds_component.lua:576-584: create, player 'critters', the real
                      'stonehearth:buffs:despawn', which injects stonehearth:actions:trapping:despawn), placed on terrain
                      away from the landing location. From here the critter's OWN AI acts: idle -> idle:bored ->
                      Despawn:run (despawn_action.lua:18-20) -> ai:execute('stonehearth:destroy_entity') -> the live
                      DestroyEntity run, which writes its ledger entry and sets its one-game-second calendar timer.
                      Before the critter exists the cell arms a chain of short calendar timers (one per calendar
                      update). The calendar's time tracker fires due timers bucket by bucket in insertion order
                      (time_tracker_controller.lua:54-108, 138-152), and every chain link is queued before any AI run
                      of its epoch with an earlier deadline (+0.5) than the action's (+1), so a link always fires
                      before the action's timer. A link only reads the private ledger (read-only); once the critter's
                      own run has scheduled it, the link destroys the critter through radiant.entities.destroy_entity,
                      the call the 'stonehearth:destroy_entity' server command makes (entities_call_handler.lua:22-27).
                      The action's own timer then finds its entity gone: the product's normal invalid branch drops its
                      own entry and prints the bounded `V605 DELIVERED #1`.
     deliver_state    read-only: race outcome, critter validity, ledger entry, product counter deltas
     deliver_cleanup  stops the chain, destroys the critter if still valid; exact accounting

   Every chain link runs under pcall: a fixture fault is recorded, never raised into the calendar's xpcall.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v605_deliver'))
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3

local CRITTER = 'stonehearth:rabbit'
local BUFF = 'stonehearth:buffs:despawn'
local CRITTER_PLAYER = 'critters'
local OWNER = 'player_1'
local LINK_S = 0.5
local MAX_LINKS = 4000
local OFFSETS = { { 28, 0 }, { -28, 0 }, { 0, 28 }, { 0, -28 }, { 24, 24 }, { -24, -24 }, { 24, -24 }, { -24, 24 },
                  { 40, 0 }, { -40, 0 }, { 0, 40 }, { 0, -40 } }
local KEYS = { 'runs', 'scheduled', 'fired_valid', 'fired_gone', 'cleaned', 'cell_cleaned', 'foreign_kept', 'already_gone',
               'mp_runs', 'mp_thinks', 'mp_pending_held', 'delivered', 'receipt_err' }

local F = nil   -- the live fixture

local function V()
   local m = require 'patches.v605_destroyledger'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

local function b(v) return v and 1 or 0 end

local function snapc()
   local t, c = {}, V().counters
   for _, k in ipairs(KEYS) do t[k] = tonumber(c[k]) or 0 end
   return t
end

-- units with AI near a point (the critter must be able to idle, not flee)
local function units_near(p, r)
   local n = 0
   local ok = pcall(function()
      local cube = Cube3(Point3(p.x - r, p.y - 3, p.z - r), Point3(p.x + r + 1, p.y + 4, p.z + r + 1))
      for _, e in pairs(radiant.terrain.get_entities_in_cube(cube) or {}) do
         if e:is_valid() and e:get_component('stonehearth:ai') then n = n + 1 end
      end
   end)
   return ok and n or -1
end

local function find_site(o)
   local first = nil
   for _, off in ipairs(OFFSETS) do
      local ok, p = pcall(function() return radiant.terrain.get_point_on_terrain(Point3(o.x + off[1], o.y, o.z + off[2])) end)
      if ok and p then
         local near = units_near(p, 12)
         if near == 0 then return p, near end
         first = first or { p, near }
      end
   end
   if first then return first[1], first[2] end
   return nil, -1
end

local function stop_chain()
   if F and F.link then
      local link = F.link
      F.link = nil
      pcall(function() link:destroy() end)
   end
end

local on_link

local function arm_link()
   F.link = stonehearth.calendar:set_timer('aoc v605 deliver race link', LINK_S, function() on_link() end)
   F.links_armed = F.links_armed + 1
end

local function link_body()
   F.link = nil
   if F.done then return end
   F.links = F.links + 1
   local cr = F.critter
   if cr == nil then
      arm_link()
      return
   end
   if not cr:is_valid() then
      -- gone before the cell saw a scheduled entry: the action's own timer (valid branch) or another producer
      F.done, F.outcome = true, 'gone_before_race'
      return
   end
   if F.ledger[F.id] ~= nil then
      -- the critter's own AI ran DestroyEntity:run; its timer is still pending: the external producer acts now
      F.seen_link = F.links
      local okD, eD = pcall(radiant.entities.destroy_entity, cr)
      F.race_err = okD and '' or tostring(eD)
      F.race_destroyed = not cr:is_valid()
      F.ledger_after_race = F.ledger[F.id] ~= nil
      F.done, F.outcome = true, 'raced'
      return
   end
   if F.links >= F.max_links then
      F.done, F.outcome = true, 'no_run'
      return
   end
   arm_link()
end

on_link = function()
   if not F then return end
   local ok, err = pcall(link_body)
   if not ok then
      F.link_err = tostring(err)
      F.done, F.outcome = true, 'link_error'
   end
end

function CELL.deliver_setup(arg)
   local out = { ok_n = 0, err = '', skipped_n = 0 }
   local Vm = V()
   local ok, err = pcall(function()
      assert(F == nil, 'a fixture is live: cleanup first')
      local C = radiant.mods.load_script(Vm.ALIASES.destroy)
      local ledger = Vm._ledgers.destroy
      out.fix_live_n = b(type(C) == 'table' and rawget(C, '_aoc_v605') == true and type(ledger) == 'table')
      out.variant = tostring(Vm._variants.destroy)
      out.mp_n = b(require('lib.mp_gate').latched())
      out.cell_active_n = b(Vm._cell_active)
      local c0 = snapc()
      out.delivered_before = c0.delivered
      assert(out.fix_live_n == 1, 'V-605 fix is not live on the destroy action')
      assert(out.mp_n == 0 and out.cell_active_n == 0, 'not a default single-player session')
      if c0.delivered ~= 0 then
         -- the receipt is already spent by a natural carrier earlier in this session: no fixture
         out.skipped_n = 1
         out.ok_n = 1
         return
      end
      local town = stonehearth.town:get_town(OWNER)
      local o = town and town:get_landing_location()
      assert(o, 'no landing location')
      local site, near = find_site(o)
      assert(site, 'no terrain point around the landing location')
      out.site = tostring(site)
      out.units_near = near
      F = { c0 = c0, ledger = ledger, links = 0, links_armed = 0, max_links = tonumber(arg and arg.max_links) or MAX_LINKS,
            done = false, outcome = 'pending', created = 0, race_err = '', link_err = '' }
      -- the chain exists before the critter, so its first link precedes any run of the critter's AI
      arm_link()
      local cr = radiant.entities.create_entity(CRITTER)
      F.critter, F.id, F.created = cr, cr:get_id(), 1
      F.name = tostring(cr)
      radiant.entities.set_player_id(cr, CRITTER_PLAYER)
      radiant.entities.add_buff(cr, BUFF)
      radiant.terrain.place_entity(cr, site)
      local okB, hb = pcall(radiant.entities.has_buff, cr, BUFF)
      out.has_buff_n = b(okB and hb)
      out.player = tostring(radiant.entities.get_player_id(cr))
      out.critter = F.id
      out.critter_s = F.name
      out.ledger_pre_n = b(ledger[F.id] ~= nil)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V605DELIVER setup ok=%d skipped=%d critter=%s site=%s units_near=%s err=%s', out.ok_n, out.skipped_n,
      tostring(out.critter_s), tostring(out.site), tostring(out.units_near), out.err)
   return out
end

function CELL.deliver_state(arg)
   local out = { ok_n = 0, err = '' }
   local Vm = V()
   local ok, err = pcall(function()
      local c1 = snapc()
      local base = F and F.c0 or c1
      for _, k in ipairs(KEYS) do out['d_' .. k] = c1[k] - (base[k] or 0) end
      out.delivered = c1.delivered
      out.cell_active_n = b(Vm._cell_active)
      out.fixture_n = b(F ~= nil and F.critter ~= nil)
      if F then
         out.done_n = b(F.done)
         out.outcome = F.outcome
         out.links = F.links
         out.links_armed = F.links_armed
         out.seen_link = F.seen_link or 0
         out.race_destroyed_n = b(F.race_destroyed)
         out.ledger_after_race_n = b(F.ledger_after_race)
         out.race_err = F.race_err
         out.link_err = F.link_err
         out.chain_live_n = b(F.link ~= nil)
         if F.critter then
            out.critter = F.id
            out.critter_valid_n = b(F.critter:is_valid())
            out.ledger_entry_n = b(F.ledger[F.id] ~= nil)
         end
      end
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.deliver_cleanup(arg)
   local out = { ok_n = 0, err = '', created = 0, destroyed_by_race = 0, destroyed_at_cleanup = 0, already_invalid = 0,
                 still_valid = 0, destroy_err = '', chain_stopped_n = 0, ledger_left_n = 0 }
   local ok, err = pcall(function()
      if not F then return end
      stop_chain()
      F.done = true
      out.chain_stopped_n = b(F.link == nil)
      out.created = F.created
      out.outcome = F.outcome
      local cr = F.critter
      if cr then
         if F.race_destroyed then
            out.destroyed_by_race = 1
         elseif cr:is_valid() then
            local okD, eD = pcall(radiant.entities.destroy_entity, cr)
            if not okD then out.destroy_err = tostring(eD) end
            if cr:is_valid() then out.still_valid = 1 else out.destroyed_at_cleanup = 1 end
         else
            out.already_invalid = 1
         end
         out.ledger_left_n = b(F.ledger[F.id] ~= nil)
      end
   end)
   if ok and out.still_valid == 0 then F = nil end
   if not ok then out.err = tostring(err) end
   out.ok_n = ok and 1 or 0
   log:always('V605DELIVER cleanup ok=%d created=%d race=%d cleanup=%d gone=%d still=%d ledger_left=%d err=%s', out.ok_n,
      out.created, out.destroyed_by_race, out.destroyed_at_cleanup, out.already_invalid, out.still_valid, out.ledger_left_n, out.err)
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v1605_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5936529b
