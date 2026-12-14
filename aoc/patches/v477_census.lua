--[[
   V-477 read-only census (gate v477_census, DEFAULT OFF; server; ACE; no product change, no receipt).

   ACE _try_spawn (monkey_patches/ace_trapping_grounds_component.lua:209-251) scans up to two radius-16 XZ cubes per
   attempt through the stock _location_is_clear_of_threats (components/trapping/trapping_grounds_component.lua:
   513-528). Every occupant visited goes through ACE _is_threatening_to_critter (ace :255-265), which reads
   stonehearth:job, the current job controller and is_trapper() before the stock predicate (:530-537) rejects
   invalid and non-AI occupants through the module global has_ai (:25-27, `~= nil`). For a valid non-AI occupant
   the job read is the work a reordered predicate would skip.

   Passive: pass-through wrappers on six class slots (the stock predicate under ACE is pinned, never wrapped). Each
   original runs exactly once with its own arguments, returns and errors (rethrown unchanged). Booked:
     grounds      distinct grounds seen by any wrapped slot; grounds_trapped: seen attempting with num_traps > 0
     attempts     _try_spawn calls, outcome read from the clear calls inside the attempt: no_type, no_trap (no
                  clear call), threat_trap, no_location, threat_spawn, spawned, err; att_us inclusive wall
     clears       _location_is_clear_of_threats calls: false results, errors, wall; clear_us_cal subtracts the
                  census's own clock and per-visit wrapper cost measured by calibrate()
     visits       predicate calls inside clears, classified read-only AFTER the clear returned: ai, nonai, invalid,
                  nonai_job (non-AI with a job component: the only shape a reorder changes), ai_trapper,
                  foreign_trapper_fn (a controller whose is_trapper is not one of the two pinned ACE bodies)
     ACE reads    job_reads = visits; ctrl_reads = visits with a job component; trap_calls = with a controller
     timers       _start_spawn_timer calls by cause: attempt, wilderness (ACE _update_wilderness_modifier),
                  add_trap, other
   Driven (selftest, booked under drv_* only): one clear through the live wrapped slot at a real site, and a bench
   that runs the UNWRAPPED ACE predicate against a reordered candidate on the real occupants of real sites (parity
   first, then ABBAABBA blocks with GC stopped): ns saved per non-AI visit and the N = 1/25/100 slope. The
   candidate exists only inside the bench; no slot ever runs it.
   Auto mode: SUMMARY every 60 s, FINAL at benchmark completion; with mods.aoc.v477_census_selftest=true also one selftest
   60 s after world ready and one at FINAL (opt-in: an unbounded bench stalled a large loaded save).
   Admission: ACE 0.9.6.22; the seven slots at their pinned spans and compiled-body hashes; not with mass_census.
]]

local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3

local V477 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v477census'))
local _installed, _live = false, false

local ACE_VERSION_LOCK = '0.9.6.22/0.9.6.22b'   -- lib/ace_version.lua decides
local TGP = 'stonehearth.components.trapping.trapping_grounds_component'
local SF = 'components/trapping/trapping_grounds_component.lua'
local AF = 'monkey_patches/ace_trapping_grounds_component.lua'
local THREAT_DISTANCE = 16   -- ace :219, the radius every clear call uses

local PINS = {
   _try_spawn = { AF, 209, 251, 'a52ba4f7:1385' },
   _is_threatening_to_critter = { AF, 255, 265, '27de3ce4:448' },
   _update_wilderness_modifier = { AF, 114, 133, '04f79040:920' },
   add_trap = { AF, 173, 176, '6b9b1b74:284' },
   _location_is_clear_of_threats = { SF, 513, 528, '56e27e22:816' },
   _ace_old__is_threatening_to_critter = { SF, 530, 537, 'd3835102:387' },
   _start_spawn_timer = { SF, 455, 466, '0ec04547:593' },
}
-- The two is_trapper bodies of the ACE composition; the fifth field is the constant each returns.
local TRAPPER_FNS = {
   { 'jobs/base_job.lua', 604, 606, '3e94ee5b:81', false },
   { 'monkey_patches/ace_trapper.lua', 6, 8, 'd6c00e63:81', true },
}
V477.PINS, V477.TRAPPER_FNS = PINS, TRAPPER_FNS

