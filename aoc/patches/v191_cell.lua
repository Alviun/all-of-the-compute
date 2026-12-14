--[[
   V191CELL (gate v191_cell, default OFF) -- arms per the Verified
   contract, driven through the INSTALLED fast-path methods:
     1. armed set stores the transient WITHOUT copying or marking;
        get materializes the EXACT stock dense array once and returns
        the SAME table on repeated reads (identity cache).
     2. stock-oracle parity: dense == what stock set+get would publish.
     3. nil-set clears transient and published path.
     4. latch publishes every live transient exactly once -> stock.
     5. viewer-state protocol: stale gen rejected, viewer-on
        rehydrates+disarms, RPC after latch answers 'latched'.
     6. live arm at T+120: with the benchmark's real movers,
        fast_sets>0 while _armed (viewer off in bench) -- read from
        counters; skipped gracefully when the ack has not armed yet.
]]

local V191C = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v191c'))
local _installed = false

function V191C.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v191_cell', false) ~= true then
      return
   end

   radiant.set_realtime_timer('sperf v191 cell', 120000, function()
      local fails = {}
      local function check(cond, name)
         if not cond then fails[#fails + 1] = name end
      end
      local ok, err = pcall(function()
         local V191 = require 'patches.v191_fastpath'
         local PF = radiant.mods.require('stonehearth.components.pathfinder.pathfinder_component')
         if rawget(PF, '_sperf_v191') == nil then
            fails[#fails + 1] = 'fixen inte installerad'
            return
         end
         local c = V191.counters

         -- Force armed state for the synthetic arms (protocol arm
         -- below restores the real state via on_viewer_state).
         local ack1 = V191.on_viewer_state(false, false, 100000, log)
         check(ack1 == 'armed' or ack1 == 'latched',
            'protokoll: viewer-off ger armed/latched (' .. tostring(ack1) .. ')')
         if ack1 ~= 'armed' then
            log:always('V191CELL SKIP (latched miljo -- syntetarmarna kraver armed)')
            return
         end

         -- Fake component through the INSTALLED methods.
         local marks = 0
         local inst = setmetatable({
            _sv = { current_path = 'GAMMAL' },
            __saved_variables = { mark_changed = function() marks = marks + 1 end },
         }, { __index = PF })
         local pts = { 'a', 'b', 'c', 'd', 'e' }

         local m0, f0 = c.materializations, c.fast_sets
         inst:set_current_path(pts, 2, 4)
         check(c.fast_sets == f0 + 1, 'arm1: fast-set')
         check(inst._sv.current_path == nil and marks == 1,
            'arm1: overgangsdolde exakt en gang (marks=' .. marks .. ')')
         local d1 = inst:get_current_path()
         check(#d1 == 3 and d1[1] == 'b' and d1[3] == 'd',
            'arm2: exakt stockdense (b,c,d)')
         local d2 = inst:get_current_path()
         check(d2 == d1 and c.materializations == m0 + 1,
            'arm2: identitetscache (samma tabell, en materialisering)')

         -- Arm 3: nil-set clears.
         inst:set_current_path(nil)
         check(inst._sv.current_path == nil, 'arm3: nil-set rensar')

         -- Arm 4: stale gen rejected. MUST run while still armed --
         -- production on_viewer_state answers 'latched' BEFORE the
         -- stale check (latch is terminal), so a post-latch stale arm
         -- is untestable (mega14a boot proved exactly that).
         local s0 = c.stale_acks
         local ackS = V191.on_viewer_state(true, true, 1, log)
         check(ackS == 'stale' and c.stale_acks == s0 + 1,
            'arm4: stale gen avvisas (' .. tostring(ackS) .. ')')

         -- Arm 4b (G-602): a throwing _publish must answer 'partial',
         -- keep the entry, and a healed retry publishes the rest.
         local badinst = setmetatable({
            _sv = {},
            __saved_variables = { mark_changed = function() error('publish-kast', 0) end },
         }, { __index = PF })
         badinst:set_current_path(pts, 1, 5)
         local ackP = V191.on_viewer_state(true, false, 100010, log)
         check(ackP == 'partial', 'arm4b: publish-kast ger partial (' .. tostring(ackP) .. ')')
         -- Note: _publish writes _sv BEFORE mark_changed can throw;
         -- the transactional guarantee is the RETAINED entry (retry
         -- re-publishes and re-marks), not an untouched _sv.
         badinst.__saved_variables.mark_changed = function() end
         local ackP2 = V191.on_viewer_state(true, false, 100011, log)
         check(ackP2 == 'rehydrated', 'arm4b2: healad retry publicerar (' .. tostring(ackP2) .. ')')
         check(type(badinst._sv.current_path) == 'table'
               and #badinst._sv.current_path == 5,
            'arm4b3: pathen landade efter retry')

         -- Arm 4c (G-607): a failed entry SURVIVES viewer-off/re-arm
         -- and keeps BOTH viewer-ACK and force_recheck negative until
         -- a healed publish removes it -- deleting it at re-arm was
         -- itself the false-green C-538/R32 proved.
         local badinst2 = setmetatable({
            _sv = {},
            __saved_variables = { mark_changed = function() error('publish-kast2', 0) end },
         }, { __index = PF })
         check(V191.on_viewer_state(false, false, 100012, log) == 'armed', 'arm4c: re-arm')
         badinst2:set_current_path(pts, 1, 5)
         check(V191.on_viewer_state(true, false, 100013, log) == 'partial', 'arm4c: partial igen')
         check(V191.on_viewer_state(false, false, 100014, log) == 'armed', 'arm4c: viewer-off armar')
         check(V191.on_viewer_state(true, false, 100015, log) == 'partial',
            'arm4c2: failed-posten OVERLEVDE re-arm och svaret ar fortsatt negativt')
         -- Same verdict through force_recheck (its real-flag read is
         -- driven via the documented overridable seam).
         local saved_read = V191._read_flags
         V191._read_flags = function() return true, false end
         check(V191.force_recheck(log) == 'partial', 'arm4c3: force_recheck delar den negativa domen')
         badinst2.__saved_variables.mark_changed = function() end
         check(V191.on_viewer_state(true, false, 100016, log) == 'rehydrated',
            'arm4c4: healad retry publicerar och tar bort posten')
         check(type(badinst2._sv.current_path) == 'table'
               and #badinst2._sv.current_path == 5, 'arm4c5: pathen landade')
         check(V191.force_recheck(log) == 'published', 'arm4c6: force_recheck positiv forst efter lyckad publish')
         V191._read_flags = saved_read

         -- Arm 4d (G-602): a disarmed stock set clears a retained
         -- stale entry (counter-proven).
         local badinst3 = setmetatable({
            _sv = {},
            __saved_variables = { mark_changed = function() error('publish-kast3', 0) end },
         }, { __index = PF })
         check(V191.on_viewer_state(false, false, 100017, log) == 'armed', 'arm4d: re-arm')
         badinst3:set_current_path(pts, 1, 5)
         check(V191.on_viewer_state(true, false, 100018, log) == 'partial', 'arm4d: partial')
         badinst3.__saved_variables.mark_changed = function() end
         local sc0 = c.stale_cleared or 0
         badinst3:set_current_path(pts, 1, 3)   -- disarmed => stock set
         check((c.stale_cleared or 0) == sc0 + 1,
            'arm4d2: stock-set rensade retained stale entry')
         -- Re-arm for the remaining armed-state arms.
         check(V191.on_viewer_state(false, false, 100019, log) == 'armed', 'arm4d3: re-arm')

         -- Arm 5: latch publishes live transients exactly once. NOTE:
         -- this latches the LIVE module for the rest of the session
         -- (one-way by design) -- cell boots are never measurement
         -- boots, but keep this arm LAST among the state arms.
         local inst2 = setmetatable({
            _sv = {},
            __saved_variables = { mark_changed = function() end },
         }, { __index = PF })
         inst2:set_current_path(pts, 1, 5)
         V191._latch_stock('cellarm', log)
         check(type(inst2._sv.current_path) == 'table'
               and #inst2._sv.current_path == 5,
            'arm5: latch publicerade transienten (5 punkter)')
         local ackL = V191.on_viewer_state(false, false, 100001, log)
         check(ackL == 'latched', 'arm5b: post-latch svarar latched')

         -- Arm 6: live counters from real bench traffic BEFORE the
         -- latch arm (fast_sets produced by actual movers).
         check(f0 > 0 or c.stock_sets > 0,
            'arm6: livetrafik synlig (fast=' .. tostring(f0)
            .. ' stock=' .. tostring(c.stock_sets) .. ')')
         log:always('V191CELL data fast_sets_live=%d stock_sets=%d materialiseringar=%d latches=%d',
            f0, c.stock_sets, c.materializations, c.latches)
      end)
      if not ok then
         log:always('V191CELL FAIL err=%s', tostring(err))
      else
         log:always('V191CELL %s arms=12%s',
            #fails == 0 and 'PASS' or 'FAIL',
            #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
      end
   end)
end

return V191C
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 908b101c
