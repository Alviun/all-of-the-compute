--[[
   V-1419 Pumpkin roots let a hearthling go at their drawn time also after a load (gate v1419_fix, default on; kill
   switch mods.aoc.v1419_fix=false; server, with ACE, MPGate first).

   ACE's RootsScript:start (data/combat/summon_scripts/roots/roots.lua:7-35) roots each target with its buff
   (pumpkin_roots_trapped, 3h by its own data) and lets it go with a plain calendar timer: 45m+5m for 100 max health,
   less for more. A save does not keep that timer, so after a load the hearthling stays rooted until the buff's own 3h
   end (Codex G-1377: 170 game minutes left after a reload ten minutes in).

   Fix: while start runs, the root buff it adds is paired with the release timer it then sets for that target, and the
   buff's own end (Buff _sv.expire_time and its timer, buff.lua:140-167, which the save keeps and a load restores) is
   set to the release time. ACE's release timer still runs; the buff simply ends at the same moment. Every other buff,
   timer and call is ACE's. MP runs ACE's.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1419'))
local _installed = false
local _c = { starts = 0, bound = 0, faults = 0, delegated_mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V.ALIAS = 'stonehearth_ace:summon_scripts:roots'

-- the buff ends when the release timer fires
function V.bind(buff, timer)
   local sv = rawget(buff, '_sv')
   if type(sv) ~= 'table' or type(buff._create_timer) ~= 'function' then error('not a buff controller', 0) end
   sv.expire_time = timer:get_expire_time()
   buff:_create_timer()
   _c.bound = _c.bound + 1
   if not V._cell_active and _c.delivered == 0 then
      _c.delivered = 1
      log:always('V1419 DELIVERED #1 a root buff ends at its drawn release time, kept in the save')
   end
end

function V._wrap(C)
   if type(C) ~= 'table' or type(C.start) ~= 'function' then error(V.ALIAS .. ' missing', 0) end
   if rawget(C, '_aoc_v1419') ~= nil then error('already patched', 0) end
   local d = debug.getinfo(C.start, 'S')
   if not (tostring(d.source):gsub('\\', '/'):find('summon_scripts/roots/roots', 1, true) and d.linedefined == 7 and d.lastlinedefined == 35) then
      error('RootsScript.start is not the expected body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined), 0)
   end
   local old = C.start
   C._aoc_v1419 = true
   V._old = old
   C.start = function(self, entity, location, info, ...)
      if MPGate.latched() or type(info) ~= 'table' or type(info.root_buff) ~= 'string' then
         if MPGate.latched() then _c.delegated_mp = _c.delegated_mp + 1 end
         return old(self, entity, location, info, ...)
      end
      _c.starts = _c.starts + 1
      local ents, cal = radiant.entities, stonehearth.calendar
      local add0 = ents.add_buff
      local had_timer = rawget(cal, 'set_timer')
      local base = cal.set_timer   -- the instance's own slot or the class method
      local last
      local add = function(target, uri, ...)
         local b = add0(target, uri, ...)
         if uri == info.root_buff and type(b) == 'table' then last = b end
         return b
      end
      local set = function(c, reason, duration, fn, ...)
         local t = base(c, reason, duration, fn, ...)
         if last and t and type(reason) == 'string' and reason:find('roots on target ', 1, true) == 1 then
            local ok, err = pcall(V.bind, last, t)
            if not ok then
               _c.faults = _c.faults + 1
               log:always('V1419 fault binding a root buff to its release (ACE\'s release kept): %s', tostring(err))
            end
            last = nil
         end
         return t
      end
      ents.add_buff = add
      rawset(cal, 'set_timer', set)
      local res = { pcall(old, self, entity, location, info, ...) }
      if ents.add_buff == add then ents.add_buff = add0 end
      if rawget(cal, 'set_timer') == set then rawset(cal, 'set_timer', had_timer) end
      if not res[1] then error(res[2], 0) end
      return unpack(res, 2, table.maxn(res))
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1419_fix', true) == false then
      log:always('PATCH v1419_fix SKIPPED (kill switch mods.aoc.v1419_fix=false)')
      return
   end
   local ok, err = pcall(function() V._wrap(radiant.mods.load_script(V.ALIAS)) end)
   if ok then pcall(function() require('lib.perf_counters').register('v1419', _c) end) end
   log:always('PATCH v1419_fix %s', ok and 'INSTALLED (a pumpkin root buff ends at its drawn release time, which the save keeps; MP runs ACE\'s)'
      or ('SKIPPED (' .. tostring(err) .. ')'))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3e7ffeb8
