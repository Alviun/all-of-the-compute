
local V206 = {}

local _installed = false
local _c = {
   contexts = 0, made = 0, nested = 0, faults = 0,
   prio_calls = 0, prio_reads = 0,
   reach_calls = 0, reach_reads = 0,
   rate_calls = 0, rate_reads = 0,
}
V206.counters = _c
V206.lazy = true   -- the top-level context made on demand (control bit v206_lazy=false: one per evaluation, as before)

V206._dep = {
   are_connected = _radiant.sim.topology.are_connected,
   is_supported = radiant.terrain.is_supported,
   get_world_location = radiant.entities.get_world_location,
}

local MAX_DISTANCE_FOR_RATING_SQ = nil   -- Bound during installation from the constant at line 16.

local _stacks = setmetatable({}, { __mode = 'k' })

-- the top-level evaluation's context is made only when something reads it (Codex G-1515: one table per evaluated
-- restock item otherwise); the private marker stands in for it, its item in s.outer; nested frames as before
local TOKEN = {}
local function _top(self)
   local s = _stacks[self]
   if s then
      local n = #s
      local f = s[n]
      if rawequal(f, TOKEN) then
         f = { item = s.outer, is_ctx = true }
         s[n] = f
         _c.made = _c.made + 1
      end
      return f
   end
   return nil
end


local function _prio_impl(self, item, new_storage_comp, st)
   if not st.has_container_state then
      st.has_container_state = true
      if st.is_ctx then
         _c.prio_reads = _c.prio_reads + 1
      end
      local current_storage = self._inventory:container_for(item)
      st.container = current_storage
      st.container_comp = current_storage and current_storage:get_component('stonehearth:storage')
      if current_storage then
         st.passed = st.container_comp:get_passed_items()[item:get_id()]
         st.cur_type = st.container_comp:get_type()
      end
   end
   if not st.container or not st.passed then
      return true
   end

   if st.cur_type == 'input_crate' then
      if new_storage_comp:get_type() ~= 'input_crate' then
         return false
      end
   else
      if new_storage_comp:get_type() == 'input_crate' then
         return true
      elseif new_storage_comp:get_type() == 'crate' and
            (st.cur_type == 'output_crate' or st.cur_type == 'stockpile') then
         return true
      end
   end

   local new_prio = new_storage_comp:get_input_bin_priority()
   if st.cur_prio == nil then
      st.cur_prio = st.container_comp:get_input_bin_priority()
   end
   return new_prio > st.cur_prio
end

-- Ethereal Storage's body (es_restock_director.lua:42-67, lib/reseat.lua BODIES) over the same call-local state: a
-- universal storage counts as a lower crate and the stockpile case is the mod's (absent); universal storage is asked
-- at call time, as the mod does
local function _prio_impl_es(self, item, new_storage_comp, st)
   if not st.has_container_state then
      st.has_container_state = true
      if st.is_ctx then
         _c.prio_reads = _c.prio_reads + 1
      end
      local current_storage = self._inventory:container_for(item)
      st.container = current_storage
      st.container_comp = current_storage and current_storage:get_component('stonehearth:storage')
      if current_storage then
         st.passed = st.container_comp:get_passed_items()[item:get_id()]
         st.cur_type = st.container_comp:get_type()
      end
   end
   if not st.container or not st.passed then
      return true
   end

   if st.cur_type == 'input_crate' then
      if new_storage_comp:get_type() ~= 'input_crate' then
         return false
      end
   else
      if new_storage_comp:get_type() == 'input_crate' then
         return true
      elseif new_storage_comp:get_type() == 'crate' and not stonehearth_ace.universal_storage:is_universal_storage_uri(new_storage_comp._entity:get_uri()) and
            (st.cur_type == 'output_crate' or stonehearth_ace.universal_storage:is_universal_storage_uri(st.container_comp._entity:get_uri())) then
         return true
      end
   end

   local new_prio = new_storage_comp:get_input_bin_priority()
   if st.cur_prio == nil then
      st.cur_prio = st.container_comp:get_input_bin_priority()
   end
   return new_prio > st.cur_prio
end
V206._es = false   -- the slot's base is Ethereal Storage's copy (at install, or after the mod patched over this fix)

