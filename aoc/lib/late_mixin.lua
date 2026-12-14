--[[
   V-1264 late-mixin audit (kill switch mods.aoc.v1264_audit=false; server and client VM; read-only).

   AOC installs inside ACE's radiant:required_loaded handler. A mod whose own handler runs later can copy its functions
   over a class with radiant.mixin (radiant/lib/util.lua:475-481: cls[k] = v for every function of the mixin). When the
   slot held a function of an AOC fix, the fix is gone while its row still says INSTALLED (Extra Map Options over
   V-386's new_game_command; which handler runs first differs between installs). V-387 checks its own slots per call;
   nothing told us about the others.

   This is a pass-through on radiant.mixin, installed after AOC's own installs. Before the original copies, it looks at
   each function of the mixin: when the class slot holds a function defined in aoc/patches or aoc/lib and the new one
   is another mod's, the slot is reported once as
       PATCH late.<aoc file>.<method> SKIPPED (overwritten after install by <mod>: <file>; AOC's function is not kept
       under another name)
   so the fix status, the Advanced Settings page's data and the voluntary diagnostics carry it. A replacement whose
   mixin holds AOC's function under another key (Autoharvest's, Hunter's and Lostems' backup fields) is a wrap:
   counted, not reported. The game's Lua has no debug.getupvalue, so a new function that holds AOC's function as an
   upvalue cannot be told from one that drops it: such a slot is reported, and the row says only what was checked.
   The original mixin then runs unchanged with the same arguments; a fault while looking is swallowed and counted.
   Nothing is repaired here.
   Not seen: a slot assigned directly (Class.f = g) or copied by radiant.util.merge_into_table.
]]

local LM = {}

local MAX_ROWS = 40

local MAX_TRACE = 80

local _installed = false
local _seen = {}
local _c = { calls = 0, replaced = 0, kept = 0, rows = 0, faults = 0, capped = 0, traced = 0 }
LM.counters = _c
-- telemetry sessions only (cells): one row per mixin call that lands on a class, with the slots it overwrites
LM.trace = false

local function _source(fn)
   local d = debug.getinfo(fn, 'S')
   local s = tostring(d and d.source or ''):gsub('^[@=]', ''):gsub('\\', '/')
   return s
end

-- 'aoc/patches/v386_live.lua' -> 'v386_live'; nil for a function that is not AOC's
function LM.aoc_file(fn)
   local s = _source(fn)
   local dir, name = s:match('^aoc/(%a+)/([%w_%-%.]+)%.lua$')
   if not dir then dir, name = s:match('/aoc/(%a+)/([%w_%-%.]+)%.lua$') end
   if dir == 'patches' or dir == 'lib' then return name end
   return nil
end

-- the replacing function's mod (first path segment) and file name
function LM.owner(fn)
   local s = _source(fn)
   local mod = s:match('^([^/]+)/') or '?'
   local file = s:match('([^/]+)$') or s
   return mod, file
end

-- the key under which the mixin keeps AOC's function, or nil (upvalues cannot be read in the game's Lua)
function LM.kept_as(cur, mixin)
   for k, v in pairs(mixin) do
      if v == cur then return tostring(k) end
   end
   return nil
end

-- lib/reseat.lua through the game's require (its loader keeps modules in a native table and never fills
-- package.loaded, so a package.loaded lookup is nil in the game); not pcall(require, ...) nor a tail call: env.lua
-- resolves a relative require from the calling frame
local _RS = nil
local function _reseat()
   if _RS == nil then
      local ok, m = pcall(function() local r = require('lib.reseat'); return r end)
      _RS = (ok and type(m) == 'table') and m or false
   end
   return _RS or nil
end
LM._reseat = _reseat

local function _report(slot, v, log, kept_unused)
   if _seen[slot] then return end
   _seen[slot] = true
   _c.replaced = _c.replaced + 1
   if _c.rows < MAX_ROWS then
      _c.rows = _c.rows + 1
      local mod, by = LM.owner(v)
      if kept_unused then
         log:always('PATCH late.%s SKIPPED (overwritten after install by %s: %s; AOC\'s function is kept as %s but the new one never calls it)',
            slot, mod, by, kept_unused)
         return
      end
      log:always('PATCH late.%s SKIPPED (overwritten after install by %s: %s; AOC\'s function is not kept under another name)', slot, mod, by)
   else
      _c.capped = _c.capped + 1
   end
end

