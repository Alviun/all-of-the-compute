--[[
   V-1104 A restock errand's validation is remembered for the seconds it was written for (kill switch v1104_fix=false;
   server, MPGate first).

   RestockDirector:_is_errand_valid (ACE restock_director.lua:950-970, stock :614-634) stamps an errand it found valid
   and answers true without looking again while `now - stamp <= ERRAND_VALIDITY_CACHE_EXPIRY_SEC` (20, stock
   constants.json). `now` is radiant.gamestate.now(), the game clock in milliseconds (the same file adds
   ERRAND_CONSIDER_LEASE_DURATION_MS to it and multiplies the rating cache's _SEC constant by 1000), so the 20 seconds
   are 20 milliseconds, less than one game tick. Every worker that thinks about restocking walks every errand
   (take_errand_to_consider :141-189) and validates each from scratch: the restockable predicate, the topology query
   between item and storage, the storage's filter key and the errand's filter function. On the Sumter stress-test save
   that was 0.45 % of the server thread, nearly all of it the topology query (profile c330, 2026-11-11).

   Fix: inside the window the constant names (its seconds as game milliseconds, counted from the stock stamp) a stamped
   errand is valid when its item and its storage still exist and the storage still has the errand's filter: three cheap
   reads. Every other call goes to the stock body, which stamps and prunes as before; stock clears the stamp itself when
   an errand finishes or fails. What changes: an errand whose item stopped being restockable, or lost its way to the
   storage, without being destroyed is found out up to 20 game seconds later (by the next full validation, or by the
   one worker whose errand then fails), as the constant intended.

   v1104_census (default off): counts the stamp's age at every call (rows and aoc:drive_v1960 v1104_state); with the
   kill switch it only counts and stock answers every call.

   V-1381 (v1381_fix, default on; player report 2026-11-26): an item can have two errands at once, one per director
   (RESTOCK: to a crate or stockpile; INPUT_BIN: to an input bin such as a workbench's fuel storage or a gear rack);
   _covered_items is per director. When the input-bin errand delivers first, stock's next validation of the other
   errand finds the item stored where it belongs (its restockable predicate refuses an item its storage passes,
   restock_director.lua:1256-1261) and prunes the errand. The three reads above did not see that, so for up to 20 game
   seconds the stale errand was handed out and its worker took the item straight back out of the input bin (pickup
   from any public storage). Inside the window the errand must also still pass the restockable predicate and its own
   filter function, the same fast calls stock makes; anything else goes to the stock body. Only the topology query is
   still skipped.
]]

local MPGate = require 'lib.mp_gate'

local V1104 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1104'))
local _installed = false
-- calls = hits (answered here) + stock_hits (inside stock's own 20 ms) + full (stock's full validation);
-- invalid: full validations that failed; gone: stamped errands inside the window whose item, storage or filter was gone
-- stale (V-1381): stamped errands inside the window whose item no longer passed the restockable predicate or the
-- errand's filter function; they went to the stock body
local _c = { calls = 0, hits = 0, stock_hits = 0, full = 0, invalid = 0, gone = 0, stale = 0, mp = 0, delivered = 0,
             delivered_v1381 = 0 }
V1104.counters = _c
-- census: the stamp's age at each call (none: no stamp; tick: within stock's 20 ms; then up to 1 s, 5 s, the window; older)
local _age = { none = 0, tick = 0, s1 = 0, s5 = 0, window = 0, older = 0 }
V1104.ages = _age
V1104.state = { fix = false, census = false, window_ms = 0, recheck = false }
V1104._cell_active = false

local CLASS = 'stonehearth.services.server.inventory.restock_director'
local PINS = {
   { 'stonehearth_ace/services/server/inventory/restock_director', 950, 970 }, { 'stonehearth_ace/services/server/inventory/restock_director', 970, 990 },  -- 0.9.6.23b
   { 'stonehearth/services/server/inventory/restock_director', 614, 634 },
}
-- what the stock comparison amounts to: the constant's 20 read as milliseconds
V1104.STOCK_MS = 20

local function _count_age(age, window_ms)
   if age <= V1104.STOCK_MS then
      _age.tick = _age.tick + 1
   elseif age <= 1000 then
      _age.s1 = _age.s1 + 1
   elseif age <= 5000 then
      _age.s5 = _age.s5 + 1
   elseif age <= window_ms then
      _age.window = _age.window + 1
   else
      _age.older = _age.older + 1
   end
end

-- V-1381: the stock body's two fast calls (ACE restock_director.lua:962 and :965, stock :626 and :629) without the
-- topology query between them
function V1104.still_wanted(self, errand, item)
   local ai_service = rawget(stonehearth, 'ai')
   local fast_call_filter_fn = ai_service.fast_call_filter_fn
   if fast_call_filter_fn(ai_service, self._is_restockable_predicate, item)
      and fast_call_filter_fn(ai_service, rawget(errand, 'filter_fn'), item) then
      return true
   end
   return false
end

