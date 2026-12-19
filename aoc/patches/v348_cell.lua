--[[
   V-348 CLIENT cell (route aoc:drive_v348 with endpoint client via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only). Drives the exact seam the template_dep_guard wraps -- ACE
   template_utils.load_template_as_temp(template_id, base_id) (template_utils.lua:405-436), the call
   BuildingService:load_building_command makes (building_client_service.lua:907) -- with REAL Workshop building
   templates that reference a mod that is not installed (package 3472577896: 03dd459f... misses the fixture alias
   archipelago_biome:decoration:fisher_sign, 2a1d37ff... the brush alias cm:build:brushes:pattern:wood_blended_diagonal)
   and with a healthy template right after. Every load is pcall'ed here, so neither leg leaves an engine error block;
   the raw shipped error text and the registry leak (data registered under the temp building's bids, next_bid advanced)
   are the control's positive outcome, the guard's friendly text + cleanup counters the fix's.
     load     { template_id } -> ok/err text, next_bid before/after, registered bids in the range, temp entity handling
     counters the guard's counters (fix leg) and whether it is installed
     cleanup  remove every data still registered in the recorded bid ranges (the shipped leak) so the boot ends clean
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v348_cell'))

local fx = { ranges = {} }

local function _guard()
   local m = require 'patches.template_dep_guard'
   return m
end

local function _registered(B, lo, hi)
   local n, bids = 0, {}
   for bid = lo, hi do
      local ok, has = pcall(function() return B:has_data(bid) end)
      if ok and has then n = n + 1; bids[#bids + 1] = bid end
   end
   return n, table.concat(bids, ',')
end

function CELL.load(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      local tid = tostring(arg and arg.template_id or '')
      assert(tid ~= '', 'template_id missing')
      -- V-1628: without ACE the game's own template_utils is the seam (ACE overrides the file)
      local TU = radiant.mods.require(rawget(_G, 'stonehearth_ace') and 'stonehearth_ace.lib.building.template_utils' or 'stonehearth.lib.building.template_utils')
      local B = stonehearth.building
      assert(type(TU) == 'table' and type(TU.load_template_as_temp) == 'function', 'template_utils missing')
      assert(type(B) == 'table' and type(B.get_next_bid) == 'function', 'client building service missing')
      local d = debug.getinfo(TU.load_template_as_temp, 'S')
      out.seam_owner = tostring(d.short_src):sub(-50)
      out.seam_guarded = tostring(d.short_src):find('template_dep_guard', 1, true) ~= nil
      local bid0 = B:get_next_bid()
      out.bid_before = bid0
      local rets = { pcall(TU.load_template_as_temp, tid, bid0) }
      out.load_ok = rets[1] == true
      local bid1 = B:get_next_bid()
      out.bid_after = bid1
      local hi = math.max(bid0, bid1 + 64)
      if out.load_ok then
         local building = rets[2]
         out.returned_entity = building ~= nil and type(building.get_id) == 'function'
         out.entity_id = out.returned_entity and building:get_id() or -1
         local bc = out.returned_entity and building:get('stonehearth:build2:temp_building') or nil
         -- TempBuilding:finish (temp_building.lua:127-132) has already unregistered every data entry and cleared
         -- _data; what remains of a healthy load is the temp entity with its temp structures/fixtures as children
         local n = 0
         if bc and bc._data then for _ in pairs(bc._data) do n = n + 1 end end
         out.data_count = n
         out.entries_converted = bid1 - bid0 - 1
         local children = 0
         pcall(function()
            local ec = building:get_component('entity_container')
            if ec then for _ in ec:each_child() do children = children + 1 end end
         end)
         out.children_n = children
         pcall(function()
            local b = bc and bc:get_bounds()
            out.bounds = b and tostring(b) or ''
         end)
         out.entity_valid_before = out.returned_entity and building:is_valid() or false
         out.registered_n, out.registered_bids = _registered(B, bid0, hi)
         -- the cell owns the healthy temp building (the placement tool never ran): destroy it as the tool would
         -- (template_placement_tool.lua:220), children cascade
         if out.returned_entity then radiant.entities.destroy_entity(building) end
         out.entity_valid_after = out.returned_entity and building:is_valid() or false
         out.registered_after_n = select(1, _registered(B, bid0, hi))
      else
         local e = tostring(rets[2] or '')
         out.err_text = e:sub(1, 240)
         out.err_friendly = e:find('This building template', 1, true) ~= nil
         out.err_raw_alias = e:find('has no alias named', 1, true) ~= nil
         out.err_raw_follow = e:find('fixture_utils.lua:159', 1, true) ~= nil or e:find('fixture_utils.lua:153', 1, true) ~= nil
         out.registered_n, out.registered_bids = _registered(B, bid0, hi)
         fx.ranges[#fx.ranges + 1] = { lo = bid0, hi = hi }
      end
      log:always('V348CELL load %s ok=%s bids %d->%d registered=%d friendly=%s', tid:sub(1, 8), tostring(out.load_ok), bid0, bid1, out.registered_n or -1, tostring(out.err_friendly))
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.counters(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      local G = _guard()
      for k, v in pairs(G.counters or {}) do out['g_' .. k] = v end
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.cleanup(arg)
   local out = { ok_n = 0, removed_n = 0, ranges_n = #fx.ranges }
   local ok, err = pcall(function()
      local B = stonehearth.building
      for _, r in ipairs(fx.ranges) do
         for bid = r.lo, r.hi do
            local okH, has = pcall(function() return B:has_data(bid) end)
            if okH and has then
               local okR = pcall(function() B:remove_data(B:get_data(bid)) end)
               if okR then out.removed_n = out.removed_n + 1 end
            end
         end
      end
      fx.ranges = {}
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- V-1247: the guard's texts on the players' path. The client's load_json of a missing alias does not raise: it logs
-- the native "has no alias named" block (the same text whether the mod is installed or not) and returns nil, so
-- fixture_utils.lua:159 fails next. Both items go through the live :159 follow-error classification with the real
-- silent probe and the host's real mod list: one in an installed mod (ACE), the players' hyphenated Workshop item.
function CELL.messages(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      local G = _guard()
      out.v1247 = G._v1247 == true
      local follow = "stonehearth_ace/lib/building/fixture_utils.lua:159: attempt to index local 'json' (a nil value)"
      local ace_uri = 'stonehearth_ace:aoc_cell_v1247_no_such_item'
      local okA, eA = pcall(radiant.resources.load_json, ace_uri)
      out.ace_raw = okA and ('returned ' .. type(eA)) or ('raised ' .. tostring(eA):sub(1, 160))
      out.ace_probe_nil = G._dep.probe_json(ace_uri) == nil
      out.ace_text = tostring(G._classify(follow, { legacy = false, fixture_uri = ace_uri }))
      local uri = 'yangz-yings:decoration:grey_throw_rug'
      local okH, eH = pcall(radiant.resources.load_json, uri)
      out.hy_raw = okH and ('returned ' .. type(eH)) or ('raised ' .. tostring(eH):sub(1, 160))
      out.hy_probe_nil = G._dep.probe_json(uri) == nil
      out.hy_text = tostring(G._classify(follow, { legacy = false, fixture_uri = uri }))
      out.ace_installed = tostring(G._dep.mod_installed('stonehearth_ace'))
      out.hy_installed = tostring(G._dep.mod_installed('yangz-yings'))
      log:always('V348CELL messages v1247=%s ace=[%s] hy=[%s]', tostring(out.v1247), out.ace_text:sub(1, 90), out.hy_text:sub(1, 90))
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- V-1248: the vine renderer's V-123 reconcile with a destroyed selection, on the live (patched) class. A client
-- authoring entity is selected through the real selection service and then destroyed, so the service still returns
-- the dead reference; an instance of the live VineRenderer class is initialized as the engine does when a vine comes
-- into view (render entity, node and datastore modelled, the vine a real authoring entity), with the "highlight the
-- whole vine" setting answered on for that one call (the player's setting is never written). Selection restored after.
function CELL.vine(arg)
   local out = { ok_n = 0 }
   local GS = stonehearth_ace and stonehearth_ace.gameplay_settings
   local own_get = GS and rawget(GS, 'get_gameplay_setting')
   local ok, err = pcall(function()
      local VR = radiant.mods.require('stonehearth_ace.renderers.vine.vine_renderer')
      out.patched = rawget(VR, '_sperf_v123') == true
      local sel0 = stonehearth.selection:get_selected()
      local gone = _radiant.client.create_authoring_entity('stonehearth:resources:wood:oak_log')
      stonehearth.selection:select_entity(gone)
      _radiant.client.destroy_authoring_entity(gone:get_id())
      out.stale_valid = gone:is_valid()
      out.selected_is_stale = rawequal(stonehearth.selection:get_selected(), gone)
      local vine = _radiant.client.create_authoring_entity('stonehearth:resources:wood:oak_log')
      local trace = { on_changed = function(t) return t end, push_object_state = function(t) return t end, destroy = function() end }
      local ds = { get_data = function() return { render_directions = {} } end, trace = function() return trace end }
      local node = { add_group_node = function() return { destroy = function() end } end }
      local re = { get_entity = function() return vine end, get_node = function() return node end }
      local base_get = GS.get_gameplay_setting   -- the method as the service resolves it now
      GS.get_gameplay_setting = function(self, mod, key)
         if mod == 'stonehearth_ace' and key == 'highlight_entire_vine_on_select' then return true end
         return base_get(self, mod, key)
      end
      local r = setmetatable({}, { __index = VR })
      local okI, errI = pcall(function() r:initialize(re, ds) end)
      GS.get_gameplay_setting = own_get
      out.init_ok = okI
      out.init_err = okI and '' or tostring(errI):sub(1, 160)
      out.selected_after = tostring(r._selected)
      pcall(function() if r._selection_listener then r._selection_listener:destroy() end end)
      pcall(function() if r._gameplay_settings_changed then r._gameplay_settings_changed:destroy() end end)
      _radiant.client.destroy_authoring_entity(vine:get_id())
      stonehearth.selection:select_entity((sel0 and sel0:is_valid()) and sel0 or nil)
      log:always('V348CELL vine patched=%s init_ok=%s selected_after=%s err=%s', tostring(out.patched), tostring(okI), out.selected_after, out.init_err)
      out.ok_n = 1
   end)
   if GS then GS.get_gameplay_setting = own_get end
   if not ok then out.err = tostring(err) end
   return out
end

-- V-819: counts the dirt nodes the field renderer creates (create_qubicle_matrix_node with the 'dirt_plot' matrix, the
-- one ACE's _create_node uses) between arm and read; disarm restores the native entry. The cell's own field only.
local _q = nil
function CELL.qubicle(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      local what = tostring(arg and arg.what or '')
      local C = _radiant.client
      if what == 'arm' then
         -- counts ACE's _create_node calls of the one field renderer whose entity is the cell's field (other fields
         -- and planters in the world also create dirt_plot nodes)
         assert(_q == nil, 'already armed')
         local fid = tonumber(arg and arg.field)
         local FF = radiant.mods.require('stonehearth.renderers.farmer_field.farmer_field_renderer')
         local orig = FF._create_node
         _q = { FF = FF, orig = orig, n = 0, other = 0 }
         FF._create_node = function(self, pt, model_data)
            local okid, id = pcall(function() return self._entity:get_id() end)
            if okid and id == fid then _q.n = _q.n + 1 else _q.other = _q.other + 1 end
            return orig(self, pt, model_data)
         end
         out.armed = fid ~= nil
      elseif what == 'read' then
         out.created = _q and _q.n or -1
         out.other_fields = _q and _q.other or -1
         if _q then _q.n = 0; _q.other = 0 end
         local okv, V = pcall(function() local m = require 'patches.v819_dirtreuse'; return m end)
         if okv and type(V) == 'table' and V.counters then
            for k, v in pairs(V.counters) do out['v819_' .. k] = v end
         end
      elseif what == 'disarm' then
         if _q then _q.FF._create_node = _q.orig end
         out.restored = _q ~= nil
         _q = nil
      end
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- V-812: reset or read the ui mode listener census (aoc/patches/v812_census.lua) for the cell's mode switches.
function CELL.v812(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      local V = require 'patches.v812_census'
      local what = tostring(arg and arg.what or '')
      if what == 'reset' then
         V.reset()
      else
         local parts = {}
         for label, r in pairs(V.snapshot()) do
            parts[#parts + 1] = string.format('%s:%d/%d/%d', label, r.calls, r.us, r.max)
         end
         table.sort(parts)
         out.rows = table.concat(parts, ' ')
      end
      out.wrapped = #V.wrapped
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v348_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file fa9694b0
