--[[
   V-137 census cell (CLIENT route aoc:drive_v137 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only). Needs the v137 census installed.

   'probe'  read-only: census and delivered-phase state, the live heatmap service (shown, map, saved tiles), counters.
   'run'    drives the REAL ACE _update_tiles (through whatever owns the other heatmap slots -- the delivered phase or
            stock) on a harness instance, never the live service: an instance whose class is the live
            HeatmapService, with a counting stand-in render node (no quads reach the renderer), a counting
            stand-in datastore (no probe value reaches the UI), its own saved-tile caches, and a settings proxy
            over the live builtin settings object carrying show's defaults (heatmap_service.lua:88-97) on the
            proxy only. Valuation reads the real world (entity cube queries, terrain blocks). No highlights.
            A drag path of brick origins O, O+(1,0,1), O+(2,0,2), O+(3,0,3), O (the stock probe rule calls
            _update_tiles only for a changed brick, :222-230), each probe's census deltas checked against
            the stand-ins: quads == window cells, one probe-value mark per probe, samples == new saved tiles,
            entity-mode tile queries == new saved tiles (location mode: none), min/max visits == saved tiles at
            entry on the stock path and none on the delivered builtin path, the revisit adds nothing.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v137_cell'))
local Point3 = _radiant.csg.Point3

local KEYS = { 'probes', 'tile_queries', 'samples', 'new_tiles', 'minmax_visits', 'region3_allocs', 'quads',
               'relevant_calls_tile', 'relevant_true_tile', 'probe_value_same', 'probe_value_changed',
               'probe_value_first', 'wall_us', 'ore_samples', 'ore_block_reads_min', 'ore_block_reads_max' }
CELL.KEYS = KEYS
local PATH = { { 0, 0 }, { 1, 1 }, { 2, 2 }, { 3, 3 }, { 0, 0 } }
CELL.PATH = PATH

local function C()
   local m = require 'patches.v137_census'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

local function count(t)
   local k = 0
   if type(t) == 'table' then for _ in pairs(t) do k = k + 1 end end
   return k
end

local function svc()
   local ace = rawget(_G, 'stonehearth_ace')
   return type(ace) == 'table' and rawget(ace, 'heatmap') or nil
end

local function H()
   local m = radiant.mods.require('stonehearth_ace.services.client.heatmap.heatmap_service')
   return m
end

function CELL.probe()
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local Cm = C()
      out.nonce = tostring(radiant.util.get_config('v137_nonce', 'none'))
      out.census_live_n = Cm.is_armed() and 1 or 0
      local Hc = H()
      out.v137_fix_n = (type(Hc) == 'table' and rawget(Hc, '_sperf_v137') == true) and 1 or 0
      out.census_on_class_n = (type(Hc) == 'table' and rawget(Hc, '_aoc_v137c') == true) and 1 or 0
      local s = svc()
      out.svc_n = s and 1 or 0
      out.shown_n = (s and rawget(s, '_heatmap_node') ~= nil) and 1 or 0
      out.map = s and s._settings and tostring(s._settings.name) or 'none'
      out.saved_tiles = s and count(rawget(s, '_saved_tiles')) or -1
      out.maps = ''
      if s and type(s._heatmaps) == 'table' then
         local names = {}
         for k in pairs(s._heatmaps) do names[#names + 1] = tostring(k) end
         table.sort(names)
         out.maps = table.concat(names, ',')
      end
      for k, v in pairs(Cm.counters) do out['c_' .. k] = v end
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V137CELL probe ok=%d nonce=%s live=%s v137_fix=%s shown=%s map=%s maps=%s probes=%s queries[tile=%s other=%s] err=%s',
      out.ok_n, tostring(out.nonce), tostring(out.census_live_n), tostring(out.v137_fix_n), tostring(out.shown_n),
      tostring(out.map), tostring(out.maps), tostring(out.c_probes), tostring(out.c_tile_queries),
      tostring(out.c_other_queries_shown), out.err)
   return out
end

-- A world point to probe around: the arg's origin, else the first root child standing on the terrain.
local function origin_from(a)
   if type(a.origin) == 'table' and a.origin.x then
      return Point3(tonumber(a.origin.x), tonumber(a.origin.y), tonumber(a.origin.z)), 'arg'
   end
   local root = radiant._root_entity
   local ec = root and root:get_component('entity_container')
   assert(ec, 'root entity container missing')
   for _, e in ec:each_child() do
      local p = e and e:is_valid() and radiant.entities.get_world_grid_location(e)
      if p and p.y > 0 then
         return Point3(p.x, p.y - 1, p.z), tostring(e:get_uri())
      end
   end
   error('no root child with a world location to probe around')
end

local function proxy(live)
   local P = setmetatable({}, { __index = live })
   rawset(P, 'fn_get_entity_heat_value', live.fn_get_entity_heat_value or function() end)
   rawset(P, 'fn_get_location_heat_value', live.fn_get_location_heat_value or function() end)
   rawset(P, 'default_heat_value', live.default_heat_value or 0)
   rawset(P, 'default_color', live.default_color or _radiant.csg.Color4(255, 0, 255, 255))
   rawset(P, 'radius', live.radius or 0)
   rawset(P, 'MAX_SQUARED_RADIUS', P.radius * P.radius)
   rawset(P, 'sample_denominator', (live.sample_denominator ~= 0 and live.sample_denominator) or 1)
   rawset(P, 'raycast_origin', live.raycast_origin or Point3(0, stonehearth.constants.raycast.STANDING_RAYCAST_HEIGHT, 0))
   rawset(P, 'shape', live.shape or 'square')
   rawset(P, 'checkerboard', live.checkerboard or false)
   return P
end

function CELL.run(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local Cm = C()
      assert(Cm.is_armed(), 'v137 census not installed')
      local a = type(arg) == 'table' and arg or {}
      local key = tostring(a.key or 'wilderness')
      local builtin = tonumber(a.builtin) == 1
      local s = svc()
      assert(s, 'live heatmap service missing')
      local live = type(s._heatmaps) == 'table' and s._heatmaps[key] or nil
      assert(live, 'settings for ' .. key .. ' not loaded by the live service')
      local Hc = H()
      local delivered = rawget(Hc, '_sperf_v137') == true
      assert(not builtin or delivered, 'builtin path requested but the delivered phase is not installed')
      local LIVE_FIELDS = { 'MAX_SQUARED_RADIUS', 'raycast_origin', 'default_color', 'default_heat_value', 'shape',
                            'checkerboard', 'sample_denominator', 'radius' }
      local live0 = {}
      for i, f in ipairs(LIVE_FIELDS) do live0[i] = rawget(live, f) end
      local svc_saved0 = count(rawget(s, '_saved_tiles'))
      local svc_value0 = s._sv and s._sv.current_probe_value
      local P = proxy(live)
      local node = { quads = 0, clears = 0, buffers = 0 }
      function node:clear() self.clears = self.clears + 1 end
      function node:add_filled_xz_quad() self.quads = self.quads + 1 end
      function node:create_buffers() self.buffers = self.buffers + 1 end
      local ds = { marks = 0 }
      function ds:mark_changed() self.marks = self.marks + 1 end
      local inst = setmetatable({ _settings = P, _saved_tiles = {}, _saved_checkerboard = {}, _hilighted_item_ids = {},
                                  _heatmap_node = node, _sv = {}, __saved_variables = ds,
                                  _sperf_v137_builtin = builtin and key or nil }, { __index = Hc })
      local o, src = origin_from(a)
      out.key, out.builtin_n, out.delivered_n, out.origin_src = key, builtin and 1 or 0, delivered and 1 or 0, src
      out.origin = string.format('%d,%d,%d', o.x, o.y, o.z)
      out.radius, out.shape, out.checker_n = P.radius, tostring(P.shape), P.checkerboard and 1 or 0
      out.mode = tostring(P.valuation_mode)
      local entity = P.valuation_mode == 'entity'
      local cells = Cm.window_cells(P.radius, P.shape)
      out.window_cells = cells
      local good = { quads = true, marks = true, samples = true, queries = true, minmax = true, derived_quads = true }
      local rows = {}
      local c = Cm.counters
      for i, step in ipairs(PATH) do
         local before = {}
         for _, k in ipairs(KEYS) do before[k] = c[k] end
         local saved0 = count(inst._saved_tiles)
         local q0, m0 = node.quads, ds.marks
         inst:_update_tiles(Point3(o.x + step[1], o.y, o.z + step[2]))
         local d = {}
         for _, k in ipairs(KEYS) do d[k] = c[k] - before[k] end
         local nq, nm = node.quads - q0, ds.marks - m0
         if nq ~= cells then good.quads = false end
         if d.quads ~= cells then good.derived_quads = false end
         if nm ~= 1 then good.marks = false end
         if d.samples ~= d.new_tiles then good.samples = false end
         if entity and d.tile_queries ~= d.new_tiles then good.queries = false end
         if not entity and d.tile_queries ~= 0 then good.queries = false end
         if builtin and d.minmax_visits ~= 0 then good.minmax = false end
         if not builtin and d.minmax_visits ~= saved0 then good.minmax = false end
         rows[#rows + 1] = string.format('%d:new=%d,q=%d,s=%d,mm=%d,r3=%d,quads=%d,marks=%d,us=%d,same=%d', i, d.new_tiles,
            d.tile_queries, d.samples, d.minmax_visits, d.region3_allocs, nq, nm, d.wall_us, d.probe_value_same)
         out['p' .. i .. '_new'], out['p' .. i .. '_queries'], out['p' .. i .. '_samples'] = d.new_tiles, d.tile_queries, d.samples
         out['p' .. i .. '_minmax'], out['p' .. i .. '_region3'], out['p' .. i .. '_wall_us'] = d.minmax_visits, d.region3_allocs, d.wall_us
         out['p' .. i .. '_ore_reads_min'], out['p' .. i .. '_ore_reads_max'] = d.ore_block_reads_min, d.ore_block_reads_max
      end
      out.rows = table.concat(rows, ' ')
      out.quads_match_n = good.quads and 1 or 0
      out.derived_quads_match_n = good.derived_quads and 1 or 0
      out.marks_match_n = good.marks and 1 or 0
      out.samples_match_n = good.samples and 1 or 0
      out.queries_match_n = good.queries and 1 or 0
      out.minmax_match_n = good.minmax and 1 or 0
      out.revisit_new = out.p5_new
      out.first_new = out.p1_new
      out.saved_final = count(inst._saved_tiles)
      local untouched = true
      for i, f in ipairs(LIVE_FIELDS) do
         if not rawequal(rawget(live, f), live0[i]) then untouched = false end
      end
      out.live_untouched_n = (untouched and count(rawget(s, '_saved_tiles')) == svc_saved0
                              and rawequal(s._sv and s._sv.current_probe_value, svc_value0)) and 1 or 0
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V137CELL run ok=%d key=%s builtin=%s mode=%s r=%s shape=%s cells=%s match[quads=%s derived=%s marks=%s samples=%s queries=%s minmax=%s] rows=%s err=%s',
      out.ok_n, tostring(out.key), tostring(out.builtin_n), tostring(out.mode), tostring(out.radius), tostring(out.shape),
      tostring(out.window_cells), tostring(out.quads_match_n), tostring(out.derived_quads_match_n), tostring(out.marks_match_n),
      tostring(out.samples_match_n), tostring(out.queries_match_n), tostring(out.minmax_match_n), tostring(out.rows), out.err)
   return out
end

-- classify  (read-only) V-137's builtin classification on the LIVE heatmap service's own keys and maps: for each builtin
--           key the service's settings file as the game handed it out, and the key V137._classify_builtin answers when
--           that map is the current settings (a view of the service, nothing on it is changed)
function CELL.classify()
   local s = svc()
   assert(s, 'no live heatmap service')
   local V137 = require 'patches.v137_heatmap'
   local out, ok_n = {}, 0
   for _, k in ipairs({ 'appeal', 'ore', 'wilderness' }) do
      local kd = s._heatmap_keys and s._heatmap_keys[k]
      local m = s._heatmaps and s._heatmaps[k]
      local view = { _heatmap_keys = s._heatmap_keys, _heatmaps = s._heatmaps, _settings = m }
      local got = (m ~= nil) and V137._classify_builtin(view) or nil
      if got == k then ok_n = ok_n + 1 end
      out[#out + 1] = k .. '=' .. tostring(got) .. '@' .. tostring(kd and kd.settings_file)
   end
   return { classified = ok_n, detail = table.concat(out, ' ') }
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v137_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1cd597e2