local function _reach_impl(self, item, storage_or_executor, st)
   local is_valid = item.is_valid
   if not (is_valid(item) and is_valid(storage_or_executor)) then
      return false
   end

   if not st.has_reach then
      st.has_reach = true
      if st.is_ctx then
         _c.reach_reads = _c.reach_reads + 1
      end
      local location = item:get('mob'):get_world_location()
      local resolved = item
      if not location then
         resolved = self._inventory:container_for(item)
         if not resolved or not resolved:is_valid() then
            st.reach_fail = true
            resolved = nil
         end
      end
      if resolved then
         local entity_forms = resolved:get('stonehearth:entity_forms')
         if entity_forms then
            resolved = entity_forms:get_interaction_proxy() or resolved
         end
      end
      st.reach_entity = resolved
      st.reach_location = location
   end
   if st.reach_fail then
      return false
   end

   local connected = V206._dep.are_connected(st.reach_entity, storage_or_executor)
   if connected then
      return true
   end
   return st.reach_location and not V206._dep.is_supported(st.reach_location)
end

local function _rate_impl(self, storage, storage_component, item, item_quality, st)
   local prioritize_high_quality = storage_component:get_prioritize_restocking_high_quality()
   local quality_rating
   if prioritize_high_quality then
      quality_rating = item_quality or 0
   else
      quality_rating = not item_quality and 1 or 0
   end

   if not st.has_src then
      st.has_src = true
      if st.is_ctx then
         _c.rate_reads = _c.rate_reads + 1
      end
      local src_location = V206._dep.get_world_location(item)
      if not src_location then
         local container = self._inventory:container_for(item)
         if container then
            src_location = V206._dep.get_world_location(container)
         end
      end
      st.src_location = src_location
   end
   if not st.src_location then
      return quality_rating
   end

   local storage_location = V206._dep.get_world_location(storage)
   if storage_location then
      local distance_rating = math.min(MAX_DISTANCE_FOR_RATING_SQ,
         st.src_location:distance_to_squared(storage_location)) / MAX_DISTANCE_FOR_RATING_SQ
      return quality_rating - distance_rating
   else
      return -1
   end
end

