--[[
   V-763 (Stabilitet #2): run the 64-bit game whenever the machine can, with as few player steps as possible (client;
   kill switch mods.aoc.crash_guard=false). Nothing here changes a setting by itself.

   The trap. The game's own setting 'Force 32-bit' (Settings > System, config key force_32_bit, read by the launcher at
   start) runs the 32-bit build, which can use at most 4 GB of address space; big towns and mod lists then crash after
   a while. Players turn it on after an earlier crash and keep it.

   Title screen (ui/crashguard/crashguard.js) asks for the status with the engine's own build architecture
   (radiant:client_about_info), the force_32_bit value and whether Windows itself is 64-bit (1/0/-1 unknown, from the
   browser's user agent), and shows at most one notice:
     switch   32-bit build with force_32_bit on, Windows not known to be 32-bit, and an AMD CPU (the shipped x64
              OpenSSL 1.0.2h never takes its crashing SHA path on AuthenticAMD): one click switches the setting off
              (the game's own radiant:set_config, the same write the Settings page makes); it applies at the next
              start. The UI records the switch only after reading force_32_bit back as off.
     intel    the same with any other or unknown CPU: on many newer Intel CPUs that OpenSSL crashes the 64-bit build
              at startup, before any mod loads, and nothing tells which CPUs safely; so no switch is offered and the
              notice only explains it and the manual way. It also offers the tested Steam launch option for an empty
              Launch Options field (G-1168/G-1169; kill switch crash_guard_steam_hint=false), which masks OpenSSL's
              SHA capability bit for the process Steam starts, with how to keep and restore earlier options. The UI
              only shows the line; it never writes Steam, the environment or any file.
     undo     the run that verified this switch attempt (its first x64 run to reach the title screen) ended without
              a requested exit: says how to go back to 32-bit. Older history never counts for a newer attempt.
   That verifying run books one bounded `V763 DELIVERED #1`. Steam has a single Windows launch entry (the root
   Stonehearth.exe, which reads force_32_bit); OpenSSL reads its capability mask once in its DllMain, before any game
   Lua runs, so the mask can only come from the process environment at start: the player's own Launch Options field,
   or a separate process-local launcher (also approved, G-1167).

   Session record (saved_objects/aoc/crashguard/session.json): state running|page_closed|exit_requested|closed (page_closed:
   a page marked its own unload; no page does today, see CG.carry_previous), phase menu|world,
   the switch attempt it verified (if any), the client's realtime clock at start and at each 30 s heartbeat. The UI's
   exit path marks 'exit_requested' just before radiant:exit (a request, not proof the process ended cleanly) and
   reopens the record if that exit call is rejected; 'radiant:shut_down' closes it when it gets to run. A record still
   'running' at the next start becomes last_abnormal.json (crash, kill or power loss alike). seen.json keeps the
   player's answers. Replies carry numbers and strings only (no Lua booleans, V-446).

   V-1289 close hint (kill switch mods.aoc.close_hint=false; page half ui/crashguard/aoc_close_hint.js). The engine
   ends the process the moment its window closes (stonehearthd FUN_180885f00: "window closed.  exiting process",
   then TerminateProcess), so nothing can be written at the close itself, and a window closed with Alt+F4 or its
   close button left the same record as a crash. The page therefore tells the record what it sees just before:
   'alt' while the Alt key is held, 'x' when the pointer left the game's picture through the top edge by the
   window's close button, 'top' when it left through the top edge elsewhere, '' otherwise. A record that still
   says 'alt' or 'x' at the next start, written no longer before its last heartbeat than ALT_GRACE_S / X_GRACE_S,
   ended with its window closed by the player: how = 'window' (the value the diagnostics already carry).
   Measured 2026-11-23 (cells_fix_20261123_111912): the client VM's pointer position stays at the last place
   inside the picture when the pointer leaves, and the page gets no leave event, so the path towards the edge is
   all there is; the page does get the Alt key.

   V-1179 crash question (Alviun 2026-11-23: "da bygger vi rutan om fragan om spelaren crasha"; kill switch
   mods.aoc.crash_question=false; the dialog is the diagnostics page's, ui/diag/aoc_diag.js, and only players who
   share diagnostics see it). A run that ended without Exit and was not recognised as a closed window is asked
   about once, on the first title screen the NEXT process shows: did it crash, or did you close it? The run in
   question rides in the session record as pending_ask (its id, minutes, phase, and the diagnostics session that
   reported it). A record left 'closed' was shut down in order inside a running process (a return to the menu, a
   load: a process exit never gets to write it), so its pending question passes to the client VM that follows; a new
   process starts from its own previous record. seen.json keeps the id asked about, the answer and "never ask".

   G-1495 (1.0.0 RC2): three answers (crashed, froze, closed). While the player shares diagnostics the record keeps
   this client VM's diagnostics session with its installation (set_sid) and what the game is doing (set_activity: menu,
   loading, world, saving, return_menu, set by the page at each change), so the next start names the run before by its
   own session: an abnormal end with its activity, or an end in order (ended_in_order: 'exit' after the Exit mark,
   'shutdown' when only the client VM shut down, a load or a return to the menu).
]]

