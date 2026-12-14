--[[
   V-191 client hook (G-385 closure): the settings flow reaches the
   renderer through exactly one consumer -- the settings call handler
   (settings_call_handler.lua:4-7) invokes
   PathfinderRenderer.on_config_changed (pathfinder_renderer.lua:14-16),
   which re-reads the show-paths flag. The renderer draws ONLY published
   datastore data (pathfinder_renderer.lua:37-41,100), so a stale or
   early draw is structurally impossible; the only variable is how long
   the server takes to republish after the flag flips. This hook removes
   that delay: the wrapped consumer asks the server to re-certify
   IMMEDIATELY, so republishing completes within one RPC round-trip
   instead of waiting for the server's own poll tick.
]]

local V191C = {}

local _installed = false

--[[
   Ack-gated ON-flip (gate v191_ack_flip, default ON per the C-545
   release decision paired with v191_fix, G-622-approved; explicit
   false is the kill switch. G-574's
   one-shot repair contract, points 3-7). ON NEVER reaches the
   original renderer consumer on reject, throw, malformed response,
   wrong generation, negative server state or silence -- those retry
   the authoritative recheck while the renderer stays hidden (the
   old backstop that drew on failure was the measured empty-frame
   regression, not a conservative fallback). Only the narrow
   generation-echoed 'published' terminal state draws. OFF
   invalidates every pending ON generation, destroys the pending
   timer exact-once and hides immediately. The timer handle is
   cleared before any callback runs so a reentrant transition can
   never destroy or reuse the wrong generation; late answers from
   older generations are silent. Built as a pure factory so the cell
   drives the SHIPPED semantics with a synthetic transport.
]]
local _ack_c = { off_direct = 0, acked = 0, negative = 0, failed = 0,
                 threw = 0, timeout = 0, superseded = 0, retries = 0 }
V191C.ack_counters = _ack_c

local ACK_RETRY_MS = 2000
-- R25b storm lesson: 38k retries in one window when the deferred
-- channel ate every response. A hard attempt cap makes that class
-- structurally impossible; at the cap the flip stays hidden and logs
-- loudly (the renderer is data-gated either way, and the next real
-- flip starts a fresh generation).
local ACK_MAX_ATTEMPTS = 10

function V191C._mk_ack_flip(deps)
   local gen = 0           -- flip generation (every ON/OFF transition)
   local rpc_gen = 0       -- monotonic generation carried by each RPC
   local pending_timer = nil

   -- Exact-once destruction with the reference cleared FIRST.
   local function destroy_timer()
      local t = pending_timer
      pending_timer = nil
      if t ~= nil then
         pcall(function() t:destroy() end)
      end
   end

   -- Optional observation hook for the live install's log rows; the
   -- factory itself stays pure and the cell runs without it.
   local note = deps.note or function() end

   return function(...)
      local nargs = select('#', ...)
      local args = { ... }
      local function run_old()
         return deps.old(unpack(args, 1, nargs))
      end

      if deps.read_flag() ~= true then
         -- OFF: invalidate every pending ON generation, tear the
         -- pending timer exact-once, hide immediately.
         gen = gen + 1
         destroy_timer()
         _ack_c.off_direct = _ack_c.off_direct + 1
         note('off_direct', gen)
         return run_old()
      end

      -- ON: a new flip generation supersedes any pending flip.
      gen = gen + 1
      destroy_timer()
      local myflip = gen
      local attempts = 0

      local attempt
      attempt = function()
         if myflip ~= gen then
            _ack_c.superseded = _ack_c.superseded + 1
            return
         end
         attempts = attempts + 1
         if attempts > ACK_MAX_ATTEMPTS then
            _ack_c.capped = (_ack_c.capped or 0) + 1
            note('retry_cap', attempts - 1)
            return
         end
         rpc_gen = rpc_gen + 1
         local myrpc = rpc_gen
         local settled = false

         local function arm_retry(why)
            if settled or myflip ~= gen then return end
            settled = true
            _ack_c[why] = _ack_c[why] + 1
            _ack_c.retries = _ack_c.retries + 1
            note(why .. '_retry', myrpc)
            destroy_timer()
            -- Renderer stays hidden; retry the authoritative recheck.
            pending_timer = deps.timer(ACK_RETRY_MS, function()
               pending_timer = nil
               attempt()
            end)
         end

         local ok = pcall(function()
            local p = deps.call('aoc:v191_viewer_state', myrpc)
            assert(p ~= nil and p.done ~= nil and p.fail ~= nil, 'ingen transport')
            p:done(function(resp)
               if settled or myflip ~= gen then
                  if myflip ~= gen then
                     _ack_c.superseded = _ack_c.superseded + 1
                  end
                  return
               end
               -- G-574 point 4: shape, generation and terminal state
               -- must all validate before the renderer consumer runs.
               if type(resp) == 'table' and resp.gen == myrpc
                     and resp.result == 'published' then
                  settled = true
                  destroy_timer()
                  _ack_c.acked = _ack_c.acked + 1
                  note('acked', myrpc)
                  run_old()
               else
                  arm_retry('negative')
               end
            end)
            p:fail(function()
               arm_retry('failed')
            end)
         end)
         if not ok then
            arm_retry('threw')
            return
         end
         if not settled then
            -- Silence backstop: a timeout RETRIES, it never draws.
            destroy_timer()
            pending_timer = deps.timer(ACK_RETRY_MS, function()
               pending_timer = nil
               if settled or myflip ~= gen then return end
               settled = true
               _ack_c.timeout = _ack_c.timeout + 1
               note('timeout_retry', myrpc)
               attempt()
            end)
         end
      end
      attempt()
   end
