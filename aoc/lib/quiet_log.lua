--[[
   V-997 quiet player log (gate quiet_log; mods.aoc.quiet_log=false writes every row, =true forces the quiet log).
   Every AOC logger is created through QL.wrap(radiant.log.create_logger('x')), so the category is still computed in
   the creating module. The wrapped write leaves out, in normal play, the rows that never help anyone reading a
   player's log:
     - PATCH ... SKIPPED rows whose reason is a deliberate default (default off, gate off, census only, quiet mode,
       telemetry off, disabled via config or by default, an explicit opt-in gate, the vanilla census);
     - setup notes (bundle installing, REQUIRE-IDENTITY ... -> true, MPGATE ARMED, PerfMonitor disabled, the default
       states of the z gates, PATCH ... detail rows);
     - the DELIVERED receipts that fire on every load or in every session and say nothing about a particular town.
   Kept: every INSTALLED row, every SKIPPED row for another reason (a guard against another mod's body, the modstack
   guard, an error, a kill switch the player set), event receipts, summaries, the version and ACE rows and every
   error. A harness session (mods.aoc.telemetry_enabled or mods.aoc.drive_rpc) writes every row, because the
   expected-installs baselines and the cell gates read them. The decision is made once per VM.

   Addendum 2026-12-09 (ACE's Dani on a player's log: 2 328 of its 4 839 rows were AOC install rows): the quiet log also
   leaves out every 'PATCH <name> INSTALLED' row, so a player's log carries one summary row per VM (how many fixes
   installed, how many rows were left out) instead of about 740 rows per load. A PATCH row the log leaves out still
   reaches Advanced Settings' fix status through status_sink (lib/fix_status.lua sets it), as receipts reach it through
   receipt_sink. SKIPPED rows for another reason than a deliberate default, receipts and errors stay.
]]

local QL = {}
local _quiet = nil
local _c = { dropped = 0, installed = 0 }
QL.counters = _c

-- lower-case reason fragments of a deliberately disabled patch
local DELIBERATE = { 'default off', 'gate off', 'gates off', 'gates av', 'quiet mode', 'disabled via config',
                     'disabled by default', 'telemetry off', 'kraver explicit', 'kräver explicit', 'requires explicit',
                     '(vanilla)' }
-- setup notes, as Lua patterns on the formatted row
local SETUP = { 'bundle installing', 'package installing', '^REQUIRE%-IDENTITY .*%-> true$', '^MPGATE ARMED',
                '^PerfMonitor disabled', ' OFF %(default', ' ON %(default', ' OFF %(enable only', 'census remains in shadow mode',
                '^PATCH %S+ detail:', '^V%d+ replica aktiv', '^V%d+ stock%-varianten patchad', '^V%d+ ace%-varianten patchad',
                '^V%d+HANDOFF FORM ', '^V%d+ optionsving ARMAD', '^V%d+ BIND live ', '%(record only%)', '^V%d+ restore index seeded',
                'pre%-fade started for menu music', '^V%d+FIX ALIAS PREBOUND ',
                -- diagnostic rows that recur in play and say nothing about the player's town (Alviun 2026-11-28: AOC is
                -- not to stand in a log where it does nothing); their failure variants stay
                '^LEAKPROBE b2 wiped: ', '^V191 REHYDRATED gen=%d+ published=%d+ %(viewer on%)$', '^V191 POLL STARTED ',
                '^V191ACKFLIP ', '^V113FIX2 woke=', '^PATCH p51 retrofit: ', '^V1125 recorded ',
                '^V488 certification: resources stock' }
-- receipts written on every load or in every session (catalog statistics, the config reserve, settings storage and
-- three startup paths every town takes)
-- (V-1267: also the three that do their work in every town, V-211, V-064 and V-191; V-1384, V-1385 and V-1386 at
-- every start)
local ROUTINE = { V785 = true, V790 = true, V529 = true, V446 = true, V786 = true, V122 = true, V290 = true,
                  V535 = true, V558 = true, V211 = true, V064 = true, V191 = true,
                  V1384 = true, V1385 = true, V1386 = true }