local CG = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('crashguard'))
local DIR = 'crashguard/'
local BEAT_MS = 30000
local _sess = nil
local _beat = nil
local _installed = false
local _active = false
local _hints = false
local _ask = false
CG.counters = { beats = 0, write_err = 0, read_err = 0, delivered = 0, hints = 0, asked = 0 }

-- radiant.mods.read/write_object resolve the calling mod from a fixed stack level: plain calls from this file, never
-- a tail call and never pcall(radiant.mods.*, ...) directly.
local function _read_raw(name)
   local v = radiant.mods.read_object(DIR .. name)
   return v
end

local function _write_raw(name, obj)
   local r = radiant.mods.write_object(DIR .. name, obj)
   return r
end

function CG.read(name)
   local ok, v = pcall(_read_raw, name)
   if not ok then
      CG.counters.read_err = CG.counters.read_err + 1
      return nil
   end
   return type(v) == 'table' and v or nil
end

function CG.write(name, obj)
   local ok = pcall(_write_raw, name, obj)
   if not ok then CG.counters.write_err = CG.counters.write_err + 1 end
   return ok
end

local function _now()
   local ok, t = pcall(function() return _host:get_realtime() end)
   return ok and type(t) == 'number' and t or 0
end

-- The previous record still saying 'running' means that run ended without a normal exit. 'page_closed' is a record a
-- page marked at its own unload (CG.page_closed). No page does today: measured 2026-11-15, the game does not run the
-- page's unload when its window is closed (tools/cells/winclose.ps1, cells_fix_20261115_202507: the window closed,
-- the game ended, the record still said 'running'), so a closed window and a crash leave the same record and how is
-- 'unknown' for both. The state and CG.how_ended stay for a signal that can tell. ctx is the page's last note of what
-- the game was doing (a short text the diagnostics wrote, CG.ack 'ctx'), ctx_age_s how long before the last
-- heartbeat it was written and lua_c_kb this client VM's Lua memory at that heartbeat.
-- A closed window ends the process within seconds of the page going down. A record whose heartbeat went on for more
-- than a beat after that mark belongs to a run that lived on without a page (a load that never finished): unknown.
local CLOSED_GRACE_S = 35
-- V-1289: a hint older than this at the record's last heartbeat is stale (Alt held on across a heartbeat, the
-- pointer parked by the close button): the run lived on, so it says nothing about how the run ended.
local ALT_GRACE_S = 5
local X_GRACE_S = 10
-- 'alt_f4' | 'window_x' | '' from the record's close hint. last: the record's last heartbeat.
function CG.close_kind(prev, last)
   local at = tonumber(prev.hint_rt)
   if not at then return '' end
   if prev.hint == 'alt' and last - at <= ALT_GRACE_S then return 'alt_f4' end
   if prev.hint == 'x' and last - at <= X_GRACE_S then return 'window_x' end
   return ''
end

function CG.how_ended(prev, last)
   if CG.close_kind(prev, last) ~= '' then return 'window' end
   if prev.state ~= 'page_closed' then return 'unknown' end
   local closed = tonumber(prev.closed_rt)
   if not closed or last - closed > CLOSED_GRACE_S then return 'unknown' end
   return 'window'