end

function V191C._run_ack_cell(log)
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   local flag = false
   local calls = {}      -- { p, args }
   local timers = {}     -- { cb = fn, handle = h }
   local olds = 0
   local destroys = 0
   local function fire_timer(i)
      local t = timers[i]
      if t and not t.fired then t.fired = true; t.cb() end
   end
   local f = V191C._mk_ack_flip({
      read_flag = function() return flag end,
      call = function(name, cargs)
         local p = { dones = {}, fails = {} }
         p.done = function(_, cb) table.insert(p.dones, cb); return p end
         p.fail = function(_, cb) table.insert(p.fails, cb); return p end
         calls[#calls + 1] = { p = p, args = cargs }
         return p
      end,
      timer = function(ms, cb)
         local h = { destroyed = 0 }
         h.destroy = function() h.destroyed = h.destroyed + 1; destroys = destroys + 1 end
         timers[#timers + 1] = { cb = cb, handle = h }
         return h
      end,
      old = function() olds = olds + 1 end,
   })
   local function ok_resp(i)
      return { gen = calls[i].args, result = 'published' }
   end

   -- B1: OFF hides immediately, no RPC, no timer.
   flag = false
   f()
   check(olds == 1 and #calls == 0 and #timers == 0,
      'B1: AV -> original direkt, ingen RPC/timer')

   -- B2: ON draws ONLY on the generation-echoed published terminal;
   -- the ack destroys the backstop and a late backstop is silent.
   flag = true
   f()
   check(olds == 1 and #calls == 1 and type(calls[1].args) == 'number',
      'B2a: PA vantar pa ack; RPC bar skalar ack_gen')
   calls[1].p.dones[1](ok_resp(1))
   check(olds == 2, 'B2b: published -> exakt en ritning')
   check(timers[1].handle.destroyed == 1, 'B2c: backstop riven exakt en gang')
   fire_timer(1)
   check(olds == 2 and #calls == 1, 'B2d: sen backstop ar tyst')

   -- B3: negative server state never draws; the retry timer re-sends
   -- and only the eventual published draws.
   f()
   calls[2].p.dones[1]({ gen = calls[2].args, result = 'armed' })
   check(olds == 2, 'B3a: negativt tillstand ritar ALDRIG')
   fire_timer(#timers)                      -- retry fires
   check(#calls == 3, 'B3b: retry skickar ny RPC')
   check(calls[3].args > calls[2].args, 'B3c: rpc-gen monoton')
   calls[3].p.dones[1](ok_resp(3))
   check(olds == 3, 'B3d: published efter retry ritar en gang')

   -- B4: malformed response -> hidden + retry.
   f()
   calls[4].p.dones[1](nil)
   check(olds == 3, 'B4a: nil-svar ritar inte')
   fire_timer(#timers)
   calls[5].p.dones[1]({ result = 'published' })   -- generation missing
   check(olds == 3, 'B4b: svar utan gen ritar inte')
   fire_timer(#timers)
   calls[6].p.dones[1](ok_resp(6))
   check(olds == 4, 'B4c: korrekt svar ritar')

   -- B5: wrong generation -> hidden + retry.
   f()
   calls[7].p.dones[1]({ gen = -1, result = 'published' })
   check(olds == 4, 'B5a: fel gen ritar inte')
   fire_timer(#timers)
   calls[8].p.dones[1](ok_resp(8))
   check(olds == 5, 'B5b: ratt gen ritar')

   -- B6: transport fail -> hidden + retry (never stock-draw).
   f()
   calls[9].p.fails[1]()
   check(olds == 5, 'B6a: fail ritar inte')
   fire_timer(#timers)
   calls[10].p.dones[1](ok_resp(10))
   check(olds == 6, 'B6b: published efter fail-retry ritar')

   -- B7: throwing transport -> hidden + retry.
   local olds2 = 0
   local threw_once = false
   local t2 = {}
   local boom = V191C._mk_ack_flip({
      read_flag = function() return true end,
      call = function(name, cargs)
         if not threw_once then threw_once = true; error('transport-kast', 0) end
         local p = { dones = {}, fails = {} }
         p.done = function(_, cb) table.insert(p.dones, cb); return p end
         p.fail = function(_, cb) return p end
         t2.p = p; t2.args = cargs
         return p
      end,
      timer = function(ms, cb)
         local h = { destroyed = 0, destroy = function() end }
         t2.cb = cb
         return h
      end,
      old = function() olds2 = olds2 + 1 end,
   })
   boom()
   check(olds2 == 0, 'B7a: transport-kast ritar inte')
   t2.cb()
   t2.p.dones[1]({ gen = t2.args, result = 'published' })
   check(olds2 == 1, 'B7b: published efter kast-retry ritar')

   -- B8: silence -> timeout re-sends, still hidden.
   f()
   fire_timer(#timers)                      -- silence backstop
   check(olds == 6 and #calls == 12, 'B8a: timeout ritar inte, ny RPC')
   calls[12].p.dones[1](ok_resp(12))
   check(olds == 7, 'B8b: published efter timeout ritar')

   -- B9: OFF supersede -- pending timer torn exact-once, immediate
   -- hide, late published for the old flip is silent.
   f()                                      -- ON pending (call 13)
   local pend = timers[#timers]
   flag = false
   f()                                      -- OFF
   check(olds == 8, 'B9a: AV doljer direkt')
   check(pend.handle.destroyed == 1, 'B9b: pending timer riven exakt en gang')
   calls[13].p.dones[1](ok_resp(13))
   check(olds == 8, 'B9c: sen published for gammal flip ar tyst')

   -- B10: ON->ON supersede -- only the newest flip draws.
   flag = true
   f()                                      -- call 14
   f()                                      -- call 15 supersedes
   calls[14].p.dones[1](ok_resp(14))
   check(olds == 8, 'B10a: foraldrad flips published ar tyst')
   calls[15].p.dones[1](ok_resp(15))
   check(olds == 9, 'B10b: nyaste flippens published ritar')

   -- B11: no timer handle is ever double-destroyed.
   local dbl = false
   for _, t in ipairs(timers) do
      if t.handle.destroyed > 1 then dbl = true end
   end
   check(not dbl, 'B11: ingen dubbelriven timer')

   -- B12: OFF with nothing pending touches no timer.
   local d0 = destroys
   flag = false
   f()
   check(destroys == d0, 'B12: AV utan pending ror ingen timer')

   log:always('V191ACKCELL %s schema=2 arms=12 off=%d acked=%d negative=%d failed=%d threw=%d timeout=%d superseded=%d retries=%d%s',
      #fails == 0 and 'PASS' or 'FAIL',
      _ack_c.off_direct, _ack_c.acked, _ack_c.negative, _ack_c.failed,
      _ack_c.threw, _ack_c.timeout, _ack_c.superseded, _ack_c.retries,
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V191C.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v191c'))
   -- Default-drift normalization (shortlist P2, 2026-08-25): this hook
   -- used to read the SAME key as the server fastpath but with the
   -- opposite default (server true by design, hook false per
   -- G-385/G-390), so one key carried two meanings -- setting
   -- v191_fix=true to be explicit silently armed this unmatrixed hook.
   -- The hook now owns its own key; the fastpath key never touches it.
   if radiant.util.get_config('v191_ack_cell', false) == true then
      local okc, errc = pcall(V191C._run_ack_cell, log)
      if not okc then
         log:always('V191ACKCELL FAIL korfel=%s', tostring(errc))
      end
   end
   if radiant.util.get_config('v191_ack_flip', true) == true then
      if radiant.util.get_config('v191_client_hook', false) == true then
         log:always('PATCH v191_ack_flip SKIPPED (v191_client_hook shares the consumer seam -- one form at a time)')
      else
         local oka, erra = pcall(function()
            local PR = radiant.mods.require('stonehearth.renderers.pathfinder.pathfinder_renderer')
            assert(type(PR) == 'table', 'PathfinderRenderer missing')
            assert(rawget(PR, '_sperf_v191c') == nil, 'already installed')
            local d = debug.getinfo(PR.on_config_changed, 'S')
            -- G-607: full normalized d.source for both accepted
            -- owners (stock renderer body or AOC's own v062_fix
            -- wrap) -- short_src truncation can never misclassify.
            local src = tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower()
            local STOCK_SUFFIX = 'renderers/pathfinder/pathfinder_renderer.lua'
            local V062_SUFFIX = 'aoc/patches/v062_fix.lua'
            assert((src:sub(-#STOCK_SUFFIX) == STOCK_SUFFIX
                  and d.linedefined == 14 and d.lastlinedefined == 16)
               or src:sub(-#V062_SUFFIX) == V062_SUFFIX,
               'on_config_changed foreign: ' .. src .. ':' .. tostring(d.linedefined))
            PR._sperf_v191c = true
            local old = PR.on_config_changed
            PR.on_config_changed = V191C._mk_ack_flip({
               read_flag = function()
                  -- G-574: util.get_config prefixes the CALLER module
                  -- (mods.aoc...), but the UI writes
                  -- mods.stonehearth.show_hearthling_paths
                  -- (settings.js:555) -- read the global key the
                  -- renderer's own flag actually lives under.
                  return radiant.util.get_global_config(
                     'mods.stonehearth.show_hearthling_paths', false) == true
               end,
               -- Scalar args: R25b proved the table-arg deferred
               -- response is eaten from client Lua.
               call = function(name, g) return _radiant.call(name, true, g) end,
               timer = function(ms, cb)
                  return radiant.set_realtime_timer('v191 ack backstop', ms, cb)
               end,
               old = old,
               -- Live observation rows for the host matrix: the draw
               -- ordering proof reads acked-after-published from the
               -- log. Rows appear only on viewer path-flag flips, so
               -- normal release sessions stay telemetry-quiet.
               note = function(event, g)
                  log:always('V191ACKFLIP %s gen=%s', tostring(event), tostring(g))
               end,
            })
         end)
         log:always('PATCH v191_ack_flip %s%s',
            oka and 'INSTALLED (ack-gatad PA-flipp; AV omedelbar; allt annat stock)' or 'SKIPPED',
            oka and '' or (' err=' .. tostring(erra)))
         if oka then return end
      end
   end
   if radiant.util.get_config('v191_client_hook', false) ~= true then
      log:always('PATCH v191_client SKIPPED (default off per G-385; owns key v191_client_hook)')
      return
   end
   local ok, err = pcall(function()
      local PR = radiant.mods.require('stonehearth.renderers.pathfinder.pathfinder_renderer')
      assert(type(PR) == 'table', 'PathfinderRenderer missing')
      assert(rawget(PR, '_sperf_v191c') == nil, 'already installed')
      assert(type(PR.on_config_changed) == 'function', 'on_config_changed missing')
      local d = debug.getinfo(PR.on_config_changed, 'S')
      assert(d.short_src:find('pathfinder_renderer', 1, true),
         'on_config_changed unknown owner: ' .. tostring(d.short_src))
      PR._sperf_v191c = true

      local old = PR.on_config_changed
      PR.on_config_changed = function(...)
         -- Fire-and-forget: any transport failure leaves the server's
         -- own poll as the backstop; the renderer stays data-gated
         -- either way.
         pcall(function()
            _radiant.call('aoc:v191_viewer_state', { force = true })
         end)
         return old(...)
      end
   end)
   log:always('PATCH v191_client %s%s',
      ok and 'INSTALLED (flag-change consumer forces immediate server republish)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
end

return V191C
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3db52a2f
