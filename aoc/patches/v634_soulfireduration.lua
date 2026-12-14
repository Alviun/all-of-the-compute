--[[
   V-634 (gate v634_fix, default ON since 2026-09-28 under C-720 rule 1 after the fix + control cell pair;
   kill switch mods.aoc.v634_fix=false; blue contract G928; Alviun chose 20 game minutes). ACE's Soulfire ward damage buff
   (stonehearth_ace:buffs:candledark:pumpkin_ward:soulfire_effect) declares `"duration": "20"`.
   CalendarService:parse_duration only reads suffixed quantities, so "20" parses to 0: the buff's
   timer expires at once, after the immediate pulse and the destroy pulse.

   Fix: a wrapper before the pinned stock Buff:activate (buff.lua:61-83). For that exact URI and the
   known effective definition, a shallow copy of the instance's _json with duration "20m" is set on
   the instance and the captured activate runs once. The cached resource document is never mutated,
   _sv.expire_time is never touched (a restored buff keeps its saved deadline through ACE's
   _create_timer), and every other URI or shape runs the captured activate unchanged. A later normal
   renew_duration goes through stock _destroy_timer -> ACE _create_timer and gets 20m.
   MPGate.latched() is the first branch. One bounded `V634 DELIVERED #1` the first time a fresh
   soulfire buff's removal timer was created with the corrected duration (post_activate completed).
]]

local MPGate = require 'lib.mp_gate'

local V634 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v634'))
local _installed = false
local _c = { activates = 0, matched = 0, shape_refused = 0, restored = 0, corrected = 0, cell_corrected = 0,
             delivered = 0, delegated_mp = 0, err = 0 }
V634.counters = _c
V634._cell_active = false

local URI = 'stonehearth_ace:buffs:candledark:pumpkin_ward:soulfire_effect'
local FIXED_DURATION = '20m'

local function _pin(fn, name, src, lo, hi)
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   local s = tostring(d.short_src):gsub('\\', '/')
   assert(s:find(src, 1, true) and d.linedefined == lo and d.lastlinedefined == hi,
      name .. ' drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   return fn
end

local function _same_list(t, want)
   if type(t) ~= 'table' or #t ~= #want then return false end
   for i = 1, #want do if t[i] ~= want[i] then return false end end
   for k in pairs(t) do if type(k) ~= 'number' then return false end end
   return true
end

-- The known effective definition (ACE json + candledark_only_buff mixin). Anything else is refused whole.
function V634._known(json)
   if type(json) ~= 'table' or getmetatable(json) ~= nil then return false, 'json' end
   if json.duration ~= '20' then return false, 'duration' end
   if json.repeat_add_action ~= 'renew_duration' then return false, 'repeat_add_action' end
   if json.script ~= 'stonehearth:buff_scripts:periodic_health_modification' then return false, 'script' end
   if json.category ~= 'candledark_ward_damage' or json.rank ~= 1 or json.unique_in_category ~= true then return false, 'category' end
   if json.effect ~= 'stonehearth_ace:effects:candledark:pumpkin_ward_effect:inflicted' then return false, 'effect' end
   if not _same_list(json.can_only_affect, { 'candledark', 'vampire' }) then return false, 'can_only_affect' end
   local si = json.script_info
   if type(si) ~= 'table' or si.health_change ~= -4 or si.pulse ~= '10m' or si.pulse_immediately ~= true
      or si.pulse_on_destroy ~= true or si.cannot_kill ~= false then
      return false, 'script_info'
   end
   return true
end

local function _copy(t)
   local out = {}
   for k, v in pairs(t) do out[k] = v end
   return out
end

-- Wraps Buff.activate (and observes post_activate for the receipt); exposed for the offline test.
function V634._wrap(Buff)
   assert(type(Buff) == 'table', 'Buff missing')
   assert(rawget(Buff, '_aoc_v634') == nil, 'already patched')
   local old_activate = _pin(Buff.activate, 'Buff.activate', 'components/buffs/buff', 61, 83)
   local old_post = _pin(Buff.post_activate, 'Buff.post_activate', 'components/buffs/buff', 85, 91)
   _pin(Buff._create_timer, 'Buff._create_timer', 'ace_buff', 221, 256)
   _pin(Buff.on_repeat_add, 'Buff.on_repeat_add', 'ace_buff', 266, 311)
   _pin(Buff._destroy_timer, 'Buff._destroy_timer', 'components/buffs/buff', 174, 180)
   if rawget(Buff, '_aoc_v508') == true then
      _pin(rawget(Buff, '_aoc_v508_old_set'), 'ACE _set_expiration_timer under V508', 'ace_buff', 258, 264)
   else
      _pin(Buff._set_expiration_timer, 'Buff._set_expiration_timer', 'ace_buff', 258, 264)
   end
   Buff._aoc_v634 = true
   Buff._aoc_v634_old = { activate = old_activate, post_activate = old_post }

   Buff.activate = function(self, ...)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old_activate(self, ...)
      end
      local sv = rawget(self, '_sv')
      if not (sv and sv.uri == URI) or rawget(self, '_should_be_destroyed') then
         return old_activate(self, ...)
      end
      _c.activates = _c.activates + 1
      local json = rawget(self, '_json')
      local ok, why = V634._known(json)
      if not ok then
         _c.shape_refused = _c.shape_refused + 1
         if _c.shape_refused == 1 then
            log:always('V634 soulfire buff kept as shipped (shape: %s)', tostring(why))
         end
         return old_activate(self, ...)
      end
      _c.matched = _c.matched + 1
      local copy = _copy(json)
      copy.duration = FIXED_DURATION
      rawset(self, '_json', copy)
      if rawget(self, '_is_restore') then
         -- The saved deadline decides a restored buff's timer; only a later renew uses the 20m.
         _c.restored = _c.restored + 1
      else
         rawset(self, '_aoc_v634_fresh', true)
      end
      return old_activate(self, ...)
   end

   Buff.post_activate = function(self, ...)
      local r = old_post(self, ...)
      if rawget(self, '_aoc_v634_fresh') then
         rawset(self, '_aoc_v634_fresh', nil)
         local sv = rawget(self, '_sv')
         local expire = sv and sv.expire_time
         local now = stonehearth.calendar:get_elapsed_time()
         if rawget(self, '_timer') and type(expire) == 'number' and expire > now then
            if V634._cell_active then
               _c.cell_corrected = _c.cell_corrected + 1
            else
               _c.corrected = _c.corrected + 1
               if _c.delivered == 0 then
                  _c.delivered = 1
                  log:always('V634 DELIVERED #1 soulfire damage buff on %s lasts %s (removal timer %d game s; the shipped "20" parsed to 0)',
                     tostring(sv._entity), FIXED_DURATION, math.floor(expire - now + 0.5))
               end
            end
         end
      end
      return r
   end
   return true
end

function V634.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v634_fix', true) == false then
      log:always('PATCH v634_fix SKIPPED (kill switch mods.aoc.v634_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V634._wrap(radiant.mods.require('stonehearth.components.buffs.buff'))
   end)
   log:always('PATCH v634_fix %s', ok and 'INSTALLED (Soulfire ward damage buff activates with duration 20m instead of the unparsed "20"; saved deadlines untouched; MP delegates to stock)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v634', _c) end)
   end
end

return V634
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 8682ef1d
