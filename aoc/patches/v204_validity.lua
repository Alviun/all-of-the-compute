
local V204 = {}

local _installed = false
local _depth = 0
local _ctx = nil

function V204._get_depth() return _depth end

local function _install()
   local MU = radiant.mods.require('stonehearth.lib.building.mutation_utils')
   assert(type(MU) == 'table', 'mutation_utils saknas')
   assert(rawget(MU, '_sperf_v204') == nil, 'already patched')
   local dpm = debug.getinfo(MU._post_mutate, 'S')
   assert(dpm.short_src:find('mutation_utils', 1, true)
      and dpm.linedefined == 970 and dpm.lastlinedefined == 1061,
      '_post_mutate moved/wrapped: ' .. tostring(dpm.short_src)
      .. '@' .. tostring(dpm.linedefined) .. '-' .. tostring(dpm.lastlinedefined))

   local B = radiant.mods.require('stonehearth.components.building2.building')
   assert(type(B) == 'table', 'Building saknas')
   assert(rawget(B, '_sperf_v204') == nil, 'building already patched')
   local dgb = debug.getinfo(B.get_all_bids, 'S')
   assert(dgb.short_src:find('building2/building', 1, true)
      and dgb.linedefined == 463 and dgb.lastlinedefined == 472,
      'get_all_bids moved/wrapped: ' .. tostring(dgb.short_src)
      .. '@' .. tostring(dgb.linedefined) .. '-' .. tostring(dgb.lastlinedefined))

   MU._sperf_v204 = true
   B._sperf_v204 = true

   local old_pm = MU._post_mutate
   MU._post_mutate = function(bids, ignored_bids)
      _depth = _depth + 1
      if _depth == 1 then
         _ctx = {}
      else
         _ctx = nil   -- Nested calls use stock behavior at every level.
      end
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local rets = { pcall(old_pm, bids, ignored_bids) }
      _depth = _depth - 1
      if _depth == 0 then
         _ctx = nil
      end
      if not rets[1] then
         error(rets[2], 0)
      end
      return unpack(rets, 2)
   end

   local old_bids = B.get_all_bids
   B.get_all_bids = function(self)
      local ctx = _ctx
      if ctx == nil or _depth ~= 1 then
         return old_bids(self)
      end
      if ctx.comp == nil then
         local t = old_bids(self)
         ctx.comp = self
         ctx.tbl = t
         ctx.used = false
         return t
      end
      if rawequal(ctx.comp, self) and ctx.used == false then
         ctx.used = true
         return ctx.tbl
      end
      return old_bids(self)
   end
end

-- ==== Cell ================================================================
local function _run_cell(k)
   local MU = radiant.mods.require('stonehearth.lib.building.mutation_utils')
   local B = radiant.mods.require('stonehearth.components.building2.building')
   assert(rawget(MU, '_sperf_v204') == true, 'v204_fix ej installerad')

   local function mk(bids)
      local scans = 0
      local items = {}
      for _, bid in ipairs(bids) do
         items[bid] = true
      end
      local bc = setmetatable({
         _sv = { blueprints = { each = function()
            scans = scans + 1
            return next, items, nil
         end } },
      }, { __index = B })
      return bc, function() return scans end
   end


   local b1, scans1 = mk({ -1, -2 })
   local t1 = B.get_all_bids(b1)
   local t2 = B.get_all_bids(b1)
   k.outside_stock = (scans1() == 2 and not rawequal(t1, t2)) and 1 or 0

   -- LEG 2: an empty _post_mutate follows the harmless stock path.
   local okPM = pcall(function()
      MU._post_mutate({}, {})
   end)
   k.empty_post_mutate_ok = okPM and 1 or 0
   k.ctx_cleared = (V204._get_depth() == 0) and 1 or 0

   local b2, scans2 = mk({ -3, -4 })
   V204._test_open_ctx()
   local q1 = B.get_all_bids(b2)
   local q2 = B.get_all_bids(b2)
   local q3 = B.get_all_bids(b2)
   local other, oscans = mk({ -9 })
   local q4 = B.get_all_bids(other)
   V204._test_close_ctx()
   k.second_identical = (rawequal(q1, q2) and not rawequal(q2, q3)) and 1 or 0
   k.third_stock = (scans2() == 2) and 1 or 0   -- Q1 and Q3 use stock behavior; Q2 is cached.
   k.other_building_stock = (not rawequal(q4, q1) and oscans() == 1) and 1 or 0

   local q5 = B.get_all_bids(b2)
   k.closed_stock = (scans2() == 3 and not rawequal(q5, q1)) and 1 or 0

   local _ = { t1, t2 }
end

function V204._test_open_ctx()
   _depth = 1
   _ctx = {}
end
function V204._test_close_ctx()
   _depth = 0
   _ctx = nil
end

function V204.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v204'))
   if radiant.util.get_config('v204_fix', true) ~= true then
      log:always('PATCH v204_fix SKIPPED (kill switch)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v204_fix %s%s',
      ok and 'INSTALLED (validity reuses first bid enumeration)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end

   if radiant.util.get_config('v204_cell', false) == true then
      local nonce = tostring(radiant.util.get_config('v204_nonce', 'none'))
      radiant.set_realtime_timer('v204 cell start', 25000, function()
         local k = { outside_stock = -1, empty_post_mutate_ok = -1, ctx_cleared = -1,
                     second_identical = -1, third_stock = -1, other_building_stock = -1,
                     closed_stock = -1, err = 0 }
         local okc, errc = pcall(_run_cell, k)
         if not okc then
            k.err = k.err + 1
            log:always('V204CELL korfel: %s', tostring(errc))
         end
         log:always('V204CELL RESULT nonce=%s schema=1 outside_stock=%d empty_post_mutate_ok=%d ctx_cleared=%d second_identical=%d third_stock=%d other_building_stock=%d closed_stock=%d err=%d',
            nonce, k.outside_stock, k.empty_post_mutate_ok, k.ctx_cleared,
            k.second_identical, k.third_stock, k.other_building_stock,
            k.closed_stock, k.err)
      end)
   end
end

return V204
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 43aa9207