-- ==== Install =============================================================
local function _install()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
   local RD = radiant.mods.require('stonehearth.services.server.inventory.restock_director')
   assert(type(RD) == 'table', 'RestockDirector saknas')
   assert(rawget(RD, '_sperf_v206') == nil, 'already patched')

   MAX_DISTANCE_FOR_RATING_SQ = stonehearth.constants.inventory.MAX_SIGNIFICANT_PATH_LENGTH
      * stonehearth.constants.inventory.MAX_SIGNIFICANT_PATH_LENGTH
   assert(type(MAX_DISTANCE_FOR_RATING_SQ) == 'number' and MAX_DISTANCE_FOR_RATING_SQ > 0,
      'MAX_SIGNIFICANT_PATH_LENGTH saknas')

   local guards = {
      { RD._eval_item_for_restocking, 706, 750, '_eval_item_for_restocking', 723, 767 },  -- second span: ACE 0.9.6.23b, same text
      { RD._are_reachable, 1199, 1225, '_are_reachable', 1219, 1245 },
      { RD._rate_storage_for_item, 1072, 1100, '_rate_storage_for_item', 1092, 1120 },
   }
   for _, g in ipairs(guards) do
      local d = debug.getinfo(g[1], 'S')
      assert(d.short_src:find('restock_director', 1, true)
         and ((d.linedefined == g[2] and d.lastlinedefined == g[3]) or (d.linedefined == g[5] and d.lastlinedefined == g[6])),
         g[4] .. ' moved/wrapped: ' .. tostring(d.short_src)
         .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   end

   local dp = debug.getinfo(RD._is_storage_higher_priority_for_item, 'S')
   local prio_pristine = dp.short_src:find('restock_director', 1, true)
      and ((dp.linedefined == 871 and dp.lastlinedefined == 896) or (dp.linedefined == 891 and dp.lastlinedefined == 916))
   local prio_v188 = rawget(RD, '_sperf_v188') == true
      and dp.short_src:find('v188_restock', 1, true)
   local V188 = require 'patches.v188_restock'
   local prio_es = (not prio_pristine) and (not prio_v188) and V188.es_copy(RD._is_storage_higher_priority_for_item)
   assert(prio_pristine or prio_v188 or prio_es,
      '_is_storage_higher_priority_for_item är varken pristine eller V-188: '
      .. tostring(dp.short_src) .. '@' .. tostring(dp.linedefined))
   V206._subsumed_v188 = prio_v188 and true or false
   V206._es = (prio_v188 and V188._kind == 'es') or (prio_es and true) or false

   if prio_v188 then
      assert(type(V188._stock_fn) == 'function', 'V188._stock_fn saknas')
      V206._oracle_prio = V188._stock_fn
   else
      V206._oracle_prio = RD._is_storage_higher_priority_for_item
   end

   RD._sperf_v206 = true

   V206._dep_eval = RD._eval_item_for_restocking
   RD._eval_item_for_restocking = function(self, item, is_primary, temp_failed)
      local s = _stacks[self]
      if not s then
         s = {}
         _stacks[self] = s
      end
      local depth = #s
      if depth > 0 then
         _c.nested = _c.nested + 1
      end
      if depth == 0 and V206.lazy then
         s.outer = item
         s[1] = TOKEN
      else
         s[depth + 1] = { item = item, is_ctx = true }
      end
      _c.contexts = _c.contexts + 1
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local ok, a, b = pcall(V206._dep_eval, self, item, is_primary, temp_failed)
      s[depth + 1] = nil
      if depth == 0 then s.outer = nil end
      if not ok then
         _c.faults = _c.faults + 1
         error(a, 0)
      end
      return a, b
   end

   local prio_fn = function(self, item, new_storage_comp)
      local impl = V206._es and _prio_impl_es or _prio_impl
      local ctx = _top(self)
      if ctx and rawequal(ctx.item, item) then
         _c.prio_calls = _c.prio_calls + 1
         return impl(self, item, new_storage_comp, ctx)
      end
      return impl(self, item, new_storage_comp, {})
   end
   RD._is_storage_higher_priority_for_item = prio_fn
   V206._prio_fn = prio_fn
   -- Ethereal Storage mixes its copy over this slot when it patches after AOC (lib/late_mixin.lua -> RS.after_mixin):
   -- this fix then runs the mod's logic over the call-local state again, once (reseat_fix=false: the mod's copy stays)
   require('lib.reseat').over('v206_fix', RD, '_is_storage_higher_priority_for_item', function(cur)
      assert(V188.es_copy(cur), 'not Ethereal Storage\'s copy')
      V206._es = true
      V206._oracle_prio = cur
      return prio_fn
   end, prio_fn, function(msg) pcall(function() require('lib.quiet_log').wrap(radiant.log.create_logger('v206')):always('%s', msg) end) end)

   RD._are_reachable = function(self, item, storage_or_executor)
      local ctx = _top(self)
      if ctx and rawequal(ctx.item, item) then
         _c.reach_calls = _c.reach_calls + 1
         return _reach_impl(self, item, storage_or_executor, ctx)
      end
      return _reach_impl(self, item, storage_or_executor, {})
   end

   RD._rate_storage_for_item = function(self, storage, storage_component, item, item_quality)
      local ctx = _top(self)
      if ctx and rawequal(ctx.item, item) then
         _c.rate_calls = _c.rate_calls + 1
         return _rate_impl(self, storage, storage_component, item, item_quality, ctx)
      end
      return _rate_impl(self, storage, storage_component, item, item_quality, {})
   end
end

-- ==== Telemetry ==========================================================
local function _start_telemetry(log)
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('v206 telemetry', 60000, function()
      if done then
         return
      end
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      log:always('V206COUNTERS %s contexts=%d nested=%d faults=%d prio=%d/%d reach=%d/%d rate=%d/%d saved=%d',
         finished and 'FINAL' or 'SUMMARY',
         _c.contexts, _c.nested, _c.faults,
         _c.prio_calls, _c.prio_reads, _c.reach_calls, _c.reach_reads,
         _c.rate_calls, _c.rate_reads,
         (_c.prio_calls - _c.prio_reads) + (_c.reach_calls - _c.reach_reads)
            + (_c.rate_calls - _c.rate_reads))
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)
end

