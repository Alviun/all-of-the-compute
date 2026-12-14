--[[
   K6 parity cell: proves that the K6a-d
   structural search keys induce the SAME sharing partition as the
   stock string keys, that shared handles tear down like stock, and
   that k6e is behaviorally identical while skipping the eager
   tostring.

   Environment: one owned transient entity carries the real
   item_finder/pathfinder components; every search uses a never-
   matching filter, and every handle and the entity are destroyed
   before RESULT. The canonical world is never mutated.

   Oracles, source-cited:
   - stock item_finder key   = tostring(loc)..':'..tostring(filter)..
     ':'..tostring(ignore normalized nil->false)..':'..
     tostring(should_sort)..':'..tostring(max_distance)
     (item_finder.lua:16-17)
   - stock astar key         = tostring(loc)..':'..tostring(managed or
     false) -- stock ITSELF merges nil/false here
   - stock ipf/bfs key       = tostring(loc)..':'..tostring(filter)..
     ':'..tostring(ignore_leases) -- raw, nil and false SEPARATE
     (pathfinder_component.lua:166,187)
   Sharing on the K6 side is read from the live bucket structures
   (_sperf_searches/_sperf_astar_pf/_sperf_ipf_searches/
   _sperf_bfs_searches): two cases share iff the bucket slot holds the
   same object.

   Matrix note (declared in BUILD letter): dimension-spanning case
   sets, not the full cross product; the stock-side partition is
   computed for exactly the same cases, so the parity judgment is
   sound for every executed pair.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('k6cell'))

local K6Fixture = {}

local _installed = false

local function _run(c)
   local Point3 = _radiant.csg.Point3

   local ent = radiant.entities.create_entity('stonehearth:object:transient')
   local item1 = radiant.entities.create_entity('stonehearth:object:transient')
   local cleanup = function()
      pcall(function() radiant.entities.destroy_entity(item1) end)
      pcall(function() radiant.entities.destroy_entity(ent) end)
   end

   local ok_all, err_all = pcall(function()
      -- Native finders and astar destinations need located entities;
      -- transients are not placeable items, so root-parenting supplies
      -- the location/parent chain without terrain or AI interference.
      local function _attach(e, x, z)
         radiant.entities.add_child(radiant._root_entity, e, Point3(x, 30, z))
      end
      _attach(ent, 18, 12)
      _attach(item1, 20, 12)
      local if_comp = ent:add_component('stonehearth:item_finder')
      local pf_comp = ent:add_component('stonehearth:pathfinder')
      local f1 = function() return false end
      local f2 = function() return false end
      local L_INT = Point3(10, 11, 12)
      local L_FR1 = Point3(10.5, 11, 12)
      local L_FR2 = Point3(10.25, 11, 12)

      -- ================= K6a: item_finder =================
      -- Spanning set over filter/location/ignore/should_sort/max_distance.
      local a_cases = {
         { f = f1, loc = L_INT, ig = nil,   ss = nil,   md = nil },
         { f = f2, loc = L_INT, ig = nil,   ss = nil,   md = nil },
         { f = f1, loc = L_FR1, ig = nil,   ss = nil,   md = nil },
         { f = f1, loc = L_FR2, ig = nil,   ss = nil,   md = nil },
         { f = f1, loc = L_INT, ig = false, ss = nil,   md = nil },
         { f = f1, loc = L_INT, ig = true,  ss = nil,   md = nil },
         { f = f1, loc = L_INT, ig = nil,   ss = false, md = nil },
         { f = f1, loc = L_INT, ig = nil,   ss = true,  md = nil },
         { f = f1, loc = L_INT, ig = nil,   ss = nil,   md = 0 },
         { f = f1, loc = L_INT, ig = nil,   ss = nil,   md = 1 },
         { f = f1, loc = L_INT, ig = nil,   ss = nil,   md = 1.5 },
      }
      local a_handles, a_objs, a_keys = {}, {}, {}
      for i, cs in ipairs(a_cases) do
         local opts = { description = 'k6cell', ignore_leases = cs.ig,
                        should_sort = cs.ss, max_distance = cs.md }
         a_handles[i] = if_comp:find_reachable_entity_type(cs.loc, cs.f, function() end, opts)
         -- Stock normalizes ignore nil->false BEFORE the key (:16).
         local ig_n = cs.ig ~= nil and cs.ig or false
         a_keys[i] = tostring(cs.loc) .. ':' .. tostring(cs.f) .. ':'
            .. tostring(ig_n) .. ':' .. tostring(cs.ss) .. ':' .. tostring(cs.md)
         local flags = (ig_n and 'L' or 'l')
            .. (cs.ss == nil and 'x' or (cs.ss and 'S' or 's'))
            .. (cs.md or '')
         local root = if_comp._sperf_searches
         a_objs[i] = root and root[cs.f] and root[cs.f][tostring(cs.loc)]
            and root[cs.f][tostring(cs.loc)][flags] or nil
         if a_objs[i] == nil then c.err = c.err + 1 end
      end

      -- ================= K6b: astar =================
      local b_cases = {
         { loc = L_INT, m = nil }, { loc = L_INT, m = false },
         { loc = L_INT, m = true }, { loc = L_FR1, m = nil },
      }
      local b_handles, b_objs, b_keys = {}, {}, {}
      for i, cs in ipairs(b_cases) do
         b_handles[i] = pf_comp:find_path_to_entity(cs.loc, item1, function() end, nil, cs.m)
         -- Stock merges managed nil/false itself (pfkey uses `managed or false`).
         b_keys[i] = tostring(cs.loc) .. ':' .. tostring(cs.m or false)
         local mkey = cs.m
         if mkey == nil then mkey = false end
         local root = pf_comp._sperf_astar_pf
         b_objs[i] = root and root[tostring(cs.loc)] and root[tostring(cs.loc)][mkey] or nil
         if b_objs[i] == nil then c.err = c.err + 1 end
      end

      -- ================= K6c: ipf =================
      local V130 = require 'patches.v130_wins'
      local lease_key = V130._lease_key_for_fixture
      local c_cases = {
         { f = f1, loc = L_INT, ig = nil }, { f = f1, loc = L_INT, ig = false },
         { f = f1, loc = L_INT, ig = true }, { f = f2, loc = L_INT, ig = nil },
         { f = f1, loc = L_FR1, ig = nil },
      }
      local c_handles, c_objs, c_keys = {}, {}, {}
      for i, cs in ipairs(c_cases) do
         c_handles[i] = pf_comp:_find_path_to_entity_type_ipf(cs.loc, cs.f, 'k6cell', function() end, cs.ig, 'player_1', nil)
         -- Stock ipf key keeps nil and false SEPARATE (:166).
         c_keys[i] = tostring(cs.loc) .. ':' .. tostring(cs.f) .. ':' .. tostring(cs.ig)
         local root = pf_comp._sperf_ipf_searches
         c_objs[i] = root and root[cs.f] and root[cs.f][tostring(cs.loc)]
            and root[cs.f][tostring(cs.loc)][lease_key(cs.ig)] or nil
         if c_objs[i] == nil then c.err = c.err + 1 end
      end

      -- ================= K6d: bfs =================
      local d_cases = {
         { f = f1, loc = L_INT, ig = nil, mr = 64 },
         { f = f1, loc = L_INT, ig = false, mr = 64 },
         { f = f1, loc = L_INT, ig = true, mr = 64 },
         -- Shared-first-range quirk: stock's key omits max_range, so a
         -- second range on the same tuple must SHARE (documented, not fixed).
         { f = f1, loc = L_INT, ig = true, mr = 128 },
      }
      local d_handles, d_objs, d_keys = {}, {}, {}
      for i, cs in ipairs(d_cases) do
         d_handles[i] = pf_comp:_find_path_to_entity_type_bfs(cs.loc, cs.f, 'k6cell', function() end, cs.ig, nil, cs.mr)
         d_keys[i] = tostring(cs.loc) .. ':' .. tostring(cs.f) .. ':' .. tostring(cs.ig)
         local root = pf_comp._sperf_bfs_searches
         d_objs[i] = root and root[cs.f] and root[cs.f][tostring(cs.loc)]
            and root[cs.f][tostring(cs.loc)][lease_key(cs.ig)] or nil
         if d_objs[i] == nil then c.err = c.err + 1 end
      end

      -- ================= partition parity =================
      local function judge(objs, keys, fam)
         for i = 1, #objs do
            for j = i + 1, #objs do
               local k6_share = objs[i] ~= nil and objs[i] == objs[j]
               local stock_share = keys[i] == keys[j]
               c.cases = c.cases + 1
               if k6_share ~= stock_share then
                  c.partition_bad = c.partition_bad + 1
                  log:always('K6CELL PARTITION-DIVERGENS fam=%s i=%d j=%d k6=%s stock=%s',
                     fam, i, j, tostring(k6_share), tostring(stock_share))
               end
            end
         end
      end
      judge(a_objs, a_keys, 'a')
      judge(b_objs, b_keys, 'b')
      judge(c_objs, c_keys, 'c')
      judge(d_objs, d_keys, 'd')
      -- Fractional locations must never merge with the integer base.
      if a_objs[1] == a_objs[3] or a_objs[1] == a_objs[4] or a_objs[3] == a_objs[4] then
         c.fractional_bad = c.fractional_bad + 1
      end
      if b_objs[1] == b_objs[4] then c.fractional_bad = c.fractional_bad + 1 end
      if c_objs[1] == c_objs[5] then c.fractional_bad = c.fractional_bad + 1 end

      -- ================= share + destructor parity (K6a) =================
      local extra = if_comp:find_reachable_entity_type(L_INT, f1, function() end,
         { description = 'k6cell' })
      local root = if_comp._sperf_searches
      local base_obj = root[f1][tostring(L_INT)]['lx']
      if base_obj ~= a_objs[1] then c.share_bad = c.share_bad + 1 end
      extra.destroy()   -- first handle out: search must survive
      if root[f1] == nil or root[f1][tostring(L_INT)] == nil
         or root[f1][tostring(L_INT)]['lx'] ~= base_obj then
         c.dtor_bad = c.dtor_bad + 1
      end
      local ok_dd = pcall(function() extra.destroy() end)   -- double destroy
      if not ok_dd then c.dtor_bad = c.dtor_bad + 1 end

      -- ================= teardown =================
      for _, h in ipairs(a_handles) do pcall(function() h.destroy() end) end
      for _, h in ipairs(b_handles) do pcall(function() h:destroy() end) end
      for _, h in ipairs(c_handles) do pcall(function() h:destroy() end) end
      for _, h in ipairs(d_handles) do pcall(function() h:destroy() end) end

      local function leaves(rootT, depth)
         local n = 0
         if type(rootT) ~= 'table' then return 0 end
         if depth == 0 then return 1 end
         for _, v in pairs(rootT) do n = n + leaves(v, depth - 1) end
         return n
      end
      c.buckets_live = leaves(if_comp._sperf_searches, 3)
         + leaves(pf_comp._sperf_astar_pf, 2)
         + leaves(pf_comp._sperf_ipf_searches, 3)
         + leaves(pf_comp._sperf_bfs_searches, 3)

      -- ================= k6e =================
      local Obs = radiant.mods.require('stonehearth.ai.observers.find_healable_target_observer')
      local old_ft = rawget(Obs, '_sperf_old__find_target')
      local new_ft = Obs._find_target
      assert(type(old_ft) == 'function' and type(new_ft) == 'function', 'k6e bodies missing')
      local ts_count = 0
      local fake_target = setmetatable({ is_valid = function() return false end },
         { __tostring = function() ts_count = ts_count + 1 return 'FAKE_TARGET' end })
      local captured = {}
      local fake_log = { info = function(_, fmt, ...) captured[#captured + 1] = { fmt = fmt, args = { ... } } end }
      local function mkself()
         return { _entity = ent, _log = fake_log,
                  _highest_scored_target = fake_target, _highest_score = 7 }
      end
      -- Old body: eager tostring at the callsite.
      ts_count = 0
      captured = {}
      local ot, os = old_ft(mkself())
      c.k6e_off_old_tostring = ts_count
      local old_cap = captured[#captured]
      ts_count = 0
      captured = {}
      local nt, ns = new_ft(mkself())
      c.k6e_off_new_tostring = ts_count
      local new_cap = captured[#captured]
      -- Rendered text (the INFO-on view) must be identical, and so must
      -- the return values.
      local function render(cap)
         if not cap then return '<none>' end
         local args = {}
         for i, a in ipairs(cap.args) do args[i] = tostring(a) end
         return string.format(cap.fmt, unpack(args))
      end
      c.k6e_on_text_equal = (render(old_cap) == render(new_cap)) and 1 or 0
      c.k6e_result_equal = (ot == nt and os == ns) and 1 or 0
   end)

   cleanup()
   if not ok_all then
      c.err = c.err + 1
      log:always('K6CELL korfel: %s', tostring(err_all))
   end
end

function K6Fixture.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('k6_fixture', false) ~= true then
      log:always('PATCH k6_fixture SKIPPED (default off)')
      return
   end
   local nonce = tostring(radiant.util.get_config('k6_nonce', 'none'))
   log:always('PATCH k6_fixture ARMED nonce=%s', nonce)

   radiant.set_realtime_timer('k6 cell start', 20000, function()
      local c = {
         cases = 0, partition_bad = 0, fractional_bad = 0,
         share_bad = 0, callback_bad = 0, dtor_bad = 0,
         buckets_live = -1, native_live = 0,
         k6e_off_old_tostring = -1, k6e_off_new_tostring = -1,
         k6e_on_text_equal = 0, k6e_result_equal = 0, err = 0,
      }
      _run(c)
      log:always('K6FIXTURE RESULT nonce=%s schema=1 cases=%d partition_bad=%d fractional_bad=%d share_bad=%d callback_bad=%d dtor_bad=%d buckets_live=%d native_live=%d k6e_off_old_tostring=%d k6e_off_new_tostring=%d k6e_on_text_equal=%d k6e_result_equal=%d err=%d',
         nonce, c.cases, c.partition_bad, c.fractional_bad,
         c.share_bad, c.callback_bad, c.dtor_bad,
         c.buckets_live, c.native_live,
         c.k6e_off_old_tostring, c.k6e_off_new_tostring,
         c.k6e_on_text_equal, c.k6e_result_equal, c.err)
   end)
end

return K6Fixture
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file d8032e9a
