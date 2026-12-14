--[[
   V-463 repeated-pair reach census (gate v463_census, default OFF;
   VERIFIED V-463 "Automatisk dom": instrument only stock's ordered
   repeated-pair calls with primary/fallback and the chosen storage).

   ACE RestockDirector:_get_next_restockable_item (:611-694) evaluates each
   queued item first as primary and, when that fails, as fallback; both
   evaluations (_eval_item_for_restocking :696-740) walk the storages and
   call _are_reachable(item, storage) (:1189-1215). This census wraps the
   drain and the reach call read-only and records, per drain, every
   (item, storage) pair that is asked twice and whether its answer FLIPPED
   between the two asks (the flip R162 saw between stock and a shadow
   replica). A stock-only flip is the finding's carrier; zero flips over a
   real hauling session is the pre-registered BOM outcome. It also reports
   the whole seam wall (calls/us) so the restock scan's magnitude is a
   number, not a guess. Nothing changes any decision.
]]

local CELL = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v463c'))
local _installed = false
local _c = { drains = 0, reach_calls = 0, reach_us = 0, pairs_seen = 0, repeated_pairs = 0, flips = 0,
             drain_us = 0, max_drain_us = 0, max_pairs_in_drain = 0, chosen = 0 }
CELL.counters = _c
local FLIP_ROW_CAP = 20
local _flip_rows = 0
local _drain = nil   -- { pairs = { [key] = result }, n = 0 } while a drain is open

local function _id(e)
   local ok, v = pcall(function() return e and e.get_id and e:get_id() or tostring(e) end)
   return ok and tostring(v) or '?'
end

-- Pure: record one reach answer inside the open drain; returns 'new' | 'repeat' | 'flip'.
function CELL.record(drain, item_id, storage_id, result)
   local key = item_id .. '|' .. storage_id
   local prev = drain.pairs[key]
   if prev == nil then
      drain.pairs[key] = result
      drain.n = drain.n + 1
      return 'new'
   end
   drain.repeats = drain.repeats + 1
   if prev ~= result then
      drain.flips = drain.flips + 1
      return 'flip'
   end
   return 'repeat'
end

function CELL.new_drain() return { pairs = {}, n = 0, repeats = 0, flips = 0 } end

local function _install()
   local RD = radiant.mods.require('stonehearth.services.server.inventory.restock_director')
   assert(type(RD) == 'table', 'RestockDirector missing')
   assert(rawget(RD, '_sperf_v463c') == nil, 'already wrapped')
   local function owner(fn, lo, hi, name, aoc_owner)
      local d = debug.getinfo(fn, 'S')
      local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
      -- R333: the default-on V-520 wrapper (aoc/patches/v520_wins.lua) owns
      -- this slot in every AOC boot; the census wraps outside it and counts
      -- through it (its cost is inside the measured wall, stated in the rows).
      if aoc_owner and src:find('aoc/patches/' .. aoc_owner, 1, true) then return end
      assert(src:find('stonehearth_ace/services/server/inventory/restock_director', 1, true) and d.linedefined == lo and d.lastlinedefined == hi,
         name .. ' foreign owner: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   end
   owner(RD._get_next_restockable_item, 621, 704, '_get_next_restockable_item', 'v520_wins')
   owner(RD._are_reachable, 1199, 1225, '_are_reachable', 'v206_restock')   -- the default-on V-206 wrapper owns this slot (R334)
   RD._sperf_v463c = true
   local old_next, old_reach = RD._get_next_restockable_item, RD._are_reachable
   RD._get_next_restockable_item = function(self, ...)
      local d = CELL.new_drain()
      _drain = d
      -- radiant.get_realtime() has no sub-millisecond resolution (R333); use the host clock.
      local h = rawget(_G, '_host')
      local t0 = (h and h.get_realtime_us) and h:get_realtime_us() or (radiant.get_realtime() * 1e6)
      local r = { old_next(self, ...) }
      local us = ((h and h.get_realtime_us) and h:get_realtime_us() or (radiant.get_realtime() * 1e6)) - t0
      _drain = nil
      pcall(function()
         _c.drains = _c.drains + 1
         _c.drain_us = _c.drain_us + us
         if us > _c.max_drain_us then _c.max_drain_us = us end
         _c.pairs_seen = _c.pairs_seen + d.n
         _c.repeated_pairs = _c.repeated_pairs + d.repeats
         _c.flips = _c.flips + d.flips
         if d.n > _c.max_pairs_in_drain then _c.max_pairs_in_drain = d.n end
         if r[1] ~= nil then _c.chosen = _c.chosen + 1 end
      end)
      return unpack(r)
   end
   RD._are_reachable = function(self, item, storage, ...)
      local t0 = radiant.get_realtime()
      local result = old_reach(self, item, storage, ...)
      pcall(function()
         _c.reach_calls = _c.reach_calls + 1
         _c.reach_us = _c.reach_us + (radiant.get_realtime() - t0) * 1e6
         if _drain then
            local kind = CELL.record(_drain, _id(item), _id(storage), result and true or false)
            if kind == 'flip' and _flip_rows < FLIP_ROW_CAP then
               _flip_rows = _flip_rows + 1
               log:always('V463 FLIP #%d item=%s storage=%s drain=%d', _flip_rows, _id(item), _id(storage), _c.drains + 1)
            end
         end
      end)
      return result
   end
   log:always('V463CENSUS INSTALLED (repeated-pair reach flips per drain; whole-seam wall)')
   local function final(tag)
      log:always('V463CENSUS %s drains=%d chosen=%d reach_calls=%d reach_ms=%.1f drain_ms=%.1f max_drain_ms=%.1f pairs=%d repeated=%d flips=%d max_pairs_in_drain=%d',
         tag, _c.drains, _c.chosen, _c.reach_calls, _c.reach_us / 1000, _c.drain_us / 1000, _c.max_drain_us / 1000,
         _c.pairs_seen, _c.repeated_pairs, _c.flips, _c.max_pairs_in_drain)
   end
   radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function() final('FINAL') end)
   radiant.set_realtime_interval('aoc v463 census summary', 60000, function() final('SUMMARY') end)
end

function CELL.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v463_census', false) ~= true then
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('V463CENSUS SKIPPED err=%s', tostring(err))
   end
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3b4face4
