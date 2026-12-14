--[[
   V-455: PhysicsService:_process_new_entities allocates a fresh {} every
   gameloop even when nothing was added.

   Stock (physics_service.lua:59-64) iterates self._sv.new_entities, unsticks
   each entity and then unconditionally writes `self._sv.new_entities = {}`.
   The root-container trace writes through the CURRENT field
   (`self._sv.new_entities[id] = entity`, :32-34), so keeping the existing empty
   table is observationally identical: same field, same (empty) contents, no
   identity held anywhere else.

   Form: an exact-body wrapper. Empty table -> return without touching the
   field; nonempty -> the stock body verbatim (iteration order, unstick calls
   and the replacement table are untouched). Unknown or foreign body is a loud
   SKIP. Gate: mods.aoc.v455_fix, default ON since R-455/FIX (G-722);
   explicit false is the kill switch.
]]

local V455 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v455'))
local _installed = false

local STOCK_SUFFIX = 'services/server/physics/physics_service.lua'
local STOCK_LINE = 59   -- linedefined of the stock _process_new_entities

V455.counters = {
   v455_calls = 0,        -- wrapper calls (one per gameloop)
   v455_empty_skips = 0,  -- loops where the table was empty and no {} was allocated
   v455_delegated = 0,    -- loops with new entities, passed to the stock body
}

local function _live_is_stock(PS)
   local fn = rawget(PS, '_process_new_entities')
   if type(fn) ~= 'function' then
      return false, '_process_new_entities is missing or inherited'
   end
   local info = debug.getinfo(fn, 'S')
   -- Full normalized source (short_src truncates long paths with '...').
   local src = tostring(info and info.source):gsub('^@', ''):gsub('\\', '/'):lower()
   if src:sub(-#STOCK_SUFFIX) ~= STOCK_SUFFIX then
      return false, 'live body is not the stock one (' .. tostring(info and info.source) .. ')'
   end
   if info.linedefined ~= STOCK_LINE then
      return false, 'stock body moved (linedefined=' .. tostring(info.linedefined) .. ', expected ' .. STOCK_LINE .. ')'
   end
   return true
end

function V455.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   -- Default ON (R-455/FIX, G-722); explicit false is the kill switch.
   if radiant.util.get_config('v455_fix', true) ~= true then
      return
   end
   local ok, err = pcall(function()
      local PS = radiant.mods.require('stonehearth.services.server.physics.physics_service')
      assert(type(PS) == 'table', 'PhysicsService class is missing')
      assert(rawget(PS, '_aoc_v455') == nil, 'already patched')
      local stock_ok, why = _live_is_stock(PS)
      if not stock_ok then error(why) end
      local stock = PS._process_new_entities
      PS._aoc_v455 = true
      PS._process_new_entities = function(self)
         local c = V455.counters
         c.v455_calls = c.v455_calls + 1
         local sv = self._sv
         local t = sv and sv.new_entities
         if type(t) == 'table' and next(t) == nil then
            c.v455_empty_skips = c.v455_empty_skips + 1
            return
         end
         c.v455_delegated = c.v455_delegated + 1
         return stock(self)
      end
   end)
   if ok then
      log:always('PATCH v455_physics_empty INSTALLED (empty new_entities table kept, no per-loop allocation)')
      if radiant.util.get_config('benchmark', false) == true then
         pcall(function()
            radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function() V455.report() end)
         end)
      end
   else
      log:always('PATCH v455_physics_empty SKIPPED err=%s', tostring(err))
   end
end

function V455.report()
   local c = V455.counters
   log:always('V455 counters calls=%d empty_skips=%d delegated=%d', c.v455_calls, c.v455_empty_skips, c.v455_delegated)
end

return V455
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 25df70fc
