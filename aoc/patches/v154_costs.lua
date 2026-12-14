
local V154 = {}

local RF = require 'lib.runtime_fault'
local _installed = false

-- V-1161 (kill switch mods.aoc.v1161_fix=false): a stock body that fails under these wrappers is raised again with
-- the stack where it failed appended to a string message, so a report names the frame that failed and not this
-- wrapper (two installs reported "Unknown C++ exception" from _commit_data with this file on top and the stock
-- frames cut; the diagnostics receiver reads a "stack traceback:" carried in the message). Other error values, a
-- message that already carries a traceback and the off switch are raised as before.
local _keep = true
local _kc = { kept = 0 }
local function _pack(...) return { n = select('#', ...), ... } end
local function _call(fn, ...)
   if not _keep then return _pack(pcall(fn, ...)) end
   local args, inner = _pack(...), nil
   local r = _pack(xpcall(function() return fn(unpack(args, 1, args.n)) end, function(e)
      if type(e) == 'string' and type(debug) == 'table' and type(debug.traceback) == 'function' then
         -- level 3: past pcall and this handler, the frame that failed comes first
         local ok, tb = pcall(debug.traceback, '', 3)
         if ok and type(tb) == 'string' then inner = tb end
      end
      return e
   end))
   if not r[1] and inner and type(r[2]) == 'string' and not r[2]:find('stack traceback:', 1, true) then
      r[2] = r[2] .. inner
      _kc.kept = _kc.kept + 1
   end
   return r
end
local BUILDING_URI = 'stonehearth:build2:building'

local _cache = setmetatable({}, { __mode = 'k' })
local _ctx = nil
local _known = nil

local function _plain_numeric(t)
   if type(t) ~= 'table' or getmetatable(t) ~= nil then
      return false
   end
   for _, v in pairs(t) do
      if type(v) ~= 'number' then
         return false
      end
   end
   return true
end

local function _copy(t)
   local out = {}
   for k, v in pairs(t) do
      out[k] = v
   end
   return out
end

local function _fast_costs(self, union)
   local items = {}
   local resources = {}
   local inner = _cache[self]
   local next_cache = {}
   local seen_data = {}

   for _, bp in self._sv.blueprints:each() do
      local comp = bp:get('stonehearth:build2:blueprint')
      local bid = comp:get_bid()
      local data = comp:get_data()
      if data == nil or seen_data[data] then
         return nil   -- Aliased or missing data uses the full stock path.
      end
      seen_data[data] = true
      if _known[data.get_cost] ~= true then
         return nil
      end
      local entry = inner and inner[bid]
      if entry and not union[bid]
            and rawequal(entry.bp, bp)
            and rawequal(entry.comp, comp)
            and rawequal(entry.data, data) then
         for k, v in pairs(entry.resources) do
            resources[k] = (resources[k] or 0) + v
         end
         for k, v in pairs(entry.items) do
            items[k] = (items[k] or 0) + v
         end
         next_cache[bid] = entry
      else
         local rs, is = comp:get_cost()
         if not (_plain_numeric(rs) and _plain_numeric(is)) then
            return nil   -- metatable/non-numeric => full stock
         end
         for k, v in pairs(rs) do
            resources[k] = (resources[k] or 0) + v
         end
         for k, v in pairs(is) do
            items[k] = (items[k] or 0) + v
         end
         next_cache[bid] = { bp = bp, comp = comp, data = data,
                             resources = _copy(rs), items = _copy(is) }
      end
   end

   _cache[self] = next_cache
   return resources, items
end