-- ==== Cell ================================================================
local function _mk_comp(t, prio, opts)
   opts = opts or {}
   return {
      get_type = function() return t end,
      get_input_bin_priority = function(self2)
         if opts.counts then opts.counts.prio = (opts.counts.prio or 0) + 1 end
         return prio
      end,
      get_passed_items = function() return opts.passed or {} end,
      get_prioritize_restocking_high_quality = function() return opts.hq and true or false end,
      get_component = function(_, name)
         if name == 'stonehearth:storage' then return nil end
      end,
   }
end

local function _mk_container(comp, counts)
   return {
      get_component = function(_, name)
         if counts then counts.get_comp = (counts.get_comp or 0) + 1 end
         if name == 'stonehearth:storage' then return comp end
      end,
      is_valid = function() return true end,
      get = function(_, name) return nil end,
   }
end

local function _mk_self(RD, container, counts)
   return setmetatable({
      _inventory = {
         container_for = function()
            if counts then counts.container_for = (counts.container_for or 0) + 1 end
            return container
         end,
      },
   }, { __index = RD })
end

local function _run_cell(k)
   local RD = radiant.mods.require('stonehearth.services.server.inventory.restock_director')
   assert(rawget(RD, '_sperf_v206') == true, 'v206_fix ej installerad')
   local Point3 = _radiant.csg.Point3

   local function push_ctx(self, item)
      local s = _stacks[self]
      if not s then s = {} _stacks[self] = s end
      s[#s + 1] = { item = item }
      return function() s[#s] = nil end
   end

   local item = {
      get_id = function() return -20601 end,
      is_valid = function() return true end,
      get = function(_, name) return nil end,
   }

   local oracle = V206._oracle_prio
   local cases = {
      { name = 'no_container', cont = nil, new = _mk_comp('crate', 3) },
      { name = 'not_passed', cur = _mk_comp('crate', 3, { passed = {} }), new = _mk_comp('crate', 5) },
      { name = 'in_input_new_normal', cur = _mk_comp('input_crate', 3, { passed = { [-20601] = true } }), new = _mk_comp('crate', 9) },
      { name = 'in_input_new_input_gt', cur = _mk_comp('input_crate', 3, { passed = { [-20601] = true } }), new = _mk_comp('input_crate', 5) },
      { name = 'in_input_new_input_le', cur = _mk_comp('input_crate', 5, { passed = { [-20601] = true } }), new = _mk_comp('input_crate', 5) },
      { name = 'in_normal_new_input', cur = _mk_comp('crate', 3, { passed = { [-20601] = true } }), new = _mk_comp('input_crate', 1) },
      { name = 'in_output_new_crate', cur = _mk_comp('output_crate', 3, { passed = { [-20601] = true } }), new = _mk_comp('crate', 1) },
      { name = 'in_stockpile_new_crate', cur = _mk_comp('stockpile', 3, { passed = { [-20601] = true } }), new = _mk_comp('crate', 1) },
   }
   local parity_ok = true
   for _, c in ipairs(cases) do
      local container = nil
      if c.cur then container = _mk_container(c.cur) end
      if c.cont ~= nil then container = c.cont end
      local sO = _mk_self(RD, container)
      local sP = _mk_self(RD, container)
      local sF = _mk_self(RD, container)
      local want = oracle(sO, item, c.new)
      local pop = push_ctx(sP, item)
      local got_ctx = RD._is_storage_higher_priority_for_item(sP, item, c.new)
      pop()
      local got_fresh = RD._is_storage_higher_priority_for_item(sF, item, c.new)
      if got_ctx ~= want or got_fresh ~= want then
         parity_ok = false
      end
   end
   k.prio_parity = parity_ok and 1 or 0

   local countsC, countsF = {}, {}
   local cur2 = _mk_comp('input_crate', 3, { passed = { [-20601] = true } })
   local s2 = _mk_self(RD, _mk_container(cur2), countsC)
   local s2f = _mk_self(RD, _mk_container(cur2), countsF)
   local news = { _mk_comp('input_crate', 5), _mk_comp('input_crate', 2), _mk_comp('crate', 9) }
   local pop2 = push_ctx(s2, item)
   local rc = {}
   for i, n in ipairs(news) do rc[i] = RD._is_storage_higher_priority_for_item(s2, item, n) end
   pop2()
   local rf = {}
   for i, n in ipairs(news) do rf[i] = RD._is_storage_higher_priority_for_item(s2f, item, n) end
   k.prio_single_read = (countsC.container_for == 1 and countsF.container_for == 3
      and rc[1] == rf[1] and rc[2] == rf[2] and rc[3] == rf[3]
      and rc[1] == true and rc[2] == false and rc[3] == false) and 1 or 0

   local dep = V206._dep
   local saved = { ac = dep.are_connected, is_sup = dep.is_supported, gwl = dep.get_world_location }
   local ok3, err3 = pcall(function()
      local seen = {}
      dep.are_connected = function(ent, st) seen[#seen + 1] = ent return false end
      dep.is_supported = function(loc) return false end
      local storage = { is_valid = function() return true end }

      local witem = {
         get_id = function() return -20602 end,
         is_valid = function() return true end,
         get = function(_, name)
            if name == 'mob' then
               return { get_world_location = function() return Point3(1, 2, 3) end }
            end
            return nil
         end,
      }
      local s3 = _mk_self(RD, nil)
      local pop3 = push_ctx(s3, witem)
      local r1 = RD._are_reachable(s3, witem, storage)
      local r2 = RD._are_reachable(s3, witem, storage)
      pop3()
      local s3f = _mk_self(RD, nil)
      local rF = RD._are_reachable(s3f, witem, storage)
      k.reach_world = ((r1 and true) == true and r1 == r2 and (rF and true) == true
         and rawequal(seen[1], witem) and rawequal(seen[2], witem)) and 1 or 0

      local proxy = { name = 'proxy' }
      local forms = { get_interaction_proxy = function() return proxy end }
      local cont = {
         is_valid = function() return true end,
         get = function(_, name)
            if name == 'stonehearth:entity_forms' then return forms end
            return nil
         end,
         get_component = function() return nil end,
      }
      local citem = {
         get_id = function() return -20603 end,
         is_valid = function() return true end,
         get = function(_, name)
            if name == 'mob' then
               return { get_world_location = function() return nil end }
            end
            return nil
         end,
      }
      seen = {}
      local counts3 = {}
      local s3b = _mk_self(RD, cont, counts3)
      dep.are_connected = function(ent) seen[#seen + 1] = ent return true end
      local pop3b = push_ctx(s3b, citem)
      local b1 = RD._are_reachable(s3b, citem, storage)
      local b2 = RD._are_reachable(s3b, citem, storage)
      pop3b()
      k.reach_proxy = (b1 == true and b2 == true and counts3.container_for == 1
         and rawequal(seen[1], proxy) and rawequal(seen[2], proxy)) and 1 or 0

      local s3c = _mk_self(RD, nil)
      local pop3c = push_ctx(s3c, citem)
      local c1 = RD._are_reachable(s3c, citem, storage)
      local c2 = RD._are_reachable(s3c, citem, storage)
      pop3c()
      k.reach_nocontainer = (c1 == false and c2 == false) and 1 or 0

      local dead = {
         get_id = function() return -20604 end,
         is_valid = function() return false end,
         get = function() error('får ej läsas') end,
      }
      local s3d = _mk_self(RD, nil)
      local pop3d = push_ctx(s3d, dead)
      local d1 = RD._are_reachable(s3d, dead, storage)
      pop3d()
      local d2 = RD._are_reachable(_mk_self(RD, nil), dead, storage)
      k.reach_invalid = (d1 == false and d2 == false) and 1 or 0

      local shared_valid = function(e) return not (e and e.invalid) end
      local vitem = {
         get_id = function() return -20609 end,
         is_valid = shared_valid,
         get = function(_, name)
            if name == 'mob' then
               return { get_world_location = function() return Point3(1, 2, 3) end }
            end
            return nil
         end,
      }
      local badstorage = { invalid = true, is_valid = shared_valid }
      local e1 = RD._are_reachable(_mk_self(RD, nil), vitem, badstorage)
      k.reach_invalid_storage = (e1 == false) and 1 or 0
   end)
   dep.are_connected = saved.ac
   dep.is_supported = saved.is_sup
   dep.get_world_location = saved.gwl
   if not ok3 then error(err3) end

   local ok4, err4 = pcall(function()
      local gwl_calls = {}
      dep.get_world_location = function(e)
         gwl_calls[#gwl_calls + 1] = e
         return e and e.loc or nil
      end
      local ritem = { loc = Point3(0, 0, 0), get_id = function() return -20605 end,
         is_valid = function() return true end, get = function() return nil end }
      local stor_near = { loc = Point3(3, 0, 4) }     -- d2=25
      local stor_far = { loc = { distance_to_squared = function() return 1e12 end } }
      local stor_far_from = Point3(0, 0, 0)
      local stor_noloc = { loc = nil }
      local comp_hq = _mk_comp('crate', 1, { hq = true })
      local comp_lq = _mk_comp('crate', 1, { hq = false })

      local s4 = _mk_self(RD, nil)
      local pop4 = push_ctx(s4, ritem)
      local q1 = RD._rate_storage_for_item(s4, stor_near, comp_hq, ritem, 2)
      local q2 = RD._rate_storage_for_item(s4, stor_near, comp_hq, ritem, nil)
      local q3 = RD._rate_storage_for_item(s4, stor_near, comp_lq, ritem, 2)
      local q4 = RD._rate_storage_for_item(s4, stor_near, comp_lq, ritem, nil)
      local qn = RD._rate_storage_for_item(s4, stor_noloc, comp_hq, ritem, 2)
      pop4()
      local item_reads = 0
      for _, e in ipairs(gwl_calls) do
         if rawequal(e, ritem) then item_reads = item_reads + 1 end
      end
      local expect_d = math.min(MAX_DISTANCE_FOR_RATING_SQ or (25000 * 25000), 25)
      local base = 25 / (stonehearth.constants.inventory.MAX_SIGNIFICANT_PATH_LENGTH ^ 2)
      k.rate_matrix = (math.abs(q1 - (2 - base)) < 1e-9
         and math.abs(q2 - (0 - base)) < 1e-9
         and math.abs(q3 - (0 - base)) < 1e-9
         and math.abs(q4 - (1 - base)) < 1e-9
         and qn == -1 and item_reads == 1) and 1 or 0
      local _ = expect_d

      local s4b = _mk_self(RD, nil)
      local pop4b = push_ctx(s4b, ritem)
      stor_far.loc = Point3(0, 0, 0)
      local ritem_far = { loc = { distance_to_squared = function() return 1e12 end },
         get_id = function() return -20606 end, is_valid = function() return true end,
         get = function() return nil end }
      pop4b()
      local pop4c = push_ctx(s4b, ritem_far)
      local qf = RD._rate_storage_for_item(s4b, stor_far, comp_hq, ritem_far, 2)
      pop4c()
      k.rate_clamp = (math.abs(qf - (2 - 1)) < 1e-9) and 1 or 0

      local cont4 = { loc = Point3(5, 0, 0), is_valid = function() return true end,
         get = function() return nil end, get_component = function() return nil end }
      local nitem = { loc = nil, get_id = function() return -20607 end,
         is_valid = function() return true end, get = function() return nil end }
      local counts4 = {}
      local s4c = _mk_self(RD, cont4, counts4)
      local pop4d = push_ctx(s4c, nitem)
      local qc1 = RD._rate_storage_for_item(s4c, stor_near, comp_lq, nitem, nil)
      local qc2 = RD._rate_storage_for_item(s4c, stor_near, comp_lq, nitem, nil)
      pop4d()
      local d2c = Point3(5, 0, 0):distance_to_squared(Point3(3, 0, 4))
      local basec = d2c / (stonehearth.constants.inventory.MAX_SIGNIFICANT_PATH_LENGTH ^ 2)
      k.rate_container_src = (math.abs(qc1 - (1 - basec)) < 1e-9 and qc1 == qc2
         and counts4.container_for == 1) and 1 or 0
   end)
   dep.get_world_location = saved.gwl
   if not ok4 then error(err4) end

   local saved_eval = V206._dep_eval
   local ok5, err5 = pcall(function()
      local s5 = _mk_self(RD, nil)
      local seen_ctx = nil
      V206._dep_eval = function(selfp, itemp, is_primary, temp_failed)
         seen_ctx = _top(selfp)
         return 'STORAGE_MARKER', 'FILTER_MARKER'
      end
      local a, b = RD._eval_item_for_restocking(s5, item, true, {})
      k.eval_ctx = (seen_ctx ~= nil and rawequal(seen_ctx.item, item)
         and a == 'STORAGE_MARKER' and b == 'FILTER_MARKER'
         and _top(s5) == nil) and 1 or 0

      local item2 = { get_id = function() return -20608 end,
         is_valid = function() return true end, get = function() return nil end }
      local inner_item_seen, outer_after_inner = nil, nil
      local recursed = false
      V206._dep_eval = function(selfp, itemp)
         if not recursed then
            recursed = true
            RD._eval_item_for_restocking(selfp, item2, false, {})
            outer_after_inner = _top(selfp)
         else
            inner_item_seen = _top(selfp)
         end
      end
      RD._eval_item_for_restocking(s5, item, true, {})
      k.eval_nesting = (inner_item_seen ~= nil and rawequal(inner_item_seen.item, item2)
         and outer_after_inner ~= nil and rawequal(outer_after_inner.item, item)
         and _top(s5) == nil) and 1 or 0

      V206._dep_eval = function() error('v206 injected fault') end
      local okf, errf = pcall(function()
         RD._eval_item_for_restocking(s5, item, true, {})
      end)
      local clean_after = (_top(s5) == nil)
      V206._dep_eval = function(selfp)
         return (_top(selfp) ~= nil) and 'OK' or nil
      end
      local again = RD._eval_item_for_restocking(s5, item, true, {})
      k.eval_fault = ((not okf) and tostring(errf):find('v206 injected fault', 1, true) ~= nil
         and clean_after and again == 'OK') and 1 or 0
   end)
   V206._dep_eval = saved_eval
   if not ok5 then error(err5) end
end

function V206.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v206'))
   if radiant.util.get_config('v206_fix', true) ~= true then
      log:always('PATCH v206_fix SKIPPED (kill switch)')
      return
   end
   if radiant.util.get_config('k043_census', false) == true then
      log:always('PATCH v206_fix SKIPPED (k043_census aktiv -- ömsesidigt exklusiva)')
      return
   end
   V206.lazy = radiant.util.get_config('v206_lazy', true) ~= false
   local ok, err = pcall(_install)
   log:always('PATCH v206_fix %s%s',
      ok and ('INSTALLED (call-local restock item-state reuse' ..
         (V206._subsumed_v188 and ', subsumerar v188' or (V206._es and '' or ', pristine prio-kropp')) .. (V206._es and ', Ethereal Storage\'s logic' or '') .. ')')
      or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end

   if radiant.util.get_config('v206_telemetry', false) == true then
      _start_telemetry(log)
   end

   -- V-165's experimental drain-snapshot form was removed per
   -- G-659 (R-165/BOM): two valid 600 s pairs showed no primary meter
   -- passing its noise floor in the right direction. Evidence archive:
   -- R175 (r175_a1/b1/a3/b3) + research/V165_FIX_PROPOSAL_2026-08-31.md.

   if radiant.util.get_config('v206_cell', false) == true then
      local nonce = tostring(radiant.util.get_config('v206_nonce', 'none'))
      radiant.set_realtime_timer('v206 cell start', 25000, function()
         local k = { prio_parity = -1, prio_single_read = -1,
                     reach_world = -1, reach_proxy = -1, reach_nocontainer = -1,
                     reach_invalid = -1, reach_invalid_storage = -1,
                     rate_matrix = -1, rate_clamp = -1, rate_container_src = -1,
                     eval_ctx = -1, eval_nesting = -1, eval_fault = -1, err = 0 }
         local okc, errc = pcall(_run_cell, k)
         if not okc then
            k.err = k.err + 1
            log:always('V206CELL korfel: %s', tostring(errc))
         end
         log:always('V206CELL RESULT nonce=%s schema=1 prio_parity=%d prio_single_read=%d reach_world=%d reach_proxy=%d reach_nocontainer=%d reach_invalid=%d reach_invalid_storage=%d rate_matrix=%d rate_clamp=%d rate_container_src=%d eval_ctx=%d eval_nesting=%d eval_fault=%d err=%d',
            nonce, k.prio_parity, k.prio_single_read, k.reach_world, k.reach_proxy,
            k.reach_nocontainer, k.reach_invalid, k.reach_invalid_storage,
            k.rate_matrix, k.rate_clamp, k.rate_container_src,
            k.eval_ctx, k.eval_nesting, k.eval_fault, k.err)
      end)
   end
end

return V206
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 168d5433
