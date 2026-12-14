--[[
   V-555 harness fixture (route aoc:drive_v555 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only). One synchronous RPC on disposable player_1 citizens, created, measured and destroyed in the same RPC so
   no AI step runs between the arms. Each citizen's random traits are cleared, an independent x2 speed modifier comes
   from the real modify_attribute, a REAL oak log is forced into its backpack (unless the arm is empty) and the REAL
   trait is added through TraitsComponent:add_trait (the script's post_activate adds its carrying modifier):
     remove   radiant.entities.remove_trait (the debugtools path)
     clear    TraitsComponent:clear_all_traits
     empty    removal while not carrying, then a log and the OLD script's _update_speed (a stale callback)
     fault    a one-shot instance fault in _recalculate_dependencies around the removal, then the retry
     readd    removal, the trait added again while carrying, then unloaded through the new script
     feather  Featherweight (same script class, another uri): record only, stock in both legs
   Teardown per citizen: the fault disarmed, the independent modifier destroyed, the log removed and destroyed, the
   citizen destroyed (TraitsComponent:destroy -> clear_all_traits: booked as destroy_stock in the fix leg).
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v555_cell'))
local Point3 = _radiant.csg.Point3
local PACK = 'stonehearth:traits:pack_mule'
local FEATHER = 'stonehearth:traits:featherweight'
local LOG_URI = 'stonehearth:resources:wood:oak_log'

local function V()
   local m = require 'patches.v555_packmule'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

local function speed(f) return f.attrs:get_attribute('speed') end
local function near(a, b) return type(a) == 'number' and type(b) == 'number' and math.abs(a - b) < 1e-6 end
local function listed(f, m)
   if m == nil then return false end
   for _, v in ipairs(f.attrs._modifiers.speed or {}) do
      if rawequal(v, m) then return true end
   end
   return false
end
local function b(v) return v and 1 or 0 end

local function load(f)
   local item = radiant.entities.create_entity(LOG_URI, { owner = 'player_1' })
   f.items[#f.items + 1] = item
   assert(f.storage:add_item(item, true), 'backpack refused the log')
end

local function unload(f)
   for _, item in ipairs(f.items) do
      if item:is_valid() then f.storage:remove_item(item:get_id()) end
   end
end

local function make(fx, uri, carrying)
   local k = #fx + 1
   local c = stonehearth.population:get_population('player_1'):create_new_citizen()
   local f = { c = c, items = {} }
   fx[k] = f
   radiant.terrain.place_entity(c, radiant.terrain.get_point_on_terrain(Point3(fx.o.x + 4 + 2 * k, fx.o.y, fx.o.z + 12)))
   f.attrs = c:get_component('stonehearth:attributes')
   f.tc = c:get_component('stonehearth:traits')
   f.storage = c:get_component('stonehearth:storage')
   f.tc:clear_all_traits()   -- the citizen's random traits leave with their own modifiers
   f.ext = f.attrs:modify_attribute('speed', { multiply = 2 })
   f.e_ext = speed(f)
   if carrying then load(f) end
   f.trait = f.tc:add_trait(uri)
   f.s = f.trait._sv._script_controller
   f.own = f.s and f.s._speed_modifier
   f.e_trait = speed(f)
   return f
end

-- state after a removal: has_trait, speed vs the measured values, which handles are listed
local function state(f, uri)
   return {
      has_n = b(f.tc:has_trait(uri or PACK)),
      speed = speed(f),
      at_ext_n = b(near(speed(f), f.e_ext)),
      at_trait_n = b(near(speed(f), f.e_trait)),
      ext_listed_n = b(listed(f, f.ext)),
      own_listed_n = b(listed(f, f.own)),
      handle_n = b(f.s and f.s._speed_modifier ~= nil),
   }
end

local function teardown(f)
   pcall(function() rawset(f.attrs, '_recalculate_dependencies', nil) end)
   pcall(function() f.ext:destroy() end)
   pcall(function() unload(f) end)
   for _, item in ipairs(f.items) do
      pcall(function() if item:is_valid() then radiant.entities.destroy_entity(item) end end)
   end
   pcall(function() if f.c:is_valid() then radiant.entities.destroy_entity(f.c) end end)
   return f.c:is_valid() and 0 or 1
end

local KEYS = { 'adopted', 'released', 'recalc_retry', 'empty', 'faults', 'reentrant_noop', 'unknown_stock', 'blocked_update',
               'blocked_add', 'blocked_remove', 'destroy_stock', 'clears', 'cell_released', 'delivered' }
local function snap(cn) local t = {}; for _, k in ipairs(KEYS) do t[k] = cn[k] or 0 end; return t end
local function delta(cn, t0) local d = {}; for _, k in ipairs(KEYS) do d[k] = (cn[k] or 0) - t0[k] end; return d end

function CELL.run()
   local out = { ok_n = 0 }
   local Vm = V()
   local TC = radiant.mods.require('stonehearth.components.traits.traits_component')
   out.fix_live_n = b(rawget(TC, '_aoc_v555') == true)
   out.mp_n = b(require('lib.mp_gate').latched())
   local fx = {}
   local c0 = snap(Vm.counters)
   Vm._cell_active = true
   local ok, err = pcall(function()
      local t = stonehearth.town:get_town('player_1')
      fx.o = t and t:get_landing_location()
      assert(fx.o, 'no landing location')

      -- remove: the debugtools path
      local f = make(fx, PACK, true)
      out.carry_effect_n = b(listed(f, f.own) and f.e_trait > f.e_ext + 1e-6)
      out.e_ext, out.e_trait = f.e_ext, f.e_trait
      radiant.entities.remove_trait(f.c, PACK)
      out.remove = state(f)

      -- clear_all_traits
      f = make(fx, PACK, true)
      f.tc:clear_all_traits()
      out.clear = state(f)

      -- empty removal, then a stale callback of the old script while carrying
      f = make(fx, PACK, false)
      out.empty_fixture_n = b(f.own == nil and near(f.e_trait, f.e_ext))
      radiant.entities.remove_trait(f.c, PACK)
      load(f)
      -- the stock body on a destroyed controller may also raise (its datastore); both are the defect
      local okS, errS = pcall(f.s._update_speed, f.s)
      out.empty = state(f)
      out.empty.stale_ok_n = b(okS)
      out.empty.stale_err = okS and '' or tostring(errS)
      out.empty.added_n = b(f.s._speed_modifier ~= nil and listed(f, f.s._speed_modifier))

      -- one-shot fault after the unlink, then the retry
      f = make(fx, PACK, true)
      local attrs = f.attrs
      rawset(attrs, '_recalculate_dependencies', function() rawset(attrs, '_recalculate_dependencies', nil); error('v555 cell fault', 0) end)
      local okR, errR = pcall(radiant.entities.remove_trait, f.c, PACK)
      out.fault_fired_n = b(rawget(attrs, '_recalculate_dependencies') == nil)
      rawset(attrs, '_recalculate_dependencies', nil)
      out.fault = state(f)
      out.fault.raised_n = b(not okR and tostring(errR):find('v555 cell fault', 1, true) ~= nil)
      out.fault.retiring_n = b(Vm.is_retiring and Vm.is_retiring(f.s) or false)
      local okU = pcall(f.s._update_speed, f.s)
      out.fault.after_update = state(f)
      out.fault.after_update.update_ok_n = b(okU)
      radiant.entities.remove_trait(f.c, PACK)
      out.fault_retry = state(f)

      -- readd while carrying, then unload through the new script
      f = make(fx, PACK, true)
      radiant.entities.remove_trait(f.c, PACK)
      local t2 = f.tc:add_trait(PACK)
      local s2 = t2._sv._script_controller
      out.readd = state(f)
      out.readd.new_listed_n = b(listed(f, s2._speed_modifier))
      out.readd.at_trait2_n = b(near(speed(f), f.e_trait * (f.e_trait / f.e_ext)))
      unload(f)
      s2:_update_speed()
      out.unload = state(f)
      out.unload.new_handle_n = b(s2._speed_modifier ~= nil)

      -- Featherweight: the same script class under another uri stays stock
      f = make(fx, FEATHER, true)
      radiant.entities.remove_trait(f.c, FEATHER)
      out.feather = state(f, FEATHER)
   end)
   out.arms = delta(Vm.counters, c0)
   -- teardown: destroying each citizen runs TraitsComponent:destroy -> clear_all_traits
   local t0 = snap(Vm.counters)
   out.citizens, out.destroyed = #fx, 0
   for _, f in ipairs(fx) do out.destroyed = out.destroyed + teardown(f) end
   Vm._cell_active = false
   out.teardown = delta(Vm.counters, t0)
   out.delivered = Vm.counters.delivered
   if ok then out.ok_n = 1 else out.err = tostring(err) end
   log:always('V555CELL run ok=%d fix_live=%d citizens=%d destroyed=%d err=%s', out.ok_n, out.fix_live_n, out.citizens, out.destroyed, tostring(out.err))
   return out
end

--[[
   Delivery (G-963 shape): the cell flag stays DOWN and the fixture carries no marker. deliver_setup lays out one
   disposable traitless player_1 citizen (PopulationFaction:create_new_citizen_traitless), a REAL oak log forced into
   its backpack and the REAL Pack Mule trait through TraitsComponent:add_trait (post_activate registers the carrying
   modifier). The removal itself is the page's: the debug console's own
   radiant.call('debugtools:remove_trait_command', citizen, 'stonehearth:traits:pack_mule')
   (debug_console_commands.js:250 -> debugtools_commands.lua:252 -> radiant.entities.remove_trait), so the release and
   its bounded `V555 DELIVERED #1` are the product's. deliver_state reads the outcome and the product counter deltas
   since the end of setup; deliver_cleanup takes the log out, destroys it, then destroys the citizen (never promoted;
   a crafter job would be changed back to worker first).
]]
local WORKER = 'stonehearth:jobs:worker'
local DKEYS = { 'removals', 'adopted', 'released', 'recalc_retry', 'empty', 'faults', 'reentrant_noop', 'unknown_stock',
                'cell_released', 'delivered' }
local DLV = {}

local function dsnap(cn) local t = {}; for _, k in ipairs(DKEYS) do t[k] = cn[k] or 0 end; return t end

function CELL.deliver_setup()
   local Vm = V()
   assert(Vm._cell_active == false, 'v555 cell flag is up')
   assert(DLV.c == nil, 'already set up')
   local out = { ok_n = 0, delivered0 = Vm.counters.delivered }
   local ok, err = pcall(function()
      local TC = radiant.mods.require('stonehearth.components.traits.traits_component')
      out.fix_live_n = b(rawget(TC, '_aoc_v555') == true)
      out.mp_n = b(require('lib.mp_gate').latched())
      local t = stonehearth.town:get_town('player_1')
      local o = t and t:get_landing_location()
      assert(o, 'no landing location')
      local c = stonehearth.population:get_population('player_1'):create_new_citizen_traitless()
      DLV.c, DLV.items = c, {}
      out.citizen = c:get_id()
      radiant.terrain.place_entity(c, radiant.terrain.get_point_on_terrain(Point3(o.x + 6, o.y, o.z + 14)))
      DLV.attrs = c:get_component('stonehearth:attributes')
      DLV.tc = c:add_component('stonehearth:traits')
      DLV.storage = c:get_component('stonehearth:storage')
      assert(DLV.attrs and DLV.storage, 'citizen without attributes or backpack')
      local jc = c:get_component('stonehearth:job')
      out.job = jc and tostring(jc:get_job_uri()) or ''
      local before = 0
      for _ in pairs(DLV.tc:get_traits()) do before = before + 1 end
      out.traits_before = before
      load(DLV)
      DLV.e_base = speed(DLV)
      DLV.trait = DLV.tc:add_trait(PACK)
      DLV.s = DLV.trait._sv._script_controller
      DLV.own = DLV.s and DLV.s._speed_modifier
      DLV.e_trait = speed(DLV)
      out.has_n = b(DLV.tc:has_trait(PACK))
      out.own_listed_n = b(listed(DLV, DLV.own))
      out.pack_items = DLV.storage:num_items()
      out.e_base, out.e_trait = DLV.e_base, DLV.e_trait
      out.carry_effect_n = b(listed(DLV, DLV.own) and DLV.e_trait > DLV.e_base + 1e-6)
      -- product counters at the end of the fixture: deliver_state judges deltas from here
      DLV.c0 = dsnap(Vm.counters)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   out.cell_active_n = b(Vm._cell_active)
   log:always('V555CELL deliver_setup ok=%d citizen=%s pack_items=%s e_base=%s e_trait=%s own_listed=%s err=%s', out.ok_n,
      tostring(out.citizen), tostring(out.pack_items), tostring(out.e_base), tostring(out.e_trait), tostring(out.own_listed_n), tostring(out.err))
   return out
end

function CELL.deliver_state()
   local Vm = V()
   assert(DLV.c and DLV.c0, 'v555 delivery not set up')
   local out = { ok_n = 0, cell_active_n = b(Vm._cell_active), delivered = Vm.counters.delivered,
                 e_base = DLV.e_base, e_trait = DLV.e_trait }
   local d = {}
   for _, k in ipairs(DKEYS) do d[k] = (Vm.counters[k] or 0) - DLV.c0[k] end
   out.d = d
   out.citizen_valid_n = b(DLV.c:is_valid())
   if DLV.c:is_valid() then
      out.has_n = b(DLV.tc:has_trait(PACK))
      out.speed = speed(DLV)
      out.at_base_n = b(near(out.speed, DLV.e_base))
      out.at_trait_n = b(near(out.speed, DLV.e_trait))
      out.own_listed_n = b(listed(DLV, DLV.own))
      out.pack_items = DLV.storage:num_items()
   end
   out.handle_n = b(DLV.s ~= nil and DLV.s._speed_modifier ~= nil)
   out.retiring_n = b(DLV.s ~= nil and Vm.is_retiring(DLV.s))
   out.ok_n = 1
   return out
end

function CELL.deliver_cleanup()
   local out = { ok_n = 0, created = 0, destroyed = 0, already_invalid = 0, still_valid = 0, demoted_n = 0, destroy_err = '' }
   local made = {}
   for _, item in ipairs(DLV.items or {}) do made[#made + 1] = item end
   if DLV.c then made[#made + 1] = DLV.c end   -- the citizen last
   out.created = #made
   if DLV.storage then pcall(function() unload(DLV) end) end
   for _, e in ipairs(made) do
      if not e:is_valid() then
         out.already_invalid = out.already_invalid + 1
      else
         local okD, errD = pcall(function()
            local jc = e:get_component('stonehearth:job')
            local uri = jc and jc:get_job_uri()
            if uri ~= nil and uri ~= WORKER then
               jc:promote_to(WORKER)
               out.demoted_n = out.demoted_n + 1
            end
            radiant.entities.destroy_entity(e)
         end)
         if not okD then out.destroy_err = out.destroy_err .. tostring(errD) .. ';' end
         if e:is_valid() then out.still_valid = out.still_valid + 1 else out.destroyed = out.destroyed + 1 end
      end
   end
   for k in pairs(DLV) do DLV[k] = nil end
   out.ok_n = 1
   log:always('V555CELL deliver_cleanup created=%d destroyed=%d already_invalid=%d still_valid=%d demoted=%d err=%s', out.created,
      out.destroyed, out.already_invalid, out.still_valid, out.demoted_n, out.destroy_err)
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v555_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1057beb1
