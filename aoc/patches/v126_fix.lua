--[[
   V-126: ACE's _get_highest_renown_title declares highest_renown but
   the winner branch never assigns it (titles_component.lua:213-222).
   The condition `not highest_renown` is therefore true on every
   iteration and the LAST pairs entry wins regardless of renown --
   while the setting's own description promises the highest-renown
   title, and _sv.titles iteration order can change across save/load.

   Minimal fix: replica of the 10-line helper with the single missing
   assignment. pairs, strict >, _get_title_renown and the nil/empty
   return are preserved; ties keep stock's first-max behavior. Form-
   locked to the ACE body; kill switch v126_fix (default on).
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v126'))

local V126 = {}

local _installed = false

local function _fix()
   local TC = require 'stonehearth_ace.components.titles.titles_component'
   assert(type(TC) == 'table', 'TitlesComponent missing')
   assert(rawget(TC, '_sperf_v126') == nil, 'already patched')
   local old = TC._get_highest_renown_title
   assert(type(old) == 'function', '_get_highest_renown_title missing')
   local di = debug.getinfo(old, 'S')
   assert(di.short_src:find('titles_component', 1, true) and di.linedefined == 213,
      'body moved: ' .. tostring(di.short_src) .. '@' .. tostring(di.linedefined))
   assert(type(TC._get_title_renown) == 'function', '_get_title_renown missing')
   TC._sperf_v126 = true
   -- Saved stock body: the cell's fault control proves the defect on it.
   TC._sperf_old_ghrt = old

   -- Replica of :213-222 with the one missing line.
   TC._get_highest_renown_title = function(self)
      local highest_title, highest_renown
      for title, rank in pairs(self._sv.titles) do
         local renown = self:_get_title_renown(title, rank)
         if renown ~= nil and (highest_renown == nil or renown > highest_renown) then
            highest_title = title
            highest_renown = renown
         end
      end
      return highest_title
   end
end

-- V-306 nil-renown matrix.
local function _run_v306_cell(k)
   local TC = require 'stonehearth_ace.components.titles.titles_component'
   local body = TC._get_highest_renown_title
   local function mk(titles, renowns)
      return setmetatable({
         _sv = { titles = titles },
         _get_title_renown = function(self, title, rank)
            return renowns[title]
         end,
      }, { __index = TC })
   end
   local function run(titles, renowns)
      local f = mk(titles, renowns)
      local okr, r = pcall(body, f)
      return okr, r
   end

   -- LEG 1: numeric values followed by nil remain valid and win.
   local ok1, r1 = run({ a = 1, b = 1 }, { a = 10, b = nil })
   k.numeric_then_nil = (ok1 and r1 == 'a') and 1 or 0
   -- LEG 2: nil followed by a numeric value.
   local ok2, r2 = run({ z = 1, a = 1 }, { z = nil, a = 7 })
   k.nil_then_numeric = (ok2 and r2 == 'a') and 1 or 0
   -- LEG 3: all nil inputs return nil without throwing.
   local ok3, r3 = run({ a = 1, b = 1 }, { a = nil, b = nil })
   k.all_nil = (ok3 and r3 == nil) and 1 or 0
   local ok4, r4 = run({ neg = 1, zero = 1 }, { neg = -5, zero = 0 })
   k.neg_zero = (ok4 and r4 == 'zero') and 1 or 0
   local titles5 = { t1 = 1, t2 = 1, t3 = 1 }
   local renowns5 = { t1 = 5, t2 = 5, t3 = 2 }
   local first_max = nil
   for title in pairs(titles5) do
      if renowns5[title] == 5 and first_max == nil then
         first_max = title
      end
   end
   local ok5, r5 = run(titles5, renowns5)
   k.tie_first = (ok5 and r5 == first_max) and 1 or 0
   local defective = function(self)
      local highest_title, highest_renown
      for title, rank in pairs(self._sv.titles) do
         local renown = self:_get_title_renown(title, rank)
         if not highest_renown or renown > highest_renown then
            highest_title = title
            highest_renown = renown
         end
      end
      return highest_title
   end
   local titles6 = { c1 = 1, c2 = 1 }
   local order6 = {}
   for title in pairs(titles6) do
      order6[#order6 + 1] = title
   end
   local renowns6 = {}
   renowns6[order6[1]] = 7
   renowns6[order6[2]] = nil   -- Second entry: nil would make nil > 7 throw.
   local f6 = mk(titles6, renowns6)
   local okS = pcall(defective, f6)
   local okP, rP6 = pcall(body, mk(titles6, renowns6))
   k.control_seen = ((not okS) and okP and rP6 == order6[1]) and 1 or 0
end

function V126.run_v306_cell(log, nonce)
   local k = { numeric_then_nil = -1, nil_then_numeric = -1, all_nil = -1,
               neg_zero = -1, tie_first = -1, control_seen = -1, err = 0 }
   local okc, errc = pcall(_run_v306_cell, k)
   if not okc then
      k.err = k.err + 1
      log:always('V306CELL korfel: %s', tostring(errc))
   end
   log:always('V306CELL RESULT nonce=%s schema=1 numeric_then_nil=%d nil_then_numeric=%d all_nil=%d neg_zero=%d tie_first=%d control_seen=%d err=%d',
      nonce, k.numeric_then_nil, k.nil_then_numeric, k.all_nil,
      k.neg_zero, k.tie_first, k.control_seen, k.err)
end

function V126.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v126_fix SKIPPED (ACE not present)')
      return
   end
   local enabled = radiant.util.get_config('v126_fix', true)
   if enabled ~= true then
      log:always('PATCH v126_fix SKIPPED (kill switch)')
      return
   end
   local ok, err = pcall(_fix)
   log:always('PATCH v126_fix %s%s',
      ok and 'INSTALLED (highest-renown title actually tracks the max)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if ok then
      V126.install_cell(ctx)
      if radiant.util.get_config('v306_cell', false) == true then
         local nonce = tostring(radiant.util.get_config('v306_nonce', 'none'))
         radiant.set_realtime_timer('v306 cell start', 25000, function()
            V126.run_v306_cell(log, nonce)
         end)
      end
   end
end

-- Cell (gate v126_cell, default off): drives the saved stock body and
-- the patched body against a fake self with a fully controlled
-- title->renown map. Alarm-capable: stock must demonstrably return the
-- LAST iterated entry (the defect) on an order where last ~= max,
-- while the patched body returns the true max; ties keep first-max.
function V126.run_cell()
   local c = { stock_defect = -1, patched_max = -1, tie_first = -1, err = 0 }
   local ok, err = pcall(function()
      local TC = require 'stonehearth_ace.components.titles.titles_component'
      local stock = rawget(TC, '_sperf_old_ghrt')
      local live = TC._get_highest_renown_title
      assert(type(stock) == 'function', 'stock body not saved (fix off?)')

      local renowns = { alpha = 5, beta = 9, gamma = 1, delta = 3 }
      local function mkself(map)
         return {
            _sv = { titles = {} },
            _get_title_renown = function(self, title, rank) return map[title] end,
         }
      end
      local fs = mkself(renowns)
      for t in pairs(renowns) do fs._sv.titles[t] = 1 end

      -- Learn this table's iteration order with a spy.
      local order = {}
      local spy = mkself(renowns)
      spy._sv.titles = fs._sv.titles
      spy._get_title_renown = function(self, title) order[#order + 1] = title; return renowns[title] end
      local stock_result = stock(spy)
      local last = order[#order]
      -- If max happens to iterate last, extend the map until it does not.
      local guard = 0
      while last == 'beta' and guard < 8 do
         guard = guard + 1
         local extra = 'pad' .. guard
         renowns[extra] = 0
         fs._sv.titles[extra] = 1
         order = {}
         stock_result = stock(spy)
         last = order[#order]
      end
      c.stock_defect = (stock_result == last and last ~= 'beta') and 1 or 0
      c.patched_max = (live(fs) == 'beta') and 1 or 0

      -- Tie: two entries at max; result must be SOME max entry.
      local ties = { a = 7, b = 7, c = 2 }
      local ts = mkself(ties)
      for t in pairs(ties) do ts._sv.titles[t] = 1 end
      local r = live(ts)
      c.tie_first = (r == 'a' or r == 'b') and 1 or 0
   end)
   if not ok then
      c.err = 1
      log:always('V126CELL korfel: %s', tostring(err))
   end
   log:always('V126CELL RESULT stock_defect=%d patched_max=%d tie_first=%d err=%d',
      c.stock_defect, c.patched_max, c.tie_first, c.err)
end

function V126.install_cell(ctx)
   if ctx ~= 'server' then
      return
   end
   if radiant.util.get_config('v126_cell', false) ~= true then
      return
   end
   radiant.set_realtime_timer('v126 cell', 15000, function()
      V126.run_cell()
   end)
end

return V126
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 14ba2bb6
