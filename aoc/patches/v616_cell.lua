--[[
   V-616 CLIENT cell (route aoc:drive_v616, endpoint client, via call_handlers/cell_dispatch_handler.lua; gated by
   mods.aoc.drive_rpc; harness only). Both legs drive the LIVE Sound class (the V-616 replica in the fix leg, ACE's
   on_server_ready in the control leg) with V-382 and client_music in the chain, on disposable service instances
   that never reach native audio: no render-frame trace, _change_music is never called and _play_sound is silenced.
   Every disposable instance carries _aoc_v616_cell, so V-616 books its deliveries as cell traffic.
     probe        the live singleton: which on_server_ready runs, its GM trace ownership, V-616 counters
     real_setup   instance A asks the REAL GameMaster RPC (a real remoted trace); instance B asks and is destroyed at once
     real_state   A's real trace delivered and is released by the live destroy chain; B's late answer (fix: nothing is
                  allocated; control: ACE allocates on the destroyed instance, released here)
     switch       a synthetic GM datastore through a scoped _radiant.call_obj swap: hunt->raid->hunt, combat-only,
                  music-only, empty, nil, identical, other requestors, 0.109/0.11 through V-382, reentry, throw, repeated
                  and out-of-order readiness, late RPC, unowned handle, destroy, publish-at-push, a failing release
     retry_state  the failing release from `switch` after V-616's bounded retry timer (fix leg)
     deliver_probe  delivery cell (tools/cells/v616deliver.ps1): a read-only view of the LIVE singleton -- its encounter
                  channels named against the client's own sound constants, the module flags and counters. It never
                  makes an instance, writes a flag or calls the product; numbers and strings only.
   Values are labels ('nil' or a fixture name); booleans are mirrored as <key>_n by the dispatcher.
]]

local CELL = {}
local CLASS = 'stonehearth.services.client.sound.sound_service'
local fx = {}

local SILENT = {}
for _, lvl in ipairs({ 'error', 'warning', 'info', 'debug', 'detail', 'spam', 'always', 'write' }) do
   SILENT[lvl] = function() end
end
SILENT.is_enabled = function() return false end

local function _mod(name)
   local m
   -- a plain require inside a closure: env.lua resolves the owning mod from this frame
   local ok = pcall(function() m = require(name) end)
   return ok and m or nil
end

local function _counters()
   local V = _mod('patches.v616_encountermusic')
   local out = {}
   if V and type(V.counters) == 'table' then
      for k, v in pairs(V.counters) do out[k] = v end
   end
   return out, V
end

local function _env()
   local Sound = radiant.mods.require(CLASS)
   assert(type(Sound) == 'table', 'Sound class missing')
   local svc = stonehearth.sound
   assert(type(svc) == 'table' and type(svc._constants) == 'table', 'live Sound service missing')
   local K = svc._constants
   local orig = rawget(Sound, '_aoc_v616_orig')
   local slot = (type(orig) == 'table' and orig.slot)
      or (type(rawget(Sound, '__user_destroy')) == 'function' and '__user_destroy' or 'destroy')
   local env = { Sound = Sound, K = K, slot = slot, order = {}, lbl = {} }
   local kpl = K.music.combat.kingdoms and K.music.combat.kingdoms['stonehearth:kingdoms:ascendancy']
   local fixtures = {
      HUNT = K.music.firstbloom_egg_hunt,
      RAID = K.music.combat.special and K.music.combat.special.something_banging,
      KPL = kpl and kpl.combat_playlist,
      KILL = K.music.combat.kill_combat_music,
      M1 = { track = '' }, A1 = { track = '' }, C1 = { track = '' },
      M_OLD = { track = '' }, M_NEW = { track = '' }, A_OLD = { track = '' },
      KCLOCK = { track = '' }, KSERV = { track = '' },
   }
   env.fx = fixtures
   for name, v in pairs(fixtures) do env.lbl[v] = name end
   assert(fixtures.HUNT and fixtures.RAID and fixtures.KPL and fixtures.KILL, 'real sound constant fixtures missing')
   return env
end

local function _label(env, v)
   if v == nil then return 'nil' end
   return env.lbl[v] or 'other'
end

local function _obs(env, f)
   local g = f._screens.game_screen
   return { override = _label(env, f._combat_music_override), music = _label(env, g.music.encounter),
            ambient = _label(env, g.ambient.encounter), combat_ch = _label(env, g.music.combat),
            clock = _label(env, g.music.clock), server = _label(env, g.music.server) }