-- A function kept under another name runs only if the new function calls that name: a method call or a field read
-- puts the name among its string constants. A mod that keeps AOC's function and never calls it (LostEms' copy of
-- dangerous_rotate keeps _old_lostems_dangerous_rotate, 2026-12-01) replaced it as surely as one that keeps nothing.
-- Without string.dump the keep is believed, as before.
function LM.calls_kept(v, name)
   local ok, d = pcall(string.dump, v)
   if not ok or type(d) ~= 'string' then return true end
   return d:find(name, 1, true) ~= nil
end

-- Answers the overwritten slots of fixes that lib/reseat.lua watches: they are reported only when the re-seat after
-- the mixin did not take them (after_mixin).
function LM.inspect(cls, mixin, log)
   local deferred = nil
   local RS = _reseat()
   for k, v in pairs(mixin) do
      if type(v) == 'function' then
         local cur = rawget(cls, k)
         if type(cur) == 'function' and cur ~= v then
            local file = LM.aoc_file(cur)
            if file and not LM.aoc_file(v) then
               local slot = file .. '.' .. tostring(k)
               local kept = LM.kept_as(cur, mixin)
               local unused = kept and not LM.calls_kept(v, kept) and kept or nil
               if kept and not unused then
                  _c.kept = _c.kept + 1
               elseif type(RS) == 'table' and type(RS.watched) == 'function' and RS.watched(cls, k) then
                  deferred = deferred or {}
                  deferred[#deferred + 1] = { slot = slot, field = k, v = v, unused = unused }
               else
                  _report(slot, v, log, unused)
               end
            end
         end
      end
   end
   return deferred
end

-- telemetry sessions: who mixes what over which existing function (at most three overwritten slots a row)
function LM.describe(cls, mixin)
   local n, over, first = 0, {}, nil
   for k, v in pairs(mixin) do
      if type(v) == 'function' then
         n = n + 1
         first = first or v
         local cur = rawget(cls, k)
         if type(cur) == 'function' and cur ~= v and #over < 3 then
            over[#over + 1] = tostring(k) .. ':' .. _source(cur)
         end
      end
   end
   if not first then return nil end
   local mod, file = LM.owner(first)
   return string.format('by %s: %s functions=%d overwrites=[%s]', mod, file, n, table.concat(over, ' '))
end

function LM.install(side)
   if _installed then return true end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('latemixin'))
   if radiant.util.get_config('v1264_audit', true) == false then
      log:always('PATCH v1264_audit SKIPPED (kill switch mods.aoc.v1264_audit=false)')
      return false
   end
   local orig = rawget(radiant, 'mixin')
   if type(orig) ~= 'function' or rawget(radiant, '_aoc_late_mixin') ~= nil then
      log:always('PATCH v1264_audit SKIPPED (radiant.mixin is missing or already watched)')
      return false
   end
   radiant._aoc_late_mixin = true
   pcall(function() LM.trace = require('lib.telemetry_gate').enabled() == true end)
   radiant.mixin = function(cls, mixin)
      _c.calls = _c.calls + 1
      local deferred = nil
      if type(cls) == 'table' and type(mixin) == 'table' then
         local okI, errI = pcall(LM.inspect, cls, mixin, log)
         if not okI then
            _c.faults = _c.faults + 1
            if LM.trace and _c.faults <= 3 then log:always('LATEMIXIN %s fault %s', tostring(side), tostring(errI)) end
         else
            deferred = errI
         end
         if LM.trace and _c.traced < MAX_TRACE then
            local ok, text = pcall(LM.describe, cls, mixin)
            if ok and text then
               _c.traced = _c.traced + 1
               log:always('LATEMIXIN %s call %d %s', tostring(side), _c.calls, text)
            end
         end
      end
      orig(cls, mixin)
      -- a fix's watched slot that another mod wrapped after AOC gets the fix back in the wrapper's backup field
      local RS = _reseat()
      if type(cls) == 'table' and type(RS) == 'table' and type(RS.after_mixin) == 'function' then
         local okR, done = pcall(RS.after_mixin, cls)
         if not okR then _c.faults = _c.faults + 1; done = nil end
         for _, d in ipairs(deferred or {}) do
            if not (done and done[d.field]) then pcall(_report, d.slot, d.v, log, d.unused) end
         end
      end
   end
   log:always('PATCH v1264_audit INSTALLED (%s: a function of an AOC fix that another mod replaces after AOC installed is reported as late.<file>.<method>)',
      tostring(side))
   -- read by cells through the telemetry counter stream (published only in telemetry sessions)
   pcall(function() require('lib.perf_counters').register('latemixin', _c) end)
   pcall(function() require('lib.reseat').arm_row() end)
   return true
end

return LM
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 00f7d2fa