local function _pending_bids(self, into)
   for bid in pairs(self._mutated) do into[#into + 1] = bid end
   for bid in pairs(self._added) do into[#into + 1] = bid end
   for bid in pairs(self._removed) do into[#into + 1] = bid end
   return into
end

local function _install()
   local BS = radiant.mods.require('stonehearth.services.server.building.building_service')
   assert(type(BS) == 'table', 'BuildingService saknas')
   assert(rawget(BS, '_sperf_v154') == nil, 'already patched')
   local B = radiant.mods.require('stonehearth.components.building2.building')
   assert(type(B) == 'table', 'Building saknas')
   assert(rawget(B, '_sperf_v154') == nil, 'building already patched')

   local guards = {
      { BS._begin_command, 'building_service', 184, 190, '_begin_command' },
      { BS._end_command, 'building_service', 232, 238, '_end_command' },
      { BS._commit_data, 'building_service', 240, 256, '_commit_data' },
      { B.get_costs, 'building2/building', 650, 665, 'get_costs' },
      { B.end_undo_transaction, 'building2/building', 388, 393, 'end_undo_transaction' },
   }
   for _, g in ipairs(guards) do
      local d = debug.getinfo(g[1], 'S')
      assert(d.short_src:find(g[2], 1, true)
         and d.linedefined == g[3] and d.lastlinedefined == g[4],
         g[5] .. ' moved/wrapped: ' .. tostring(d.short_src)
         .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   end

   local BuildingData = radiant.mods.require('stonehearth.lib.building.building_data')
   local RoomData = radiant.mods.require('stonehearth.lib.building.room_data')
   local RoofData = radiant.mods.require('stonehearth.lib.building.roof_data')
   local FixtureData = radiant.mods.require('stonehearth.lib.building.fixture_data')
   assert(type(BuildingData.get_cost) == 'function'
      and type(RoomData.get_cost) == 'function'
      and type(RoofData.get_cost) == 'function'
      and type(FixtureData.get_cost) == 'function', 'datakostnadskroppar saknas')
   _known = {
      [BuildingData.get_cost] = true,
      [RoomData.get_cost] = true,
      [RoofData.get_cost] = true,
      [FixtureData.get_cost] = true,
   }

   BS._sperf_v154 = true
   B._sperf_v154 = true

   local old_begin = BS._begin_command
   BS._begin_command = function(self, building_id)
      local rets = { old_begin(self, building_id) }
      self._sperf_v154_gen = { building_id = building_id, union = {}, live = true }
      return unpack(rets)
   end

   local old_commit = BS._commit_data
   BS._commit_data = function(self, building_id)
      local gen = self._sperf_v154_gen
      local pend = nil
      if gen and gen.live and gen.building_id == building_id then
         pend = _pending_bids(self, {})
      elseif gen then
         gen.live = false
      end
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local rets = _call(old_commit, self, building_id)
      if not rets[1] then
         if gen then gen.live = false end
         error(rets[2], 0)
      end
      if gen and pend then
         for _, bid in ipairs(pend) do
            gen.union[bid] = true
         end
      end
      return unpack(rets, 2, rets.n)
   end

   local old_end = BS._end_command
   BS._end_command = function(self, building_id)
      local gen = self._sperf_v154_gen
      self._sperf_v154_gen = nil
      if gen and gen.live and gen.building_id == building_id and _ctx == nil then
         -- Uncommitted pending mutations also invalidate the union.
         local rest = _pending_bids(self, {})
         for _, bid in ipairs(rest) do
            gen.union[bid] = true
         end
         local okc, bc = pcall(function()
            return self:_get_building(building_id):get(BUILDING_URI)
         end)
         if okc and bc then
            _ctx = { comp = bc, union = gen.union, used = false }
         elseif not okc then
            RF.once('v154.building_ctx', bc)
         end
      end
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local rets = _call(old_end, self, building_id)
      _ctx = nil
      if not rets[1] then
         error(rets[2], 0)
      end
      return unpack(rets, 2, rets.n)
   end

   local old_costs = B.get_costs
   B.get_costs = function(self)
      local ctx = _ctx
      if not (ctx and ctx.used == false and rawequal(ctx.comp, self)) then
         return old_costs(self)
      end
      ctx.used = true
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local ok, res, its = pcall(_fast_costs, self, ctx.union)
      if not ok then
         _cache[self] = nil
         error(res, 0)
      end
      if res == nil then
         _cache[self] = nil
         return old_costs(self)   -- unknown/alias => full stock
      end
      return res, its
   end
end

-- ==== Cell ================================================================
local function _mk_world(BS, B, BuildingData)
   local st = { get_cost_calls = 0 }
   local comp
   local blueprints = { _items = {} }
   blueprints.each = function(m)
      return next, m._items, nil
   end
   local function add_bp(bid, wood)
      local data = { get_cost = BuildingData.get_cost }
      local bpc
      bpc = {
         get_bid = function() return bid end,
         get_data = function() return bpc._data end,
         get_cost = function()
            st.get_cost_calls = st.get_cost_calls + 1
            return { wood = bpc._wood }, { bed = 1 }
         end,
         _data = data,
         _wood = wood,
      }
      local bp = { get = function() return bpc end }
      blueprints._items[bid] = bp
      return bpc
   end
   comp = setmetatable({
      _sv = { blueprints = blueprints, _op_stack = {}, _current_op = 0 },
      __saved_variables = { mark_changed = function() end },
      begin_undo_transaction = function() end,
      commit_transaction = function() end,
      has_blueprint = function() return true end,
      end_undo_transaction = function(c)
         c._sv.resource_cost, c._sv.item_cost = c:get_costs()
      end,
   }, { __index = B })
   local building = { get = function() return comp end }
   local svc = setmetatable({
      _sv = { buildings = { get = function() return building end } },
      _mutated = {}, _added = {}, _removed = {},
   }, { __index = BS })
   return svc, comp, add_bp, st
end

local function _run_cell(k)
   local BS = radiant.mods.require('stonehearth.services.server.building.building_service')
   local B = radiant.mods.require('stonehearth.components.building2.building')
   local BuildingData = radiant.mods.require('stonehearth.lib.building.building_data')
   assert(rawget(BS, '_sperf_v154') == true, 'v154_fix ej installerad')

   local svc, comp, add_bp, st = _mk_world(BS, B, BuildingData)
   add_bp(1, 2); add_bp(2, 3); add_bp(3, 5)
   BS._begin_command(svc, 42)
   svc._mutated[1] = true
   BS._commit_data(svc, 42)
   svc._mutated[2] = true
   BS._commit_data(svc, 42)
   BS._commit_data(svc, 42)   -- Empty final commit.
   local gen = svc._sperf_v154_gen
   k.union_accum = (gen and gen.union[1] == true and gen.union[2] == true
      and gen.union[3] == nil) and 1 or 0

   BS._end_command(svc, 42)
   local first_calls = st.get_cost_calls
   BS._begin_command(svc, 42)
   svc._mutated[2] = true
   BS._commit_data(svc, 42)
   st.get_cost_calls = 0
   BS._end_command(svc, 42)
   k.fast_hit = (first_calls == 3 and st.get_cost_calls == 1
      and comp._sv.resource_cost.wood == 10
      and comp._sv.item_cost.bed == 3) and 1 or 0

   -- LEG 3: a new data object forces recomputation even with an empty union.
   local bpc1 = svc._sv.buildings.get().get()._sv.blueprints._items[1].get()
   bpc1._data = { get_cost = BuildingData.get_cost }
   BS._begin_command(svc, 42)
   st.get_cost_calls = 0
   BS._end_command(svc, 42)
   k.identity_miss = (st.get_cost_calls == 1) and 1 or 0

   local bpc3 = svc._sv.buildings.get().get()._sv.blueprints._items[3].get()
   local saved_data = bpc3._data
   bpc3._data = { get_cost = function() end }
   BS._begin_command(svc, 42)
   st.get_cost_calls = 0
   BS._end_command(svc, 42)
   local full1 = st.get_cost_calls
   bpc3._data = saved_data
   k.unknown_stock = (full1 == 3) and 1 or 0

   local bpc2 = svc._sv.buildings.get().get()._sv.blueprints._items[2].get()
   local old_gc = bpc2.get_cost
   bpc2.get_cost = function() error('v154 injected') end
   BS._begin_command(svc, 42)
   svc._mutated[2] = true
   BS._commit_data(svc, 42)
   -- V301-EXEMPT: Failures are reported through the owning result channel.
   local okE = pcall(function() BS._end_command(svc, 42) end)
   bpc2.get_cost = old_gc
   BS._begin_command(svc, 42)
   st.get_cost_calls = 0
   BS._end_command(svc, 42)   -- Clearing the cache restores all stock paths.
   k.fault_clear = ((not okE) and st.get_cost_calls == 3) and 1 or 0

   st.get_cost_calls = 0
   local rs = comp:get_costs()
   k.direct_stock = (st.get_cost_calls == 3 and rs.wood == 10) and 1 or 0

   st.get_cost_calls = 0
   BS._end_command(svc, 42)
   k.second_end_stock = (st.get_cost_calls == 3) and 1 or 0

   BS._begin_command(svc, 42)
   BS._commit_data(svc, 99)
   st.get_cost_calls = 0
   BS._end_command(svc, 42)
   k.cross_building = (st.get_cost_calls == 3) and 1 or 0
end

function V154.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v154'))
   if radiant.util.get_config('v154_fix', true) ~= true then
      log:always('PATCH v154_fix SKIPPED (kill switch mods.aoc.v154_fix=false)')
      log:always('PATCH v1161_fix SKIPPED (kill switch mods.aoc.v154_fix=false: no wrapper to keep the stack in)')
      return
   end
   _keep = radiant.util.get_config('v1161_fix', true) ~= false
   local ok, err = pcall(_install)
   log:always('PATCH v154_fix %s%s',
      ok and 'INSTALLED (transaction-scoped blueprint cost reuse)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      log:always('PATCH v1161_fix SKIPPED (v154_fix did not install: no wrapper to keep the stack in)')
      return
   end
   log:always('PATCH v1161_fix %s', _keep
      and 'INSTALLED (a building commit that fails under V-154 is raised again with the stack where it failed)'
      or 'SKIPPED (kill switch mods.aoc.v1161_fix=false)')

   if radiant.util.get_config('v154_cell', false) == true then
      local nonce = tostring(radiant.util.get_config('v154_nonce', 'none'))
      radiant.set_realtime_timer('v154 cell start', 25000, function()
         local k = { union_accum = -1, fast_hit = -1, identity_miss = -1,
                     unknown_stock = -1, fault_clear = -1, direct_stock = -1,
                     second_end_stock = -1, cross_building = -1, err = 0 }
         local okc, errc = pcall(_run_cell, k)
         if not okc then
            k.err = k.err + 1
            log:always('V154CELL korfel: %s', tostring(errc))
         end
         log:always('V154CELL RESULT nonce=%s schema=1 union_accum=%d fast_hit=%d identity_miss=%d unknown_stock=%d fault_clear=%d direct_stock=%d second_end_stock=%d cross_building=%d err=%d',
            nonce, k.union_accum, k.fast_hit, k.identity_miss, k.unknown_stock,
            k.fault_clear, k.direct_stock, k.second_end_stock, k.cross_building, k.err)
      end)
   end
end

-- offline test and cell seams
V154._call = _call
V154.keep_counters = _kc
function V154._set_keep(on) _keep = on == true end

return V154
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 10058091
