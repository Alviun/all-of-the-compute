--[[
   V-191 -- singleplayer-only path publication fast path
   (gate v191_fix, default ON per the C-545 release decision paired
   with v191_ack_flip, G-622-approved; explicit false is the kill
   switch; server-side certification).

   Stock carrier: PathFinderComponent:set_current_path builds a dense
   copy of points[index..stop_index] into _sv.current_path with an
   unconditional mark on EVERY mover pulse
   (pathfinder_component.lua:293-306); get_current_path returns the
   array (:289-291). Two independent legs measured ~31.2-31.6k calls
   and ~98k copied points per three minutes with both viewer flags off.

   Fast path (ARMED only after full certification):
     - non-nil setter stores ONLY a component-local transient
       {points, index, stop_index, gen}; _sv.current_path is cleared
       and marked AT MOST ONCE at the transition into certified
       viewer-off; steady state does zero copies and zero marks.
     - nil setter / destroy / initialize clear the transient.
     - public get_current_path materializes the exact stock dense array
       once per setter generation and returns the SAME table for
       repeated reads within the generation (patrol_helpers first-point
       semantics and read identity preserved).

   CERTIFICATION IS SERVER-SIDE (no client protocol): the server polls
   the real viewer flags itself every 2 s via get_global_config and
   drives the state machine on change only. The client's single
   flag-change consumer (settings_call_handler.lua:4-7 ->
   PathfinderRenderer.on_config_changed) is additionally hooked in
   patches/v191_client.lua to force an immediate authoritative re-read,
   so a mid-session flip republishes within one RPC round-trip. The
   renderer draws only published datastore data
   (pathfinder_renderer.lua:37-41,100), so it can never show anything
   the server has not republished -- visibility ordering is structural.

   STOCK LATCH (one-way per session) on ANY of: remote connections
   enabled (set_remote_connections_enabled wrap), unreadable flags,
   unknown wrapper/body drift. Latch = materialize+publish every live
   transient with exactly one mark per component, then permanent stock.
   REHYDRATION: when any viewer flag turns on, the server materializes
   and publishes ALL active generations (one mark per component) and
   disarms.

   Certification requirements at install (else SKIPPED, stock):
     - exact body pins on get_current_path (:289-291) and
       set_current_path (:293-306);
     - session_server owns the remote-connections surface;
     - executable mod census matches the allowlisted stack.

   V-943b (gate v943_path_fix, default OFF, opt-in true; off keeps the full stock latch): after the remote latch the
   setter still writes _sv.current_path exactly as stock (pathfinder_component.lua:294-303), so the server and
   patrol_helpers read the live path, but the mark that streams the component to every client runs only when a path
   starts (new stop index or first point), ends (nil), or at most every PATH_MARK_S real seconds per mover. Stock
   marks at every waypoint: 307 marks a second, 24 % of every dirtying Lua call in the Ottoman MP census (CR-225
   V-943, c58). With the host's own viewer flag on every set marks as stock; a remote player who turns the debug path
   display on sees a tail at most PATH_MARK_S old, because the server trusts only its own flag read (G-385).
   Default off (CR-226): with the host's path display off the two-player village cell skipped 24.6 % of the sets
   (census marks -20 %), below the 30 % its fix oracle required; Ottoman with the display off is unmeasured.
]]

local V191 = {}

-- V-943b's server branch: a latched MPGate (mods.aoc.mp_all_fixes=false) keeps stock marks
local MPGate = require 'lib.mp_gate'

local _installed = false
local _c = { sets = 0, fast_sets = 0, stock_sets = 0, clears = 0, mp_marks = 0, mp_skipped = 0,
             gets = 0, materializations = 0, cached_gets = 0,
             transition_marks = 0, rehydrate_publishes = 0,
             latches = 0, viewer_acks = 0, stale_acks = 0, err = 0 }
V191.counters = _c

-- Session state.
local _armed = false
local _latched = false
local _viewer_gen = 0
-- comp -> { points, index, stop_index, gen, dense, dense_gen }
local _registry = setmetatable({}, { __mode = 'k' })
-- V-943b: throttled marks after the remote latch (comp -> { t, stop, first })
local PATH_MARK_S = 2.0
local _mp_throttle = false
local _last_mark = setmetatable({}, { __mode = 'k' })
local _host_flags_on, _host_flags_t = false, -1e9

