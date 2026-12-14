--[[
   MPGATE -- shared singleplayer-only gate (G-319 generalization).

   V-191's Codex-approved form (strict singleplayer-only: remote-on,
   MP and every protocol surprise goes stock) generalized for every
   fix whose remaining residual is a real-2P regression. A fix that
   consults this gate is active only in singleplayer sessions:

     - BOOT STATE: stonehearth.session_server._sv.remote_connections_
       enabled (session_server_service.lua:12-16,36 -- persisted, so a
       save with MP enabled restores true) OR the native
       _radiant.sim.is_game_open_to_remote_players() (:78) marks the
       session MP at install time.
     - LIVE LATCH: MP can start mid-session; a wrap on
       SessionServerService:set_remote_connections_enabled (:31-39)
       latches BEFORE any remote client can connect. One-way: once MP,
       stock for the rest of the session -- no mid-session re-install.
     - FAIL-OPEN: any surprise reading the surface latches MP (stock),
       never the other way.

   Consumers call MPGate.latched() as the first branch of their
   wrapped bodies (one boolean read per call) and/or subscribe for a
   one-time notification. Fixes whose PURPOSE is multiplayer (V-121,
   V-122) must NOT use this gate.
]]

local MPGate = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('mp_gate'))

local _installed = false
local _latched = false
local _subs = {}
-- mods.aoc.mp_all_fixes (default ON since Alviun 2026-11-01 after the G-1259 join tests): AOC's fixes stay active in
-- multiplayer; false latches as before (singleplayer-only fixes run stock in MP). 0.95's opt-in was mp_experimental,
-- whose settings screen saved its default false into user_settings; the new key keeps that saved value from applying.
-- Read once at install; MP is then logged but never latched for the session.
local _experimental = false
local _experimental_logged = false

local function _latch(reason)
   if _latched then
      return
   end
   if _experimental then
      if not _experimental_logged then
         _experimental_logged = true
         log:always('MPGATE MP detected (%s): AOC fixes stay active (mods.aoc.mp_all_fixes on)', tostring(reason))
      end
      return
   end
   _latched = true
   log:always('MPGATE LATCHED MP (%s) -- SP-only fixes run stock for the rest of the session', tostring(reason))
   for name, cb in pairs(_subs) do
      local ok, err = pcall(cb, reason)
      if not ok then
         log:always('MPGATE subscriber %s fel: %s', tostring(name), tostring(err))
      end
   end
   _subs = {}
end

-- True once the session is (or has become) multiplayer.
function MPGate.latched()
   return _latched
end

-- Fixes kept on in multiplayer too (Alviun via Codex G-1256): each is a pure computation change whose result is the
-- same for any number of players. Their bodies ask latched_for(key) instead of latched(). mods.aoc.mp_safe_fixes=false
-- (all of them) or mods.aoc.<key>_mp=false (one) restores stock in MP. Read once, at the first MP call.
MPGate.MP_ON = { v281_fix = true, v894_fix = true, v911_fix = true, v539_fix = true, v928_fix = true }
-- G-1258 (Alviun via Codex: "om han inte tycker någon passar så kan han blockera dem"; none blocked): pure computation,
-- one rule for every player, no state shared between players
for _, k in ipairs({ 'v067_fix', 'v264_fix', 'v355_fix', 'v365_fix', 'v366_fix', 'v403_fix', 'v404_fix', 'v516_fix', 'v529_fix', 'v535_fix', 'v568_fix', 'v573_fix', 'v583_fix', 'v613_fix', 'v692_fix', 'v737_fix', 'v760_fix', 'v879_fix', 'v883_fix', 'v916_fix' }) do MPGate.MP_ON[k] = true end
local _mp_on = nil
function MPGate.latched_for(key)
   if not _latched then return false end
   if _mp_on == nil then
      _mp_on = {}
      pcall(function()
         if radiant.util.get_config('mp_safe_fixes', true) == false then return end
         for k in pairs(MPGate.MP_ON) do
            if radiant.util.get_config(k:gsub('_fix$', '') .. '_mp', true) ~= false then _mp_on[k] = true end
         end
      end)
   end
   return not _mp_on[key]
end
-- test seam: forget the cached switches
function MPGate._reset_mp_on() _mp_on = nil end

-- True when the host opted in (mods.aoc.mp_all_fixes). Readable before install, for consumers with their own
-- early MP check (V-785 runs inside ACE's catalog build).
function MPGate.experimental()
   if _installed then
      return _experimental
   end
   local v = false
   pcall(function() v = radiant.util.get_config('mp_all_fixes', true) ~= false end)
   return v
end

-- One-time notification when the session latches MP; fires immediately
-- if already latched. Callbacks must be safe to run mid-session.
function MPGate.subscribe(name, cb)
   if _latched then
      pcall(cb, 'already_latched')
      return
   end
   _subs[name] = cb
end

-- Seam for the cell: the native openness read, mutable to a throw.
function MPGate._native_open()
   return _radiant.sim.is_game_open_to_remote_players() == true
end

-- Evaluate the current session state. Fail-open: unreadable => MP.
-- G-389: a FAILING native call must itself classify as MP -- the
-- inner result may never be ignored.
function MPGate.is_mp_now()
   local mp = true
   local ok = pcall(function()
      local ss = stonehearth.session_server
      local sv = ss and ss._sv
      local enabled = sv ~= nil and sv.remote_connections_enabled == true
      local okOpen, open = pcall(MPGate._native_open)
      if not okOpen then
         mp = true   -- native error: latch MP/stock, never SP
         return
      end
      mp = enabled or open == true
   end)
   if not ok then
      return true
   end
   return mp
end

-- Install once on the server after services exist (required_loaded).
function MPGate.install()
   if _installed then
      return
   end
   _installed = true
   pcall(function() _experimental = radiant.util.get_config('mp_all_fixes', true) ~= false end)
   if not _experimental then
      log:always('MPGATE multiplayer keeps only the MP fixes (mods.aoc.mp_all_fixes=false)')
   end
   local ok, err = pcall(function()
      if MPGate.is_mp_now() then
         _latch('boot_state')
         return
      end
      local ss = stonehearth.session_server
      assert(type(ss) == 'table'
         and type(ss.set_remote_connections_enabled) == 'function',
         'session_server-ytan saknas')
      local old = ss.set_remote_connections_enabled
      ss.set_remote_connections_enabled = function(self, flag, ...)
         if flag then
            _latch('remote_connections_enabled')
         end
         return old(self, flag, ...)
      end
      log:always('MPGATE ARMED (SP session; live latch on remote-enable)')
   end)
   if not ok then
      _latch('install_error: ' .. tostring(err))
   end
end

return MPGate
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f1d36780