local NATURAL = { 'grounds', 'grounds_trapped', 'attempts', 'att_no_type', 'att_no_trap', 'att_threat_trap',
   'att_no_location', 'att_threat_spawn', 'att_spawned', 'att_err', 'att_us', 'clears', 'clears_false', 'clears_err',
   'clear_us', 'clear_visits', 'visits_max', 'direct_visits', 'ai', 'nonai', 'invalid', 'nonai_job', 'ai_trapper',
   'foreign_trapper_fn', 'ctrl_reads', 'trap_calls', 'timers', 't_attempt', 't_wilderness', 't_add_trap', 't_other' }
V477.NATURAL = NATURAL
local _c = { drv_clears = 0, drv_visits = 0, drv_false = 0, class_err = 0, err = 0, selftests = 0 }
for _, k in ipairs(NATURAL) do _c[k] = 0 end
V477.counters = _c
local _cal = { clock_ns = 0, wrap_ns = 0 }
V477.cal = _cal

function V477.body_hash(fn)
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

local function _matches(fn, p)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   if not (_ends_with_path(src, p[1]) and d.linedefined == p[2] and d.lastlinedefined == p[3]) then
      return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
   end
   local h, why = V477.body_hash(fn)
   if h ~= p[4] then return false, 'body ' .. tostring(h or why) .. ' pinned ' .. p[4] end
   return true
end
V477._matches = _matches

local function _now_us()
   local h = rawget(_G, '_host')
   if h and type(h.get_realtime_us) == 'function' then return h:get_realtime_us() end
   return radiant.get_realtime() * 1000000
end
V477._now_us = _now_us

------------------------------------------------------------------------------------------------------------------------
-- state
local _TG = nil          -- the live class
local _orig = {}         -- the pinned originals, captured at arm
local _frames = {}       -- open clear calls (innermost last)
local _att = {}          -- open attempts
local _cause = {}        -- open timer causes
local _driven = false    -- set only by drive_clear
local _grounds = setmetatable({}, { __mode = 'k' })
local _trapped = setmetatable({}, { __mode = 'k' })
local _tfn = setmetatable({}, { __mode = 'k' })   -- is_trapper function -> { known, value }
local _t_install, _g_install = 0, nil
V477._frames = _frames

local function _game_now()
   local ok, v = pcall(function() return stonehearth.calendar:get_elapsed_time() end)
   return (ok and tonumber(v)) or nil
end

local function _note_ground(self)
   if type(self) == 'table' and not _grounds[self] then
      _grounds[self] = true
      _c.grounds = _c.grounds + 1
   end
end

-- is_trapper identity of a controller without calling it: known (one of the pinned bodies) and its constant.
local function _trapper_fn(ctrl)
   local f = ctrl.is_trapper
   if type(f) ~= 'function' then return false, nil end
   local e = _tfn[f]
   if e == nil then
      e = { false, nil }
      for _, p in ipairs(TRAPPER_FNS) do
         if _matches(f, p) then e = { true, p[5] } break end
      end
      _tfn[f] = e
   end
   return e[1], e[2]
end

-- One visited occupant, read-only: the stock has_ai test (`~= nil`) and what ACE's job lines read.
local function _classify(e)
   if e == nil or not e:is_valid() then
      _c.invalid = _c.invalid + 1
      return
   end
   local ai = e:get_component('stonehearth:ai') ~= nil
   if ai then _c.ai = _c.ai + 1 else _c.nonai = _c.nonai + 1 end
   local job = e:get_component('stonehearth:job')
   if job then
      _c.ctrl_reads = _c.ctrl_reads + 1
      if not ai then _c.nonai_job = _c.nonai_job + 1 end
      local ctrl = job:get_curr_job_controller()
      if ctrl then
         _c.trap_calls = _c.trap_calls + 1
         local known, value = _trapper_fn(ctrl)
         if not known then
            _c.foreign_trapper_fn = _c.foreign_trapper_fn + 1
         elseif value and ai then
            _c.ai_trapper = _c.ai_trapper + 1
         end
      end
   end
