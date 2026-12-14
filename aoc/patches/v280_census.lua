--[[
   V-280 census (gate v280_census, default OFF). ACE's restock-backpack
   action calls path:get_destination() twice per successful path find
   (ace_put_another_restockable_item_into_backpack_action.lua:192 debug
   arg + :197 logic), with no mutation in between. The contracted fix is
   a full version-locked body replica -- the SAME shape as V-279, which
   was BOM-closed (C-371) because two full replicas for 0.004-0.008
   percent of a core did not carry the product risk. So: census first.
   This probe counts calls, successful path finds (== duplicated
   get_destination pairs) and wall time, giving the BOM/GO basis
   WITHOUT any replica. No behavior change.
]]

local V280 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v280'))
local _installed = false
local _c = { calls = 0, paths = 0, wall_us = 0, err = 0 }
V280.counters = _c

local function _install()
   local Act = radiant.mods.require('stonehearth.ai.actions.put_another_restockable_item_into_backpack_action')
   assert(type(Act) == 'table', 'restock-backpack action saknas')
   assert(rawget(Act, '_sperf_v280') == nil, 'already installed')
   local fp = Act._find_path_to_item
   assert(type(fp) == 'function', '_find_path_to_item saknas (ACE-mixin uteblev?)')
   -- Live body is ACE's mixed-in one, possibly under our own v090/f52
   -- wrapper (aoc composes on this seam). Accept the composed top but
   -- ALWAYS verify the ACE base body in the chain.
   local d = debug.getinfo(fp, 'S')
   local base = fp
   if d.short_src:find('v090_wins', 1, true) then
      base = rawget(Act, '_sperf_old__find_path_to_item')
      assert(type(base) == 'function', 'v090-wrap utan sparad ACE-bas')
      d = debug.getinfo(base, 'S')
   end
   -- Lua truncates long short_src to '...<suffix>' -- match a suffix
   -- that survives truncation (boot-3 lesson: the full ACE filename
   -- never matched despite correct lines).
   assert(d.short_src:find('into_backpack_action', 1, true)
      and d.linedefined == 70 and d.lastlinedefined == 218,
      '_find_path_to_item basdriftad: ' .. tostring(d.short_src) .. ':'
         .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   Act._sperf_v280 = true

   local clock = nil
   pcall(function()
      clock = require('lib.sub_profiler').pick_clock(2000, 0.0001)
   end)

   Act._find_path_to_item = function(self, ai, entity, args)
      local t0 = clock and clock() or nil
      local r = fp(self, ai, entity, args)
      local okS = pcall(function()
         _c.calls = _c.calls + 1
         if self._path then
            -- A set path means :192 AND :197 both ran -> one duplicated
            -- native get_destination() pair.
            _c.paths = _c.paths + 1
         end
         if t0 then
            _c.wall_us = _c.wall_us + (clock() - t0) * 1000000
         end
      end)
      if not okS then _c.err = _c.err + 1 end
      return r
   end

   radiant.set_realtime_interval('sperf v280 census', 60000, function()
      log:always('V280CENSUS SUMMARY calls=%d paths=%d dup_gets=%d wall_us=%d err=%d',
         _c.calls, _c.paths, _c.paths, math.floor(_c.wall_us + 0.5), _c.err)
   end)
   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('v280', _c)
   end)
end

function V280.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v280_census', false) ~= true then
      log:always('PATCH v280_census SKIPPED (gate off; census first, BOM question to Codex)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v280_census %s%s',
      ok and 'INSTALLED (restock path dup-get census)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
end

return V280
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f84aaf28