end

-- G-1495 (Alviun via Codex, 1.0.0 RC2): the record also keeps this client VM's diagnostics session id with the
-- installation it belongs to (only while the player shares, CG.set_sid) and what the game was doing (CG.set_activity),
-- so the next start can name the run it reports and say whether it was in a menu, loading, in a world, saving or on
-- its way back to the menu.
local function _sid_of(prev)
   local sid, inst = prev.sid, prev.sid_install
   if type(sid) == 'string' and sid ~= '' and type(inst) == 'string' and inst ~= '' then return sid, inst end
   return '', ''
end

function CG.carry_previous(prev)
   if type(prev) ~= 'table' or (prev.state ~= 'running' and prev.state ~= 'page_closed') then return nil end
   local last = tonumber(prev.last_rt) or 0
   local ran = last - (tonumber(prev.started_rt) or 0)
   local ctx = type(prev.ctx) == 'string' and prev.ctx or ''
   local ctx_age = -1
   if ctx ~= '' and tonumber(prev.ctx_rt) then ctx_age = math.max(0, math.floor(last - tonumber(prev.ctx_rt) + 0.5)) end
   local sid, inst = _sid_of(prev)
   return { ran_s = math.max(0, math.floor(ran + 0.5)), phase = tostring(prev.phase or 'menu'),
            beats = tonumber(prev.beats) or 0, id = tostring(prev.id or ''), arch = tostring(prev.arch or ''),
            attempt = tostring(prev.attempt or ''), how = CG.how_ended(prev, last), kind = CG.close_kind(prev, last),
            ctx = ctx, ctx_age_s = ctx_age, lua_c_kb = math.floor(tonumber(prev.lua_c_kb) or -1),
            sid = sid, sid_install = inst, activity = type(prev.activity) == 'string' and prev.activity or '' }
end

-- G-1495: a run that ended in order. 'exit' when the UI's Exit path marked it (exit_req, kept even if the client's
-- shut-down event closed the record after it), 'shutdown' when only the client VM shut down (a load or a return to
-- the menu inside the same process). Only with a diagnostics session to name; nil otherwise.
function CG.ended_in_order(prev)
   if type(prev) ~= 'table' or (prev.state ~= 'closed' and prev.state ~= 'exit_requested') then return nil end
   local sid, inst = _sid_of(prev)
   if sid == '' then return nil end
   local last = tonumber(prev.last_rt) or 0
   local ran = math.max(0, math.floor(last - (tonumber(prev.started_rt) or 0) + 0.5))
   local exit = prev.state == 'exit_requested' or tonumber(prev.exit_req) == 1
   return { sid = sid, sid_install = inst, how = exit and 'exit' or 'shutdown', ran_s = ran }
end

-- The shipped x64 OpenSSL 1.0.2h (x64\LIBEAY32.dll) reads the CPU's SHA-extension flag only outside its AuthenticAMD
-- branch and then crashes in its SHA1 code at startup, before any mod loads (forced flag:
-- benchmarks/logs/v763ssl_20261012_205339, LIBEAY32+0x3763). That AMD branch is the only CPU evidence there is: a
-- brand string or a model number proves neither the absence of SHA extensions nor which DLL a player has.
-- 'amd' | 'other' (Intel, another vendor or unknown)
function CG.cpu_class(cpu)
   local s = string.lower(tostring(cpu or ''))
   if s:find('amd', 1, true) and not s:find('intel', 1, true) then return 'amd' end
   return 'other'
end

-- The CPU as the engine reports it (its own analytics session data); '' when unavailable.
function CG.sysinfo()
   local cpu = ''
   pcall(function()
      local d = _radiant.analytics.get_client_session_data()
      local v = d and d.cpu_info
      if v ~= nil then cpu = tostring(v) end
   end)
   return cpu
end

local function _start_beat()
   if _beat then return end
   _beat = radiant.set_realtime_interval('aoc crash guard heartbeat', BEAT_MS, function() CG.beat() end)
end

local function _stop_beat()
   if _beat then
      pcall(function() _beat:destroy() end)
      _beat = nil
   end
