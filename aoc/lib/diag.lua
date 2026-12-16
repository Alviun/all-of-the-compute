--[[
   AOC voluntary diagnostics, client half (the UI half is ui/diag/aoc_diag.js; the receiver is
   server/aoc-diag-cloudflare). Nothing here sends anything: it keeps the player's answer, the random installation id
   that answer created, a small queue of reports the UI could not deliver, and tells the UI whether this is a harness
   session (cells_boot's mods.aoc.drive_rpc / telemetry_enabled), where nothing is ever asked or sent unless
   mods.aoc.diag_test=true.

   Records (saved_objects/aoc/diag/): state.json { v, choice = ''|'yes'|'no'|'closed', install, at } and queue.json
   { v, items = { report text, ... } } (at most QUEUE_MAX items of at most ITEM_MAX bytes). developer.json
   { developer = 1 } is never written here: it is placed by hand on the developer's machine, which then never sends. The install id is made by
   the UI (crypto.getRandomValues) only when the player says Yes and is dropped when the answer becomes No. The session
   id lives as long as this client Lua VM. The previous run's abnormal end comes from crash guard (lib/crashguard.lua).
   Replies carry numbers and strings only (no Lua booleans, V-446).
]]

local Diag = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('diag'))
local CG = require('lib.crashguard')
local DIR = 'diag/'
local QUEUE_MAX = 8
local ITEM_MAX = 48 * 1024
local ID_PATTERN = '^[%w_%-]+$'
local _session = nil
Diag.counters = { read_err = 0, write_err = 0, queued = 0, dropped = 0 }

-- radiant.mods.read/write_object resolve the calling mod from a fixed stack level: plain calls from this file, never
-- a tail call and never pcall(radiant.mods.*, ...) directly (as lib/crashguard.lua).
local function _read_raw(name)
   local v = radiant.mods.read_object(DIR .. name)
   return v
end

local function _write_raw(name, obj)
   local r = radiant.mods.write_object(DIR .. name, obj)
   return r
end

local function _read(name)
   local ok, v = pcall(_read_raw, name)
   if not ok then
      Diag.counters.read_err = Diag.counters.read_err + 1
      return nil
   end
   return type(v) == 'table' and v or nil
end

local function _write(name, obj)
   local ok = pcall(_write_raw, name, obj)
   if not ok then Diag.counters.write_err = Diag.counters.write_err + 1 end
   return ok
end

local function _valid_id(s)
   return type(s) == 'string' and #s >= 16 and #s <= 40 and s:match(ID_PATTERN) ~= nil
end

-- a plain call: get_config, like read/write_object, finds the calling mod from the stack (pcall would hide it)
local function _cfg(key)
   local v = radiant.util.get_config(key, nil)
   return v
end

