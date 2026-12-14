--[[
   V-616 (P11, blue contract G-1001; default on since its fix/control cells (C720), kill switch mods.aoc.v616_fix=false;
   CLIENT only).

   ACE's Sound:on_server_ready (monkey_patches/ace_sound_service.lua:111-137) traces the player's GameMaster
   datastore but treats a present encounter_music as a partial update (:117-126): only the fields it carries are
   recommended. The GM publishes the whole winning post (ace_game_master.lua:31-80), so a hunt -> raid -> hunt switch
   keeps the raid's _combat_music_override and a combat-only post keeps the previous encounter music/ambient.

   Fix: a narrow replica of that ACE body. Order kept: the stock delegate (_ace_old_on_server_ready = stock :60-62),
   the GM RPC, then the soundtrack override. Each delivery is a local full snapshot applied in the existing order
   through the live (dynamic) methods, so V-382 and client_music stay in the chain:
      self:recommend_combat_music(m and m.combat or nil)
      self:recommend_game_music('encounter', 'music', m and m.music or nil)
      self:recommend_game_music('encounter', 'ambient', m and m.ambient or nil)
   Priorities, playlists, combat thresholds, fades and stingers are untouched.

   Ownership: one GM trace per instance and life generation. The handle is published before on_changed/push can
   deliver; an RPC answered after destroy or after a newer readiness allocates nothing; a repeated readiness retires
   its own previous trace first, and a failed release keeps that exact handle live and creates no new trace. Destroy
   raises the generation, moves only its own handle out of _gm_data_trace into a strong cleanup owner, tries the
   release and delegates the remaining teardown (ACE's destroy) exactly once.
   A failed release stays owned for a bounded retry with a visible error and is never counted as released. A
   reentrant delivery supersedes the older one, which stops after its current call. Unknown wrappers, an existing
   GM trace or a server_ready that already ran -> SKIP (no hot adoption). Client-local, so no MPGate; this proves
   nothing about multiplayer parity. No saved state.

   Receipt: one bounded `V616 DELIVERED #1` the first time a real (non-cell) delivery revoked a channel ACE would
   have kept (encounter_music present without that field; the channel was set before and is clear after all three
   calls returned). Deliveries while V616._cell_active is set, or on an instance marked _aoc_v616_cell, book
   cell_events/cell_revoked and never consume it.
]]

local V616 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v616'))
local _installed = false
local _c = { readies = 0, rpc_done = 0, rpc_stale = 0, traces_created = 0, traces_retired = 0, retire_failed = 0,
             refused_unowned = 0, callbacks = 0, stale_callbacks = 0, superseded = 0, applied = 0,
             revoked_combat = 0, revoked_music = 0, revoked_ambient = 0, destroys = 0, released = 0,
             release_failed = 0, released_retry = 0, cell_events = 0, cell_revoked = 0, delivered = 0 }
V616.counters = _c
V616._cell_active = false

local CLASS = 'stonehearth.services.client.sound.sound_service'
local STOCK = 'services/client/sound/sound_service.lua'
local ACE = 'monkey_patches/ace_sound_service.lua'
-- { source suffix, linedefined, lastlinedefined, string.dump body hash }
local PINS = {
   ace_ready = { ACE, 111, 137, 'c56e1736:1583' },
   stock_ready = { STOCK, 60, 62, '651ef9e3:109' },
   ace_destroy = { ACE, 5, 11, '4ec52b32:205' },
   stock_destroy = { STOCK, 40, 58, 'dac341d3:452' },
}
V616.PINS = PINS
local TRACE_NAME = 'sound service trace gm data'
local MAX_RELEASE = 3
local RETRY_MS = 2000

-- Lua 5.1 dump: 12-byte header, then the top-level source string (size_t length + bytes). Skipping it keeps the
-- hash independent of the load path while covering code, constants, line info and nested closures.
function V616.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil, 'no dump' end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil, 'dump failed' end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil, 'unexpected size_t ' .. tostring(sizet) end
   local len = 0
   for k = sizet, 1, -1 do len = len * 256 + d:byte(12 + k) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil, 'empty body' end
   local h = 5381
   for k = 1, #body do
      h = (h * 33 + body:byte(k)) % 4294967296
   end
   return string.format('%08x:%d', h, #body)
end

local function _ends_with_path(src, suffix)
   if src == suffix then return true end
   local n = #suffix
   return #src > n and src:sub(-n) == suffix and src:sub(-n - 1, -n - 1) == '/'
end

function V616.check_pin(fn, name)
   local p = PINS[name]
   if type(fn) ~= 'function' then return false, name .. ' missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   if not (_ends_with_path(src, p[1]) and d.linedefined == p[2] and d.lastlinedefined == p[3]) then
      return false, name .. ' drifted: ' .. src .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
   end
   local h, why = V616.body_hash(fn)
   if h ~= p[4] then
      return false, name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. p[4]
   end
   return true
end

local function _pin(fn, name)
   local ok, why = V616.check_pin(fn, name)
   assert(ok, why)
end

local function _state(self)
   local st = rawget(self, '_aoc_v616_st')
   if st == nil then
      st = { gen = 0, req = 0, seq = 0 }
      rawset(self, '_aoc_v616_st', st)
   end
   return st
end
V616.state_of = function(self) return rawget(self, '_aoc_v616_st') end

-- Strong cleanup owner: handles whose release has not been confirmed. A record leaves only on a returned destroy().
local _pending = {}
local _retry_timer = nil
V616.pending_count = function() return #_pending end
V616.retry_armed = function() return _retry_timer ~= nil end

local function _release(h)
   return pcall(function() h:destroy() end)
end

local function _drop(rec)
   for i = #_pending, 1, -1 do
      if rawequal(_pending[i], rec) then table.remove(_pending, i) end
   end
end

local _drain

local function _arm_retry()
   if _retry_timer ~= nil then return end
   for _, rec in ipairs(_pending) do
      if rec.tries < MAX_RELEASE then
         _retry_timer = radiant.set_realtime_timer('aoc v616 gm trace release retry', RETRY_MS, function()
            _retry_timer = nil
            _drain()
         end)
         return
      end
   end
end

_drain = function()
   local snapshot = {}
   for i, rec in ipairs(_pending) do snapshot[i] = rec end
   for _, rec in ipairs(snapshot) do
      if rec.tries < MAX_RELEASE then
         rec.tries = rec.tries + 1
         local ok, err = _release(rec.h)
         if ok then
            _drop(rec)
            _c.released_retry = _c.released_retry + 1
            log:always('V616 GM trace released on attempt %d/%d', rec.tries, MAX_RELEASE)
         else
            _c.release_failed = _c.release_failed + 1
            log:always('V616 ERROR GM trace release failed (attempt %d/%d): %s', rec.tries, MAX_RELEASE, tostring(err))
            if rec.tries >= MAX_RELEASE then
               log:always('V616 ERROR GM trace release FAILED after %d attempts; the handle stays owned and is never counted as released', MAX_RELEASE)
            end
         end
      end
   end
   _arm_retry()
end

local function _retire_on_destroy(h)
   local rec = { h = h, tries = 1 }
   _pending[#_pending + 1] = rec   -- owned before the attempt, so a throw cannot lose it
   local ok, err = _release(h)
   if ok then
      _drop(rec)
      _c.released = _c.released + 1
      return
   end
   _c.release_failed = _c.release_failed + 1
   log:always('V616 ERROR GM trace release failed at destroy (attempt 1/%d): %s; handle kept for a bounded retry', MAX_RELEASE, tostring(err))
   _arm_retry()
end

local function _peek(self, channel)
   local v
   pcall(function() v = self._screens.game_screen[channel].encounter end)
   return v
end

local function _current(st, gen, seq, t)
   return st.gen == gen and st.seq == seq and rawequal(st.trace, t)
end

local function _on_gm_changed(self, st, gen, t, obj)
   -- A retired or orphaned trace never recommends (late callbacks after destroy or replacement).
   if st.gen ~= gen or not rawequal(st.trace, t) then
      _c.stale_callbacks = _c.stale_callbacks + 1
      return
   end
   local data = obj:get_data()
   local m = data.encounter_music
   local snap = { combat = m and m.combat or nil, music = m and m.music or nil, ambient = m and m.ambient or nil }
   st.seq = st.seq + 1
   local seq = st.seq
   st.latest = snap
   local cell = V616._cell_active or rawget(self, '_aoc_v616_cell') == true
   _c.callbacks = _c.callbacks + 1
   if cell then _c.cell_events = _c.cell_events + 1 end
   -- Channels ACE would have kept: the post is present, the field is absent, the channel is set now.
   local pc = m ~= nil and snap.combat == nil and self._combat_music_override ~= nil
   local pm = m ~= nil and snap.music == nil and _peek(self, 'music') ~= nil
   local pa = m ~= nil and snap.ambient == nil and _peek(self, 'ambient') ~= nil

   self:recommend_combat_music(snap.combat)
   if not _current(st, gen, seq, t) then _c.superseded = _c.superseded + 1; return end
   self:recommend_game_music('encounter', 'music', snap.music)
   if not _current(st, gen, seq, t) then _c.superseded = _c.superseded + 1; return end
   self:recommend_game_music('encounter', 'ambient', snap.ambient)
   if not _current(st, gen, seq, t) then _c.superseded = _c.superseded + 1; return end
   _c.applied = _c.applied + 1

   local rc = pc and self._combat_music_override == nil
   local rm = pm and _peek(self, 'music') == nil
   local ra = pa and _peek(self, 'ambient') == nil
   if not (rc or rm or ra) then return end
   if cell then
      _c.cell_revoked = _c.cell_revoked + 1
      return
   end
   if rc then _c.revoked_combat = _c.revoked_combat + 1 end
   if rm then _c.revoked_music = _c.revoked_music + 1 end
   if ra then _c.revoked_ambient = _c.revoked_ambient + 1 end
   if _c.delivered == 0 then
      _c.delivered = 1
      log:always('V616 DELIVERED #1 a new encounter post revoked stale channels ACE would have kept: combat=%s music=%s ambient=%s',
         tostring(rc), tostring(rm), tostring(ra))
   end
end

local function _on_root(self, st, req, gen, response)
   if st.gen ~= gen or st.req ~= req then
      _c.rpc_stale = _c.rpc_stale + 1   -- answered after destroy or a newer readiness: allocate nothing
      return
   end
   _c.rpc_done = _c.rpc_done + 1
   local cur = self._gm_data_trace
   if cur ~= nil and not (st.trace ~= nil and rawequal(cur, st.trace)) then
      _c.refused_unowned = _c.refused_unowned + 1
      log:always('V616 ERROR an unowned GM trace occupies _gm_data_trace; no new trace, the handle is left to its owner')
      return
   end
   local old = st.trace
   if old ~= nil then
      local ok, err = _release(old)
      if not ok then
         _c.retire_failed = _c.retire_failed + 1
         log:always('V616 ERROR releasing the previous GM trace at a repeated readiness failed: %s; that handle stays live and owned, no new trace', tostring(err))
         return
      end
      st.trace = nil
      if rawequal(self._gm_data_trace, old) then self._gm_data_trace = nil end
      _c.traces_retired = _c.traces_retired + 1
   end
   local obj = response.__self
   local t = obj:trace(TRACE_NAME)
   -- Published before on_changed/push can deliver: the callback checks ownership against this exact handle.
   st.trace = t
   self._gm_data_trace = t
   _c.traces_created = _c.traces_created + 1
   t:on_changed(function()
      _on_gm_changed(self, st, gen, t, obj)
   end)
   t:push_object_state()
end

-- Replica of ace_sound_service.lua:111-137 (call order kept: stock delegate, GM RPC, soundtrack override).
local function _ready(self)
   if #_pending > 0 then _drain() end
   _c.readies = _c.readies + 1
   self:_ace_old_on_server_ready()
   local st = _state(self)
   st.req = st.req + 1
   local req, gen = st.req, st.gen
   _radiant.call_obj('stonehearth.game_master', 'get_root_node_command'):done(function(response)
      _on_root(self, st, req, gen, response)
   end)
   self:set_soundtrack_override(stonehearth_ace.gameplay_settings:get_gameplay_setting('stonehearth_ace', 'soundtrack_override'))
end

local function _install()
   assert(rawget(_G, 'stonehearth_ace') ~= nil, 'ACE not present')
   local Sound = radiant.mods.require(CLASS)
   assert(type(Sound) == 'table', 'Sound class missing')
   assert(rawget(Sound, '_aoc_v616') == nil, 'already patched')
   local ace_ready = rawget(Sound, 'on_server_ready')
   _pin(ace_ready, 'ace_ready')
   _pin(rawget(Sound, '_ace_old_on_server_ready'), 'stock_ready')
   _pin(rawget(Sound, '_ace_old_destroy'), 'stock_destroy')
   -- class(): the user destroy lives raw in __user_destroy behind a dispatcher reached through the class chain.
   local slot = type(rawget(Sound, '__user_destroy')) == 'function' and '__user_destroy' or 'destroy'
   assert(type(Sound.destroy) == 'function', 'destroy dispatcher unreachable')
   local live_destroy = rawget(Sound, slot)
   _pin(live_destroy, 'ace_destroy')
   local owner = 'ace'
   for _, name in ipairs({ 'recommend_combat_music', 'recommend_game_music', 'set_soundtrack_override' }) do
      assert(type(Sound[name]) == 'function', name .. ' missing')
   end
   -- No hot adoption: the live singleton must not own a GM trace or have seen server_ready yet.
   local sh = rawget(_G, 'stonehearth')
   local svc = type(sh) == 'table' and rawget(sh, 'sound') or nil
   if svc ~= nil then
      assert(rawget(svc, 'on_server_ready') == nil and rawget(svc, slot) == nil, 'live Sound instance carries its own slot')
      assert(svc._gm_data_trace == nil, 'an unowned GM trace already exists (no hot adoption)')
   end
   assert(rawget(stonehearth_ace, 'initialized') ~= true, 'server_ready already ran; a pending or unowned GM trace cannot be adopted')

   local function destroy(self, ...)
      _c.destroys = _c.destroys + 1
      local st = _state(self)
      st.gen = st.gen + 1   -- first: pending RPCs and live callbacks go stale
      st.seq = st.seq + 1
      local h = st.trace
      st.trace = nil
      if h ~= nil then
         -- ACE's destroy must not release the same handle a second time.
         if rawequal(self._gm_data_trace, h) then self._gm_data_trace = nil end
         _retire_on_destroy(h)
      end
      return live_destroy(self, ...)
   end

   Sound.on_server_ready = _ready
   Sound[slot] = destroy
   Sound._aoc_v616 = true
   Sound._aoc_v616_orig = { ready = ace_ready, destroy = live_destroy, slot = slot, owner = owner }
   return owner
end

function V616.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true
   if radiant.util.get_config('v616_fix', true) == false then
      log:always('PATCH v616_fix SKIPPED (kill switch mods.aoc.v616_fix=false)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v616_fix SKIPPED (ACE not present; stock has no encounter music trace)')
      return
   end
   local ok, r = pcall(_install)
   if not ok then
      log:always('PATCH v616_fix SKIPPED err=%s', tostring(r))
      return
   end
   log:always('PATCH v616_fix INSTALLED (encounter music applied as a full snapshot incl. nil through the live methods; one owned GM trace per Sound instance; destroy chain %s; client-local, no MPGate; default on since its fix/control cells (C720))', tostring(r))
   pcall(function() require('lib.perf_counters').register('v616', _c) end)
end

return V616
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1a08f666