end

-- In a world the engine's UI route starts with 'game' (set only by the join path). radiant:client:game_joined can
-- fire before this client VM listens (a save loaded at start, or the client restarted for a load), which left every
-- record in 'menu' (diagnostics 2026-11-13: 12 of 12 abnormal ends in 'menu', up to 148 minutes long).
local function _in_world()
   local ok, yes = pcall(function()
      local d = _radiant.client.get_ui_route_datastore():get_data()
      return d ~= nil and type(d.route) == 'string' and string.find(d.route, 'game', 1, true) == 1
   end)
   return ok and yes == true
end

function CG.beat()
   if not _sess then return end
   if _sess.phase ~= 'world' and _in_world() then _sess.phase = 'world' end
   _sess.last_rt = _now()
   -- this client VM's Lua memory, so a run that ended while it climbed shows it
   _sess.lua_c_kb = math.floor(collectgarbage('count'))
   _sess.beats = _sess.beats + 1
   CG.counters.beats = CG.counters.beats + 1
   CG.write('session', _sess)
end

function CG.set_phase(phase)
   if not _sess or _sess.phase == phase then return end
   _sess.phase = phase
   CG.beat()
end

-- state: 'closed' (the client's shut-down event) or 'exit_requested' (the UI's exit path, just before radiant:exit)
function CG.close(state)
   state = state or 'closed'
   if not _sess or _sess.state == state or _sess.state == 'closed' then return end
   _sess.state = state
   -- the Exit mark outlives a shut-down event that closes the record after it (G-1495: exit, not shutdown)
   if state == 'exit_requested' then _sess.exit_req = 1 end
   _sess.last_rt = _now()
   CG.write('session', _sess)
   _stop_beat()
end

-- The exit call the record was marked for was rejected, or a page asked 'alive' after a page before it marked its
-- unload: the run goes on, so the record is live again.
function CG.reopen()
   if not _sess or (_sess.state ~= 'exit_requested' and _sess.state ~= 'page_closed') then return false end
   _sess.state = 'running'
   _sess.exit_req = nil
   _sess.last_rt = _now()
   CG.write('session', _sess)
   _start_beat()
   return true
end

-- G-1495: this client VM's diagnostics session and the installation it belongs to, set by the diagnostics only while
-- the player shares (lib/diag.lua); '' clears it (sharing switched off). Written only when it changes.
function CG.set_sid(sid, install)
   if not _sess then return false end
   if sid == '' then
      if _sess.sid == nil then return true end
      _sess.sid, _sess.sid_install = nil, nil
      return CG.write('session', _sess)
   end
   if type(sid) ~= 'string' or type(install) ~= 'string' or install == '' then return false end
   if _sess.sid == sid and _sess.sid_install == install then return true end
   _sess.sid, _sess.sid_install = sid, install
   return CG.write('session', _sess)
end

-- G-1495: what the game is doing, set by the page at each change it sees (no polling); kept in the record
local ACTIVITIES = { menu = true, loading = true, world = true, saving = true, return_menu = true }
function CG.set_activity(a)
   if not _sess or type(a) ~= 'string' or not ACTIVITIES[a] then return false end
   if _sess.activity == a then return true end
   _sess.activity = a
   return CG.write('session', _sess)
end

-- A page marks its own unload while the run is live. The heartbeat goes on, so a run that lives on is not taken for
-- an ended one (CG.how_ended). Kept for a signal that can tell a closed window from a crash; unused today.
function CG.page_closed()
   if not _sess or _sess.state ~= 'running' then return false end
   _sess.state = 'page_closed'
   _sess.last_rt = _now()
   _sess.closed_rt = _sess.last_rt
   return CG.write('session', _sess)
end

-- The page's note of what the game is doing (diagnostics, once a minute while sharing is on): kept in the record so
-- the next start can say what the last minute of a run that ended without Exit looked like. Text only, capped.
local CTX_MAX = 400
function CG.note(text)
   if not _sess or type(text) ~= 'string' or #text > CTX_MAX then return false end
   _sess.ctx = text
   _sess.ctx_rt = _now()
   return CG.write('session', _sess)
end

