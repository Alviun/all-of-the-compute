--[[
   V-1375 ACE's level titles (Master to Scion of Cid) are given when a hearthling's total level reaches them (gate
   v1375_fix, default on; kill switch mods.aoc.v1375_fix=false; server, with ACE, MPGate first).

   ACE's JobComponent:level_up (ace_job_component.lua:162-249) writes the hearthling's own level statistic with
   StatisticsComponent:set_stat (statistics_component.lua:38-40), which sends no stonehearth_ace:stat_changed, unlike
   increment_stat (:43-50). TitlesComponent hands out titles only on that event (titles_component.lua:19, :225-235), and
   the six population titles read exactly totals/levels (6/11/16/31/61/91), so none of them is ever given (Codex G-1364;
   seen in the game in CR-671: six level-ups, total level 7, no event, no title).

   Fix: after ACE's level_up, when the statistic holds the new total level, the event set_stat leaves out is sent once,
   the way increment_stat sends it (statistics_component.lua:79-87, async). The titles component then gives every rank
   the level has reached, as ACE's numeric rule does for its other statistics. A hearthling of an older save gets its
   level titles at its next level-up; nothing is recomputed at a load (Claude's choice of Alviun's open question, CR-758).
   MP runs ACE's.
   Under Nordlingmod (its level_up wrapper keeps ACE's body in nordlingmod_old_level_up and calls it as self:...) the
   fix sits in that backup field (lib/reseat.lua), so the wrapper runs first, as when AOC patches first (2026-12-20,
   rule 9; V-1375 was off for 15 players, all with Nordlingmod).
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1375'))
local _installed = false
local _c = { level_ups = 0, sent = 0, faults = 0, delegated_mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

-- the event ACE's set_stat leaves out, when the level statistic holds the new total level
function V.announce(job)
   local entity = job._entity
   local stats = entity and entity:get_component('stonehearth_ace:statistics')
   local lvl = rawget(job, '_sv') and job._sv.total_level
   if not (stats and type(lvl) == 'number' and type(stats._trigger_on_changed) == 'function') then return false end
   if stats:get_stat('totals', 'levels') ~= lvl then return false end
   stats:_trigger_on_changed('totals', 'levels', lvl)
   _c.sent = _c.sent + 1
   if not V._cell_active and _c.delivered == 0 then
      _c.delivered = 1
      log:always('V1375 DELIVERED #1 a level-up reached the titles (total level %d)', lvl)
   end
   return true
end

local function _ace_body(f)
   local d = debug.getinfo(f, 'S')
   return (tostring(d.source):gsub('\\', '/'):find('monkey_patches/ace_job_component', 1, true)) ~= nil and d.linedefined == 162 and d.lastlinedefined == 249
end

function V._wrap(C)
   if type(C) ~= 'table' or type(C.level_up) ~= 'function' then error('JobComponent.level_up missing', 0) end
   if rawget(C, '_aoc_v1375') ~= nil then error('already patched', 0) end
   -- ACE's body in the slot, or under a listed wrapper (Nordlingmod) in that wrapper's backup field (lib/reseat.lua)
   local RS = require 'lib.reseat'
   local field, old, via = RS.resolve(C, 'level_up', _ace_body)
   if not field then
      local d = debug.getinfo(C.level_up, 'S')
      error('JobComponent.level_up is not ACE\'s expected body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined), 0)
   end
   C._aoc_v1375 = true
   V._old = old
   V.where = RS.where(field, via)
   local w = function(self, ...)
      local res = { old(self, ...) }
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
      else
         _c.level_ups = _c.level_ups + 1
         local ok, err = pcall(V.announce, self)
         if not ok then
            _c.faults = _c.faults + 1
            log:always('V1375 fault announcing a level-up to the titles: %s', tostring(err))
         end
      end
      return unpack(res, 1, table.maxn(res))
   end
   C[field] = w
   RS.note('v1375_fix', C, field, w)
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1375_fix', true) == false then
      log:always('PATCH v1375_fix SKIPPED (kill switch mods.aoc.v1375_fix=false)')
      return
   end
   local ok, err = pcall(function() V._wrap(radiant.mods.require('stonehearth.components.job.job_component')) end)
   if ok then pcall(function() require('lib.perf_counters').register('v1375', _c) end) end
   log:always('PATCH v1375_fix %s', ok and ('INSTALLED (a level-up sends the level statistic\'s change to ACE\'s titles; MP runs ACE\'s' .. (V.where or '') .. ')')
      or ('SKIPPED (' .. tostring(err) .. ')'))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file cf51e48f
