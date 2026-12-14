--[[
   V-775 retirable spatial-cache filter (v775_fix default ON since its fix/control legs on Ottoman, kill switch
   mods.aoc.v775_fix=false; the counting census mods.aoc.v775_census stays default off; SP only: R334 itself runs
   stock in MP, so no shim is ever registered there).

   The engine pins every closure that becomes a native spatial-cache key and keeps evaluating it for the session:
   the V-775 cell (cells_fix_20261023_061733) measured all 500 of its private caches still calling their filters
   after the cell dropped every Lua reference and ran two full collections, about 23 calls per created and destroyed
   item per cache. R334 (patches/v334_searchowner.lua) registers one such cache per restock search, keyed by a fresh
   closure, so the work per world change grows with the session.

   Through R334's two hooks this module hands the engine a shim instead of the ACE closure. The shim calls the closure
   and returns its result unchanged while the search lives. When R334 releases the search (_release, after the stock
   cleanup destroyed its finders), the shim is retired:
     v775_census  counts the shim's calls, live and after release, and writes one V775SUM row per minute; it never
                  retires
     v775_fix     the retired shim returns false at once and drops its reference to the ACE closure, so neither the
                  filter work nor the closure's captured state stays alive through the pinned cache.
   The cache, its item finder and the ItemSearch are keyed by tostring(shim), not tostring(closure): the engine pins
   the shim for the session, so its address is never reused, while a released closure can be collected and its
   address handed to a later closure (CR-14 review STOP: 152 of 300 keys reused offline on the game's Lua 5.1).
   Unknown shapes keep R334's raw registration.
]]

local V775 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v775'))
local _installed = false
local _c = { shims = 0, retired = 0, live_calls = 0, retired_calls = 0, faults = 0 }
local _win = { live_calls = 0, retired_calls = 0, shims = 0, retired = 0 }
V775.counters = _c

local _state = setmetatable({}, { __mode = 'k' })   -- ACE closure -> its shim's state, until release

-- the shim for one search's closure; count and retire are fixed at creation
function V775._make_shim(inner, count, retire)
   local st = { inner = inner, retired = false }
   local shim
   if count and retire then
      shim = function(entity)
         if st.retired then _c.retired_calls = _c.retired_calls + 1; _win.retired_calls = _win.retired_calls + 1; return false end
         _c.live_calls = _c.live_calls + 1; _win.live_calls = _win.live_calls + 1
         return st.inner(entity)
      end
   elseif retire then
      shim = function(entity)
         if st.retired then return false end
         return st.inner(entity)
      end
   else
      shim = function(entity)
         if st.retired then _c.retired_calls = _c.retired_calls + 1; _win.retired_calls = _win.retired_calls + 1
         else _c.live_calls = _c.live_calls + 1; _win.live_calls = _win.live_calls + 1 end
         return st.inner(entity)
      end
   end
   st.retire_drops = retire
   return shim, st
end

function V775.install(ctx)
   if _installed or ctx ~= 'server' then return end
   local count = radiant.util.get_config('v775_census', false) == true
   local retire = radiant.util.get_config('v775_fix', true) ~= false
   if not count and not retire then
      log:always('PATCH v775_fix SKIPPED (kill switch mods.aoc.v775_fix=false)')
      return
   end
   _installed = true
   local ok, err = pcall(function()
      local R = require 'patches.v334_searchowner'
      assert(type(R) == 'table' and R._release ~= nil, 'R334 missing')
      -- R334 must actually own the searches (its install marks the class; a kill switch or fault leaves it unmarked)
      local NIS = radiant.mods.require('stonehearth_ace.services.server.inventory.nearby_item_search')
      assert(type(NIS) == 'table' and rawget(NIS, '_aoc_v334so') == true, 'R334 not installed')
      assert(R._spatial_fn == nil and R._on_release == nil, 'R334 hooks already taken')
      R._spatial_fn = function(filter_fn, rec)
         local shim, st = V775._make_shim(filter_fn, count, retire)
         _state[filter_fn] = st
         _c.shims = _c.shims + 1; _win.shims = _win.shims + 1
         return shim, tostring(shim)
      end
      R._on_release = function(filter_fn, rec)
         local st = _state[filter_fn]
         if not st then return end
         _state[filter_fn] = nil
         st.retired = true
         if st.retire_drops then st.inner = nil end   -- the ACE closure is no longer reachable through the pinned shim
         _c.retired = _c.retired + 1; _win.retired = _win.retired + 1
      end
      if count then
         radiant.set_realtime_interval('v775 census', 60000, function()
            pcall(function()
               log:always('V775SUM window shims=%d retired=%d live_calls=%d retired_calls=%d run_shims=%d run_retired=%d run_live_calls=%d run_retired_calls=%d',
                  _win.shims, _win.retired, _win.live_calls, _win.retired_calls, _c.shims, _c.retired, _c.live_calls, _c.retired_calls)
            end)
            _win = { live_calls = 0, retired_calls = 0, shims = 0, retired = 0 }
         end)
      end
   end)
   if ok then
      log:always('PATCH v775_fix %s', retire and 'INSTALLED (released restock search filters retire in their pinned spatial caches)'
                                              or 'SKIPPED (census only: v775_census counts, no retirement)')
   else
      log:always('PATCH v775_fix SKIPPED (fault: %s)', tostring(err))
   end
end

return V775
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 72ada74a