function Diag.state(session_hint)
   local st = _read('state') or {}
   if not _session and _valid_id(session_hint) then _session = session_hint end
   local q = _read('queue')
   local items = (q and type(q.items) == 'table') and q.items or {}
   local harness = (_cfg('drive_rpc') == true or _cfg('telemetry_enabled') == true) and 1 or 0
   local test = (_cfg('diag_test') == true) and 1 or 0
   local endpoint = _cfg('diag_endpoint')
   local dev = _read('developer')
   local out = { ok_n = 1, choice = tostring(st.choice or ''), install = _valid_id(st.install) and st.install or '',
                 session = _session or '', harness_n = harness, test_n = test, queue_n = #items,
                 -- on by default (Alviun 2026-11-12); kill switch mods.aoc.diag=false
                 enabled_n = (_cfg('diag') ~= false) and 1 or 0,
                 -- the developer's own machine (saved_objects/aoc/diag/developer.json { developer = 1 }): the UI never
                 -- asks and never sends from it, except a test session against a local receiver
                 dev_n = (type(dev) == 'table' and tonumber(dev.developer) == 1) and 1 or 0,
                 -- the on/off row in AOC's settings (mods.aoc.diag_share, data/modded_settings): 1 on, 0 off, -1 never set
                 share_n = (_cfg('diag_share') == true) and 1 or ((_cfg('diag_share') == false) and 0 or -1),
                 endpoint = type(endpoint) == 'string' and endpoint or '',
                 prev_abnormal_n = 0, prev_phase = '', prev_minutes = 0, prev_arch = '',
                 -- how that run ended ('window': its page was taken down in order; 'unknown': crash, kill or power),
                 -- the page's last note of what the game was doing, the note's age at the last heartbeat in seconds
                 -- and the client VM's Lua memory at that heartbeat in KB (-1 = none)
                 prev_how = '', prev_ctx = '', prev_ctx_age = -1, prev_lua_c_kb = -1,
                 -- V-1179 crash question: 1 when a run is owed its question, with that run's id, minutes and phase
                 -- and the diagnostics session that reported it
                 ask_n = 0, ask_id = '', ask_minutes = 0, ask_phase = '', ask_sid = '',
                 -- G-1495: the run before's own diagnostics session (abnormal end and the question about it) and what
                 -- the game was doing; end_n 1 when it ended in order instead ('exit' or a client VM's 'shutdown')
                 prev_sid = '', prev_activity = '', ask_prev_sid = '', end_n = 0, end_sid = '', end_how = '', end_minutes = 0 }
   local sharing = st.choice == 'yes' and _valid_id(st.install)
   -- the session this client VM reports under, kept with the installation only while the player shares; no history
   -- across a change of answer or a new installation (the installation id is new then)
   if type(CG) == 'table' and type(CG.set_sid) == 'function' then
      if sharing and _session then pcall(CG.set_sid, _session, st.install) elseif not sharing then pcall(CG.set_sid, '') end
   end
   local function ours(sid, install) return sharing and _valid_id(sid) and install == st.install and sid ~= _session end
   local c = type(CG) == 'table' and CG._carried or nil
   if type(c) == 'table' then
      out.prev_abnormal_n = 1
      out.prev_phase = tostring(c.phase or '')
      out.prev_minutes = math.floor((tonumber(c.ran_s) or 0) / 60)
      out.prev_arch = tostring(c.arch or '')
      out.prev_how = tostring(c.how or '')
      out.prev_ctx = type(c.ctx) == 'string' and c.ctx or ''
      out.prev_ctx_age = tonumber(c.ctx_age_s) or -1
      out.prev_lua_c_kb = tonumber(c.lua_c_kb) or -1
      if ours(c.sid, c.sid_install) then out.prev_sid = c.sid end
      out.prev_activity = type(c.activity) == 'string' and c.activity or ''
   end
   local e = type(CG) == 'table' and CG._ended or nil
   if type(e) == 'table' and ours(e.sid, e.sid_install) then
      out.end_n = 1
      out.end_sid = e.sid
      out.end_how = (e.how == 'exit') and 'exit' or 'shutdown'
      out.end_minutes = math.floor((tonumber(e.ran_s) or 0) / 60)
   end
   if type(CG) == 'table' and type(CG.question) == 'function' then
      -- the first session a page names in this process is the one whose start report carries the pending run
      if _session then pcall(CG.set_pending_sid, _session) end
      local okQ, q = pcall(CG.question)
      if okQ and type(q) == 'table' and q.ask_n == 1 then
         out.ask_n = 1
         out.ask_id = tostring(q.id or '')
         out.ask_minutes = tonumber(q.minutes) or 0
         out.ask_phase = tostring(q.phase or '')
         out.ask_sid = tostring(q.sid or '')
         if ours(q.prev_sid, q.prev_install) then out.ask_prev_sid = q.prev_sid end
      end
   end
   return out
end

-- choice: 'yes' (with the UI's new install id), 'no' or 'closed'; No and closed drop the id and the queue
function Diag.set_choice(choice, install)
   if choice ~= 'yes' and choice ~= 'no' and choice ~= 'closed' then return false end
   local st = { v = 1, choice = choice, install = '', at = 0 }
   pcall(function() st.at = _host:get_realtime() end)
   if choice == 'yes' then
      local prev = _read('state') or {}
      st.install = _valid_id(prev.install) and prev.install or (_valid_id(install) and install or '')
      if st.install == '' then return false end
   else
      _write('queue', { v = 1, items = {} })
   end
   local ok = _write('state', st)
   -- G-1495: the record keeps this VM's session from the moment the player shares, and drops it with any other answer
   if type(CG) == 'table' and type(CG.set_sid) == 'function' then
      if ok and choice == 'yes' and _session then pcall(CG.set_sid, _session, st.install) elseif choice ~= 'yes' then pcall(CG.set_sid, '') end
   end
   log:always('DIAG choice=%s', choice)
   return ok
end

function Diag.queue_put(text)
   if type(text) ~= 'string' or #text == 0 or #text > ITEM_MAX then return false end
   local st = _read('state') or {}
   if st.choice ~= 'yes' then return false end
   local q = _read('queue') or { v = 1, items = {} }
   if type(q.items) ~= 'table' then q.items = {} end
   table.insert(q.items, text)
   while #q.items > QUEUE_MAX do
      table.remove(q.items, 1)
      Diag.counters.dropped = Diag.counters.dropped + 1
   end
   Diag.counters.queued = Diag.counters.queued + 1
   return _write('queue', q)
end

-- Frame times over one window (the UI asks for it a few times per session after Yes): the wall time between rendered
-- frames (_radiant.client.trace_render_frame, as monitor/frame_meter.lua), summarised as mean, 95th percentile and
-- longest in ms. The trace exists only for the window and is destroyed when it ends, by time or by FRAME_CAP frames;
-- a realtime timer ends it as well if frames stop (minimised window). done(out) gets numbers only.
local FRAME_CAP = 20000
function Diag.frames(seconds, done)
   seconds = math.max(5, math.min(tonumber(seconds) or 30, 120))
   local dts, last, trace, timer, finished = {}, nil, nil, nil, false
   local t0 = require('lib.clock_us').now_us()
   local function finish()
      if finished then return end
      finished = true
      if trace then pcall(function() trace:destroy() end) end
      if timer then pcall(function() timer:destroy() end) end
      trace, timer = nil, nil
      table.sort(dts)
      local n, sum = #dts, 0
      for i = 1, n do sum = sum + dts[i] end
      done({ ok_n = 1, frames = n, seconds = (require('lib.clock_us').now_us() - t0) / 1000000,
             mean_ms = n > 0 and sum / n or 0, p95_ms = n > 0 and dts[math.max(1, math.floor(n * 0.95))] or 0,
             max_ms = n > 0 and dts[n] or 0 })
   end
   local ok, err = pcall(function()
      trace = _radiant.client.trace_render_frame():on_frame_start('aoc diag frames', function()
         if finished then return end
         local t = require('lib.clock_us').now_us()
         if last then dts[#dts + 1] = (t - last) / 1000 end
         last = t
         if t - t0 >= seconds * 1000000 or #dts >= FRAME_CAP then finish() end
      end)
      timer = radiant.set_realtime_timer('aoc diag frames', (seconds + 5) * 1000, finish)
   end)
   if not ok then
      finished = true
      if trace then pcall(function() trace:destroy() end) end
      done({ ok_n = 0, err = tostring(err) })
   end
end

-- The processor (the start report's sys part, asked once per client VM after Yes): how fast it runs the game's
-- script code. A fixed piece of Lua work (tables, arithmetic, strings, the same in every version that reports
-- bench = CPU_BENCH) is timed BENCH_RUNS times on this thread; the answer is the fastest run in microseconds.
-- Stonehearth's speed is bound by one thread running Lua, which a thread count does not tell. The processor's name
-- is not part of it: the game's Lua has no os.getenv (cell diagcpu, cells_fix_20261122_143437: empty), and nothing
-- else in the game names the processor. The answer is kept for the VM: the work runs once (about 2 ms per run on a
-- fast processor).
local CPU_BENCH = 1
local BENCH_RUNS = 3
local _cpu = nil
function Diag._bench_work()
   local t, s, acc = {}, 0, 0
   for i = 1, 20000 do t[i] = i * 1.5 end
   for i = 1, 20000 do
      local v = t[i]
      s = s + v % 7
      if v > 100 then acc = acc + math.floor(v / 3) end
   end
   local parts = {}
   for i = 1, 2000 do parts[#parts + 1] = tostring(i) end
   local n = 0
   for _ in table.concat(parts, ','):gmatch('%d+') do n = n + 1 end
   local o = {}
   for i = 1, 4000 do
      local k = 'k' .. (i % 97)
      o[k] = (o[k] or 0) + i
   end
   return s + acc + n + o.k1
end

function Diag.cpu()
   if _cpu then return _cpu end
   local out = { ok_n = 1, us = 0, bench = CPU_BENCH }
   local ok = pcall(function()
      local clock = require('lib.clock_us')
      local best = nil
      for _ = 1, BENCH_RUNS do
         local t0 = clock.now_us()
         Diag._bench_work()
         local dt = clock.now_us() - t0
         if dt > 0 and (best == nil or dt < best) then best = dt end
      end
      out.us = best and math.floor(best) or 0
   end)
   if not ok then out.us = 0 end
   _cpu = out
   return out
end
-- tests only
function Diag._reset_cpu() _cpu = nil end

-- hands every stored report to the UI and empties the queue (the UI puts back what it still cannot deliver)
function Diag.queue_take()
   local q = _read('queue')
   local items = (q and type(q.items) == 'table') and q.items or {}
   if #items > 0 then _write('queue', { v = 1, items = {} }) end
   local out = { ok_n = 1, count = #items }
   for i, text in ipairs(items) do out['i' .. i] = tostring(text) end
   return out
end

return Diag
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7d6367ba
