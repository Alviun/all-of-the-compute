--[[
   V-684 real fixture on demand (route aoc:drive_v684 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only). The module under test is client-local (the workshop's craftability marker);
   this file only lays out the server state that the page's own traces deliver:
     * a fixture citizen promoted to mason (the harness village has no mason, so its job info has no bench yet),
     * one hunk of stone on the ground in player_1's inventory (the usable tracker admits ground items),
     * on request one real mason workbench or its Northern Alliance equivalent, placed and registered in the
       inventory (the workbench tracker keys placed benches by uri, workbench_item_tracker.lua:7-12), or removed again.
   Every precondition is read before the first world mutation.
     setup              precheck (no mason bench or equivalent tracked), then the mason and the stone
     bench_place{uri}   one real bench of an allowed uri, placed and in the inventory
     bench_remove       the placed bench leaves the inventory (trackers drop its key), then is destroyed
     state              tracker presence per bench uri, usable stone count
     cleanup            bench and stone destroyed with exact accounting; the mason changed back to a worker
                        (a registered crafter is never destroyed)
]]

local CELL = {}
local Point3 = _radiant.csg.Point3

local PLAYER = 'player_1'
local JOB = 'stonehearth:jobs:mason'
local BENCH = 'stonehearth:mason:workbench'
local EQUIVALENT = 'stonehearth_ace:northern_alliance:mason:workbench'
local ALLOWED = { [BENCH] = true, [EQUIVALENT] = true }
local STONE = 'stonehearth:resources:stone:hunk_of_stone'

local fx = {}

local function _origin()
   local o
   pcall(function()
      local t = stonehearth.town:get_town(PLAYER)
      o = t and t:get_landing_location()
   end)
   if not o then
      pcall(function()
         for _, c in stonehearth.population:get_population(PLAYER):get_citizens():each() do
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

local function _inv()
   local inv = stonehearth.inventory:get_inventory(PLAYER)
   assert(inv, 'no inventory for ' .. PLAYER)
   return inv
end

local function _tracking(name)
   local tr = _inv():get_item_tracker(name)
   return tr and tr:get_tracking_data()
end

local function _tracked(uri)
   local td = _tracking('stonehearth:workbench_item_tracker')
   return (td and td:contains(uri)) and 1 or 0
end

-- the exact uri plus the catalog's equivalents, the order the UI reads them in
local function _bench_uris()
   local uris = { BENCH }
   local cd = stonehearth.catalog:get_catalog_data(BENCH)
   for _, u in ipairs(cd and cd.workshop_equivalents or {}) do uris[#uris + 1] = u end
   return uris
end

local function _usable_stone()
   local td = _tracking('stonehearth:usable_item_tracker')
   if not td or not td:contains(STONE) then return 0 end
   local d = td:get(STONE)
   local n = 0
   for _ in pairs(d and d.items or {}) do n = n + 1 end
   return n
end

local function _presence(out)
   local parts = {}
   for _, u in ipairs(_bench_uris()) do parts[#parts + 1] = u .. '=' .. _tracked(u) end
   out.presence = table.concat(parts, ',')
end

function CELL.setup()
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.crafter == nil, 'fixture already armed; cleanup first')
      local uris = _bench_uris()
      local any = 0
      for _, u in ipairs(uris) do any = any + _tracked(u) end
      _presence(out)
      out.equivalents = #uris - 1
      out.equivalent_listed_n = 0
      for _, u in ipairs(uris) do if u == EQUIVALENT then out.equivalent_listed_n = 1 end end
      out.precheck_clear_n = (any == 0) and 1 or 0
      out.stone_before = _usable_stone()
      assert(any == 0, 'a mason bench or an equivalent is already tracked: ' .. out.presence)
      assert(out.equivalent_listed_n == 1, EQUIVALENT .. ' is not a catalog equivalent of ' .. BENCH)
      local crafter_at, stone_at = _ground(-14, -12), _ground(-10, -14)
      local c = stonehearth.population:get_population(PLAYER):create_new_citizen()
      fx.crafter = c
      radiant.terrain.place_entity(c, crafter_at)
      c:add_component('stonehearth:job'):promote_to(JOB)
      local job_info = stonehearth.job:get_job_info(PLAYER, JOB)
      out.highest_level = job_info and tonumber(job_info._sv.highest_level) or -1
      local e = radiant.entities.create_entity(STONE, { owner = PLAYER })
      radiant.terrain.place_entity(e, stone_at, { force_iconic = false })
      local inv = _inv()
      if not inv:contains_item(e) then inv:add_item(e) end
      fx.stone = e
      out.stone_after = _usable_stone()
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.bench_place(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.crafter, 'fixture not armed')
      assert(fx.bench == nil, 'a bench is already placed; bench_remove first')
      local uri = tostring(arg and arg.uri or BENCH)
      assert(ALLOWED[uri], 'bench uri not allowed: ' .. uri)
      local b = radiant.entities.create_entity(uri, { owner = PLAYER })
      fx.bench = b
      fx.placed = (fx.placed or 0) + 1
      radiant.terrain.place_entity(b, _ground(-8, -12), { force_iconic = false })
      local inv = _inv()
      if not inv:contains_item(b) then inv:add_item(b) end
      out.uri = uri
      out.workshop_n = b:get_component('stonehearth:workshop') and 1 or 0
      out.tracked_n = _tracked(uri)
      _presence(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.bench_remove()
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      local b = fx.bench
      assert(b and b:is_valid(), 'no placed bench')
      local uri, id = b:get_uri(), b:get_id()
      _inv():remove_item(id)
      radiant.entities.destroy_entity(b)
      fx.bench = nil
      out.uri = tostring(uri)
      out.valid_n = b:is_valid() and 1 or 0
      out.tracked_n = _tracked(uri)
      _presence(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.state()
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      _presence(out)
      out.stone = _usable_stone()
      out.armed_n = fx.crafter and 1 or 0
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- Every created object is classified (destroyed / already invalid / still valid); a failed cleanup never reports ok.
function CELL.cleanup()
   local out = { ok_n = 0, destroyed = 0, already_invalid = 0, still_valid = 0, placed = fx.placed or 0 }
   local errs = {}
   local ok, err = pcall(function()
      local inv = _inv()
      for _, key in ipairs({ 'bench', 'stone' }) do
         local e = fx[key]
         if e then
            if not e:is_valid() then
               out.already_invalid = out.already_invalid + 1
            else
               local id = e:get_id()
               local okd, ed = pcall(function()
                  inv:remove_item(id)
                  radiant.entities.destroy_entity(e)
               end)
               if okd and not e:is_valid() then out.destroyed = out.destroyed + 1
               else out.still_valid = out.still_valid + 1; errs[#errs + 1] = key .. ': ' .. tostring(ed) end
            end
         end
      end
      out.demoted_n = 1
      if fx.crafter and fx.crafter:is_valid() then
         local okd, ed = pcall(function() fx.crafter:get_component('stonehearth:job'):promote_to('stonehearth:jobs:worker') end)
         out.demoted_n = okd and 1 or 0
         if not okd then errs[#errs + 1] = 'demote: ' .. tostring(ed) end
      end
      _presence(out)
      out.stone = _usable_stone()
   end)
   out.destroy_err = table.concat(errs, ' | ')
   if not ok then out.err = tostring(err) end
   if ok and #errs == 0 and out.still_valid == 0 and out.demoted_n == 1 then out.ok_n = 1 end
   fx = {}
   return out
end

--[[
   Delivery fixture (tools/cells/v684deliver.ps1: the default composition, the client module's cell flag stays down).
   It owns its own table, so it never shares an object with the cell fixture above, and it lists every object it
   creates by kind/id/uri. The page opens the workshop itself; nothing here reads or writes the client module.
     deliver_setup              precheck (no mason bench or equivalent tracked, neither fixture armed), then a mason
                                and one stone, as `setup` lays them out
     deliver_bench_place{uri}   one real bench of an allowed uri created, placed and in the inventory
     deliver_bench_remove       the placed bench destroyed; the inventory's own pre_destroy listener removes the item
                                (inventory.lua:301, 401-408), so the trackers drop its key
     deliver_cleanup            every listed object destroyed or classified (destroyed / removed by
                                deliver_bench_remove / already invalid / still valid); the mason changed back to a
                                worker (a registered crafter is never destroyed)
]]
local dx = {}

local function _dx_list(kind, e)
   dx.created[#dx.created + 1] = { kind = kind, id = e:get_id(), uri = e:get_uri(), entity = e }
end

function CELL.deliver_setup()
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.crafter == nil, 'the cell fixture is armed; cleanup first')
      assert(dx.crafter == nil, 'delivery fixture already armed; deliver_cleanup first')
      local uris = _bench_uris()
      local any = 0
      for _, u in ipairs(uris) do any = any + _tracked(u) end
      _presence(out)
      out.equivalents = #uris - 1
      out.precheck_clear_n = (any == 0) and 1 or 0
      out.stone_before = _usable_stone()
      assert(any == 0, 'a mason bench or an equivalent is already tracked: ' .. out.presence)
      local crafter_at, stone_at = _ground(-14, -12), _ground(-10, -14)
      dx.created, dx.removed = {}, {}
      local c = stonehearth.population:get_population(PLAYER):create_new_citizen()
      dx.crafter = c
      out.crafter = c:get_id()
      radiant.terrain.place_entity(c, crafter_at)
      c:add_component('stonehearth:job'):promote_to(JOB)
      out.job = tostring(c:get_component('stonehearth:job'):get_job_uri())
      local job_info = stonehearth.job:get_job_info(PLAYER, JOB)
      out.highest_level = job_info and tonumber(job_info._sv.highest_level) or -1
      local e = radiant.entities.create_entity(STONE, { owner = PLAYER })
      _dx_list('stone', e)
      radiant.terrain.place_entity(e, stone_at, { force_iconic = false })
      local inv = _inv()
      if not inv:contains_item(e) then inv:add_item(e) end
      out.stone = e:get_id()
      out.stone_after = _usable_stone()
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.deliver_bench_place(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(dx.crafter, 'delivery fixture not armed')
      assert(dx.bench == nil, 'a delivery bench is already placed; deliver_bench_remove first')
      local uri = tostring(arg and arg.uri or BENCH)
      assert(ALLOWED[uri], 'bench uri not allowed: ' .. uri)
      local b = radiant.entities.create_entity(uri, { owner = PLAYER })
      dx.bench = b
      _dx_list('bench', b)
      radiant.terrain.place_entity(b, _ground(-8, -12), { force_iconic = false })
      local inv = _inv()
      out.inventory_before_add_n = inv:contains_item(b) and 1 or 0
      if not inv:contains_item(b) then inv:add_item(b) end
      out.uri = uri
      out.bench = b:get_id()
      out.workshop_n = b:get_component('stonehearth:workshop') and 1 or 0
      out.tracked_n = _tracked(uri)
      _presence(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.deliver_bench_remove()
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      local b = dx.bench
      assert(b and b:is_valid(), 'no placed delivery bench')
      local uri, id = b:get_uri(), b:get_id()
      radiant.entities.destroy_entity(b)
      dx.bench = nil
      dx.removed[id] = true
      out.uri = tostring(uri)
      out.bench = id
      out.valid_n = b:is_valid() and 1 or 0
      out.tracked_n = _tracked(uri)
      _presence(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- A failed cleanup never reports ok; the delivery table is reset either way.
function CELL.deliver_cleanup()
   local out = { ok_n = 0, created = 0, destroyed = 0, removed = 0, already_invalid = 0, still_valid = 0,
                 demoted_n = 0, crafter_valid_n = 0 }
   local errs, objects = {}, {}
   local ok, err = pcall(function()
      local inv = _inv()
      for _, rec in ipairs(dx.created or {}) do
         out.created = out.created + 1
         local e, state = rec.entity, 'still_valid'
         if not e:is_valid() then
            if dx.removed and dx.removed[rec.id] then
               out.removed = out.removed + 1
               state = 'removed'
            else
               out.already_invalid = out.already_invalid + 1
               state = 'already_invalid'
            end
         else
            local okd, ed = pcall(function()
               inv:remove_item(rec.id)
               radiant.entities.destroy_entity(e)
            end)
            if okd and not e:is_valid() then
               out.destroyed = out.destroyed + 1
               state = 'destroyed'
            else
               out.still_valid = out.still_valid + 1
               errs[#errs + 1] = rec.kind .. ' ' .. tostring(rec.id) .. ': ' .. tostring(ed)
            end
         end
         objects[#objects + 1] = rec.kind .. ':' .. tostring(rec.id) .. ':' .. tostring(rec.uri) .. '=' .. state
      end
      local c = dx.crafter
      if c and c:is_valid() then
         out.crafter_valid_n = 1
         local okd, ed = pcall(function() c:get_component('stonehearth:job'):promote_to('stonehearth:jobs:worker') end)
         out.demoted_n = okd and 1 or 0
         if not okd then errs[#errs + 1] = 'demote: ' .. tostring(ed) end
         out.job_after = tostring(c:get_component('stonehearth:job'):get_job_uri())
      elseif c then
         errs[#errs + 1] = 'the fixture mason is no longer valid'
      end
      _presence(out)
      out.stone = _usable_stone()
   end)
   out.objects = table.concat(objects, ',')
   out.destroy_err = table.concat(errs, ' | ')
   if not ok then out.err = tostring(err) end
   if ok and #errs == 0 and out.still_valid == 0 and (dx.crafter == nil or out.demoted_n == 1) then out.ok_n = 1 end
   dx = {}
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v684_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b11c521f
