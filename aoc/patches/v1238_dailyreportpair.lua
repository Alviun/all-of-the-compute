--[[
   V-1238 A destroyed daily report lets go of its bulletin (gate v1238_fix, default on; kill switch
   mods.aoc.v1238_fix=false; server; MP runs the stock destroy via lib.mp_gate).

   The daily report script (stock daily_report_script.lua:40-70, ACE's start in ace_daily_report_script.lua) saves its
   bulletin in _sv.immigration_bulletin, and the bulletin saves the report as its callback_instance
   (bulletin.lua:199-205). Neither side drops the other when it is destroyed (Immigration:destroy :288-298,
   Bulletin:destroy :33-36), so every finished report and its bulletin hold each other, and through the report its
   node context and encounter: none of them is ever released (G-1330 audit: Cyber 231 pairs, Sumter 59 pairs; in
   Sumter each dead report is referenced only by its dead bulletin, the bulletin only by the report, the context only
   by the report and the encounter only by the context, tools/save_dead_controllers.py).

   Fix: after the report's own destroy has run, its immigration_bulletin becomes nil and its saved variables are marked
   changed. After destroy nothing reads it: the expiry path removes the bulletin before _destroy_node (:274-280), decline
   and arrival call _destroy_node last (:261-266, :238), and _destroy_node reads only ctx after destroy (:282-286), which
   is left as it is. The bulletin itself, and every other bulletin owner, is not touched.
]]

local MPGate = require 'lib.mp_gate'
local TIG = require 'patches.thought_icon_guard'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1238'))

local CLASS = 'stonehearth.data.gm.campaigns.game_events.arcs.trigger.game_events.encounters.daily_report_script'
V.PIN = { 'stonehearth/data/gm/campaigns/game_events/arcs/trigger/game_events/encounters/daily_report_script.lua', 288, 298, '4172cb8a:289' }

local _installed, _wrapped = false, false
local _c = { destroyed = 0, cleared = 0, mp = 0, faults = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

function V._wrap(orig)
   return function(self, ...)
      local r = { orig(self, ...) }
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return unpack(r, 1, table.maxn(r))
      end
      _c.destroyed = _c.destroyed + 1
      local ok, err = pcall(function()
         local sv = rawget(self, '_sv')
         if sv and sv.immigration_bulletin ~= nil then
            sv.immigration_bulletin = nil
            self.__saved_variables:mark_changed()
            _c.cleared = _c.cleared + 1
            if _c.delivered == 0 and not V._cell_active then
               _c.delivered = 1
               log:always('V1238 DELIVERED #1 a finished daily report let go of its bulletin')
            end
         end
      end)
      if not ok then
         _c.faults = _c.faults + 1
         if _c.faults <= 3 then pcall(function() log:always('V1238 clear fault (the report keeps its bulletin as stock does): %s', tostring(err)) end) end
      end
      return unpack(r, 1, table.maxn(r))
   end
end

-- the user destroy is stock's Immigration:destroy (unclasslib keeps it as __user_destroy)
function V._install(C)
   assert(type(C) == 'table', 'daily report script class missing')
   assert(rawget(C, '_aoc_v1238') == nil, 'already patched')
   local slot = type(rawget(C, '__user_destroy')) == 'function' and '__user_destroy' or 'destroy'
   local fn = rawget(C, slot)
   local ok, why = TIG._matches(fn, V.PIN)
   assert(ok, 'destroy is not the pinned stock body: ' .. tostring(why))
   C._aoc_v1238 = true
   C[slot] = V._wrap(fn)
   return slot
end

function V.state()
   local out = { installed = _wrapped and 1 or 0 }
   for k, v in pairs(_c) do out[k] = v end
   return out
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1238_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1238_fix', true) == false then
      log:always('PATCH v1238_fix SKIPPED (kill switch mods.aoc.v1238_fix=false)')
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.require(CLASS)) end)
   _wrapped = ok
   if not ok then
      log:always('PATCH v1238_fix SKIPPED err=%s', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v1238', _c) end)
   log:always('PATCH v1238_fix INSTALLED (a finished daily report lets go of its bulletin; MP runs the stock destroy)')
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 01fbf2eb