end

-- A disposable service instance on the live class; the overrides only count and delegate to the live slots.
local function _fake(env)
   local Sound, K = env.Sound, env.K
   local f = setmetatable({}, { __index = Sound })
   f._aoc_v616_cell = true
   f._log = SILENT
   f._constants = K
   f._current_music_info = {}
   f._screens = {}
   for screen in pairs(K.all_screens) do
      local ch = {}
      f._screens[screen] = ch
      for channel in pairs(K.all_channels) do ch[channel] = {} end
   end
   f._kingdom = 'stonehearth:kingdoms:ascendancy'
   f._is_in_combat, f._threat_level, f._combat_started = false, 0, false
   f._calls = { monitor = 0, combat = 0, enc_music = 0 }
   f._play_sound = function() end
   f._monitor_city_tier = function(self)
      self._calls.monitor = self._calls.monitor + 1
      env.order[#env.order + 1] = 'monitor'
   end
   f.recommend_combat_music = function(self, m)
      self._calls.combat = self._calls.combat + 1
      return Sound.recommend_combat_music(self, m)
   end
   f.recommend_game_music = function(self, req, ch, info)
      if req == 'encounter' and ch == 'music' then self._calls.enc_music = self._calls.enc_music + 1 end
      return Sound.recommend_game_music(self, req, ch, info)
   end
   f.set_soundtrack_override = function(self, v)
      env.order[#env.order + 1] = 'soundtrack'
      return Sound.set_soundtrack_override(self, v)
   end
   return f
end

local function _destroy(env, f)
   return env.Sound[env.slot](f)
end

---------------------------------------------------------------- synthetic GM datastore (luabind-shaped handles)
local TraceMT = {}
TraceMT.__index = {
   on_changed = function(self, fn) self.fn = fn; return self end,
   push_object_state = function(self)
      if self.probe then self.probe(self) end
      if self.fn then self.fn() end
      return self
   end,
   destroy = function(self)
      self.destroy_calls = self.destroy_calls + 1
      if self.fail > 0 then self.fail = self.fail - 1; error('v616 cell release fault', 0) end
      self.seq_ref.n = self.seq_ref.n + 1
      self.destroyed = self.seq_ref.n
   end,
}
TraceMT.__eq = function() error('v616 cell: two handles compared with ==', 0) end

local function _trace(env)
   env.seq.n = env.seq.n + 1
   return setmetatable({ fail = 0, destroy_calls = 0, created = env.seq.n, seq_ref = env.seq }, TraceMT)
end

local function _ds(env, em)
   local ds = { data = { encounter_music = em }, traces = {} }
   function ds:get_data() return self.data end
   function ds:trace()
      local t = _trace(env)
      t.probe = env.probe
      self.traces[#self.traces + 1] = t
      return t
   end
   function ds:set(em2)
      self.data = { encounter_music = em2 }
      for _, t in ipairs(self.traces) do
         if not t.destroyed and t.fn then t.fn() end
      end
   end
   return ds
end

local function _ready(env, f)
   local n0 = #env.rpcs
   f:on_server_ready()
   assert(#env.rpcs == n0 + 1, 'no GM rpc issued')
   return env.rpcs[#env.rpcs]
end

local function _resolve(p, ds) p.cb({ __self = ds }) end

local function _arm(out, name, fn)
   local ok, err = pcall(fn)
   if not ok then
      out['arm_err_' .. name] = tostring(err)
      out.arm_errors = (out.arm_errors or 0) + 1
   end
end

---------------------------------------------------------------- switch arms
local function _arms_posts(env, out)
   local X = env.fx
   _arm(out, 'hrh', function()
      local f, ds = _fake(env), _ds(env, nil)
      _resolve(_ready(env, f), ds)
      ds:set({ music = X.HUNT })
      ds:set({ combat = X.RAID })
      local a = _obs(env, f)
      ds:set({ music = X.HUNT })
      local b = _obs(env, f)
      out.hrh_raid_music, out.hrh_raid_override = a.music, a.override
      out.hrh_hunt_music, out.hrh_hunt_override = b.music, b.override
   end)
   _arm(out, 'co', function()
      local f, ds = _fake(env), _ds(env, nil)
      _resolve(_ready(env, f), ds)
      ds:set({ music = X.M1, ambient = X.A1 })
      ds:set({ combat = X.C1 })
      local o = _obs(env, f)
      out.co_music, out.co_ambient, out.co_override = o.music, o.ambient, o.override
   end)
   _arm(out, 'mo', function()
      local f, ds = _fake(env), _ds(env, nil)
      _resolve(_ready(env, f), ds)
      ds:set({ combat = X.C1 })
      ds:set({ music = X.M1 })
      local o = _obs(env, f)
      out.mo_override, out.mo_music = o.override, o.music
   end)
   _arm(out, 'em', function()
      local f, ds = _fake(env), _ds(env, nil)
      _resolve(_ready(env, f), ds)
      ds:set({ combat = X.C1, music = X.M1, ambient = X.A1 })
      ds:set({})
      local o = _obs(env, f)
      out.em_override, out.em_music, out.em_ambient = o.override, o.music, o.ambient
   end)
   _arm(out, 'nl', function()
      local f, ds = _fake(env), _ds(env, nil)
      _resolve(_ready(env, f), ds)
      ds:set({ combat = X.C1, music = X.M1, ambient = X.A1 })
      ds:set(nil)
      local o = _obs(env, f)
      out.nl_override, out.nl_music, out.nl_ambient = o.override, o.music, o.ambient
   end)
   _arm(out, 'id', function()
      local f, ds = _fake(env), _ds(env, nil)
      _resolve(_ready(env, f), ds)
      f:recommend_game_music('clock', 'music', X.KCLOCK)
      f:recommend_game_music('server', 'music', X.KSERV)
      local c0, m0 = f._calls.combat, f._calls.enc_music
      for _ = 1, 3 do ds:set({ music = X.M1 }) end
      local o = _obs(env, f)
      out.id_music, out.id_clock, out.id_server, out.id_override = o.music, o.clock, o.server, o.override
      out.id_combat_calls, out.id_enc_calls = f._calls.combat - c0, f._calls.enc_music - m0
   end)
end

local function _arms_thresholds(env, out)
   local X = env.fx
   _arm(out, 't11', function()
      local f, ds = _fake(env), _ds(env, nil)
      f._is_in_combat, f._threat_level, f._combat_started = true, 0.11, false
      _resolve(_ready(env, f), ds)
      ds:set({ combat = X.RAID })
      local a = _obs(env, f)
      ds:set({ music = X.HUNT })
      local b = _obs(env, f)
      out.t11_raid_combat, out.t11_hunt_combat, out.t11_hunt_override = a.combat_ch, b.combat_ch, b.override
   end)
   _arm(out, 't109', function()
      local f, ds = _fake(env), _ds(env, nil)
      f._is_in_combat, f._threat_level, f._combat_started = true, 0.109, false
      _resolve(_ready(env, f), ds)
      ds:set({ combat = X.RAID })
      ds:set({ music = X.HUNT })
      local o = _obs(env, f)
      out.t109_combat_ch, out.t109_override = o.combat_ch, o.override
      out.t109_v382_timer = f._sperf_v382_timer ~= nil
   end)
   _arm(out, 't109s', function()
      -- ACE's end branch on the first (nil) push: V-382 owns the fade timer; its callback reaches only this instance
      local f, ds = _fake(env), _ds(env, nil)
      f._is_in_combat, f._threat_level, f._combat_started = true, 0.109, true
      _resolve(_ready(env, f), ds)
      out.t109s_owned = f._sperf_v382_timer ~= nil
      out.t109s_combat_ch = _obs(env, f).combat_ch
   end)
end

local function _arms_lifecycle(env, out)
   local X = env.fx
   _arm(out, 're', function()
      local f, ds = _fake(env), _ds(env, nil)
      _resolve(_ready(env, f), ds)
      local fire = function() ds:set({ music = X.M_NEW }) end
      setmetatable(f._screens.game_screen.music, { __newindex = function(t, k, v)
         rawset(t, k, v)
         if k == 'encounter' and fire then local g = fire; fire = nil; g() end
      end })
      ds:set({ combat = X.C1, music = X.M_OLD, ambient = X.A_OLD })
      local o = _obs(env, f)
      out.re_override, out.re_music, out.re_ambient = o.override, o.music, o.ambient
   end)
   _arm(out, 'th', function()
      local f, ds = _fake(env), _ds(env, nil)
      _resolve(_ready(env, f), ds)
      setmetatable(f._screens.game_screen.ambient, { __newindex = function(t, k, v)
         if k == 'encounter' and v ~= nil then error('ambient sink fault', 0) end
         rawset(t, k, v)
      end })
      local c0, m0 = f._calls.combat, f._calls.enc_music
      local ok, err = pcall(function() ds:set({ music = X.M1, ambient = X.A1 }) end)
      out.th_ok, out.th_err = ok, tostring(err)
      out.th_music = _obs(env, f).music
      out.th_combat_calls, out.th_enc_calls = f._calls.combat - c0, f._calls.enc_music - m0
   end)
   _arm(out, 'late', function()
      local f, ds = _fake(env), _ds(env, nil)
      local p = _ready(env, f)
      _destroy(env, f)
      _resolve(p, ds)
      out.late_traces, out.late_field = #ds.traces, f._gm_data_trace ~= nil
   end)
   _arm(out, 'rr', function()
      local f, ds = _fake(env), _ds(env, nil)
      _resolve(_ready(env, f), ds)
      local t1 = ds.traces[#ds.traces]
      _resolve(_ready(env, f), ds)
      local t2 = ds.traces[#ds.traces]
      local m0 = f._calls.enc_music
      ds:set({ music = X.M1 })
      out.rr_traces, out.rr_t1_released = #ds.traces, t1.destroyed ~= nil
      out.rr_before = (t1.destroyed or math.huge) < t2.created
      out.rr_field_t2 = rawequal(f._gm_data_trace, t2)
      out.rr_deliveries = f._calls.enc_music - m0
   end)
   _arm(out, 'ooo', function()
      local f, ds = _fake(env), _ds(env, nil)
      local p1 = _ready(env, f)
      local p2 = _ready(env, f)
      _resolve(p2, ds)
      local newest = ds.traces[#ds.traces]
      _resolve(p1, ds)
      out.ooo_traces, out.ooo_newest = #ds.traces, rawequal(f._gm_data_trace, newest)
   end)
   _arm(out, 'd', function()
      local f, ds = _fake(env), _ds(env, nil)
      _resolve(_ready(env, f), ds)
      local t = ds.traces[#ds.traces]
      f._weather_service = 'cell'
      _destroy(env, f)
      local c0, m0 = f._calls.combat, f._calls.enc_music
      t.fn()
      out.d_calls, out.d_field = t.destroy_calls, f._gm_data_trace ~= nil
      out.d_stock_ran = f._weather_service == nil
      out.d_late = f._calls.combat - c0 + f._calls.enc_music - m0
   end)
   _arm(out, 'uo', function()
      local f, ds = _fake(env), _ds(env, nil)
      local foreign = _trace(env)
      local p = _ready(env, f)
      f._gm_data_trace = foreign
      _resolve(p, ds)
      out.uo_field_foreign, out.uo_traces = rawequal(f._gm_data_trace, foreign), #ds.traces
      _destroy(env, f)
      out.uo_foreign_calls = foreign.destroy_calls
   end)
end

local function _arms_owner(env, out, V)
   local X = env.fx
   _arm(out, 'pub', function()
      local f, ds = _fake(env), _ds(env, { music = X.M1 })
      local seen
      env.probe = function(t) seen = rawequal(f._gm_data_trace, t) end
      _resolve(_ready(env, f), ds)
      env.probe = nil
      out.pub_at_push = seen == true
      out.pub_music = _obs(env, f).music
   end)
   _arm(out, 'order', function()
      env.order = {}
      _ready(env, _fake(env))
      out.order = table.concat(env.order, ',')
   end)
   _arm(out, 'rt', function()
      -- a repeated readiness whose release of the previous trace fails
      local f, ds = _fake(env), _ds(env, nil)
      _resolve(_ready(env, f), ds)
      local t1 = ds.traces[1]
      t1.fail = 1
      _resolve(_ready(env, f), ds)
      out.rt_traces, out.rt_kept = #ds.traces, rawequal(f._gm_data_trace, t1)
      out.rt_t1_calls = t1.destroy_calls
      _resolve(_ready(env, f), ds)
      out.rt_after_traces, out.rt_after_released = #ds.traces, t1.destroyed ~= nil
   end)
   _arm(out, 'rf', function()
      -- a failing release at destroy: fix keeps it for the bounded retry; control's ACE destroy raises
      local f, ds = _fake(env), _ds(env, nil)
      _resolve(_ready(env, f), ds)
      local t = ds.traces[1]
      t.fail = 1
      f._weather_service = 'cell'
      local p0 = V and V.pending_count() or -1
      local ok, err = pcall(_destroy, env, f)
      out.rf_threw, out.rf_err = not ok, ok and '' or tostring(err)
      out.rf_pending_delta = V and (V.pending_count() - p0) or -1
      out.rf_retry_armed = V ~= nil and V.retry_armed() == true
      out.rf_calls, out.rf_stock_ran = t.destroy_calls, f._weather_service == nil
      out.rf_field = f._gm_data_trace ~= nil
      fx.rf = { trace = t, pending0 = p0 }
   end)
end

---------------------------------------------------------------- commands
function CELL.probe()
   local out = {}
   local Sound = radiant.mods.require(CLASS)
   local d = debug.getinfo(Sound.on_server_ready, 'S')
   out.ready_src = tostring(d and d.source or ''):gsub('\\', '/'):sub(-48)
   out.installed = rawget(Sound, '_aoc_v616') == true
   local orig = rawget(Sound, '_aoc_v616_orig')
   out.owner = type(orig) == 'table' and tostring(orig.owner) or 'none'
   out.v382 = rawget(Sound, '_sperf_v382') == true
   local svc = stonehearth.sound
   out.live_has_trace = svc ~= nil and svc._gm_data_trace ~= nil
   local c, V = _counters()
   local st = V and svc and V.state_of(svc)
   out.live_owned = st ~= nil and st.trace ~= nil and rawequal(st.trace, svc._gm_data_trace)
   out.live_gen = st and st.gen or -1
   out.live_req = st and st.req or -1
   for _, k in ipairs({ 'readies', 'rpc_done', 'rpc_stale', 'traces_created', 'callbacks', 'applied', 'delivered', 'cell_events', 'cell_revoked' }) do
      out['c_' .. k] = c[k] or -1
   end
   return out
end

function CELL.real_setup()
   local env = _env()
   env.rpcs = {}
   local c0 = _counters()
   local a = _fake(env)
   a:on_server_ready()   -- the live class and the real GameMaster RPC
   local b = _fake(env)
   b:on_server_ready()
   _destroy(env, b)      -- destroyed before its real answer can arrive
   fx.real = { env = env, a = a, b = b, c0 = c0 }
   return { order = table.concat(env.order, ','), a_monitor = a._calls.monitor, b_monitor = b._calls.monitor }
end

function CELL.real_state()
   local r = fx.real
   assert(r, 'real_setup first')
   fx.real = nil
   local out = {}
   local a, b, env = r.a, r.b, r.env
   local _, V = _counters()
   out.a_trace = a._gm_data_trace ~= nil
   local st = V and V.state_of(a)
   out.a_owned = st ~= nil and st.trace ~= nil and rawequal(st.trace, a._gm_data_trace)
   out.a_combat_calls, out.a_enc_calls = a._calls.combat, a._calls.enc_music
   local ok, err = pcall(_destroy, env, a)
   out.a_destroy_ok, out.a_destroy_err = ok, ok and '' or tostring(err)
   out.a_field_after = a._gm_data_trace ~= nil
   out.b_field = b._gm_data_trace ~= nil
   out.b_late_calls = b._calls.combat + b._calls.enc_music
   out.b_cleaned = false
   if b._gm_data_trace ~= nil then
      -- control: ACE allocated a real trace on the destroyed instance; release it so the boot ends clean
      local h = b._gm_data_trace
      local okc = pcall(function() h:destroy() end)
      if okc then b._gm_data_trace = nil end
      out.b_cleaned = okc
   end
   local c1 = _counters()
   for _, k in ipairs({ 'rpc_done', 'rpc_stale', 'traces_created', 'released', 'delivered' }) do
      out['d_' .. k] = (c1[k] or 0) - (r.c0[k] or 0)
   end
   return out
end

function CELL.switch()
   local env = _env()
   env.seq = { n = 0 }
   env.rpcs = {}
   local V = _mod('patches.v616_encountermusic')
   local V382 = _mod('patches.v382_combatmusic')
   local c0 = _counters()
   local out = { arm_errors = 0 }
   local saved = _radiant.call_obj
   _radiant.call_obj = function(name, method)
      env.order[#env.order + 1] = 'call_obj'
      local p = { name = name, method = method }
      function p:done(cb) self.cb = cb; return self end
      function p:fail() return self end
      env.rpcs[#env.rpcs + 1] = p
      return p
   end
   out.swapped = not rawequal(_radiant.call_obj, saved)
   local v382_cell = V382 and V382._cell_active
   if V then V._cell_active = true end
   if V382 then V382._cell_active = true end
   local ok, err = pcall(function()
      assert(out.swapped, '_radiant.call_obj could not be swapped')
      _arms_posts(env, out)
      _arms_thresholds(env, out)
      _arms_lifecycle(env, out)
      _arms_owner(env, out, V)
   end)
   _radiant.call_obj = saved
   if V then V._cell_active = false end
   if V382 then V382._cell_active = v382_cell end
   out.restored = rawequal(_radiant.call_obj, saved)
   out.run_ok, out.run_err = ok, ok and '' or tostring(err)
   local c1 = _counters()
   for _, k in ipairs({ 'superseded', 'cell_revoked', 'cell_events', 'delivered', 'revoked_music', 'revoked_combat',
                        'rpc_stale', 'traces_retired', 'retire_failed', 'refused_unowned', 'released', 'release_failed' }) do
      out['d_' .. k] = (c1[k] or 0) - (c0[k] or 0)
   end
   fx.c_switch = c1
   return out
end

function CELL.retry_state()
   local rf = fx.rf
   assert(rf, 'switch first')
   fx.rf = nil
   local c1, V = _counters()
   local c0 = fx.c_switch or {}
   return { rf_calls = rf.trace.destroy_calls, rf_released = rf.trace.destroyed ~= nil,
            rf_pending_back = V ~= nil and V.pending_count() == rf.pending0,
            rf_retry_armed = V ~= nil and V.retry_armed() == true,
            d_released_retry = (c1.released_retry or 0) - (c0.released_retry or 0) }
end

---------------------------------------------------------------- delivery probe (default composition, read-only)
local DELIVER_COUNTERS = { 'callbacks', 'applied', 'superseded', 'stale_callbacks', 'revoked_combat', 'revoked_music',
                           'revoked_ambient', 'cell_events', 'cell_revoked', 'delivered', 'rpc_done', 'traces_created' }

-- A remoted post is a copy of the server's table: name it by its track list.
local function _track_key(info)
   local t = type(info) == 'table' and info.track or nil
   if type(t) == 'string' then return t end
   if type(t) ~= 'table' then return nil end
   local parts = {}
   for i = 1, #t do parts[i] = tostring(t[i]) end
   return table.concat(parts, ',')
end

function CELL.deliver_probe()
   local Sound = radiant.mods.require(CLASS)
   assert(type(Sound) == 'table', 'Sound class missing')
   local svc = stonehearth.sound
   assert(type(svc) == 'table' and type(svc._constants) == 'table', 'live Sound service missing')
   local K = svc._constants
   local hunt = _track_key(K.music.firstbloom_egg_hunt)
   local raid = _track_key(K.music.combat.special and K.music.combat.special.something_banging)
   assert(hunt ~= nil and raid ~= nil and hunt ~= raid, 'fixture sound constants missing')
   local function name(v)
      if v == nil then return 'nil' end
      local key = _track_key(v)
      if key == hunt then return 'HUNT' end
      if key == raid then return 'RAID' end
      return 'other'
   end
   local c, V = _counters()
   local out = {}
   out.installed_n = rawget(Sound, '_aoc_v616') == true and 1 or 0
   local d = debug.getinfo(Sound.on_server_ready, 'S')
   out.ready_v616_n = tostring(d and d.source or ''):find('v616_encountermusic', 1, true) and 1 or 0
   out.module_n = V ~= nil and 1 or 0
   out.cell_active_n = (V ~= nil and V._cell_active == true) and 1 or 0
   out.cell_marked_n = rawget(svc, '_aoc_v616_cell') ~= nil and 1 or 0
   local st = V and V.state_of(svc)
   out.owned_n = (st ~= nil and st.trace ~= nil and rawequal(st.trace, svc._gm_data_trace)) and 1 or 0
   local g = svc._screens.game_screen
   out.override = name(svc._combat_music_override)
   out.enc_music = name(g.music.encounter)
   out.enc_ambient = name(g.ambient.encounter)
   out.combat_ch = name(g.music.combat)
   out.in_combat_n = svc._is_in_combat == true and 1 or 0
   out.threat = tonumber(svc._threat_level) or -1
   out.combat_started_n = svc._combat_started == true and 1 or 0
   for _, k in ipairs(DELIVER_COUNTERS) do out['c_' .. k] = tonumber(c[k]) or -1 end
   return out
end

function CELL.drive(cmd, arg)
   local fn = CELL[tostring(cmd)]
   assert(type(fn) == 'function' and cmd ~= 'drive', 'unknown command ' .. tostring(cmd))
   return fn(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 54d4b08a