end
V477._classify = _classify

local function _book_clear(fr, ok, value, dt)
   if fr.driven then
      _c.drv_clears = _c.drv_clears + 1
      _c.drv_visits = _c.drv_visits + fr.n
      if ok and value == false then _c.drv_false = _c.drv_false + 1 end
      return
   end
   _c.clears = _c.clears + 1
   _c.clear_us = _c.clear_us + dt
   _c.clear_visits = _c.clear_visits + fr.n
   if fr.n > _c.visits_max then _c.visits_max = fr.n end
   if not ok then
      _c.clears_err = _c.clears_err + 1
   elseif value == false then
      _c.clears_false = _c.clears_false + 1
   end
   local att = _att[#_att]
   if att then
      att.clears = att.clears + 1
      local r = 'err'
      if ok then r = value and true or false end
      if att.clears == 1 then att.r1 = r elseif att.clears == 2 then att.r2 = r end
   end
   for i = 1, fr.n do
      if not pcall(_classify, fr.list[i]) then _c.class_err = _c.class_err + 1 end
   end
end

local function _book_attempt(fr, ok, dt)
   _c.attempts = _c.attempts + 1
   _c.att_us = _c.att_us + dt
   if not ok then
      _c.att_err = _c.att_err + 1
   elseif fr.no_type then
      _c.att_no_type = _c.att_no_type + 1
   elseif fr.clears == 0 then
      _c.att_no_trap = _c.att_no_trap + 1
   elseif fr.clears == 1 then
      if fr.r1 == false then _c.att_threat_trap = _c.att_threat_trap + 1
      elseif fr.r1 == true then _c.att_no_location = _c.att_no_location + 1
      else _c.att_err = _c.att_err + 1 end
   else
      if fr.r2 == true then _c.att_spawned = _c.att_spawned + 1
      elseif fr.r2 == false then _c.att_threat_spawn = _c.att_threat_spawn + 1
      else _c.att_err = _c.att_err + 1 end
   end
end

local function _pre_attempt(self, fr)
   _note_ground(self)
   local sv = self._sv
   fr.no_type = not sv.trapping_grounds_type
   if (tonumber(sv.num_traps) or 0) > 0 and not _trapped[self] then
      _trapped[self] = true
      _c.grounds_trapped = _c.grounds_trapped + 1
   end
end

-- The predicate pass-through: one frame slot per visit, then a tail call into the original.
local function _pred_wrapper(orig)
   return function(self, other_entity)
      local fr = _frames[#_frames]
      if fr then
         local n = fr.n + 1
         fr.n = n
         fr.list[n] = other_entity
      else
         _c.direct_visits = _c.direct_visits + 1
      end
      return orig(self, other_entity)
   end
end
V477._pred_wrapper = _pred_wrapper

local function _with_cause(cause, orig, self, ...)
   _note_ground(self)
   _cause[#_cause + 1] = cause
   local depth = #_cause
   local r = { pcall(orig, self, ...) }
   _cause[depth] = nil
   if not r[1] then error(r[2], 0) end
   return unpack(r, 2, table.maxn(r))
end

local function _wrap(TG)
   TG._try_spawn = function(self, ...)
      local fr = { clears = 0, r1 = nil, r2 = nil, no_type = false }
      if not pcall(_pre_attempt, self, fr) then _c.err = _c.err + 1 end
      _att[#_att + 1] = fr
      local adepth = #_att
      _cause[#_cause + 1] = 'attempt'
      local cdepth = #_cause
      local t0 = _now_us()
      local r = { pcall(_orig._try_spawn, self, ...) }
      local dt = _now_us() - t0
      _cause[cdepth] = nil
      _att[adepth] = nil
      if not pcall(_book_attempt, fr, r[1], dt) then _c.err = _c.err + 1 end
      if not r[1] then error(r[2], 0) end
      return unpack(r, 2, table.maxn(r))
   end

   TG._location_is_clear_of_threats = function(self, ...)
      local fr = { n = 0, list = {}, driven = _driven }
      _frames[#_frames + 1] = fr
      local depth = #_frames
      local t0 = _now_us()
      local r = { pcall(_orig._location_is_clear_of_threats, self, ...) }
      local dt = _now_us() - t0
      _frames[depth] = nil
      if not pcall(_book_clear, fr, r[1], r[2], dt) then _c.err = _c.err + 1 end
      if not r[1] then error(r[2], 0) end
      return unpack(r, 2, table.maxn(r))
   end

   TG._is_threatening_to_critter = _pred_wrapper(_orig._is_threatening_to_critter)

   TG._start_spawn_timer = function(self, ...)
      _note_ground(self)
      local cause = _cause[#_cause] or 'other'
      _c.timers = _c.timers + 1
      _c['t_' .. cause] = _c['t_' .. cause] + 1
      return _orig._start_spawn_timer(self, ...)
   end

   TG._update_wilderness_modifier = function(self, ...)
      return _with_cause('wilderness', _orig._update_wilderness_modifier, self, ...)
   end

   TG.add_trap = function(self, ...)
      return _with_cause('add_trap', _orig.add_trap, self, ...)
   end
end

-- deps = { class = live TrappingGroundsComponent, version = ACE version string }
function V477.arm(deps)
   local TG = deps.class
   assert(require('lib.ace_version').known(deps.version, 'v477_census'), 'ACE ' .. tostring(deps.version) .. ' != locked ' .. ACE_VERSION_LOCK)
   assert(type(TG) == 'table', 'TrappingGroundsComponent missing')
   assert(rawget(TG, '_aoc_v477census') == nil, 'already installed')
   for name, p in pairs(PINS) do
      local ok, why = _matches(rawget(TG, name), p)
      assert(ok, name .. ' is not the pinned body: ' .. tostring(why))
   end
   for name in pairs(PINS) do _orig[name] = rawget(TG, name) end
   _wrap(TG)
   rawset(TG, '_aoc_v477census', true)
   _TG = TG
   _live = true
   _t_install = _now_us()
   _g_install = _game_now()
end

function V477.is_live() return _live end

------------------------------------------------------------------------------------------------------------------------
-- calibration: the cost of one clock read and of the predicate wrapper's own frame bookkeeping per visit
function V477.calibrate(n)
   n = math.max(100, tonumber(n) or 4000)
   local t0 = _now_us()
   for _ = 1, n do _now_us() end
   local clock_ns = 1000 * (_now_us() - t0) / n
   local noop = function() return false end
   local W = _pred_wrapper(noop)
   local fr = { n = 0, list = {} }
   _frames[#_frames + 1] = fr
   local depth = #_frames
   local okW, w_us, b_us = pcall(function()
      local a0 = _now_us()
      for i = 1, n do noop(nil, i) end
      local a1 = _now_us()
      for i = 1, n do W(nil, i) end
      local a2 = _now_us()
      return a2 - a1, a1 - a0
   end)
   _frames[depth] = nil
   _cal.clock_ns = math.max(0, clock_ns)
   _cal.wrap_ns = okW and math.max(0, 1000 * (w_us - b_us) / n) or 0
   return _cal.clock_ns, _cal.wrap_ns
end

------------------------------------------------------------------------------------------------------------------------
-- bench and driven clear
local function _cube(p, d)
   return Cube3(p):inflated(Point3(d, 0, d))
end

-- The reordered candidate: stock has_ai (`~= nil`) first, ACE's trapper test only for AI occupants. Invalid or nil
-- occupants delegate the complete ACE body.
local function _cand(self, e)
   if e == nil or not e:is_valid() then
      return _orig._is_threatening_to_critter(self, e)
   end
   if e:get_component('stonehearth:ai') == nil then
      return false
   end
   local job = e:get_component('stonehearth:job')
   if job then
      local ctrl = job:get_curr_job_controller()
      if ctrl and ctrl:is_trapper() then
         return false
      end
   end
   local pid = radiant.entities.get_player_id(e)
   return pid ~= 'critters' and pid ~= 'animals'
end
V477._cand = _cand

local function _cand_scan(self, location, d)
   for _, e in pairs(radiant.terrain.get_entities_in_cube(_cube(location, d))) do
      if _cand(self, e) then
         return false
      end
   end
   return true
end

-- A self whose predicate slot is the UNWRAPPED ACE body (the stock predicate below it); nothing is booked.
local function _quiet_self()
   local P = setmetatable({ _is_threatening_to_critter = _orig._is_threatening_to_critter }, { __index = _TG })
   return setmetatable({}, { __index = P })
end

local function _site_key(p) return string.format('%d,%d,%d', p.x, p.y, p.z) end

-- Real sites: armed traps of live grounds, else ground origins, else up to four player citizens.
function V477.find_sites(max)
   max = math.max(1, math.min(32, tonumber(max) or 16))
   local sites, grounds, armed = {}, 0, 0
   for _, e in pairs(_radiant.sim.get_all_entities()) do
      local tg = e:is_valid() and e:get_component('stonehearth:trapping_grounds')
      if tg then
         grounds = grounds + 1
         local any = false
         for _, trap in pairs((tg._sv and tg._sv.traps) or {}) do
            if trap and trap:is_valid() then
               local bt = trap:get_component('stonehearth:bait_trap')
               if bt and bt:is_armed() then
                  local p = radiant.entities.get_world_grid_location(trap)
                  if p then
                     sites[#sites + 1] = { p = p, kind = 'trap' }
                     armed, any = armed + 1, true
                  end
               end
            end
         end
         if not any then
            local p = radiant.entities.get_world_grid_location(e)
            if p then sites[#sites + 1] = { p = p, kind = 'ground' } end
         end
      end
   end
   if #sites == 0 then
      pcall(function()
         for _, c in stonehearth.population:get_population('player_1'):get_citizens():each() do
            local p = radiant.entities.get_world_grid_location(c)
            if p then sites[#sites + 1] = { p = p, kind = 'citizen' } end
            if #sites >= 4 then break end
         end
      end)
   end
   table.sort(sites, function(a, b)
      if a.kind ~= b.kind then return a.kind > b.kind end   -- trap, ground, citizen
      return _site_key(a.p) < _site_key(b.p)
   end)
   while #sites > max do sites[#sites] = nil end
   return sites, grounds, armed
end

local function _snap_natural()
   local s = {}
   for _, k in ipairs(NATURAL) do s[k] = _c[k] end
   return s
end

-- One clear call through the LIVE wrapped slot at a real site, booked under drv_* only; compared with the
-- unwrapped ACE scan at the same site.
function V477.drive_clear(p)
   assert(_live, 'census not live')
   local before, d0, v0 = _snap_natural(), _c.drv_clears, _c.drv_visits
   local live_self = setmetatable({}, { __index = _TG })
   _driven = true
   local ok, res = pcall(_TG._location_is_clear_of_threats, live_self, p, THREAT_DISTANCE)
   _driven = false
   local ok2, ref = pcall(_orig._location_is_clear_of_threats, _quiet_self(), p, THREAT_DISTANCE)
   local unchanged = true
   for k, v in pairs(_snap_natural()) do
      if before[k] ~= v then unchanged = false end
   end
   return { ok = ok, result = ok and res, ref = ok2 and ref, parity = (ok == ok2 and (not ok or res == ref)),
            drv_clears = _c.drv_clears - d0, drv_visits = _c.drv_visits - v0, natural_unchanged = unchanged,
            err = ok and '' or tostring(res) }
end

local function _same(okA, a, okB, b)
   if okA ~= okB then return false end
   if okA then return a == b end
   return true   -- both raised: the bench records it, the occupant leaves the timed lists
end

-- GC is held only for one timed block at a time (a whole-bench stop let a large save grow unchecked).
local function _abba(order, self, L, reps)
   local a_us, b_us, calls = 0, 0, 0
   for k = 1, #order do
      local fn = (order:sub(k, k) == 'A') and _orig._is_threatening_to_critter or _cand
      collectgarbage('stop')
      local t0 = _now_us()
      local okB, errB = pcall(function()
         for _ = 1, reps do
            for i = 1, #L do fn(self, L[i]) end
         end
      end)
      local dt = _now_us() - t0
      collectgarbage('restart')
      assert(okB, errB)
      if order:sub(k, k) == 'A' then a_us = a_us + dt; calls = calls + reps * #L else b_us = b_us + dt end
   end
   return a_us, b_us, calls
end

local function _cycle(pool, n)
   local out = {}
   for i = 1, n do out[i] = pool[((i - 1) % #pool) + 1] end
   return out
end

-- opts: { sites = { {p=Point3,kind=...}, ... } (else find_sites), reps = blocks' repeat count, max_occ = cap }
function V477.bench(opts)
   assert(_live, 'census not live')
   opts = opts or {}
   local reps = math.max(1, math.min(200, tonumber(opts.reps) or 10))
   local max_occ = math.max(1, math.min(4096, tonumber(opts.max_occ) or 48))
   local order = 'ABBAABBA'
   local sites = opts.sites or V477.find_sites(opts.max_sites)
   local self = _quiet_self()
   local out = { sites = #sites, occupants = 0, ai = 0, nonai = 0, invalid = 0, nonai_job = 0, mismatches = 0,
                 raised = 0, scan_mismatches = 0, reps = reps, a_us_nonai = 0, b_us_nonai = 0, calls_nonai = 0,
                 a_us_ai = 0, b_us_ai = 0, calls_ai = 0, a_ns_nonai = 0, delta_ns_nonai = 0, delta_ns_ai = 0,
                 slope1 = 0, slope25 = 0, slope100 = 0, timed_nonai = 0, timed_ai = 0, kinds = '' }
   local kinds = {}
   local seen, all = {}, {}
   for _, s in ipairs(sites) do
      kinds[s.kind] = (kinds[s.kind] or 0) + 1
      local ents = radiant.terrain.get_entities_in_cube(_cube(s.p, THREAT_DISTANCE))
      local ids = {}
      for id in pairs(ents) do ids[#ids + 1] = id end
      table.sort(ids, function(a, b) return tostring(a) < tostring(b) end)
      for _, id in ipairs(ids) do
         if not seen[id] and #all < max_occ then
            seen[id] = true
            all[#all + 1] = ents[id]
         end
      end
      local okA, rA = pcall(_orig._location_is_clear_of_threats, self, s.p, THREAT_DISTANCE)
      local okB, rB = pcall(_cand_scan, self, s.p, THREAT_DISTANCE)
      if not _same(okA, rA, okB, rB) then out.scan_mismatches = out.scan_mismatches + 1 end
   end
   local k = {}
   for name, v in pairs(kinds) do k[#k + 1] = name .. ':' .. v end
   table.sort(k)
   out.kinds = table.concat(k, ',')
   out.occupants = #all
   -- parity on every distinct occupant; only occupants both arms return on enter the timed lists
   local L_nonai, L_ai = {}, {}
   for _, e in ipairs(all) do
      local okA, a = pcall(_orig._is_threatening_to_critter, self, e)
      local okB, b = pcall(_cand, self, e)
      if not _same(okA, a, okB, b) then out.mismatches = out.mismatches + 1 end
      if not okA or not okB then
         out.raised = out.raised + 1
      else
         local okC, valid, ai, job = pcall(function()
            if not e:is_valid() then return false end
            return true, e:get_component('stonehearth:ai') ~= nil, e:get_component('stonehearth:job') ~= nil
         end)
         if okC and valid then
            if ai then
               out.ai = out.ai + 1
               L_ai[#L_ai + 1] = e
            else
               out.nonai = out.nonai + 1
               if job then out.nonai_job = out.nonai_job + 1 end
               L_nonai[#L_nonai + 1] = e
            end
         else
            out.invalid = out.invalid + 1
         end
      end
   end
   local okT, errT = pcall(function()
      if #L_nonai > 0 then
         out.a_us_nonai, out.b_us_nonai, out.calls_nonai = _abba(order, self, L_nonai, reps)
         out.a_ns_nonai = math.floor(1000 * out.a_us_nonai / out.calls_nonai + 0.5)
         out.delta_ns_nonai = math.floor(1000 * (out.a_us_nonai - out.b_us_nonai) / out.calls_nonai + 0.5)
         for _, n in ipairs({ 1, 25, 100 }) do
            local Ln = _cycle(L_nonai, n)
            local a, b, calls = _abba(order, self, Ln, math.max(1, math.floor(200 / n)))
            out['slope' .. n] = math.floor(1000 * (a - b) / calls + 0.5)
         end
         out.timed_nonai = 1
      end
      if #L_ai > 0 then
         out.a_us_ai, out.b_us_ai, out.calls_ai = _abba(order, self, L_ai, reps)
         out.delta_ns_ai = math.floor(1000 * (out.a_us_ai - out.b_us_ai) / out.calls_ai + 0.5)
         out.timed_ai = 1
      end
   end)
   assert(okT, errT)
   out.clock_ns = math.floor(_cal.clock_ns + 0.5)
   out.wrap_ns = math.floor(_cal.wrap_ns + 0.5)
   return out
end

function V477.selftest(tag)
   _c.selftests = _c.selftests + 1
   local okS, sites, grounds, armed = pcall(V477.find_sites, 16)
   if not okS then
      _c.err = _c.err + 1
      log:always('V477DRIVE %s ok=0 err=%s', tostring(tag), tostring(sites))
      return
   end
   if sites[1] then
      local okD, d = pcall(V477.drive_clear, sites[1].p)
      if okD then
         log:always('V477DRIVE %s ok=%d site=%s kind=%s result=%s ref=%s parity=%d drv_clears=%d drv_visits=%d natural_unchanged=%d err=%s',
            tostring(tag), d.ok and 1 or 0, _site_key(sites[1].p), sites[1].kind, tostring(d.result), tostring(d.ref),
            d.parity and 1 or 0, d.drv_clears, d.drv_visits, d.natural_unchanged and 1 or 0, d.err)
      else
         _c.err = _c.err + 1
         log:always('V477DRIVE %s ok=0 err=%s', tostring(tag), tostring(d))
      end
   else
      log:always('V477DRIVE %s ok=0 sites=0 err=no site', tostring(tag))
   end
   local okB, b = pcall(V477.bench, { sites = sites, reps = radiant.util.get_config('v477_census_bench_reps', 10) })
   if okB then
      log:always('V477BENCH %s grounds=%d armed=%d sites=%d kinds=%s occupants=%d ai=%d nonai=%d invalid=%d nonai_job=%d mismatches=%d raised=%d scan_mismatches=%d reps=%d timed_nonai=%d timed_ai=%d calls_nonai=%d a_ns_nonai=%d delta_ns_nonai=%d delta_ns_ai=%d slope1=%d slope25=%d slope100=%d clock_ns=%d wrap_ns=%d',
         tostring(tag), grounds, armed, b.sites, b.kinds, b.occupants, b.ai, b.nonai, b.invalid, b.nonai_job, b.mismatches,
         b.raised, b.scan_mismatches, b.reps, b.timed_nonai, b.timed_ai, b.calls_nonai, b.a_ns_nonai, b.delta_ns_nonai,
         b.delta_ns_ai, b.slope1, b.slope25, b.slope100, b.clock_ns, b.wrap_ns)
   else
      _c.err = _c.err + 1
      log:always('V477BENCH %s ok=0 err=%s', tostring(tag), tostring(b))
   end
end

------------------------------------------------------------------------------------------------------------------------
function V477.snapshot()
   local out = {}
   for k, v in pairs(_c) do out[k] = v end
   return out
end

function V477.clear_us_cal()
   return math.max(0, _c.clear_us - _c.clears * _cal.clock_ns / 1000 - _c.clear_visits * _cal.wrap_ns / 1000)
end

function V477.report(tag)
   local real_s = (_now_us() - _t_install) / 1000000
   local g = _game_now()
   local game_s = (g and _g_install) and (g - _g_install) or -1
   -- every key is unique in the row (the cell parses key=value pairs)
   log:always('V477CENSUS %s real_s=%d game_s=%d grounds=%d grounds_trapped=%d attempts=%d att_no_type=%d att_no_trap=%d att_threat_trap=%d att_no_location=%d att_threat_spawn=%d att_spawned=%d att_err=%d att_us=%d clears=%d clears_false=%d clears_err=%d clear_us=%d clear_us_cal=%d visits=%d visits_max=%d direct_visits=%d ai=%d nonai=%d invalid=%d nonai_job=%d ai_trapper=%d foreign_trapper_fn=%d job_reads=%d ctrl_reads=%d trap_calls=%d timers=%d t_attempt=%d t_wilderness=%d t_add_trap=%d t_other=%d drv_clears=%d drv_visits=%d clock_ns=%d wrap_ns=%d class_err=%d err=%d',
      tostring(tag), math.floor(real_s + 0.5), math.floor(game_s + 0.5), _c.grounds, _c.grounds_trapped, _c.attempts,
      _c.att_no_type, _c.att_no_trap, _c.att_threat_trap, _c.att_no_location, _c.att_threat_spawn, _c.att_spawned,
      _c.att_err, math.floor(_c.att_us + 0.5), _c.clears, _c.clears_false, _c.clears_err, math.floor(_c.clear_us + 0.5),
      math.floor(V477.clear_us_cal() + 0.5), _c.clear_visits, _c.visits_max, _c.direct_visits, _c.ai, _c.nonai,
      _c.invalid, _c.nonai_job, _c.ai_trapper, _c.foreign_trapper_fn, _c.clear_visits, _c.ctrl_reads, _c.trap_calls,
      _c.timers, _c.t_attempt, _c.t_wilderness, _c.t_add_trap, _c.t_other, _c.drv_clears, _c.drv_visits,
      math.floor(_cal.clock_ns + 0.5), math.floor(_cal.wrap_ns + 0.5), _c.class_err, _c.err)
end

function V477.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v477_census', false) ~= true then
      log:always('PATCH v477_census SKIPPED (default off; census only)')
      return
   end
   if radiant.util.get_config('mass_census', false) == true then
      log:always('PATCH v477_census SKIPPED (mass_census requested: it wraps _try_spawn and _is_threatening_to_critter)')
      return
   end
   local ok, err = pcall(function()
      assert(rawget(_G, 'stonehearth_ace'), 'ACE not present (vanilla mode)')
      local info = radiant.resources.load_json('/stonehearth_ace/version.json')
      V477.arm({ class = radiant.mods.require(TGP), version = info and tostring(info.version) })
   end)
   log:always('PATCH v477_census %s', ok and 'INSTALLED (read-only: trapping attempts, clear calls, occupant visits by AI/non-AI/job, spawn-timer causes; bench + driven clear booked apart; originals untouched)'
      or ('SKIPPED err=' .. tostring(err)))
   if not ok then return end
   pcall(V477.calibrate)
   pcall(function() require('lib.perf_counters').register('v477census', _c) end)
   -- The automatic selftest is opt-in: on a large loaded save it stalled the server for 15 s (R25, 2026-10-04). The
   -- natural rows alone bound the avoidable cost (it cannot exceed the calibrated clear wall).
   local selftest_on = radiant.util.get_config('v477_census_selftest', false) == true
   if not selftest_on then log:always('V477SELFTEST off (opt-in: mods.aoc.v477_census_selftest=true)') end
   local ticks, ready_tick, tested, done, interval = 0, nil, not selftest_on, false, nil
   interval = radiant.set_realtime_interval('aoc v477 census summary', 5000, function()
      if done then return end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if not ready_tick and sp and sp.world_ready == true then ready_tick = ticks end
      if not tested and not finished and ready_tick and ticks - ready_tick >= 12 then
         tested = true
         pcall(V477.selftest, 'world')
      end
      if finished then
         if selftest_on then pcall(V477.selftest, 'final') end
         pcall(V477.report, 'FINAL')
         done = true
         if interval then interval:destroy(); interval = nil end
      elseif ticks % 12 == 0 then
         pcall(V477.report, 'SUMMARY')
      end
   end)
end

return V477
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1c816b83
