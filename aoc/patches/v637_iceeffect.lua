--[[
   V-637 (gate v637_fix, default on; kill switch mods.aoc.v637_fix=false; SP only via lib.mp_gate; Alviun approved a
   short existing ice effect once on the victim, G1001). ACE's frost trap gives the ice_trap buff
   (data/buffs/ice_trap/ice_trap_buff.json): speed 0 for 30m and an aura script whose pulse_effect is
   stonehearth_ace:effects:iced_ground. The aura has no aura_buff and returns before its pulse interval, and the buff
   names no effect of its own, so the configured ice effect never plays; the freeze itself works.

   Fix: a pass-through on the live Buff:_create_effect (buff.lua:126-131, pinned span and body hash). For a NEW
   stonehearth_ace:buffs:ice_trap buff (not a restore, no effect argument, no effect running, an aura without aura_buff
   whose pulse_effect is a string) the original runs once with that pulse_effect, so the victim shows the iced ground
   when frozen; the buff's own effect handle stops it as usual. Renewals, the 30m duration, the stun, neighbours and
   every other buff are unchanged.
]]

local MPGate = require 'lib.mp_gate'

local V637 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v637'))
local _installed = false
local _c = { creates = 0, iced = 0, mp = 0, delivered = 0 }
V637.counters = _c
V637._cell_active = false
V637.URI = 'stonehearth_ace:buffs:ice_trap'

local CLASS = 'stonehearth.components.buffs.buff'
local SRC = 'components/buffs/buff.lua'
-- stonehearth release-949 buff.lua: span and string.dump body hash (V-630's body_hash form)
local PIN = { 126, 131, 'db7bac07:317' }

-- the ice effect a new ice_trap buff should show, or nil
local function _ice(self, effect)
   if effect ~= nil or rawget(self, '_is_restore') or rawget(self, '_effect') ~= nil then return nil end
   local sv = rawget(self, '_sv')
   if not sv or sv.uri ~= V637.URI then return nil end
   local json = rawget(self, '_json')
   local info = type(json) == 'table' and json.effect == nil and json.script_info
   if type(info) ~= 'table' or info.aura_buff ~= nil or type(info.pulse_effect) ~= 'string' then return nil end
   return info.pulse_effect
end

function V637._wrap(orig)
   return function(self, effect)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, effect)
      end
      _c.creates = _c.creates + 1
      local ice = _ice(self, effect)
      if ice then
         _c.iced = _c.iced + 1
         if _c.delivered == 0 and not V637._cell_active then
            _c.delivered = 1
            pcall(function() log:always('V637 DELIVERED #1 a frost trap victim shows %s', ice) end)
         end
         return orig(self, ice)
      end
      return orig(self, effect)
   end
end

local function _install()
   local C = radiant.mods.require(CLASS)
   assert(type(C) == 'table', 'Buff missing')
   assert(rawget(C, '_aoc_v637') == nil, 'already patched')
   local orig = rawget(C, '_create_effect')
   assert(type(orig) == 'function', '_create_effect missing')
   local d = debug.getinfo(orig, 'S')
   local src = tostring(d.source):gsub('\\', '/')
   assert(src:sub(-#SRC) == SRC and d.linedefined == PIN[1] and d.lastlinedefined == PIN[2],
      '_create_effect drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = require('patches.v630_legacylist').body_hash(orig)
   assert(h == PIN[3], '_create_effect body differs: read ' .. tostring(h or why) .. ' pinned ' .. PIN[3])
   rawset(C, '_aoc_v637', true)
   rawset(C, '_create_effect', V637._wrap(orig))
end

function V637.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v637_fix', true) == false then
      log:always('PATCH v637_fix SKIPPED (kill switch mods.aoc.v637_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v637_fix SKIPPED (fault: %s)', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v637', _c) end)
   log:always('PATCH v637_fix INSTALLED (a frost trap victim shows the ice effect once when frozen; MP keeps stock)')
end

return V637
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 631e3a89
