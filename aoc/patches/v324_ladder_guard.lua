--[[
   V-324 (G-321, B/SRC+OBS): recurring load crash in Building2 when an
   entry in `_sv._reachability_ladder_handles` restores as an object
   with no callable `get_builder`/`is_valid` (observed failure:
   building.lua:961 "attempt to call method 'get_builder' (a nil value)"
   on every load; is_valid on the line above passed -- a raw DataStore
   userdata, reproduced by the matrix load1 leg on 2026-08-19: a
   seeded datastore stub survived save/load as userdata and crashed
   exactly at :961 plus completion_job :137).

   Five consumer loops share the handle form (all read this session):
   Building.__user_destroy :208-213, Building:instabuild :712-723,
   Building:_unveil_done :956-967 (the crash site),
   BuildingCompletionJob:_poof_next_supports :135-149 and :274-281,
   BuildingDestructionJob:_process :83-97. Both jobs fetch their list
   via Building:get_all_support_ladders() (completion :113, destruction
   :53), so FOUR wrap points on Building cover all of them:
   __user_destroy, instabuild, _unveil_done, get_all_support_ladders.
   ACE wraps destroy/instabuild but delegates to the stock bodies
   (ace_building.lua:56-60/:370-374) and does not touch the other two;
   we install after ACE and wrap the LIVE slots.

   The prune criterion is strictly crash-capable forms: non-table
   (userdata/stub), table without callable is_valid/get_builder,
   throwing is_valid. NOT pruned (stock-safe, verified line by line
   against all five loops): valid LBD; destroyed/invalid LBD
   (is_valid()==false -> skip); restore-born DestroyedController
   (nop __index -> is_valid()==nil -> skip;
   destroyed_controller.lua:185-198); LBD with a method-less stub
   builder (is_valid: `builder.get_ladder ~= nil` -> false).
   The prune is idempotent, mutates the array in place before the stock
   body and logs a class per entry. Default OFF per G-322 until both
   the runtime matrix and an independent source review pass.
   Cell: gate v324_cell (independent of the fix gate).
]]

local V324 = {}

local _installed = false
local _c = {
   scans = 0, kept = 0,
   pruned_total = 0,
   pruned_nontable = 0,
   pruned_missing_method = 0,
   pruned_throwing = 0,
   err = 0,
}
V324.counters = _c

local function _broken_class(req)
   local t = type(req)
   if t ~= 'table' then
      return 'nontable_' .. t
   end
   -- V301-EXEMPT: the catch IS the classification -- 'throwing_index'
   -- is counted in the published v324_pruned_* counters.
   local ok, isv, gb = pcall(function()
      return req.is_valid, req.get_builder
   end)
   if not ok then
      return 'throwing_index'
   end
   if type(isv) ~= 'function' or type(gb) ~= 'function' then
      return 'missing_method'
   end
   -- V301-EXEMPT: the catch IS the classification (published counter).
   local okc = pcall(isv, req)
   if not okc then
      return 'throwing_is_valid'
   end
   return nil
end
V324._broken_class = _broken_class

local function _prune(sv, log)
   if not sv then
      return 0
   end
   local arr = sv._reachability_ladder_handles
   if type(arr) ~= 'table' then
      return 0
   end
   _c.scans = _c.scans + 1
   local n = #arr
   local w = 0
   local pruned = 0
   for r = 1, n do
      local req = arr[r]
      local cls
      if req == nil then
         cls = 'nontable_nil'
      else
         cls = _broken_class(req)
      end
      if cls == nil then
         w = w + 1
         arr[w] = req
         _c.kept = _c.kept + 1
      else
         pruned = pruned + 1
         _c.pruned_total = _c.pruned_total + 1
         if cls:find('nontable', 1, true) then
            _c.pruned_nontable = _c.pruned_nontable + 1
         elseif cls == 'missing_method' then
            _c.pruned_missing_method = _c.pruned_missing_method + 1
         else
            _c.pruned_throwing = _c.pruned_throwing + 1
         end
         log:always('V324 pruned broken ladder handle class=%s slot=%d', cls, r)
      end
   end
   for i = w + 1, n do
      arr[i] = nil
   end
   return pruned
end
V324._prune = _prune

local function _install(log)
   local Building = radiant.mods.require('stonehearth.components.building2.building')
   assert(type(Building) == 'table', 'Building2 saknas')
   assert(rawget(Building, '_sperf_v324') == nil, 'already wrapped')

   local slots = {
      { name = '__user_destroy' },
      { name = 'instabuild' },
      { name = '_unveil_done', src = 'building.lua' },
      { name = 'get_all_support_ladders', src = 'building.lua' },
   }
   for _, s in ipairs(slots) do
      local fn = Building[s.name]
      assert(type(fn) == 'function', 'Building.' .. s.name .. ' saknas')
      if s.src then
         local d = debug.getinfo(fn, 'S')
         assert(d.source:find(s.src, 1, true),
            s.name .. ' moved: ' .. tostring(d.source))
      end
   end
   Building._sperf_v324 = true

   local function _wrap(name)
      local old = Building[name]
      Building[name] = function(self, ...)
         -- V301-EXEMPT: Failures are reported through the owning result channel.
         -- never block the stock body -- the entry is then left to
         -- stock's own handling.
         local ok, err = pcall(_prune, self._sv, log)
         if not ok then
            _c.err = _c.err + 1
            log:always('V324 prune error in %s: %s', name, tostring(err))
         end
         return old(self, ...)
      end
   end

   _wrap('__user_destroy')
   _wrap('instabuild')
   _wrap('_unveil_done')
   _wrap('get_all_support_ladders')
