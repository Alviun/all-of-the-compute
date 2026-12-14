--[[
   V-375 live fixture (route aoc:drive_v375 via call_handlers/cell_dispatch_handler.lua,
   gated by mods.aoc.drive_rpc; harness only, never armed in play).

   Two simultaneously living Inventory instances: player_1 (A) and the fixture NPC
   player 'aoc_v375_b' (B), created exactly like the game's own NPC players
   (PlayerService:_create_npc_players -> add_player(id, kingdom, {is_npc, color})),
   so B owns a population, a town (RestockDirector:_get_max_errands reads its task
   groups), an Inventory and both ACE restock directors. Fixture entities stand on
   real terrain next to player_1's landing spot: a placed small crate holding one
   oak log, a placed ACE input bin (storage type input_crate, the second director)
   and a stockpile made by Inventory:create_stockpile. Ownership flips go through
   the real radiant.entities.set_player_id -> player_id traces ->
   StorageComponent:_update_player_id (sync trace) and
   StockpileComponent:_assign_to_player (trace callback; the driver reads after a
   settle). Inventory state is only READ here; the fix (patches/v375_ownership.lua)
   or stock decides what the maps contain.
     setup     create B and the entities; V375._cell_active marks the whole fixture
               window so the product counters/receipt stay untouched (G-849)
     flip      {which=crate|bin|sp, to=a|b|blank}
     state     per entity and inventory: storage map type, stockpile map, director
               storage filter, inventory filter fn, owner; the log's item membership;
               V375 counters; fix installed
     destroy   destroy the named fixture entity (the global pre_destroy cleanup)
     teardown  destroy what is left; B stays like any NPC player until process exit
               (the harness never saves this world)
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v375cell'))
local Point3 = _radiant.csg.Point3

local B_ID = 'aoc_v375_b'
local CRATE_URI = 'stonehearth:containers:small_crate'
local BIN_URI = 'stonehearth_ace:containers:amphora'   -- storage type input_crate (INPUT_BIN director)
local LOG_URI = 'stonehearth:resources:wood:oak_log'

local fx = { crate = nil, bin = nil, sp = nil, lg = nil, b_origin = '', errors = 0 }

local function _v375()
   local m = require 'patches.v375_ownership'
   return m
end

local function _inv(pid)
   return stonehearth.inventory:get_inventory(pid)
end

local function _storage_type(inv, id)
   if not inv or not inv._sv or not inv._sv._storage then return '' end
   for typ, map in pairs(inv._sv._storage) do
      if map[id] then return tostring(typ) end
   end
   return ''
end

local function _in_stockpiles(inv, id)
   return inv and inv._sv and inv._sv._stockpiles and inv._sv._stockpiles[id] ~= nil
end

local function _director_has(inv, id)
   local n = 0
   for _, d in pairs((inv and inv._restock_directors) or {}) do
      if type(d) == 'table' and d._storage_filters and d._storage_filters[id] then n = n + 1 end
   end
   return n
end

local function _filter_fn_has(inv, id)
   return inv and inv._storage_to_filter_fn and inv._storage_to_filter_fn[id] ~= nil
end

local function _item_in(inv, id)
   return inv and inv._sv and inv._sv._items and inv._sv._items[id] ~= nil
end

local function _mem(tag, e, out)
   local id = (e and e:is_valid()) and e:get_id() or -1
   out[tag .. '_id'] = id
   out[tag .. '_owner'] = (id > 0) and tostring(radiant.entities.get_player_id(e)) or ''
   for _, side in ipairs({ { 'a', 'player_1' }, { 'b', B_ID } }) do
      local inv = _inv(side[2])
      local k = tag .. '_' .. side[1]
      out[k .. '_storage'] = (id > 0) and _storage_type(inv, id) or ''
      out[k .. '_stockpile'] = ((id > 0) and _in_stockpiles(inv, id)) and 1 or 0
      out[k .. '_dir'] = (id > 0) and _director_has(inv, id) or 0
      out[k .. '_filter'] = ((id > 0) and _filter_fn_has(inv, id)) and 1 or 0
   end
end

local function _origin()
   local o
   pcall(function()
      local t = stonehearth.town:get_town('player_1')
      o = t and t:get_landing_location()
   end)
   if not o then
      pcall(function()
         for _, c in stonehearth.population:get_population('player_1'):get_citizens():each() do
            o = radiant.entities.get_world_grid_location(c)
            if o then break end
         end
      end)
   end
   assert(o, 'no origin (landing location or citizen)')
   return o
end

local function _ground(o, dx, dz)
   local p = Point3(o.x + dx, o.y, o.z + dz)
   local on
   pcall(function() on = radiant.terrain.get_point_on_terrain(p) end)
   return on or p
end

local function _ensure_b()
   if _inv(B_ID) then return 'existing' end
   -- The game's own NPC creation shape (player_service.lua:229-232). The ascendancy
   -- kingdom file carries no amenity_to_strangers, so B is neutral to player_1.
   local ok, err = pcall(function()
      stonehearth.player:add_player(B_ID, 'stonehearth:kingdoms:ascendancy', { is_npc = true, color = Point3(200, 120, 40) })
   end)
   assert(ok, 'add_player(B) failed: ' .. tostring(err))
   assert(_inv(B_ID), 'B inventory missing after add_player')
   assert(stonehearth.town:get_town(B_ID), 'B town missing after add_player')
   return 'created'
end

function CELL.setup()
   local V375 = _v375()
   V375._cell_active = true
   fx.b_origin = _ensure_b()
   local o = _origin()
   local out = { ok = true, ok_n = 1, b = fx.b_origin, err = '' }
   -- Crate ROOT form placed on terrain: radiant.terrain.place_entity swaps in the
   -- iconic form unless force_iconic=false (terrain.lua:105-116; batch114 placed
   -- the icon and the root never registered). Then one log is stored inside (A's item).
   fx.crate = radiant.entities.create_entity(CRATE_URI, { owner = 'player_1' })
   radiant.terrain.place_entity(fx.crate, _ground(o, 6, 6), { force_iconic = false })
   fx.lg = radiant.entities.create_entity(LOG_URI, { owner = 'player_1' })
   local sc = fx.crate:get_component('stonehearth:storage')
   assert(sc, 'crate has no storage component')
   assert(sc:add_item(fx.lg, true), 'log not accepted by the crate')
   -- The village builds houses all boot long and fetches wood from any storage
   -- (batch116: the log left the crate within 15 s). The crate holds the AI
   -- reservation lease on its own log, which item_search and the restock
   -- directors respect; released at teardown.
   assert(stonehearth.ai:acquire_ai_lease(fx.lg, fx.crate), 'reservation lease on the log refused')
   -- ACE input bin (missing without ACE: recorded, the bin arms then read absent).
   local okb, eb = pcall(function()
      fx.bin = radiant.entities.create_entity(BIN_URI, { owner = 'player_1' })
      radiant.terrain.place_entity(fx.bin, _ground(o, 9, 6), { force_iconic = false })
   end)
   if not okb then fx.bin = nil; out.err = 'bin: ' .. tostring(eb) end
   -- Stockpile through the real inventory API (stockpile + storage components).
   fx.sp = _inv('player_1'):create_stockpile(_ground(o, 6, 9), { x = 2, y = 2 })
   out.crate_id, out.bin_id, out.sp_id, out.log_id =
      fx.crate:get_id(), fx.bin and fx.bin:get_id() or -1, fx.sp:get_id(), fx.lg:get_id()
   log:always('V375LIVE setup b=%s crate=%d bin=%d sp=%d log=%d', fx.b_origin, out.crate_id, out.bin_id, out.sp_id, out.log_id)
   return out
end

function CELL.state()
   local out = { ok = true, ok_n = 1, err = '' }
   _mem('crate', fx.crate, out)
   _mem('bin', fx.bin, out)
   _mem('sp', fx.sp, out)
   local lid = (fx.lg and fx.lg:is_valid()) and fx.lg:get_id() or -1
   out.log_id = lid
   out.log_a = ((lid > 0) and _item_in(_inv('player_1'), lid)) and 1 or 0
   out.log_b = ((lid > 0) and _item_in(_inv(B_ID), lid)) and 1 or 0
   local ca = (lid > 0) and _inv('player_1') and _inv('player_1'):container_for(fx.lg)
   local cb = (lid > 0) and _inv(B_ID) and _inv(B_ID):container_for(fx.lg)
   out.log_container_a = ca and ca:get_id() or -1
   out.log_container_b = cb and cb:get_id() or -1
   out.b_exists = _inv(B_ID) and 1 or 0
   -- Dead entries left in a saved stockpile map (the stale-map consequence after destroy).
   for _, side in ipairs({ { 'a', 'player_1' }, { 'b', B_ID } }) do
      local inv, dead, total = _inv(side[2]), 0, 0
      for _, e in pairs((inv and inv._sv and inv._sv._stockpiles) or {}) do
         total = total + 1
         if not (e and e:is_valid()) then dead = dead + 1 end
      end
      out[side[1] .. '_stockpiles_dead'] = dead
      out[side[1] .. '_stockpiles_total'] = total
   end
   local V375 = _v375()
   local c = V375.counters or {}
   out.storage_deregs, out.cell_deregs = c.storage_deregs or 0, c.cell_deregs or 0
   out.stockpile_reassigns, out.cell_reassigns = c.stockpile_reassigns or 0, c.cell_reassigns or 0
   out.fix_err = c.err or 0
   out.cell_active = V375._cell_active and 1 or 0
   local SC = radiant.mods.require('stonehearth.components.storage.storage_component')
   out.fix_installed = (rawget(SC, '_sperf_v375') ~= nil) and 1 or 0
   out.fixture_errors = fx.errors
   return out
end

function CELL.flip(arg)
   local which, to = tostring(arg and arg.which), tostring(arg and arg.to)
   local e = fx[which]
   assert(e and e:is_valid(), 'no fixture entity ' .. which)
   local pid = (to == 'a' and 'player_1') or (to == 'b' and B_ID) or (to == 'blank' and '')
   assert(pid ~= nil, 'bad target ' .. to)
   local ok, err = pcall(radiant.entities.set_player_id, e, pid)
   if not ok then fx.errors = fx.errors + 1 end
   local owner = tostring(radiant.entities.get_player_id(e))
   local errtxt = ok and '' or tostring(err)   -- pcall's second value is a return value on success
   log:always('V375LIVE flip %s -> %s ok=%s owner_now=%s err=%s', which, pid == '' and '<blank>' or pid, tostring(ok), owner, errtxt)
   return { ok = ok, ok_n = ok and 1 or 0, which = which, to = pid, owner_now = owner, err = errtxt }
end

function CELL.destroy(arg)
   local which = tostring(arg and arg.which)
   local e = fx[which]
   assert(e and e:is_valid(), 'no fixture entity ' .. which)
   local id = e:get_id()
   -- The stored log leaves through the inventory's own pre_destroy path first, so
   -- no item is left pointing at a dead container.
   if which == 'crate' and fx.lg and fx.lg:is_valid() then
      pcall(radiant.entities.destroy_entity, fx.lg)
      fx.lg = nil
   end
   local ok, err = pcall(radiant.entities.destroy_entity, e)
   if ok then fx[which] = nil else fx.errors = fx.errors + 1 end
   log:always('V375LIVE destroy %s(%d) ok=%s err=%s', which, id, tostring(ok), tostring(err or ''))
   return { ok = ok, ok_n = ok and 1 or 0, which = which, id = id, err = tostring(err or '') }
end

function CELL.teardown()
   local n = 0
   if fx.lg and fx.lg:is_valid() and fx.crate and fx.crate:is_valid() then
      pcall(function() stonehearth.ai:release_ai_lease(fx.lg, fx.crate) end)
   end
   for _, k in ipairs({ 'lg', 'crate', 'bin', 'sp' }) do
      local e = fx[k]
      if e and e:is_valid() then
         pcall(radiant.entities.destroy_entity, e)
         n = n + 1
      end
      fx[k] = nil
   end
   local V375 = _v375()
   V375._cell_active = false
   log:always('V375LIVE teardown destroyed=%d fixture_errors=%d', n, fx.errors)
   return { ok = true, ok_n = 1, destroyed = n, fixture_errors = fx.errors }
end

function CELL.drive(cmd, arg)
   assert(cmd == 'setup' or cmd == 'state' or cmd == 'flip' or cmd == 'destroy' or cmd == 'teardown', 'unknown command')
   return CELL[cmd](arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2dba692e