local ALLOWED_MODS = {
   stonehearth = true, stonehearth_ace = true, rayyas_children = true,
   northern_alliance = true, radiant = true, debugtools = true,
   aoc = true, microworld = true, autotest_framework = true,
   stonehearth_autotest = true, stonehearth_tests = true,
   metaclass_override = true,
   -- Vetted 2026-08-21 (zip-grep): archipelago's
   -- custom_follow_path_action WRITES via the same public
   -- set_current_path(points, index, stop_index) signature and never
   -- reads current_path -- the caller-agnostic wrapper covers it with
   -- identical semantics.
   archipelago_biome = true,
   -- Vetted 2026-10-26 (extra_map_options.smod 73B20B89..., all 14 Lua files): world generation and free-fall physics
   -- mixins only; no reference to set_current_path, get_current_path, pathfinder or session_server.
   extra_map_options = true,
}

local function _materialize(entry)
   local dense = {}
   for i = entry.index, entry.stop_index do
      dense[#dense + 1] = entry.points[i]
   end
   return dense
end

local function _publish(comp, entry)
   comp._sv.current_path = _materialize(entry)
   comp.__saved_variables:mark_changed()
end

function V191._latch_stock(reason, log)
   if _latched then return end
   _latched = true
   _armed = false
   _c.latches = _c.latches + 1
   _mp_throttle = reason == 'remote_connections_enabled' and radiant.util.get_config('v943_path_fix', false) == true
   -- G-602: the latch publish is transactional too -- a throwing
   -- _publish keeps the entry (marked failed) so the stale points
   -- stay owned until the next stock set clears them; deleting on
   -- throw silently lost the path.
   local n, failed = 0, 0
   for comp, entry in pairs(_registry) do
      local ok = pcall(function()
         if entry.points then
            _publish(comp, entry)
         end
      end)
      if ok then
         _registry[comp] = nil
         n = n + 1
      else
         _c.err = _c.err + 1
         entry._aoc_publish_failed = true
         failed = failed + 1
      end
   end
   log:always('V191 LATCH STOCK reason=%s published=%d failed=%d v943_path=%s', tostring(reason), n, failed,
      _mp_throttle and 'throttled' or 'stock')
end

-- V-943b: the stock dense copy (pathfinder_component.lua:294-303) with the mark held back between path changes.
local function _host_flags()
   local now = radiant.get_realtime()
   if now - _host_flags_t >= PATH_MARK_S then
      _host_flags_t = now
      local h, n = V191._read_flags()
      _host_flags_on = h == nil or h or n
   end
   return _host_flags_on
end

function V191._throttled_set(self, points, index, stop_index)
   local prev = self._sv.current_path
   if points then
      local active_points = {}
      for i = index, stop_index do
         table.insert(active_points, points[i])
      end
      self._sv.current_path = active_points
   else
      self._sv.current_path = nil
   end
   local now = radiant.get_realtime()
   local lm = _last_mark[self]
   -- the first point by its coordinates: get_path_points() hands out new Point3 userdata every call, so their
   -- identity (and tostring) never repeats (c62: every set marked)
   local p1 = points and points[1]
   local first = p1 and (p1.x .. ',' .. p1.y .. ',' .. p1.z) or nil
   if points == nil or prev == nil or lm == nil or lm.stop ~= stop_index or lm.first ~= first
         or now - lm.t >= PATH_MARK_S or _host_flags() then
      self.__saved_variables:mark_changed()
      _last_mark[self] = points and { t = now, stop = stop_index, first = first } or nil
      _c.mp_marks = _c.mp_marks + 1
   else
      _c.mp_skipped = _c.mp_skipped + 1
   end
   return self
end

local function _install(log)
   local PF = radiant.mods.require('stonehearth.components.pathfinder.pathfinder_component')
   assert(type(PF) == 'table', 'PathFinderComponent saknas')
   assert(rawget(PF, '_sperf_v191') == nil, 'already patched')
   local getp = PF.get_current_path
   local setp = PF.set_current_path
   -- G-607: full normalized d.source (short_src truncates) + exact
   -- spans -- the exact-owner law applied to V-191's own guards.
   local PF_SUFFIX = 'components/pathfinder/pathfinder_component.lua'
   local function _pf_src_ok(fn)
      local d2 = debug.getinfo(fn, 'S')
      local src = tostring(d2.source):gsub('^@', ''):gsub('\\', '/'):lower()
      return src:sub(-#PF_SUFFIX) == PF_SUFFIX, d2
   end
   local okg, dg = _pf_src_ok(getp)
   assert(okg and dg.linedefined == 289 and dg.lastlinedefined == 291,
      'get_current_path moved/wrapped')
   local oks, dsi = _pf_src_ok(setp)
   assert(oks and dsi.linedefined == 293 and dsi.lastlinedefined == 306,
      'set_current_path moved/wrapped')

   local ss = stonehearth.session_server
   assert(type(ss) == 'table'
      and type(ss.set_remote_connections_enabled) == 'function',
      'session_server-ytan saknas')
   -- Full executable mod census: any unknown CODE mod refuses install.
   -- Pure building-template packs (info.is_building_template_mod, the
   -- ACE-respected flag) carry no code and are allowed by class --
   -- mega13c found Skuldos_T2 et al are exactly these.
   -- V-1263: asked for only with mods.aoc.v1263_fix=false. The two accessors are pinned above, every read through the
   -- getter gets the stock array, and the client's path display draws only what the server publishes when its own
   -- flag read turns on; a mod that reads _sv.current_path past the getter sees no path while the display is off.
   local census = radiant.util.get_config('v1263_fix', true) == false
   for _, mod in ipairs(census and radiant.resources.get_mod_list() or {}) do
      if not ALLOWED_MODS[mod] then
         local is_template = false
         pcall(function()
            local mf = radiant.resources.load_manifest(mod)
            is_template = mf and mf.info
               and mf.info.is_building_template_mod == true
         end)
         assert(is_template,
            'modstack-guard, fail-closed by design: unknown content mod in the stack: ' .. tostring(mod))
      end
   end

   PF._sperf_v191 = true

   PF.set_current_path = function(self, points, index, stop_index)
      _c.sets = _c.sets + 1
      if not _armed then
         -- G-602: a disarmed stock set first clears any retained
         -- stale entry (a rehydration/latch publish that FAILED keeps
         -- its entry registered) so the stale points can never be
         -- re-published over this fresh stock write.
         if _registry[self] ~= nil then
            _registry[self] = nil
            _c.stale_cleared = (_c.stale_cleared or 0) + 1
         end
         _c.stock_sets = _c.stock_sets + 1
         if _latched and _mp_throttle and not MPGate.latched() then
            return V191._throttled_set(self, points, index, stop_index)
         end
         return setp(self, points, index, stop_index)
      end
      if points then
         local entry = _registry[self]
         if entry == nil then
            entry = {}
            _registry[self] = entry
         end
         entry.points = points
         entry.index = index
         entry.stop_index = stop_index
         entry.gen = (entry.gen or 0) + 1
         _c.fast_sets = _c.fast_sets + 1
         if _c.fast_sets == 1 then
            log:always('V191 DELIVERED #1 a path was kept unpublished while the path display is off (single player)')
         end
         -- One-time transition: hide any published path exactly once.
         if self._sv.current_path ~= nil then
            self._sv.current_path = nil
            self.__saved_variables:mark_changed()
            _c.transition_marks = _c.transition_marks + 1
         end
      else
         _registry[self] = nil
         _c.clears = _c.clears + 1
         if self._sv.current_path ~= nil then
            self._sv.current_path = nil
            self.__saved_variables:mark_changed()
         end
      end
      return self
   end

   PF.get_current_path = function(self)
      _c.gets = _c.gets + 1
      local entry = _registry[self]
      if entry == nil or entry.points == nil then
         return getp(self)
      end
      if entry.dense ~= nil and entry.dense_gen == entry.gen then
         _c.cached_gets = _c.cached_gets + 1
         return entry.dense
      end
      entry.dense = _materialize(entry)
      entry.dense_gen = entry.gen
      _c.materializations = _c.materializations + 1
      return entry.dense
   end

   -- Lifecycle: initialize/activate/destroy clear the transient.
   for _, name in ipairs({ 'initialize', 'activate' }) do
      local old = PF[name]
      if type(old) == 'function' then
         PF[name] = function(self, ...)
            _registry[self] = nil
            return old(self, ...)
         end
      end
   end
   local dname = type(rawget(PF, '__user_destroy')) == 'function'
      and '__user_destroy' or 'destroy'
   if type(PF[dname]) == 'function' then
      local oldd = PF[dname]
      PF[dname] = function(self, ...)
         _registry[self] = nil
         return oldd(self, ...)
      end
   end

   -- Remote enable latches stock BEFORE any remote client can observe. Deliberately outside mods.aoc.mp_all_fixes:
   -- the server polls only the host's viewer flags, so a remote player's path display would stay empty.
   local old_sre = ss.set_remote_connections_enabled
   ss.set_remote_connections_enabled = function(self2, enabled, ...)
      if enabled then
         V191._latch_stock('remote_connections_enabled', log)
      end
      return old_sre(self2, enabled, ...)
   end
end

-- Viewer state RPC (wired via perf_call_handler at landing):
--   aoc:v191_viewer_state { hpaths, npaths, gen }
function V191.on_viewer_state(hpaths, npaths, gen, log)
   _c.viewer_acks = _c.viewer_acks + 1
   if _latched then return 'latched' end
   if type(gen) ~= 'number' or gen < _viewer_gen then
      _c.stale_acks = _c.stale_acks + 1
      return 'stale'   -- stale answers never regress the newest config
   end
   _viewer_gen = gen
   if hpaths == false and npaths == false then
      local remote_on = true
      local okR = pcall(function()
         -- Attested surface (session_server_service.lua:31-38): the
         -- state lives in _sv.remote_connections_enabled; no plain
         -- getter exists (only the _command RPC variant).
         local ss = stonehearth.session_server
         remote_on = ss._sv.remote_connections_enabled == true
      end)
      if not okR or remote_on then
         V191._latch_stock('remote_check_failed_or_on', log)
         return 'latched'
      end
      -- G-607 supersedes C-535's ARM-CLEANUP interpretation, which caused
      -- the false green. Failed entries are never removed while the viewer
      -- is off. They survive rearming, the next viewer-on republishes them,
      -- and both viewer ACK and force_recheck stay negative until a successful
      -- mark_changed removes the entry. Only a new disarmed stock set for the
      -- same component clears its own stale entry through the set path below.
      _armed = true
      log:always('V191 ARMED gen=%d (viewer off, remote off)', gen)
      return 'armed'
   end
   -- Any flag on: rehydrate EVERYTHING first, then disarm.
   -- C-535-domen (false-ACK): a throwing _publish must NOT delete the
   -- entry -- an emptied registry would then answer 'published' to
   -- the ack flip although a live transient was never republished.
   -- Failed entries stay registered, so force_recheck reads a
   -- non-empty registry and answers 'partial' (negative); the
   -- client's retry re-runs this rehydration for the remainder.
   _armed = false
   local n, failed = 0, 0
   for comp, entry in pairs(_registry) do
      local ok = pcall(function()
         if entry.points then _publish(comp, entry) end
      end)
      if ok then
         _registry[comp] = nil
         n = n + 1
      else
         _c.err = _c.err + 1
         entry._aoc_publish_failed = true
         failed = failed + 1
      end
   end
   _c.rehydrate_publishes = _c.rehydrate_publishes + n
   if failed > 0 then
      log:always('V191 REHYDRATED gen=%d published=%d FAILED=%d (partial; retry required)', gen, n, failed)
      return 'partial'
   end
   log:always('V191 REHYDRATED gen=%d published=%d (viewer on)', gen, n)
   return 'rehydrated'
end

-- Server-side flag producer (G-381/G-382 redesign): the server reads
-- the REAL viewer flags itself via get_global_config, so the entire
-- client certification protocol (RPC, ack gating, transport latch)
-- is eliminated rather than hardened. The overridable seam exists for
-- the cell's flip arms.
function V191._read_flags()
   if type(radiant.util.get_global_config) ~= 'function' then
      return nil
   end
   local ok, h, n = pcall(function()
      return radiant.util.get_global_config('mods.stonehearth.show_hearthling_paths', false) == true,
             radiant.util.get_global_config('mods.stonehearth.show_npc_paths', false) == true
   end)
   if not ok then
      return nil
   end
   return h, n
end

local _poll_iv = nil
local _last_h, _last_n = nil, nil

local function _poll(log)
   local h, n = V191._read_flags()
   if h == nil then
      -- Unreadable flags certify nothing: permanent stock.
      V191._latch_stock('flag_read_failed', log)
      if _poll_iv then
         pcall(function() _poll_iv:destroy() end)
         _poll_iv = nil
      end
      return
   end
   -- Only drive the state machine on change (first read included);
   -- identical readings must never re-log or re-run the remote check.
   if h ~= _last_h or n ~= _last_n then
      _last_h, _last_n = h, n
      V191.on_viewer_state(h, n, _viewer_gen + 1, log)
   end
end

local function _start_poll(log, why)
   if _latched then
      return
   end
   if _poll_iv then
      pcall(function() _poll_iv:destroy() end)
      _poll_iv = nil
   end
   -- Force a fresh certification pass in the new phase.
   _last_h, _last_n = nil, nil
   _poll_iv = radiant.set_realtime_interval('aoc v191 flag poll', 2000, function()
      local ok = pcall(_poll, log)
      if not ok then
         _c.err = _c.err + 1
      end
   end)
   pcall(_poll, log)
   log:always('V191 POLL STARTED (%s)', tostring(why))
end

-- G-385: the client's flag-change consumer hook calls this through the
-- RPC endpoint so a mid-session flip republishes within one round-trip
-- instead of waiting for the next poll tick.
--
-- G-574 point 3: 'published' is the ONLY positive terminal state for
-- the ack-gated client flip, and it is returned exclusively when the
-- server itself reads a viewer flag ON and the transient registry is
-- drained (on_viewer_state publishes and removes every live entry, so
-- an empty registry with the viewer on means every live transient has
-- been republished). armed/stock/latched/partial/err are all negative.
function V191.force_recheck(log)
   _c.force_rechecks = (_c.force_rechecks or 0) + 1
   _last_h, _last_n = nil, nil
   local ok = pcall(_poll, log)
   if not ok then
      _c.err = _c.err + 1
      return 'err'
   end
   if _latched then
      return 'latched'
   end
   local h, n = V191._read_flags()
   if h == nil then
      return 'err'
   end
   if h or n then
      if next(_registry) == nil then
         return 'published'
      end
      return 'partial'
   end
   return _armed and 'armed' or 'stock'
end

function V191.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v191'))
   -- The client certification protocol (whose renderer-
   -- gate and transport-failure holes G-377/G-380 identified) is
   -- REPLACED by server-side flag polling -- the server reads the real
   -- viewer flags itself every 2 s via get_global_config, drives the
   -- proven state machine on change only, and latches permanent stock
   -- when the flags are unreadable. No RPC, no ack, no client gate:
   -- the failure modes are eliminated by design, not hardened.
   -- Release history: G-503 held this gate default OFF because U19-M1
   -- proved a visible gap -- renderers empty-draw 0.2-1.0 ms after the
   -- ON flip while real lines arrive only after REHYDRATED. That gap
   -- is closed by the verified default-on PAIR with v191_ack_flip
   -- (v191_client.lua): the ON flip reaches the original renderer only
   -- after server-acknowledged publication. Default ON per the C-545
   -- release decision, G-622-approved.
   if radiant.util.get_config('v191_fix', true) ~= true then
      log:always('PATCH v191_fix SKIPPED (disabled via config)')
      return
   end
   local ok, err = pcall(_install, log)
   log:always('PATCH v191_fix %s%s',
      ok and 'INSTALLED (SP path-publication fast path; server-side flag polling)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if ok then
      -- Start certification now (covers in-world installs) and restart
      -- it at every world phase: realtime timers registered in the
      -- menu phase are cleared when a world is created (mega14 timer
      -- lesson), so each phase event re-creates the interval.
      _start_poll(log, 'install')
      pcall(function()
         radiant.events.listen(radiant, 'radiant:new_game', function()
            _start_poll(log, 'new_game')
         end)
         radiant.events.listen(radiant, 'radiant:game_loaded', function()
            _start_poll(log, 'game_loaded')
         end)
      end)
   end
   if ok then
      pcall(function()
         local PC = require 'lib.perf_counters'
         PC.register('v191', _c)
      end)
   end
end

return V191
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9fff9ede