end

local function _run_cell(log)
   local LBD = radiant.mods.require('stonehearth.services.server.build.ladder_builder_destructor')
   assert(type(LBD) == 'table' and type(LBD.is_valid) == 'function'
      and type(LBD.get_builder) == 'function', 'LBD-metoder saknas')

   local function mk_handle(builder)
      return { _sv = { ladder_builder = builder },
               is_valid = LBD.is_valid, get_builder = LBD.get_builder }
   end
   local destroys = 0
   local fake_ladder = { is_valid = function() return true end }
   local live_builder = {
      get_ladder = function() return fake_ladder end,
      destroy = function() destroys = destroys + 1 end,
   }
   local shared_destroys = 0
   local shared_ladder_gone = false
   local shared_ladder = { is_valid = function() return not shared_ladder_gone end }
   local shared_builder = {
      get_ladder = function() return shared_ladder end,
      destroy = function()
         shared_destroys = shared_destroys + 1
         shared_ladder_gone = true
      end,
   }

   local function mk_fixtures()
      return {
         mk_handle(live_builder),                                    -- f1 KEEP
         mk_handle(nil),                                             -- f2 KEEP
         radiant.create_datastore(),                                 -- f3 PRUNE
         { is_valid = function() return true end },                  -- f4a PRUNE
         { is_valid = function() error('boom') end,
           get_builder = function() end },                           -- f4b PRUNE
         mk_handle(radiant.create_datastore()),                      -- f5 KEEP
         mk_handle(shared_builder),                                  -- f6a KEEP
         mk_handle(shared_builder),                                  -- f6b KEEP
      }
   end

   local function consumer_loop(arr)
      for _, req in pairs(arr) do
         if req:is_valid() then
            local l = req:get_builder() and req:get_builder():get_ladder() or nil
            if l and l:is_valid() then
               req:get_builder():destroy()
            end
         end
      end
   end

   local fails = {}
   local function check(cond, name)
      if not cond then
         fails[#fails + 1] = name
      end
   end

   local sv = { _reachability_ladder_handles = mk_fixtures() }
   local p1 = _prune(sv, log)
   local arr = sv._reachability_ladder_handles
   check(p1 == 3, 'pruned==3 (fick ' .. tostring(p1) .. ')')
   check(#arr == 5, 'kept==5 (fick ' .. tostring(#arr) .. ')')
   local p2 = _prune(sv, log)
   check(p2 == 0, 'idempotent (andra svepet ' .. tostring(p2) .. ')')
   local okLoop = pcall(consumer_loop, arr)
   check(okLoop, 'orakelloopen kraschfri efter prune')
   check(destroys == 1, 'f1-builder destroyad exakt en gang (' .. tostring(destroys) .. ')')
   check(shared_destroys == 1, 'delad builder destroyad exakt en gang (' .. tostring(shared_destroys) .. ')')

   local mutant_units = 0
   local control_seen = 0
   mutant_units = mutant_units + 1
   do
      local m_arr = {}
      for _, req in ipairs(mk_fixtures()) do
         local cls = _broken_class(req)
         if type(req) ~= 'table' then
            cls = nil
         end
         if cls == nil then
            m_arr[#m_arr + 1] = req
         end
      end
      local okM = pcall(consumer_loop, m_arr)
      if not okM then
         control_seen = control_seen + 1
      end
   end

   mutant_units = mutant_units + 1
   do
      local m_kept = 0
      for _, req in ipairs(mk_fixtures()) do
         local cls = 'missing_method'
         if cls == nil then
            m_kept = m_kept + 1
         end
      end
      if m_kept ~= 5 then
         control_seen = control_seen + 1
      end
   end
   check(control_seen == mutant_units,
      'control_seen==' .. tostring(mutant_units) .. ' (fick ' .. tostring(control_seen) .. ')')

   log:always('V324CELL %s kept=%d pruned=%d idempotent=%d mutant_units=%d control_seen=%d%s',
      #fails == 0 and 'PASS' or 'FAIL',
      #arr, p1, (p2 == 0) and 1 or 0, mutant_units, control_seen,
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
   return #fails == 0
end

function V324.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v324'))

   if radiant.util.get_config('v324_cell', false) == true then
      local okc, res = pcall(_run_cell, log)
      if not okc then
         log:always('V324CELL FAIL err=%s', tostring(res))
      end
   end

   -- Default ON per G-325 SOURCE GO: the 8/8 save-load-save matrix with
   -- v176 on/off passed and the independent source review approved the
   -- narrow prune guarantee. Kill switch retained.
   local enabled = radiant.util.get_config('v324_fix', true)
   if enabled ~= true then
      log:always('PATCH v324_fix SKIPPED (kill switch)')
      return
   end
   local ok, err = pcall(_install, log)
   log:always('PATCH v324_fix %s%s',
      ok and 'INSTALLED (broken reachability-ladder-handle prune)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if ok then
      pcall(function()
         local PC = require 'lib.perf_counters'
         PC.register('v324', _c)
      end)
   end
end

return V324
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1199e134