-- recheck: nil (V-1104 alone) or V1104.still_wanted (V-1381)
function V1104._wrap(orig, window_ms, fix, census, recheck)
   local now = radiant.gamestate.now
   local stock_ms = V1104.STOCK_MS
   return function(self, errand_id, errand)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, errand_id, errand)
      end
      _c.calls = _c.calls + 1
      local stamps = rawget(self, '_errand_last_validated')
      local stamp = stamps and rawget(stamps, errand_id)
      if stamp then
         local age = now() - stamp
         if census then
            _count_age(age, window_ms)
         end
         if age <= stock_ms then
            -- stock's own cache answers (also a stamp from the future, as stock has it)
            _c.stock_hits = _c.stock_hits + 1
            return orig(self, errand_id, errand)
         end
         if fix and age <= window_ms then
            local item, storage = rawget(errand, 'main_item'), rawget(errand, 'storage')
            if item and storage and item:is_valid() and storage:is_valid()
               and self._storage_filters[storage:get_id()] == rawget(errand, 'filter_key') then
               if recheck == nil or recheck(self, errand, item) then
                  _c.hits = _c.hits + 1
                  if _c.delivered == 0 and not V1104._cell_active then
                     _c.delivered = 1
                     pcall(function()
                        log:always('V1104 DELIVERED #1 a restock errand validated %d ms ago was not validated again (stock forgets after 20 ms)', age)
                     end)
                  end
                  return true
               end
               _c.stale = _c.stale + 1
               if _c.delivered_v1381 == 0 and not V1104._cell_active then
                  _c.delivered_v1381 = 1
                  pcall(function()
                     log:always('V1381 DELIVERED #1 a restock errand validated %d ms ago went back to the full validation: its item is no longer restockable (e.g. already stored in an input bin)', age)
                  end)
               end
            else
               _c.gone = _c.gone + 1
            end
         end
      elseif census then
         _age.none = _age.none + 1
      end
      _c.full = _c.full + 1
      local res = orig(self, errand_id, errand)
      if not res then
         _c.invalid = _c.invalid + 1
      end
      return res
   end
end

function V1104._window_ms()
   local rd = stonehearth.constants and stonehearth.constants.inventory and stonehearth.constants.inventory.restock_director
   local sec = rd and tonumber(rd.ERRAND_VALIDITY_CACHE_EXPIRY_SEC)
   assert(sec and sec > 0 and sec <= 3600, 'ERRAND_VALIDITY_CACHE_EXPIRY_SEC is not a usable number: ' .. tostring(rd and rd.ERRAND_VALIDITY_CACHE_EXPIRY_SEC))
   return sec * 1000
end

function V1104._install(C, fix, census, recheck)
   assert(type(C) == 'table', 'RestockDirector missing')
   assert(rawget(C, '_aoc_v1104') == nil, 'already patched')
   local orig = rawget(C, '_is_errand_valid')
   assert(type(orig) == 'function', '_is_errand_valid missing')
   local d = debug.getinfo(orig, 'S')
   local src = tostring(d.source):gsub('\\', '/')
   local pinned = false
   for _, p in ipairs(PINS) do
      if src:find(p[1], 1, true) and d.linedefined == p[2] and d.lastlinedefined == p[3] then
         pinned = true
      end
   end
   assert(pinned, '_is_errand_valid is not a pinned body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local window_ms = V1104._window_ms()
   C._aoc_v1104 = true
   local rc = (fix and recheck) and V1104.still_wanted or nil
   C._is_errand_valid = V1104._wrap(orig, window_ms, fix, census, rc)
   V1104.state.fix, V1104.state.census, V1104.state.window_ms, V1104.state.recheck = fix, census, window_ms, rc ~= nil
end

function V1104.row(tag)
   return string.format('V1104 %s fix=%s window_ms=%d calls=%d hits=%d stock_hits=%d full=%d invalid=%d gone=%d stale=%d mp=%d ages[none=%d tick=%d s1=%d s5=%d window=%d older=%d]',
      tag, tostring(V1104.state.fix), V1104.state.window_ms, _c.calls, _c.hits, _c.stock_hits, _c.full, _c.invalid, _c.gone, _c.stale, _c.mp,
      _age.none, _age.tick, _age.s1, _age.s5, _age.window, _age.older)
end

function V1104.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   local sw = radiant.util.get_config('v1104_fix', true)
   local cs = radiant.util.get_config('v1104_census', false)
   local rs = radiant.util.get_config('v1381_fix', true)
   local fix, census, recheck = sw ~= false, cs == true, rs ~= false
   if not fix and not census then
      log:always('PATCH v1104_fix SKIPPED (kill switch mods.aoc.v1104_fix=false)')
      log:always('PATCH v1381_fix SKIPPED (v1104_fix is off: stock validates every errand)')
      return
   end
   local ok, err = pcall(function() V1104._install(radiant.mods.require(CLASS), fix, census, recheck) end)
   if ok then pcall(function() require('lib.perf_counters').register('v1104', _c) end) end
   if not ok then
      log:always('PATCH v1104_fix SKIPPED err=%s', tostring(err))
      log:always('PATCH v1381_fix SKIPPED (v1104_fix not installed)')
   elseif not fix then
      log:always('PATCH v1104_fix SKIPPED (kill switch mods.aoc.v1104_fix=false; census only, stock answers every call)')
      log:always('PATCH v1381_fix SKIPPED (v1104_fix is off: stock validates every errand)')
   else
      log:always('PATCH v1104_fix INSTALLED (a validated restock errand stays valid for the stock constant\'s %d game seconds instead of 20 ms; item, storage and filter are read every time; MP keeps stock)',
         V1104.state.window_ms / 1000)
      if V1104.state.recheck then
         log:always('PATCH v1381_fix INSTALLED (inside that window a restock errand must still pass the restockable predicate and its own filter, as stock checks: an item already stored in an input bin is not fetched back out; only the topology query is skipped)')
      else
         log:always('PATCH v1381_fix SKIPPED (kill switch mods.aoc.v1381_fix=false)')
      end
   end
   if ok and census then
      -- not through pcall: get_config names the mod from its caller's frame
      local bench = radiant.util.get_config('benchmark', false)
      if bench == true then
         radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
            pcall(function() log:always('%s', V1104.row('FINAL')) end)
         end)
      end
   end
end

return V1104
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 978882af
