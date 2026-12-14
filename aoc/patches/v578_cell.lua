--[[
   V-578 population fixture (route aoc:drive_v578 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only). The module under test is client-local (the start menu's town-inventory warning); this file only
   changes the server value that the page's real population trace delivers, through the product's own setter
   PopulationFaction:set_inventory_state (population_faction.lua:1392-1395, the call Inventory makes at
   inventory.lua:1335-1340: _sv write + mark_changed -> one population delivery). Every precondition is read before the
   first world mutation.
     setup{cell}    precheck (player_1 population/inventory, the setter, inventory not full, state not 'full'); remembers
                    the original state. cell=1 (fix/control cells) writes the provenance marker _sv.aoc_v578_cell = true,
                    a remoted key the page module reads, so the marker survives the page reload; the delivery cell
                    leaves it down.
     set{state}     'full' or '' (INVENTORY_STATE.FULL / NONE, inventory.lua:41-45) through the setter
     citizen        one disposable citizen (create_new_citizen): an unrelated population change that re-delivers the
                    unchanged state, the way a growing town does
     state          the server value, the marker, inventory fullness
     cleanup        the citizen destroyed with exact accounting, the original state restored through the setter, the
                    marker cleared; a failed cleanup never reports ok
]]

local CELL = {}
local Point3 = _radiant.csg.Point3

local PLAYER = 'player_1'
local ALLOWED = { full = true, [''] = true }
local MARK = 'aoc_v578_cell'

local fx = {}

local function _pop()
   local p = stonehearth.population:get_population(PLAYER)
   assert(p, 'no population for ' .. PLAYER)
   assert(type(p.set_inventory_state) == 'function', 'PopulationFaction:set_inventory_state missing')
   return p
end

local function _inv()
   local inv = stonehearth.inventory:get_inventory(PLAYER)
   assert(inv, 'no inventory for ' .. PLAYER)
   return inv
end

local function _state_text(v)
   if v == nil then return '<nil>' end
   return tostring(v)
end

local function _snap(out)
   local p = _pop()
   out.server_state = _state_text(p._sv.inventory_state)
   out.marker_n = (p._sv[MARK] == true) and 1 or 0
   local inv = stonehearth.inventory:get_inventory(PLAYER)
   out.inventory_full_n = (inv and inv:is_full()) and 1 or 0
end

local function _origin()
   local o
   pcall(function()
      local t = stonehearth.town:get_town(PLAYER)
      o = t and t:get_landing_location()
   end)
   if not o then
      pcall(function()
         for _, c in _pop():get_citizens():each() do
            o = radiant.entities.get_world_grid_location(c)
            if o then break end
         end
      end)
   end
   assert(o, 'no origin (landing location or citizen)')
   return o
end

local function _ground(dx, dz)
   local o = _origin()
   local at
   pcall(function() at = radiant.terrain.get_point_on_terrain(Point3(o.x + dx, 0, o.z + dz)) end)
   assert(at, 'no terrain point at ' .. tostring(dx) .. ',' .. tostring(dz))
   return at
end

function CELL.setup(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.armed == nil, 'fixture already armed; cleanup first')
      local p = _pop()
      local inv = _inv()
      _snap(out)
      out.precheck_clear_n = (not inv:is_full() and p._sv.inventory_state ~= 'full' and p._sv[MARK] == nil) and 1 or 0
      assert(out.precheck_clear_n == 1, 'precheck: inventory full, state already full or a marker left: ' .. out.server_state)
      fx.armed = true
      fx.orig = p._sv.inventory_state
      fx.sets = 0
      out.original = _state_text(fx.orig)
      if arg and tonumber(arg.cell) == 1 then
         p._sv[MARK] = true
         p.__saved_variables:mark_changed()
         fx.marked = true
      end
      _snap(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.set(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.armed, 'fixture not armed')
      local state = arg and arg.state
      assert(type(state) == 'string' and ALLOWED[state], 'state not allowed: ' .. tostring(state))
      _pop():set_inventory_state(state)
      fx.sets = fx.sets + 1
      out.sets = fx.sets
      _snap(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.citizen()
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.armed, 'fixture not armed')
      assert(fx.citizen == nil, 'the disposable citizen already exists')
      local at = _ground(-12, -16)
      local c = _pop():create_new_citizen()
      fx.citizen = c
      radiant.terrain.place_entity(c, at)
      out.citizen_id = c:get_id()
      _snap(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.state()
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      _snap(out)
      out.armed_n = fx.armed and 1 or 0
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.cleanup()
   local out = { ok_n = 0, destroyed = 0, already_invalid = 0, still_valid = 0, restored_n = 0, sets = fx.sets or 0 }
   local errs = {}
   local ok, err = pcall(function()
      local c = fx.citizen
      if c then
         if not c:is_valid() then
            out.already_invalid = out.already_invalid + 1
         else
            local okd, ed = pcall(function() radiant.entities.destroy_entity(c) end)
            if okd and not c:is_valid() then out.destroyed = out.destroyed + 1
            else out.still_valid = out.still_valid + 1; errs[#errs + 1] = 'citizen: ' .. tostring(ed) end
         end
      end
      local p = _pop()
      if fx.armed then
         p:set_inventory_state(fx.orig)
         out.original = _state_text(fx.orig)
      end
      if p._sv[MARK] ~= nil then
         p._sv[MARK] = nil
         p.__saved_variables:mark_changed()
      end
      _snap(out)
      out.restored_n = (not fx.armed or p._sv.inventory_state == fx.orig) and 1 or 0
   end)
   out.destroy_err = table.concat(errs, ' | ')
   if not ok then out.err = tostring(err) end
   if ok and #errs == 0 and out.still_valid == 0 and out.restored_n == 1 and out.marker_n == 0 then out.ok_n = 1 end
   fx = {}
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v578_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 49b74e1a
