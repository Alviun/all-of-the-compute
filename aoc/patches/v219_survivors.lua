
local V219 = {}

local _installed = false
local _c = {
   scans = 0, hits = 0, misses = 0, audits = 0, stock_scans = 0,
   static_skips = 0, saved_outer_visits = 0, gen_bumps = 0,
   partial_no_store = 0, false_neg = 0,
}
V219.counters = _c

-- tracker -> { gen = n, caches = { [sig] = { arr = {ids...}, full = n } } }
local _state = setmetatable({}, { __mode = 'k' })

local K29 = require 'patches.k29_shadow'

local function _roles_key(roles)
   local keys = {}
   for r in pairs(roles or {}) do
      keys[#keys + 1] = tostring(r)
   end
   table.sort(keys)
   return table.concat(keys, ',')
end

local function _sig_of(self)
   local entity = self._entity
   if not entity or not entity:is_valid() then
      return nil
   end
   local job = entity:get_component('stonehearth:job')
   if not job then
      return nil
   end
   local job_uri = job:get_job_uri()
   local level = job:get_current_job_level()
   local roles = job:get_roles()
   if not job_uri or not roles then
      return nil
   end
   return tostring(job_uri) .. '|' .. tostring(level) .. '|' .. _roles_key(roles)
end

local function _bump(tracker)
   local st = _state[tracker]
   if st then
      st.gen = st.gen + 1
      st.caches = {}
      _c.gen_bumps = _c.gen_bumps + 1
   end
end

local function _get_state(tracker)
   local st = _state[tracker]
   if not st then
      st = { gen = 0, caches = {} }
      _state[tracker] = st
      radiant.events.listen(tracker, 'stonehearth:inventory_tracker:item_added:sync', function()
         _bump(tracker)
      end)
      radiant.events.listen(tracker, 'stonehearth:inventory_tracker:item_removed:sync', function()
         _bump(tracker)
      end)
   end
   return st
end

local function _stock_loop(self)
   _c.stock_scans = _c.stock_scans + 1
   for id, piece in self._tracker:get_tracking_data():each() do
      if piece and piece:is_valid() then
         self:_check_equipment_piece(piece)
      end

      if self._ready then
         return
      end
   end
end

local _log = require('lib.quiet_log').wrap(radiant.log.create_logger('v219'))

local function _install()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
   local FEU = radiant.mods.require('stonehearth.ai.actions.upgrade_equipment.find_equipment_upgrade_action')
   assert(type(FEU) == 'table', 'FindEquipmentUpgrade saknas')
   assert(rawget(FEU, '_sperf_v219') == nil, 'already patched')

   local IT = require 'stonehearth.services.server.inventory.inventory_tracker'
   assert(rawget(IT, '_sperf_v071') == true,
      'v591/V-071-trackerkroppen saknas -- inga synkrona generationsevent')

   local d = debug.getinfo(FEU._check_all_tracker_equipment, 'S')
   local pristine = d.short_src:find('find_equipment_upgrade_action', 1, true)
      and d.linedefined == 31 and d.lastlinedefined == 41
   local k29body = rawget(FEU, '_sperf_k29p') == true
      and d.short_src:find('k29_shadow', 1, true)
   assert(pristine or k29body,
      '_check_all_tracker_equipment är varken pristine eller k29: '
      .. tostring(d.short_src) .. '@' .. tostring(d.linedefined))
   V219._subsumed_k29 = k29body and true or false

   local guards = {
      { FEU._check_equipment_piece, 54, 82, '_check_equipment_piece' },
      { FEU._on_equipment_item_added, 43, 52, '_on_equipment_item_added' },
   }
   for _, g in ipairs(guards) do
      local dg = debug.getinfo(g[1], 'S')
      assert(dg.short_src:find('find_equipment_upgrade_action', 1, true)
         and dg.linedefined == g[2] and dg.lastlinedefined == g[3],
         g[4] .. ' moved/wrapped: ' .. tostring(dg.short_src)
         .. '@' .. tostring(dg.linedefined) .. '-' .. tostring(dg.lastlinedefined))
   end

   local audit_n = radiant.util.get_config('v219_audit_n', 16)
   if type(audit_n) ~= 'number' or audit_n < 2 then
      audit_n = 16
   end
   audit_n = math.floor(audit_n)
   V219._audit_n = audit_n

   FEU._sperf_v219 = true

   if rawget(IT, '_sperf_v219_reeval') == nil then
      IT._sperf_v219_reeval = true
      local old_reeval = IT.reevaluate_item
      IT.reevaluate_item = function(self, ...)
         _bump(self)
         return old_reeval(self, ...)
      end
   end

   FEU._check_all_tracker_equipment = function(self)
      _c.scans = _c.scans + 1
      local tracker = self._tracker

      if not K29.is_filter_open() then
         return _stock_loop(self)
      end
      -- V-1305: with K29's lean switch the signature comes with its parts, and K29 judges each item without
      -- building it again (the same text as _sig_of)
      local sig, juri, jlevel, jroles
      if K29.lean() then
         sig, juri, jlevel, jroles = K29.job_sig(self._entity)
      else
         sig = _sig_of(self)
      end
      if not sig then
         return _stock_loop(self)
      end

      local st = _get_state(tracker)
      local audit = (_c.scans % audit_n == 0)
      local entry = (not audit) and st.caches[sig] or nil

      if entry then
         _c.hits = _c.hits + 1
         _c.saved_outer_visits = _c.saved_outer_visits + (entry.full - #entry.arr)
         local td = tracker:get_tracking_data()
         for i = 1, #entry.arr do
            local id = entry.arr[i]
            local piece = td:contains(id) and td:get(id)
            if piece and piece:is_valid() then
               self:_check_equipment_piece(piece)
            end
            if self._ready then
               return
            end
         end
         return
      end

      if audit then
         _c.audits = _c.audits + 1
      else
         _c.misses = _c.misses + 1
      end
      local newarr = {}
      local full = 0
      for id, piece in tracker:get_tracking_data():each() do
         if piece and piece:is_valid() then
            full = full + 1
            local verdict
            if juri ~= nil then
               verdict = K29.verdict_with_sig(sig, juri, jlevel, jroles, piece)
            else
               verdict = K29.verdict_or_nil(self, piece)
            end
            if verdict == false and not audit then
               _c.static_skips = _c.static_skips + 1
            else
               if verdict ~= false then
                  newarr[#newarr + 1] = id
               end
               local was_ready = self._ready and true or false
               self:_check_equipment_piece(piece)
               if audit and verdict == false and not was_ready and self._ready then
                  K29.close_filter()
                  _c.false_neg = _c.false_neg + 1
                  -- V301-EXEMPT: Failures are reported through the owning result channel.
                  pcall(function()
                     _log:always('V219 SHADOWFAIL AUDIT false negative: item=%s -- filter stängt för processen',
                        tostring(piece))
                  end)
               end
            end
         end
         if self._ready then
            _c.partial_no_store = _c.partial_no_store + 1
            return
         end
      end
      if K29.is_filter_open() then
         st.caches[sig] = { arr = newarr, full = full }
      end
   end
end

-- ==== Telemetry ==========================================================
local function _start_telemetry(log)
   -- 5 s tick, SUMMARY every 12th tick, FINAL within 5 s of benchmark_done
   -- (60 s tick lost the FINAL line: save_pair kills the game 5 s after
   -- BENCH RESULT -- standard pattern per v150_wins._start_counter_reporting)
   local ticks = 0
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('v219 telemetry', 5000, function()
      if done then
         return
      end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if not finished and ticks % 12 ~= 0 then
         return
      end
      log:always('V219COUNTERS %s scans=%d hits=%d misses=%d audits=%d stock=%d static_skips=%d saved_outer=%d gen_bumps=%d partial=%d false_neg=%d',
         finished and 'FINAL' or 'SUMMARY',
         _c.scans, _c.hits, _c.misses, _c.audits, _c.stock_scans,
         _c.static_skips, _c.saved_outer_visits, _c.gen_bumps,
         _c.partial_no_store, _c.false_neg)
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)
end

local function _mk_piece(id, opts)
   opts = opts or {}
   local ep = {
      get_slot = function() return opts.slot ~= false and 'torso' or nil end,
      suitable_for_roles = function() return opts.roles ~= false end,
      get_required_job_level = function() return opts.req_level or 0 end,
      is_upgrade_for = function() return opts.upgrade == true end,
   }
   local root = {
      is_valid = function() return true end,
      get_component = function(_, name)
         if name == 'stonehearth:equipment_piece' then return ep end
      end,
   }
   if opts.broken_root then
      root = nil
   end
   return {
      get_id = function() return id end,
      is_valid = function() return opts.invalid ~= true end,
      get_component = function(_, name)
         if name == 'stonehearth:iconic_form' and opts.not_equipment ~= true then
            return { get_root_entity = function() return root end }
         end
      end,
   }
end

local function _mk_tracker(order, map)
   local t = {}
   t._order = order
   t._map = map
   t.get_tracking_data = function()
      return {
         each = function()
            local i = 0
            return function()
               i = i + 1
               local id = t._order[i]
               if id == nil then return nil end
               return id, t._map[id]
            end
         end,
         contains = function(_, id) return t._map[id] ~= nil end,
         get = function(_, id) return t._map[id] end,
      }
   end
   return t
end

local function _mk_self(FEU, tracker, visited)
   local fake = setmetatable({
      _tracker = tracker,
      _ready = false,
      _entity = {
         is_valid = function() return true end,
         get_component = function(_, name)
            if name == 'stonehearth:job' then
               return {
                  get_job_uri = function() return 'stonehearth:jobs:footman' end,
                  get_current_job_level = function() return 3 end,
                  get_roles = function() return { melee = true } end,
               }
            end
         end,
      },
   }, { __index = FEU })
   fake._check_equipment_piece = function(self, piece)
      visited[#visited + 1] = piece:get_id()
      if self._sperf_cell_ready_on and piece:get_id() == self._sperf_cell_ready_on then
         self._ready = true
      end
   end
   return fake
end

local function _run_cell(k)
   local FEU = radiant.mods.require('stonehearth.ai.actions.upgrade_equipment.find_equipment_upgrade_action')
   assert(rawget(FEU, '_sperf_v219') == true, 'v219_fix ej installerad')
   assert(K29.is_filter_open(), 'filtret redan stängt -- cellen kräver öppen grind')

   local p1 = _mk_piece(-21901, {})
   local p2 = _mk_piece(-21902, { req_level = 99 })
   local p3 = _mk_piece(-21903, { broken_root = true })
   local tracker = _mk_tracker({ -21901, -21902, -21903 },
      { [-21901] = p1, [-21902] = p2, [-21903] = p3 })

   -- LEG 1: a miss builds the array in stock order and excludes static p2.
   local v1 = {}
   local f1 = _mk_self(FEU, tracker, v1)
   if (_c.scans + 1) % V219._audit_n == 0 then FEU._check_all_tracker_equipment(f1) v1 = {} f1 = _mk_self(FEU, tracker, v1) end
   local skips_before = _c.static_skips
   f1:_check_all_tracker_equipment()
   k.miss_builds = (#v1 == 2 and v1[1] == -21901 and v1[2] == -21903
      and _c.static_skips == skips_before + 1) and 1 or 0

   local v2 = {}
   local f2 = _mk_self(FEU, tracker, v2)
   if (_c.scans + 1) % V219._audit_n == 0 then FEU._check_all_tracker_equipment(_mk_self(FEU, tracker, {})) end
   local saved_before = _c.saved_outer_visits
   local hits_before = _c.hits
   f2:_check_all_tracker_equipment()
   k.hit_order = (_c.hits == hits_before + 1 and #v2 == 2
      and v2[1] == -21901 and v2[2] == -21903
      and _c.saved_outer_visits == saved_before + 1) and 1 or 0

   radiant.events.trigger(tracker, 'stonehearth:inventory_tracker:item_added:sync', { key = -21904 })
   local misses_before = _c.misses
   local f3 = _mk_self(FEU, tracker, {})
   if (_c.scans + 1) % V219._audit_n == 0 then FEU._check_all_tracker_equipment(_mk_self(FEU, tracker, {})) end
   f3:_check_all_tracker_equipment()
   k.add_bumps = (_c.misses >= misses_before + 1 and _c.gen_bumps >= 1) and 1 or 0

   local bumps_before = _c.gen_bumps
   radiant.events.trigger(tracker, 'stonehearth:inventory_tracker:item_removed:sync', { key = -21902 })
   k.remove_bumps = (_c.gen_bumps == bumps_before + 1) and 1 or 0

   local v5 = {}
   local f5 = _mk_self(FEU, tracker, v5)
   f5._sperf_cell_ready_on = -21901
   if (_c.scans + 1) % V219._audit_n == 0 then FEU._check_all_tracker_equipment(_mk_self(FEU, tracker, {})) end
   local partial_before = _c.partial_no_store
   f5:_check_all_tracker_equipment()
   local m5 = _c.misses
   local f5b = _mk_self(FEU, tracker, {})
   if (_c.scans + 1) % V219._audit_n == 0 then FEU._check_all_tracker_equipment(_mk_self(FEU, tracker, {})) end
   f5b:_check_all_tracker_equipment()
   k.partial_no_store = (_c.partial_no_store == partial_before + 1
      and _c.misses == m5 + 1 and #v5 == 1 and v5[1] == -21901) and 1 or 0

   k.unknown_included = (v1[2] == -21903 and v2[2] == -21903) and 1 or 0

   local p2b = _mk_piece(-21905, { req_level = 99 })   -- Statically false.
   local tracker7 = _mk_tracker({ -21905 }, { [-21905] = p2b })
   local v7 = {}
   local f7 = _mk_self(FEU, tracker7, v7)
   f7._sperf_cell_ready_on = -21905   -- Stock accepts the synthetic item.
   while (_c.scans + 1) % V219._audit_n ~= 0 do
      local fd = _mk_self(FEU, _mk_tracker({}, {}), {})
      fd:_check_all_tracker_equipment()
   end
   f7:_check_all_tracker_equipment()
   local closed = not K29.is_filter_open()
   local v7b = {}
   local f7b = _mk_self(FEU, tracker7, v7b)
   local stock_before = _c.stock_scans
   f7b:_check_all_tracker_equipment()
   k.audit_closes = (#v7 == 1 and v7[1] == -21905 and closed
      and _c.false_neg >= 1 and _c.stock_scans == stock_before + 1
      and #v7b == 1) and 1 or 0
end

function V219.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v219'))
   if radiant.util.get_config('v219_fix', true) ~= true then
      log:always('PATCH v219_fix SKIPPED (kill switch)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v219_fix %s%s',
      ok and ('INSTALLED (generation-bound survivor arrays'
         .. (V219._subsumed_k29 and ', subsumerar k29' or ', pristine scankropp') .. ')')
      or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end

   if radiant.util.get_config('v219_telemetry', false) == true then
      _start_telemetry(log)
   end

   if radiant.util.get_config('v219_cell', false) == true then
      local nonce = tostring(radiant.util.get_config('v219_nonce', 'none'))
      radiant.set_realtime_timer('v219 cell start', 25000, function()
         local k = { miss_builds = -1, hit_order = -1, add_bumps = -1,
                     remove_bumps = -1, partial_no_store = -1,
                     unknown_included = -1, audit_closes = -1, err = 0 }
         local okc, errc = pcall(_run_cell, k)
         if not okc then
            k.err = k.err + 1
            log:always('V219CELL korfel: %s', tostring(errc))
         end
         log:always('V219CELL RESULT nonce=%s schema=1 miss_builds=%d hit_order=%d add_bumps=%d remove_bumps=%d partial_no_store=%d unknown_included=%d audit_closes=%d err=%d',
            nonce, k.miss_builds, k.hit_order, k.add_bumps, k.remove_bumps,
            k.partial_no_store, k.unknown_included, k.audit_closes, k.err)
      end)
   end
end

return V219
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5af00e74
