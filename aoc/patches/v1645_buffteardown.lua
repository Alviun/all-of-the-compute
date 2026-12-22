--[[
   V-1645 A creature that goes away takes all its buffs with it (gate v1645_fix, default on; kill switch
   mods.aoc.v1645_fix=false; server; MPGate first).

   BuffsComponent:destroy (the game's components/buffs/buffs_component.lua:34-38, kept by ACE) walks
   pairs(self._sv.buffs) and removes each buff. Two things break the walk:
     - ACE's remove_buff adds the buff's leftover_buffs (ace_buffs_component.lua:476-482: a fire leaves burns, a deep
       wound a scar) to the same creature, a new key in the table being walked. In Lua 5.1 the walk may then miss keys:
       with the two real bodies and one leftover buff the new buff stayed in about two runs of three and an older one in up
       to one of three, by table size (tools/tests/v1645_buffteardown.test.lua).
     - a buff whose own cleanup raises ends the walk, and every buff after it stays (field stacks b5d74201, 68ddc744).
   A buff left behind keeps its timers: an aura goes on pulsing on a creature that is gone (field error bcae69f1,
   ace_aura_buff.lua:33), and a burn's medicine order (queue_crafting_order) is never taken back.

   Fix: while a creature's buffs are being cleaned up, and after, its component takes no new buff (add_buff answers nil,
   as it does for a buff it refuses), and what the walk left is then removed one by one. An error of the walk is raised
   again unchanged once the rest is gone; a further one from the rest is reported like any script error. A creature that
   lives on is not touched: a fire that burns out still leaves its burns.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1645'))
local _installed = false
local _c = { teardowns = 0, refused = 0, swept = 0, raised = 0, mp = 0, faults = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V.MAX_SWEEP = 500   -- a creature carries a handful; the bound only keeps a foreign remove_buff from looping

-- the components whose cleanup has begun; weak, so a finished component is not kept
local _dying = setmetatable({}, { __mode = 'k' })

local function _delivered(text, uri)
   if V._cell_active or _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function() log:always('V1645 DELIVERED #1 %s: %s', text, tostring(uri)) end)
end

-- removes what the walk left; the component's own remove_buff first, the buff itself when that kept it
function V._sweep(self)
   local sv = self._sv
   local buffs = sv and sv.buffs
   if type(buffs) ~= 'table' then return end
   for _ = 1, V.MAX_SWEEP do
      local uri, buff = next(buffs)
      if uri == nil then return end
      _c.swept = _c.swept + 1
      _delivered('a buff the cleanup of a creature had missed was removed', uri)
      local ok, err = pcall(self.remove_buff, self, uri, true)
      if buffs[uri] ~= nil then
         buffs[uri] = nil
         if ok then ok, err = pcall(function() buff:destroy() end) end
      end
      if not ok then
         _c.faults = _c.faults + 1
         pcall(radiant.report_error, tostring(err))
      end
   end
end

function V._install(C)
   assert(type(C) == 'table', 'BuffsComponent missing')
   assert(rawget(C, '_aoc_v1645_installed') == nil, 'already patched')
   local add, destroy = C.add_buff, C.__user_destroy
   assert(type(add) == 'function', 'add_buff missing')
   assert(type(C.remove_buff) == 'function', 'remove_buff missing')
   assert(type(destroy) == 'function', 'destroy missing')
   rawset(C, '_aoc_v1645_installed', true)

   C.add_buff = function(self, uri, ...)
      if _dying[self] then
         _c.refused = _c.refused + 1
         _delivered('a creature that goes away got no new buff during its cleanup', uri)
         return nil
      end
      return add(self, uri, ...)
   end

   C.__user_destroy = function(self, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return destroy(self, ...)
      end
      _c.teardowns = _c.teardowns + 1
      _dying[self] = true
      -- V301-EXEMPT: raised again unchanged below, after the buffs behind the failing one are gone.
      local ok, err = pcall(destroy, self, ...)
      V._sweep(self)
      if not ok then
         _c.raised = _c.raised + 1
         error(err, 0)
      end
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1645_fix', true) == false then
      log:always('PATCH v1645_fix SKIPPED (kill switch mods.aoc.v1645_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V._install(radiant.mods.require('stonehearth.components.buffs.buffs_component'))
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1645', _c) end) end
   log:always('PATCH v1645_fix %s', ok and 'INSTALLED (a creature that goes away takes all its buffs with it: no new buff during its cleanup, none missed)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a79a82f9