-- V-1289: what the page sees the player do with the window right now ('alt', 'x', 'top' or ''); written only when it
-- changes. hint_rt is its own clock: a heartbeat does not renew it.
local HINTS = { alt = true, x = true, top = true, [''] = true }
function CG.hint(kind)
   if not _sess or not _hints or type(kind) ~= 'string' or not HINTS[kind] then return false end
   if (_sess.hint or '') == kind then return true end
   _sess.hint = kind
   _sess.hint_rt = _now()
   CG.counters.hints = CG.counters.hints + 1
   return CG.write('session', _sess)
end

-- V-1179: the run the crash question is about, or ask_n 0. Numbers and strings only.
function CG.question()
   local out = { ask_n = 0, id = '', minutes = 0, phase = '', sid = '', prev_sid = '', prev_install = '' }
   if not _active or not _ask or not _sess then return out end
   local id = _sess.pending_ask
   if type(id) ~= 'string' or id == '' then return out end
   local seen = CG.read('seen') or {}
   if tonumber(seen.never_crash_ask) == 1 or tostring(seen.crash_asked_id or '') == id then return out end
   out.ask_n = 1
   out.id = id
   out.minutes = math.max(0, math.floor(tonumber(_sess.pending_min) or 0))
   out.phase = tostring(_sess.pending_phase or 'menu')
   out.sid = tostring(_sess.pending_sid or '')
   -- G-1495: the diagnostics session of the run the question is about (its own, not the reporting one)
   out.prev_sid = tostring(_sess.pending_prev_sid or '')
   out.prev_install = tostring(_sess.pending_prev_install or '')
   return out
end

-- The diagnostics session that reported the pending run (the first one a page names in this process): the answer
-- is sent under it, so the receiver finds the row it belongs to.
function CG.set_pending_sid(sid)
   if not _sess or type(sid) ~= 'string' or sid == '' then return false end
   if type(_sess.pending_ask) ~= 'string' or _sess.pending_ask == '' then return false end
   if type(_sess.pending_sid) == 'string' and _sess.pending_sid ~= '' then return false end
   _sess.pending_sid = sid
   return CG.write('session', _sess)
end

-- What the title screen shows. arch: the engine's build architecture; force32: 1 when force_32_bit is on; os64: 1
-- when Windows is known to be 64-bit, 0 when it is known to be 32-bit, anything else unknown.
function CG.status(arch, force32, os64)
   local out = { switch_n = 0, undo_n = 0, intel_n = 0, steam_n = 0, active_n = _active and 1 or 0 }
   if not _active then return out end
   local test_arch = radiant.util.get_config('crash_guard_test_arch', '')
   if type(test_arch) == 'string' and test_arch ~= '' then arch = test_arch end   -- harness only
   local test_cpu = radiant.util.get_config('crash_guard_test_cpu', '')
   test_cpu = type(test_cpu) == 'string' and test_cpu or ''
   arch = tostring(arch or '')
   local f32 = tonumber(force32) == 1
   local seen = CG.read('seen') or {}
   out.arch = arch
   if _sess and _sess.arch ~= arch then
      _sess.arch = arch
      CG.write('session', _sess)
   end
   -- the engine's about info names the 32-bit build 'x32' (observed on release-949); 'x86' is accepted as well
   local is32 = arch == 'x32' or arch == 'x86'
   local attempt = tostring(seen.switched64 or '')
   if is32 and f32 then
      -- on 32-bit Windows the launcher can only run the 32-bit build, so there is nothing to offer
      if tonumber(seen.never_switch) ~= 1 and tonumber(os64) ~= 0 then
         local cpu = CG.sysinfo()
         local class = CG.cpu_class(cpu)
         if test_cpu ~= '' then class = test_cpu end   -- harness only
         out.cpu = string.sub(cpu, 1, 120)
         out.cpu_class = class
         -- off AMD the switch could leave a game that crashes at every start before AOC can say anything
         if class == 'amd' then
            out.switch_n = 1
         elseif tonumber(seen.never_intel) ~= 1 then
            out.intel_n = 1
            -- the optional Steam launch-option steps (the UI never writes Steam, env or files); default on since
            -- G-1169, kill switch crash_guard_steam_hint=false
            out.steam_n = radiant.util.get_config('crash_guard_steam_hint', true) ~= false and 1 or 0
         end
      end
   elseif arch == 'x64' and attempt ~= '' then
      if tostring(seen.verified64 or '') == '' then
         -- the first x64 run of this attempt to reach the title screen verifies it and carries its id, so only this
         -- run's own failure can later be shown as the attempt's
         seen.verified64 = _sess and _sess.id or 'x64'
         CG.write('seen', seen)
         if _sess then
            _sess.attempt = attempt
            CG.write('session', _sess)
         end
         if CG.counters.delivered == 0 then
            CG.counters.delivered = 1
            pcall(function()
               log:always('V763 DELIVERED #1 the game starts as 64-bit after the player switched Force 32-bit off (was 32-bit at %s)',
                  attempt)
            end)
         end
      end
      local ab = CG.read('last_abnormal')
      if ab and tostring(ab.arch) == 'x64' and tostring(ab.attempt or '') == attempt and
         tostring(ab.id) == tostring(seen.verified64 or '') and tostring(ab.id) ~= tostring(seen.abnormal_id or '') and
         tonumber(seen.never_undo) ~= 1 then
         out.undo_n = 1
         out.abnormal_id = tostring(ab.id)
         out.ran_s = tonumber(ab.ran_s) or 0
      end
   end
   return out
