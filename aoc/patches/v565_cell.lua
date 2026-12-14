--[[
   V-565 harness fixture (route aoc:drive_v565 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only). A disposable player_1 citizen's REAL AttributesComponent carries a probe attribute (basic, 90) so
   the citizen's own trait/buff modifiers cannot mix in. Modifiers come from the real modify_attribute
   (invisible_to_player = private) and leave through AttributeModifier:destroy:
     setup:   private max 30, then public max 50 (kept for the client read of the remoted attributes table)
     cases:   public-first, remove/re-add, private min 120 before public min 100, fractional multiply/add, a private
              clamp alone -- each read and torn down in the same RPC
     cleanup: modifiers destroyed, citizen destroyed
   Save/load leg (own citizen and state, independent of the commands above):
     sl_setup: a second disposable citizen gets the same private max 30 then public max 50 and is KEPT for the save
     sl_check: after the real load, reads the restored rows, re-applies the two modifiers as an owner does on load
               (saved order, then reverse order), compares each with the pre-save values, then tears the citizen down
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v565_cell'))
local Point3 = _radiant.csg.Point3
local PROBE = 'aoc_v565_probe'
local BASE = 90
local S = { mods = {} }

local function V()
   local m = require 'patches.v565_visibleclamp'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

local function read(attrs)
   local d = attrs._sv._attribute_data[PROBE]
   local p = attrs._sv.attributes[PROBE]
   return d.user_visible_value, d.effective_value, p and p.user_visible_value or -1
end

local function clear(attrs)
   for i = #S.mods, 1, -1 do
      local m = table.remove(S.mods, i)
      m:destroy()
   end
   local v, e = read(attrs)
   return v == BASE and e == BASE
end

local function add(attrs, data, private)
   local m = attrs:modify_attribute(PROBE, data, private)
   S.mods[#S.mods + 1] = m
   return m
end

function CELL.setup()
   assert(S.citizen == nil, 'already set up')
   local out = {}
   local t = stonehearth.town:get_town('player_1')
   local o = t and t:get_landing_location()
   assert(o, 'no landing location')
   local c = stonehearth.population:get_population('player_1'):create_new_citizen()
   radiant.terrain.place_entity(c, radiant.terrain.get_point_on_terrain(Point3(o.x + 5, o.y, o.z + 10)))
   S.citizen = c
   local attrs = c:get_component('stonehearth:attributes')
   attrs:set_attribute(PROBE, BASE)
   local C = radiant.mods.require('stonehearth.components.attributes.attributes_component')
   out.fix_live_n = rawget(C, '_aoc_v565') == true and 1 or 0
   V()._cell_active = true
   local ok, err = pcall(function()
      add(attrs, { max = 30 }, true)
      add(attrs, { max = 50 })
   end)
   V()._cell_active = false
   if not ok then out.err = tostring(err) end
   out.citizen_id = c:get_id()
   out.visible, out.effective, out.published = read(attrs)
   out.cell_changed = V().counters.cell_changed
   return out
end

function CELL.cases()
   local attrs = S.citizen:get_component('stonehearth:attributes')
   local out = {}
   local Vm = V()
   Vm._cell_active = true
   local ok, err = pcall(function()
      out.clear_a_n = clear(attrs) and 1 or 0
      -- public first
      add(attrs, { max = 50 }); add(attrs, { max = 30 }, true)
      out.b_visible, out.b_effective = read(attrs)
      out.clear_b_n = clear(attrs) and 1 or 0
      -- private, public, remove the private, add it again (it now follows the public clamp)
      local p = add(attrs, { max = 30 }, true); add(attrs, { max = 50 })
      for i, m in ipairs(S.mods) do if m == p then table.remove(S.mods, i); break end end
      p:destroy()
      out.c_removed_visible, out.c_removed_effective = read(attrs)
      add(attrs, { max = 30 }, true)
      out.c_visible, out.c_effective = read(attrs)
      out.clear_c_n = clear(attrs) and 1 or 0
      -- private min 120 before public min 100
      add(attrs, { min = 120 }, true); add(attrs, { min = 100 })
      out.d_visible, out.d_effective = read(attrs)
      out.clear_d_n = clear(attrs) and 1 or 0
      -- fractional multiply/add without clamps
      add(attrs, { multiply = 0.55 }, true); add(attrs, { add = 3.7 }); add(attrs, { multiply = 1.3 })
      local v, e = read(attrs)
      out.e_ok_n = (v == math.floor(BASE * 1.3 + 3.7) and math.abs(e - (BASE * 0.55 * 1.3 + 3.7)) < 1e-9) and 1 or 0
      out.e_visible = v
      out.clear_e_n = clear(attrs) and 1 or 0
      -- a private clamp alone
      add(attrs, { max = 30 }, true)
      out.f_visible, out.f_effective = read(attrs)
      out.clear_f_n = clear(attrs) and 1 or 0
   end)
   Vm._cell_active = false
   if not ok then out.err = tostring(err) end
   out.cell_changed = Vm.counters.cell_changed
   out.changed = Vm.counters.changed
   out.delivered = Vm.counters.delivered
   return out
end

function CELL.cleanup()
   local out = { destroyed_n = 0 }
   if S.citizen and S.citizen:is_valid() then
      pcall(function() clear(S.citizen:get_component('stonehearth:attributes')) end)
      radiant.entities.destroy_entity(S.citizen)
      out.destroyed_n = S.citizen:is_valid() and 0 or 1
   end
   S.citizen, S.mods = nil, {}
   log:always('V565CELL cleanup destroyed=%d', out.destroyed_n)
   return out
end

-- Save/load leg. Stock persists only _sv (attributes_component.lua:70-72); modifiers live in self._modifiers, which
-- initialize() resets on every load (:74-76), and restore() recalculates only the attributes named in the entity's
-- JSON (:103-115). The probe is not in any JSON, so its saved _attribute_data and published rows come back verbatim
-- with no modifiers behind them; real owners (buffs, buff.lua:100) re-add theirs through modify_attribute on load.
local SL = { citizen = nil, mods = {} }
local SL_MODS = { { data = { max = 30 }, private = true }, { data = { max = 50 } } }

local function sl_read(attrs)
   local d = attrs._sv._attribute_data[PROBE]
   local p = attrs._sv.attributes[PROBE]
   assert(d, 'probe attribute missing')
   return { shown = d.user_visible_value, effective = d.effective_value, value = d.value,
            published = p and p.user_visible_value or -1, published_effective = p and p.effective_value or -1 }
end

local function sl_clear(attrs)
   for i = #SL.mods, 1, -1 do
      local m = table.remove(SL.mods, i)
      m:destroy()
   end
   local r = sl_read(attrs)
   return r.shown == BASE and r.effective == BASE
end

-- the modifiers in SL_MODS order (step 1) or reverse order (step -1), through the real modify_attribute
local function sl_apply(attrs, step)
   local first, last = 1, #SL_MODS
   if step < 0 then first, last = last, first end
   for i = first, last, step do
      local m = SL_MODS[i]
      SL.mods[#SL.mods + 1] = attrs:modify_attribute(PROBE, m.data, m.private)
   end
end

local function sl_live()
   local C = radiant.mods.require('stonehearth.components.attributes.attributes_component')
   return rawget(C, '_aoc_v565') == true and 1 or 0
end

-- owner-exact teardown: only the citizen this module created or adopted (it carries the probe attribute)
local function sl_teardown(out)
   local c = SL.citizen
   if c and c:is_valid() then
      pcall(function() sl_clear(c:get_component('stonehearth:attributes')) end)
      radiant.entities.destroy_entity(c)
      out.destroyed_n = c:is_valid() and 0 or 1
   end
   SL.citizen, SL.mods = nil, {}
end

function CELL.sl_setup()
   local out = { ok_n = 0, done_n = 0, attr = PROBE }
   if SL.citizen and SL.citizen:is_valid() then
      out.err = 'already set up'
      out.cit_id = SL.citizen:get_id()
      return out
   end
   local Vm = V()
   local ok, err = pcall(function()
      local t = stonehearth.town:get_town('player_1')
      local o = t and t:get_landing_location()
      assert(o, 'no landing location')
      local c = stonehearth.population:get_population('player_1'):create_new_citizen()
      assert(c and c:is_valid(), 'no citizen')
      SL.citizen = c
      radiant.terrain.place_entity(c, radiant.terrain.get_point_on_terrain(Point3(o.x + 7, o.y, o.z + 10)))
      local attrs = c:get_component('stonehearth:attributes')
      assert(attrs, 'no attributes component')
      attrs:set_attribute(PROBE, BASE)
      out.fix_live_n = sl_live()
      Vm._cell_active = true
      local ok2, err2 = pcall(sl_apply, attrs, 1)
      Vm._cell_active = false
      assert(ok2, err2)
      local r = sl_read(attrs)
      out.cit_id = c:get_id()
      out.shown, out.effective, out.published, out.published_effective, out.value = r.shown, r.effective, r.published, r.published_effective, r.value
      out.mods = #(attrs._modifiers[PROBE] or {})
      out.cell_changed = Vm.counters.cell_changed
      out.done_n = 1
   end)
   Vm._cell_active = false
   if not ok then
      out.err = tostring(err)
      sl_teardown(out)   -- a half-built citizen never reaches the save
   else
      SL.mods = {}       -- the handles do not survive the save; the citizen does
   end
   log:always('V565CELL sl_setup citizen=%s shown=%s effective=%s published=%s err=%s', tostring(out.cit_id), tostring(out.shown), tostring(out.effective), tostring(out.published), tostring(out.err))
   out.ok_n = out.done_n
   return out
end

-- arg = { cit_id, attr, shown, effective [, published] } from the pre-save sl_setup
function CELL.sl_check(arg)
   local out = { ok_n = 0, done_n = 0, found_n = 0, equal_n = 0, destroyed_n = 0 }
   local Vm = V()
   local ok, err = pcall(function()
      assert(type(arg) == 'table', 'no argument')
      local id, shown, effective = tonumber(arg.cit_id), tonumber(arg.shown), tonumber(arg.effective)
      local published = tonumber(arg.published) or shown
      assert(id and shown and effective, 'cit_id/shown/effective missing')
      assert(arg.attr == PROBE, 'unexpected attr ' .. tostring(arg.attr))
      local c = radiant.entities.get_entity(id)
      if not (c and c:is_valid()) then error('citizen ' .. tostring(id) .. ' not found') end
      local attrs = c:get_component('stonehearth:attributes')
      if not (attrs and attrs._sv._attribute_data[PROBE]) then error('entity ' .. tostring(id) .. ' has no probe attribute') end
      out.found_n = 1
      SL.citizen, SL.mods = c, {}
      out.fix_live_n = sl_live()
      -- the rows as the load restored them
      local r = sl_read(attrs)
      out.shown_after, out.effective_after, out.published_after = r.shown, r.effective, r.published
      out.published_effective_after, out.value_after = r.published_effective, r.value
      out.mods_after = #(attrs._modifiers[PROBE] or {})
      out.restoring_n = attrs._restoring and 1 or 0
      out.equal_n = (r.shown == shown and r.effective == effective and r.published == published and r.published_effective == effective) and 1 or 0
      -- the owner's re-add on load: saved order, then reverse order
      local c0 = Vm.counters.changed
      Vm._cell_active = true
      local ok2, err2 = pcall(function()
         sl_apply(attrs, 1)
         local a = sl_read(attrs)
         out.re_shown, out.re_effective, out.re_published = a.shown, a.effective, a.published
         out.clear_re_n = sl_clear(attrs) and 1 or 0
         sl_apply(attrs, -1)
         local b = sl_read(attrs)
         out.rev_shown, out.rev_effective, out.rev_published = b.shown, b.effective, b.published
         out.clear_rev_n = sl_clear(attrs) and 1 or 0
      end)
      Vm._cell_active = false
      assert(ok2, err2)
      out.re_equal_n = (out.re_shown == shown and out.re_effective == effective and out.re_published == published) and 1 or 0
      out.rev_equal_n = (out.rev_shown == shown and out.rev_effective == effective and out.rev_published == published) and 1 or 0
      out.cell_changed = Vm.counters.cell_changed
      out.changed_delta = Vm.counters.changed - c0
      out.done_n = 1
   end)
   Vm._cell_active = false
   if not ok then out.err = tostring(err) end
   sl_teardown(out)
   log:always('V565CELL sl_check found=%d equal=%d destroyed=%d', out.found_n, out.equal_n, out.destroyed_n)
   out.ok_n = out.done_n
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v565_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 35b8af73