-- set by lib/fix_status.lua at install: a function taking the formatted text of a receipt row this log left out
QL.receipt_sink = nil
-- set by lib/fix_status.lua at install: a function taking the formatted text of a PATCH status row this log left out
QL.status_sink = nil

function QL.quiet()
   if _quiet == nil then
      local ok, q = pcall(function()
         local forced = radiant.util.get_config('quiet_log', nil)
         if forced == false then return false end
         if forced == true then return true end
         if radiant.util.get_config('telemetry_enabled', false) == true or radiant.util.get_config('drive_rpc', false) == true then
            return false
         end
         return true
      end)
      _quiet = (ok and q == true) or false
   end
   return _quiet
end

-- for tests: forget the per-VM decision
function QL._reset() _quiet = nil end

-- true when the formatted row is one the quiet log leaves out
function QL.drop(msg)
   if type(msg) ~= 'string' then return false end
   -- an install row is left out (counted in the summary; Advanced Settings still gets it through status_sink); any other
   -- row with INSTALLED before its first parenthesis is kept, whatever its description says
   local ihead = msg:match('^PATCH ([^%(]-) INSTALLED')
   if ihead and #ihead <= 60 then return true end
   if msg:match('^[^%(]*'):find('INSTALLED', 1, true) then return false end
   -- the patch name may hold words ('PATCH v123 diagnostics SKIPPED (...)'), never a parenthesis
   local head = msg:match('^PATCH ([^%(]-) SKIPPED')
   if head and #head <= 60 then
      local low = msg:lower()
      for _, frag in ipairs(DELIBERATE) do
         if low:find(frag, 1, true) then return true end
      end
      return false
   end
   for _, pat in ipairs(SETUP) do
      if msg:find(pat) then return true end
   end
   local id = msg:match('^(V%d+) DELIVERED')
   if id and ROUTINE[id] then return true end
   return false
end

-- radiant's Log.format (log.lua): non-string, non-number arguments go through tostring
local function _format(fmt, ...)
   local n = select('#', ...)
   if n == 0 then return fmt end
   local args = { ... }
   for i = 1, n do
      local t = type(args[i])
      if t ~= 'string' and t ~= 'number' then args[i] = tostring(args[i]) end
   end
   local ok, s = pcall(string.format, fmt, unpack(args, 1, n))
   return ok and s or nil
end

-- one row per VM after the install loop, so a reader of a quiet log knows rows were left out and how to get them
function QL.summary(logger, ctx)
   if QL.quiet() and (_c.dropped > 0 or _c.installed > 0) and type(logger) == 'table' and type(logger.always) == 'function' then
      logger:always('AOC quiet log (%s): %d fixes installed and %d setup rows left out of this log (install rows, patches '
         .. 'off by default, diagnostics, setup notes, per-load statistics); mods.aoc.quiet_log=false writes every row',
         tostring(ctx), _c.installed, _c.dropped)
   end
end

function QL.wrap(logger)
   if type(logger) ~= 'table' or rawget(logger, '_aoc_quiet') then return logger end
   local write = rawget(logger, 'write')
   if type(write) ~= 'function' then return logger end
   rawset(logger, '_aoc_quiet', true)
   rawset(logger, 'write', function(self, level, format, ...)
      if level == 0 and type(format) == 'string' and QL.quiet() then
         local ok, drop, text = pcall(function(...) local s = _format(format, ...); return QL.drop(s), s end, ...)
         if ok and drop then
            if string.find(text, '^PATCH [^%(]- INSTALLED') then
               _c.installed = _c.installed + 1
            else
               _c.dropped = _c.dropped + 1
            end
            -- V-1267: a receipt left out of the player's log still counts as work done (lib/fix_status.lua sets the sink)
            local sink = QL.receipt_sink
            if sink and string.find(text, ' DELIVERED #', 1, true) then pcall(sink, text) end
            -- a PATCH status row left out still reaches Advanced Settings' fix status
            local ssink = QL.status_sink
            if ssink and string.find(text, '^PATCH ') then pcall(ssink, text) end
            return
         end
      end
      return write(self, level, format, ...)
   end)
   return logger
end

return QL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file fd3b6fe2