end

-- The player's answer. Only the answer is stored; the setting itself is written by the UI through the game's own
-- radiant:set_config, exactly as the Settings page does.
function CG.ack(what, choice, id)
   if what == 'session' then
      -- the UI's exit path marks the record just before radiant:exit (the client's shut-down event never gets to)
      -- and reopens it when that exit call is rejected
      if not _sess then return false end
      if choice == 'exit' then
         CG.close('exit_requested')
         return true
      elseif choice == 'reopen' then
         return CG.reopen()
      elseif choice == 'alive' then
         -- a new page asks whether a record is live before it arms its unload mark; a record the page before it
         -- marked at its unload is live again
         if _sess.state == 'page_closed' then CG.reopen() end
         return true
      elseif choice == 'mark' then
         -- every page arms its Exit mark on this answer (ui/crashguard/crashguard.js); the world's page has no title
         -- screen and its Esc-menu Exit went unmarked (Manji 2026-12-07). Control bit crash_guard_world_mark=false
         -- answers no, so only the title page arms it, as before.
         return radiant.util.get_config('crash_guard_world_mark', true) ~= false
      elseif choice == 'page_closed' then
         return CG.page_closed()
      elseif choice == 'ctx' then
         return CG.note(id)
      elseif choice == 'hint' then
         return CG.hint(id)
      elseif choice == 'activity' then
         return CG.set_activity(id)
      end
      return false
   end
   local seen = CG.read('seen') or {}
   if what == 'switch' then
      if choice == 'yes' then
         -- a new attempt: its id is this 32-bit session's; nothing recorded before it belongs to it
         seen.switched64 = _sess and _sess.id or 'x86'
         seen.verified64 = nil
      elseif choice == 'never' then
         seen.never_switch = 1
      end
   elseif what == 'undo' then
      seen.abnormal_id = tostring(id or '')
      if choice == 'never' then seen.never_undo = 1 end
   elseif what == 'intel' then
      if choice == 'never' then seen.never_intel = 1 end
   elseif what == 'crash_ask' then
      -- V-1179: crashed | froze (G-1495) | closed | dismissed (the dialog closed without a choice) | never; one answer
      -- per run
      if choice ~= 'crashed' and choice ~= 'froze' and choice ~= 'closed' and choice ~= 'dismissed' and choice ~= 'never' then return false end
      if not _sess or type(id) ~= 'string' or id == '' or _sess.pending_ask ~= id then return false end
      seen.crash_asked_id = id
      seen.crash_answer = choice
      if choice == 'never' then seen.never_crash_ask = 1 end
      _sess.pending_ask = nil
      _sess.pending_min = nil
      _sess.pending_phase = nil
      _sess.pending_sid = nil
      _sess.pending_prev_sid = nil
      _sess.pending_prev_install = nil
      CG.write('session', _sess)
      CG.counters.asked = CG.counters.asked + 1
   else
      return false
   end
   return CG.write('seen', seen)
end

function CG.install()
   if _installed then return end
   _installed = true
   if radiant.util.get_config('crash_guard', true) == false then
      log:always('PATCH crash_guard SKIPPED (kill switch mods.aoc.crash_guard=false)')
      log:always('PATCH close_hint SKIPPED (the crash guard is off: there is no session record to mark)')
      log:always('PATCH crash_question SKIPPED (the crash guard is off: there is no session record to ask about)')
      return
   end
   _active = true
   local prev = CG.read('session')
   local carried = CG.carry_previous(prev)
   CG._carried = carried
   -- G-1495: the run before, when it ended in order and had a diagnostics session (exit or a client VM's shut-down)
   CG._ended = CG.ended_in_order(prev)
   if carried then CG.write('last_abnormal', carried) end
   local t = _now()
   _sess = { v = 1, id = string.format('%.3f', t) .. '-' .. tostring(math.random(100000, 999999)), state = 'running',
             phase = 'menu', arch = '', started_rt = t, last_rt = t, beats = 0 }
   -- V-1179: the run a crash question is owed for. This process's own previous run when it ended without Exit and
   -- not as a closed window; otherwise what the client VM before this one (shut down in order) still carried.
   if carried and carried.how ~= 'window' and carried.id ~= '' then
      _sess.pending_ask = carried.id
      _sess.pending_min = math.floor(carried.ran_s / 60)
      _sess.pending_phase = carried.phase
      if carried.sid ~= '' then _sess.pending_prev_sid, _sess.pending_prev_install = carried.sid, carried.sid_install end
   elseif type(prev) == 'table' and prev.state == 'closed' and type(prev.pending_ask) == 'string' and prev.pending_ask ~= '' then
      _sess.pending_ask = prev.pending_ask
      _sess.pending_min = tonumber(prev.pending_min) or 0
      _sess.pending_phase = tostring(prev.pending_phase or 'menu')
      _sess.pending_sid = type(prev.pending_sid) == 'string' and prev.pending_sid or nil
      _sess.pending_prev_sid = type(prev.pending_prev_sid) == 'string' and prev.pending_prev_sid or nil
      _sess.pending_prev_install = type(prev.pending_prev_install) == 'string' and prev.pending_prev_install or nil
   end
   CG.write('session', _sess)
   _start_beat()
   radiant.events.listen(radiant, 'radiant:client:game_joined', function() CG.set_phase('world') end)
   radiant.events.listen_once(radiant, 'radiant:shut_down', function() CG.close() end)
   log:always('PATCH crash_guard INSTALLED (64-bit guidance on the title screen; session record in saved_objects/aoc/crashguard; previous run %s)',
      carried and string.format('ended without a normal exit after %d s in %s, %s', carried.ran_s, carried.phase,
         carried.how == 'window' and 'its window was closed' or 'cause unknown') or 'closed normally or none')
   -- V-1289: the record takes the page's close hints unless the kill switch says no; what an earlier run's record
   -- says is read either way
   if radiant.util.get_config('close_hint', true) == false then
      log:always('PATCH close_hint SKIPPED (kill switch mods.aoc.close_hint=false)')
   else
      _hints = true
      log:always('PATCH close_hint INSTALLED (the session record notes the Alt key and the pointer leaving by the close button, so a window the player closed is not taken for a crash; client)')
   end
   if carried and carried.kind ~= '' then
      log:always('V1289 DELIVERED #1 the previous run ended with its window closed by the player (%s)', carried.kind == 'alt_f4' and 'Alt+F4' or 'the close button')
   end
   -- V-1179: the crash question
   if radiant.util.get_config('crash_question', true) == false then
      log:always('PATCH crash_question SKIPPED (kill switch mods.aoc.crash_question=false)')
   else
      _ask = true
      log:always('PATCH crash_question INSTALLED (a run that ended without Exit, and not as a window the player closed, is asked about once on the title screen, for players who share diagnostics; client)')
   end
end

CG._state = function() return _sess end
return CG
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file daeae228
