--[[
   Hitch probe (diagnostic, gate res_probe, default off; server and client VMs). Microsecond wall clock
   (_host:get_realtime_us; radiant.get_realtime is frame-cached and cannot time work inside a tick) around:
     res:<fn>       the native resource entry points _radiant.res.load_json / load_manifest / apply_manifest /
                    remove_from_json_cache / convert_to_canonical_path (keyed by function and uri)
     create:<uri>   _radiant.sim.create_entity
     timers         radiant.gamestate.set_now (every game timer due this tick fires inside it)
     tm:<reason>    each timer callback, for every TimeTracker instance (game, realtime, calendar): non-persistent
                    callbacks are wrapped at set_timer; persistent timers (whose saved _fn must stay untouched)
                    are timed in the timer controller's fire, keyed by reason, or by the bound method's source
                    for timers restored from the save
     events         radiant.events._update (async deliveries + the game-loop event), split into
     async / gameloop / prune  its _fire_async_triggers / _trigger_gameloop / _prune_dead_listeners steps
     trig:<event>   radiant.events.trigger, inclusive of every listener (also ones registered before install)
     ev:<event>     each event listener registered through radiant.events.listen after install
     loop:<reason>  each radiant.on_game_loop listener registered after install
     ai:thread_loop _radiant.ai.LuaThread.loop, the AI thread scheduler behind 'thread poll' (when luabind lets the
                    static field be replaced)
     svc:calendar / svc:ai / rt:increment_now  the methods behind the 'calendar service poll', 'ai service poll' and
                    'fire realtime timers' game-loop listeners, which are registered before AOC loads
   GC atomic detector: around timers and each events step, and across every tick, a fresh table is held only through a
   weak-valued table. Only the collector's atomic phase clears it, so a cleared slot proves an atomic phase ran inside
   that span. TICK rows name those spans (gc=[...]) with the heap size before/after; RESPROBE GC rows summarize how
   many ticks, and how many long ticks, contained an atomic phase.
   Listener identity is preserved: a closure listener is re-registered as instance = the closure with one
   dispatcher per event, and a method listener's wrapper is cached per (method, event), so the stock
   (instance, fn) entry key -- and its de-duplication -- is the same for repeated registrations.
   A tick that starts >= 200 ms after the previous one (measured at set_now, the first Lua work of radiant.update)
   logs RESPROBE TICK with the finished tick's top buckets (buckets nest: timers and events contain their tm:/ev:
   children); a single call >= res_probe_ms (default 20) logs RESPROBE CALL with the callee's source and its
   two Lua callers. Rows are bounded (200 CALL, 60 TICK). Arguments, results and errors pass through.
]]

local ResProbe = {}
-- wrapper -> the native function it times, for the _radiant.res entry points this probe wrapped (weak keys)
ResProbe.res_originals = setmetatable({}, { __mode = 'k' })

local function _caller(level)
   local ok, info = pcall(debug.getinfo, level, 'Sl')
   if ok and info then
      return tostring(info.short_src) .. ':' .. tostring(info.currentline)
   end
   return '?'
end

local _labels = setmetatable({}, { __mode = 'k' })
local function _src_of(f)
   if type(f) ~= 'function' then
      return type(f)
   end
   local l = _labels[f]
   if l then
      return l
   end
   local ok, info = pcall(debug.getinfo, f, 'S')
   l = (ok and info) and (tostring(info.short_src) .. ':' .. tostring(info.linedefined)) or '?'
   _labels[f] = l
   return l
end

local function _fn_label(fn)
   if type(fn) == 'table' and fn.type == 'binding' then
      local ok, m = pcall(function() return fn.obj and fn.obj[fn.fn] end)
      return 'bind:' .. tostring(fn.fn) .. '@' .. _src_of(ok and m or nil)
   end
   return _src_of(fn)
end

--[[
   Split census (gate res_probe_heapsplit, default off; candidates/HEAP/HEAP_OWNERS.md H1/H3), server only. It starts
   at probe tick res_probe_heapsplit_at (default 600), never while the census above is pending or running.
     REACH  each of five roots is walked with its own seen set and stops at every other named root (package.loaded
            modules, top-level globals, members of radiant/stonehearth/stonehearth_ace), so a root's size does not
            depend on root order. ov_cal_* counts the tables the root shares with calendar's reach.
     SPLIT  each reached table is booked to its key path below the root, res_probe_heapsplit_depth levels deep (an
            _sv or __fields step does not consume a level; maps of more than 32 entries collapse string keys to '*',
            number keys are '#'). EDGE counts references from the reach to other named roots.
     typed  calendar timers (active = _sv._fn present, as TimerController:is_active) and alarms (dead = is_dead or no
            _fn, as CalendarAlarm:is_dead); per-player job recipe trees; started game-master encounters that no
            arc's running_encounters holds; catalog entries by shape.
   Walked data is only read through rawget/next/type/getmetatable (labels add debug.getinfo): no method, metamethod
   or native call. Work is sliced per tick (res_probe_heapsplit_ms, checked every 64 units; a unit is one table
   iteration or one classified entry); seen sets hold strong references until their phase ends.
]]
local HS = {}
local HS_ROOTS = { { 'stonehearth', 'calendar' }, { 'stonehearth', 'job' }, { 'stonehearth_ace', 'crafter_info' },
                   { 'stonehearth', 'game_master' }, { 'stonehearth', 'catalog' } }
local HS_CHECK = 64
local HS_MAX_LABELS = 4000
local HS_MAX_REASONS = 500

local function svget(t, k)
   if type(t) ~= 'table' then return nil end
   local v = rawget(t, k)
   if v == nil then
      local f = rawget(t, '__fields')   -- radiant sv_table layout (mods.radiant.use_sv_tables)
      if type(f) == 'table' then v = rawget(f, k) end
   end
   return v
end
local function sv_of(obj)
   return type(obj) == 'table' and rawget(obj, '_sv') or nil
end
-- the method a binding names, resolved through raw class slots only (unclasslib: metatable = class, bases via __index)
local function method_of(obj, name)
   if type(name) ~= 'string' then return nil end
   local m = rawget(obj, name)
   local c = getmetatable(obj)
   local hops = 0
   while m == nil and type(c) == 'table' and hops < 6 do
      hops = hops + 1
      m = rawget(c, name)
      if m == nil then
         local idx = rawget(c, '__index')
         if type(idx) == 'table' and idx ~= c then
            c = idx
         else
            local mt = getmetatable(c)
            local nidx = type(mt) == 'table' and rawget(mt, '__index') or nil
            c = (type(nidx) == 'table' and nidx ~= c) and nidx or nil
         end
      end
   end
   return m
end
local function bind_label(b)
   local name, obj = rawget(b, 'fn'), rawget(b, 'obj')
   local m = type(obj) == 'table' and method_of(obj, name) or nil
   return 'bind:' .. tostring(name) .. '@' .. (type(m) == 'function' and _src_of(m) or type(obj))
end
local function key_label(k, parent_cnt, collapse)
   local tk = type(k)
   if tk == 'string' then
      if parent_cnt > collapse then return '*' end
      return #k > 40 and (k:sub(1, 40) .. '~') or k
   elseif tk == 'number' then
      return '#'
   end
   return '<' .. tk .. '>'
end
local function horizon(h)
   if type(h) ~= 'number' then return 7 end
   if h < 0 then return 1 elseif h < 3600 then return 2 elseif h < 21600 then return 3
   elseif h < 86400 then return 4 elseif h < 604800 then return 5 end
   return 6
end
local function ranked(map, score)
   local arr = {}
   for name, s in next, map do arr[#arr + 1] = { name = name, s = s } end
   table.sort(arr, function(a, b)
      local x, y = score(a.s), score(b.s)
      if x ~= y then return x > y end
      return tostring(a.name) < tostring(b.name)
   end)
   return arr
end
local function bump(map, key, cap, i, n)
   if key == '__n' then key = '<__n>' end
   local s = map[key]
   if not s then
      if map.__n >= cap then key = '<overflow>'; s = map[key] end
      if not s then
         s = { 0, 0, 0 }
         map[key] = s
         map.__n = map.__n + 1
      end
   end
   s[i] = s[i] + (n or 1)
   return s
end
local function newmap() return { __n = 0 } end
local function each(map, f)
   for k, v in next, map do if k ~= '__n' then f(k, v) end end
end
local function ranked_map(map, score)
   local plain = {}
   each(map, function(k, v) plain[k] = v end)
   return ranked(plain, score)
end

-- every named root: the walks stop there (counted as an EDGE) instead of entering it
local function build_barrier()
   local b, n = {}, 0
   local function put(t, name)
      if not b[t] then n = n + 1 end
      b[t] = name
   end
   put(_G, '_G')
   local pkg = rawget(_G, 'package')
   if type(pkg) == 'table' then
      put(pkg, 'package')
      local pl = rawget(pkg, 'loaded')
      if type(pl) == 'table' then
         put(pl, 'package.loaded')
         for name, m in next, pl do
            if type(m) == 'table' and not b[m] then put(m, 'pkg:' .. tostring(name)) end
         end
      end
   end
   for k, v in next, _G do
      if type(v) == 'table' and v ~= _G then put(v, tostring(k)) end
   end
   for _, top in ipairs({ 'radiant', 'stonehearth', 'stonehearth_ace' }) do
      local v = rawget(_G, top)
      if type(v) == 'table' then
         for k2, v2 in next, v do
            if type(v2) == 'table' then put(v2, top .. '.' .. tostring(k2)) end
         end
      end
   end
   return b, n
end

-- one sliced depth-first walk; o: seen, root, depth, collapse, track (per-label stats), ov (set to intersect), all
-- (set for distinct counts), visit(t, entries)
local function W_new(S, o)
   return { seen = o.seen or {}, barrier = S.barrier, root = o.root, cap = S.cap, depth = o.depth or 0,
            collapse = o.collapse or 32, track = o.track, ov = o.ov, all = o.all, visit = o.visit,
            stack = {}, lab = {}, dep = {}, tables = 0, entries = 0, ov_t = 0, ov_e = 0, fresh = 0,
            edges = {}, labels = newmap() }
end
local function W_push(W, t, l, d)
   local i = #W.stack + 1
   W.stack[i], W.lab[i], W.dep[i] = t, l, d
end
local function W_child(W, v, l, d, kl, transparent)
   local b = W.barrier[v]
   if b and v ~= W.root then
      W.edges[b] = (W.edges[b] or 0) + 1
      return
   end
   if d < W.depth then
      W_push(W, v, (l == '') and kl or (l .. '.' .. kl), transparent and d or d + 1)
   else
      W_push(W, v, l, d)
   end
end
-- 'done', 'cap', or nil when the deadline passed
local function W_run(W, S, deadline)
   local stack, lab, dep, seen = W.stack, W.lab, W.dep, W.seen
   local ov, all, visit, track = W.ov, W.all, W.visit, W.track
   local n = 0
   while true do
      local top = #stack
      if top == 0 then
         S.units = S.units + n
         return 'done'
      end
      local t, l, d = stack[top], lab[top], dep[top]
      stack[top], lab[top], dep[top] = nil, nil, nil
      if not seen[t] then
         seen[t] = true
         local split = d < W.depth
         local cnt = 0
         if split then
            for _ in next, t do cnt = cnt + 1 end
         end
         local c = 0
         for k, v in next, t do
            c = c + 1
            if type(v) == 'table' and not seen[v] then
               W_child(W, v, l, d, split and key_label(k, cnt, W.collapse), k == '_sv' or k == '__fields')
            end
            if type(k) == 'table' and not seen[k] then
               W_child(W, k, l, d, '<key>', false)
            end
         end
         W.tables = W.tables + 1
         W.entries = W.entries + c
         if c > S.max_entries then S.max_entries = c end
         if ov and ov[t] then
            W.ov_t = W.ov_t + 1
            W.ov_e = W.ov_e + c
         end
         if all and not all[t] then
            all[t] = true
            W.fresh = W.fresh + 1
         end
         if track then
            local s = bump(W.labels, (l == '') and '(root)' or l, HS_MAX_LABELS, 1)
            s[2] = s[2] + c
         end
         if visit then visit(t, c) end
         if W.tables >= W.cap then
            S.units = S.units + n + 1
            return 'cap'
         end
      end
      n = n + 1
      if n % HS_CHECK == 0 and S.now() >= deadline then
         S.units = S.units + n
         return nil
      end
   end
end
local function W_edges(S, W, root_name)
   local arr = ranked(W.edges, function(x) return x end)
   for i = 1, math.min(8, #arr) do
      S.log:always('RESPROBE HSPLIT EDGE run=%d root=%s i=%d refs=%d to=%s', S.run, root_name, i, arr[i].s, arr[i].name)
   end
end

local function ph_prep(S)
   local nb
   S.barrier, nb = build_barrier()
   S.roots = {}
   local names = {}
   for i, r in ipairs(HS_ROOTS) do
      local top = rawget(_G, r[1])
      local t = type(top) == 'table' and rawget(top, r[2]) or nil
      S.roots[i] = { name = r[1] .. '.' .. r[2], t = type(t) == 'table' and t or nil }
      names[#names + 1] = S.roots[i].name .. (S.roots[i].t and '' or '(missing)')
   end
   S.log:always('RESPROBE HSPLIT START ctx=%s run=%d depth=%d budget_ms=%d cap=%d barriers=%d roots=%s', tostring(S.ctx), S.run,
      S.depth, S.ms, S.cap, nb, table.concat(names, ','))
   return true
end

-- game_master shapes seen during its reach: arcs (running_encounters) and encounter nodes (_info.type == 'encounter';
-- started = a node ctx exists, game_master_lib.create_context)
local function gm_visitor(S)
   local G = { arcs = 0, enc = {}, running = {} }
   S.gm = G
   return function(t)
      local sv = rawget(t, '_sv')
      if type(sv) ~= 'table' then return end
      local re = svget(sv, 'running_encounters')
      if type(re) == 'table' then
         G.arcs = G.arcs + 1
         for _, e in next, re do
            if type(e) == 'table' then G.running[e] = true end
         end
      end
      local info = svget(sv, '_info')
      if type(info) == 'table' and rawget(info, 'type') == 'encounter' then
         local c = svget(sv, 'ctx')
         G.enc[#G.enc + 1] = { t = t, started = c ~= nil, arc = type(c) == 'table' and svget(sv_of(c), 'arc') or nil }
      end
   end
end

local function ph_reach(i)
   return function(S, deadline)
      local r = S.roots[i]
      local W = S.cur
      if not W then
         if not r.t then
            S.log:always('RESPROBE HSPLIT REACH run=%d root=%s reason=missing tables=0 entries=0 ov_cal_tables=0 ov_cal_entries=0 labels=0',
               S.run, r.name)
            if i == #HS_ROOTS then S.cal_seen = nil end
            return true
         end
         W = W_new(S, { root = r.t, depth = S.depth, track = true, ov = (i > 1) and S.cal_seen or nil,
                        visit = (r.name == 'stonehearth.game_master') and gm_visitor(S) or nil })
         W_push(W, r.t, '', 0)
         S.cur = W
      end
      local res = W_run(W, S, deadline)
      if not res then return false end
      S.cur = nil
      r.res, r.tables = res, W.tables
      if i == 1 then
         S.cal_seen = W.seen
         W.ov_t, W.ov_e = W.tables, W.entries
      end
      S.log:always('RESPROBE HSPLIT REACH run=%d root=%s reason=%s tables=%d entries=%d ov_cal_tables=%d ov_cal_entries=%d labels=%d',
         S.run, r.name, res, W.tables, W.entries, W.ov_t, W.ov_e, W.labels.__n)
      local arr = ranked_map(W.labels, function(s) return s[1] end)
      local rest_t, rest_e = 0, 0
      for j, a in ipairs(arr) do
         if j <= 15 then
            S.log:always('RESPROBE HSPLIT SPLIT run=%d root=%s i=%d tables=%d entries=%d path=%s', S.run, r.name, j, a.s[1], a.s[2], a.name)
         else
            rest_t, rest_e = rest_t + a.s[1], rest_e + a.s[2]
         end
      end
      if #arr > 15 then
         S.log:always('RESPROBE HSPLIT SPLIT run=%d root=%s i=rest tables=%d entries=%d path=<rest:%d>', S.run, r.name, rest_t, rest_e, #arr - 15)
      end
      W_edges(S, W, r.name)
      if r.name == 'stonehearth.game_master' and S.gm then S.gm.reach, S.gm.res = W.tables, res end
      if i == #HS_ROOTS then S.cal_seen = nil end
      return true
   end
end

-- calendar: snapshot the TimeTracker bucket map (one table pass), then classify bucket by bucket
local function ph_cal_snap(S)
   local cal = S.roots[1].t
   local csv = sv_of(cal)
   local trsv = sv_of(svget(csv, '_time_tracker'))
   local buckets, now = svget(trsv, '_buckets'), svget(trsv, '_now')
   S.alarm_src = csv
   if type(buckets) ~= 'table' or type(now) ~= 'number' then
      S.log:always('RESPROBE HSPLIT CAL run=%d shape=unknown', S.run)
      return true
   end
   local arr = {}
   for _, b in next, buckets do arr[#arr + 1] = b end
   if #arr > S.max_entries then S.max_entries = #arr end
   S.units = S.units + #arr
   S.calx = { arr = arr, i = 0, now = now, seen = {}, buckets = #arr, bucket_tables = 0, entries = 0, hist = { 0, 0, 0, 0 },
              dead_only = 0, persistent = 0, active = 0, dead = 0, native = 0, other = 0, closures = 0, timer_tables = 0,
              timer_sv = 0, binding_tables = 0, args_tables = 0, empty_args = 0, hz = { active = { 0, 0, 0, 0, 0, 0, 0 },
              dead = { 0, 0, 0, 0, 0, 0, 0 } }, reasons = newmap(), owners = {}, owner_lab = {}, owner_timers = newmap() }
   return true
end
local function cal_entry(S, X, e)
   local te = type(e)
   if te == 'userdata' then
      X.native = X.native + 1
      return 'native'
   elseif te ~= 'table' then
      X.other = X.other + 1
      return 'other'
   end
   local seen = X.seen
   X.persistent = X.persistent + 1
   if not seen[e] then seen[e] = true; X.timer_tables = X.timer_tables + 1 end
   local sv = rawget(e, '_sv')
   if type(sv) == 'table' and not seen[sv] then seen[sv] = true; X.timer_sv = X.timer_sv + 1 end
   local fn, exp = svget(sv, '_fn'), svget(sv, '_expire_time')
   local state = (fn ~= nil) and 'active' or 'dead'
   local reason = S.reasons and S.reasons[e]
   if fn ~= nil then
      if type(fn) == 'table' and rawget(fn, 'type') == 'binding' then
         local lab = bind_label(fn)
         reason = reason or ('?' .. lab)
         if not seen[fn] then seen[fn] = true; X.binding_tables = X.binding_tables + 1 end
         local args = rawget(fn, 'args')
         if type(args) == 'table' and not seen[args] then
            seen[args] = true
            X.args_tables = X.args_tables + 1
            if next(args) == nil then X.empty_args = X.empty_args + 1 end
         end
         local obj = rawget(fn, 'obj')
         if type(obj) == 'table' then
            X.owners[#X.owners + 1] = obj
            X.owner_lab[#X.owner_lab + 1] = lab
            bump(X.owner_timers, lab, HS_MAX_LABELS, 1)
         end
      elseif type(fn) == 'table' then
         reason = reason or '?table_fn'
         X.owners[#X.owners + 1] = fn
         X.owner_lab[#X.owner_lab + 1] = 'table_fn'
         bump(X.owner_timers, 'table_fn', HS_MAX_LABELS, 1)
      else
         reason = reason or ('?fn@' .. _src_of(fn))
         X.closures = X.closures + 1
      end
      X.active = X.active + 1
   else
      reason = reason or '?dead'
      X.dead = X.dead + 1
   end
   local h = X.hz[state]
   local hi = horizon(type(exp) == 'number' and (exp - X.now) or nil)
   h[hi] = h[hi] + 1
   bump(X.reasons, reason, HS_MAX_REASONS, state == 'active' and 1 or 2)
   return state
end
local function ph_cal_scan(S, deadline)
   local X = S.calx
   if not X then return true end
   local n = 0
   while X.i < #X.arr do
      X.i = X.i + 1
      local b = X.arr[X.i]
      if type(b) == 'table' then
         if not X.seen[b] then X.seen[b] = true; X.bucket_tables = X.bucket_tables + 1 end
         local m, all_dead = 0, true
         for _, e in next, b do
            m = m + 1
            if cal_entry(S, X, e) ~= 'dead' then all_dead = false end
         end
         X.entries = X.entries + m
         local hb = (m <= 1) and 1 or (m <= 3) and 2 or (m <= 7) and 3 or 4
         X.hist[hb] = X.hist[hb] + 1
         if m > 0 and all_dead then X.dead_only = X.dead_only + 1 end
         if m > S.max_entries then S.max_entries = m end
         n = n + m + 1
      else
         n = n + 1
      end
      if n >= HS_CHECK then
         S.units = S.units + n
         n = 0
         if S.now() >= deadline then return false end
      end
   end
   S.units = S.units + n
   return true
end
-- the owner graphs behind bound timers: one walk sharing the bookkeeping seen set, first owner label wins
local function ph_cal_owners(S, deadline)
   local X = S.calx
   if not X then return true end
   local W = X.W
   if not W then
      W = W_new(S, { seen = X.seen, track = true })
      for i = #X.owners, 1, -1 do
         local o = X.owners[i]
         local b = S.barrier[o]
         if b then
            W.edges[b] = (W.edges[b] or 0) + 1
         else
            W_push(W, o, X.owner_lab[i], 0)
         end
      end
      X.W = W
   end
   local res = W_run(W, S, deadline)
   if not res then return false end
   local hz = function(s)
      return string.format('past=%d lt1h=%d 1-6h=%d 6-24h=%d 1-7d=%d gt7d=%d none=%d', s[1], s[2], s[3], s[4], s[5], s[6], s[7])
   end
   S.log:always('RESPROBE HSPLIT CAL run=%d now=%.0f buckets=%d bucket_entries=%d hist=1:%d,2-3:%d,4-7:%d,8+:%d dead_only_buckets=%d persistent=%d active=%d dead=%d native=%d other=%d closures=%d',
      S.run, X.now, X.buckets, X.entries, X.hist[1], X.hist[2], X.hist[3], X.hist[4], X.dead_only, X.persistent, X.active,
      X.dead, X.native, X.other, X.closures)
   S.log:always('RESPROBE HSPLIT CALH run=%d state=active %s', S.run, hz(X.hz.active))
   S.log:always('RESPROBE HSPLIT CALH run=%d state=dead %s', S.run, hz(X.hz.dead))
   local arr = ranked_map(X.reasons, function(s) return s[1] + s[2] end)
   local ra, rd = 0, 0
   for j, a in ipairs(arr) do
      if j <= 25 then
         S.log:always('RESPROBE HSPLIT CALR run=%d i=%d active=%d dead=%d reason=%s', S.run, j, a.s[1], a.s[2], a.name)
      else
         ra, rd = ra + a.s[1], rd + a.s[2]
      end
   end
   if #arr > 25 then
      S.log:always('RESPROBE HSPLIT CALR run=%d i=rest active=%d dead=%d reason=<rest:%d>', S.run, ra, rd, #arr - 25)
   end
   S.log:always('RESPROBE HSPLIT CALT run=%d bucket_tables=%d timer_tables=%d timer_sv_tables=%d binding_tables=%d args_tables=%d empty_args=%d owner_tables=%d owner_entries=%d walk=%s',
      S.run, X.bucket_tables, X.timer_tables, X.timer_sv, X.binding_tables, X.args_tables, X.empty_args, W.tables, W.entries, res)
   local owners = newmap()
   each(X.owner_timers, function(k, v) bump(owners, k, HS_MAX_LABELS * 2, 1, v[1]) end)
   each(W.labels, function(k, v) bump(owners, k, HS_MAX_LABELS * 2, 2, v[1]); bump(owners, k, HS_MAX_LABELS * 2, 3, v[2]) end)
   local oarr = ranked_map(owners, function(s) return s[2] end)
   for j = 1, math.min(12, #oarr) do
      local a = oarr[j]
      S.log:always('RESPROBE HSPLIT CALO run=%d i=%d timers=%d tables=%d entries=%d owner=%s', S.run, j, a.s[1], a.s[2], a.s[3], a.name)
   end
   W_edges(S, W, 'calendar.owners')
   S.calx = nil
   return true
end
local function ph_alarms(S)
   local csv = S.alarm_src
   local past, fut = svget(csv, '_past_alarms'), svget(csv, '_future_alarms')
   local function dead(a)
      local sv = sv_of(a)
      return svget(sv, 'is_dead') == true or svget(sv, '_fn') == nil
   end
   local p, pl, pd, pn = 0, 0, 0, 0
   if type(past) == 'table' then
      for _, a in next, past do
         p = p + 1
         if type(a) ~= 'table' then pn = pn + 1 elseif dead(a) then pd = pd + 1 else pl = pl + 1 end
      end
   end
   local heap = type(fut) == 'table' and rawget(fut, '_heap') or nil
   local h, hl, hd, hn = 0, 0, 0, 0
   if type(heap) == 'table' then
      for _, node in next, heap do
         h = h + 1
         local a = type(node) == 'table' and rawget(node, 'data') or nil
         if type(a) ~= 'table' then hn = hn + 1 elseif dead(a) then hd = hd + 1 else hl = hl + 1 end
      end
   end
   S.units = S.units + p + h
   if p > S.max_entries then S.max_entries = p end
   if h > S.max_entries then S.max_entries = h end
   S.log:always('RESPROBE HSPLIT ALARM run=%d shape=%s past=%d past_live=%d past_dead=%d past_naked=%d heap=%d heap_size=%s heap_live=%d heap_dead=%d heap_naked=%d',
      S.run, (type(past) == 'table' and type(heap) == 'table') and 'ok' or 'unknown', p, pl, pd, pn, h,
      tostring(type(fut) == 'table' and rawget(fut, 'size') or nil), hl, hd, hn)
   S.alarm_src = nil
   return true
end

-- job: one item per (player, job) holding a recipe tree (R-066 keeps a cut-over tree on _aoc_v210_tree)
local function ph_job_snap(S)
   local players = svget(sv_of(S.roots[2].t), 'players')
   if type(players) ~= 'table' then
      S.log:always('RESPROBE HSPLIT JOB run=%d shape=unknown', S.run)
      return true
   end
   local J = { items = {}, players = {}, i = 0, all = {} }
   local n = 0
   for pid, pj in next, players do
      local P = { pid = tostring(pid), jobs = 0, trees = 0, tables = 0, recipes = 0 }
      J.players[#J.players + 1] = P
      local jobs = svget(sv_of(pj), 'jobs')
      if type(jobs) == 'table' then
         for alias, ji in next, jobs do
            n = n + 1
            P.jobs = P.jobs + 1
            if type(ji) == 'table' then
               local tree = rawget(ji, '_aoc_v210_tree')
               if tree == nil then tree = svget(sv_of(ji), 'recipe_list') end
               if type(tree) == 'table' then J.items[#J.items + 1] = { P = P, alias = tostring(alias), tree = tree } end
            end
         end
      end
      n = n + 1
   end
   S.units = S.units + n
   S.jobx = J
   return true
end
local function ph_job_trees(S, deadline)
   local J = S.jobx
   if not J then return true end
   while true do
      if not J.W then
         J.i = J.i + 1
         local it = J.items[J.i]
         if not it then break end
         local rc = 0
         for _, cat in next, it.tree do
            local rs = type(cat) == 'table' and rawget(cat, 'recipes') or nil
            if type(rs) == 'table' then
               for _ in next, rs do rc = rc + 1 end
            end
         end
         it.recipes = rc
         J.W = W_new(S, { all = J.all })
         W_push(J.W, it.tree, '', 0)
      end
      local res = W_run(J.W, S, deadline)
      if not res then return false end
      local it = J.items[J.i]
      it.tables, it.fresh, it.res = J.W.tables, J.W.fresh, res
      J.W = nil
      if S.now() >= deadline then return false end
   end
   local trees, tt, fresh, rec, holders = 0, 0, 0, 0, 0
   local aliases = {}
   for _, it in ipairs(J.items) do
      trees, tt, fresh, rec = trees + 1, tt + it.tables, fresh + it.fresh, rec + it.recipes
      local P = it.P
      if P.trees == 0 then holders = holders + 1 end
      P.trees, P.tables, P.recipes = P.trees + 1, P.tables + it.tables, P.recipes + it.recipes
      local a = aliases[it.alias]
      if not a then
         a = { holders = 0, tmin = it.tables, tmax = it.tables, rmin = it.recipes, rmax = it.recipes }
         aliases[it.alias] = a
      end
      a.holders = a.holders + 1
      a.tmin, a.tmax = math.min(a.tmin, it.tables), math.max(a.tmax, it.tables)
      a.rmin, a.rmax = math.min(a.rmin, it.recipes), math.max(a.rmax, it.recipes)
   end
   S.log:always('RESPROBE HSPLIT JOB run=%d players=%d holders=%d trees=%d tree_tables=%d distinct_tables=%d recipes=%d',
      S.run, #J.players, holders, trees, tt, fresh, rec)
   local pm = {}
   for _, P in ipairs(J.players) do pm[P.pid] = P end
   local parr = ranked(pm, function(P) return P.tables end)
   for j = 1, math.min(16, #parr) do
      local P = parr[j].s
      S.log:always('RESPROBE HSPLIT JOBP run=%d i=%d jobs=%d trees=%d tables=%d recipes=%d player=%s', S.run, j, P.jobs, P.trees, P.tables, P.recipes, P.pid)
   end
   local aarr = ranked(aliases, function(a) return a.holders * 1e9 + a.tmax end)
   for j = 1, math.min(30, #aarr) do
      local a = aarr[j].s
      S.log:always('RESPROBE HSPLIT JOBA run=%d i=%d holders=%d tables_min=%d tables_max=%d recipes_min=%d recipes_max=%d alias=%s',
         S.run, j, a.holders, a.tmin, a.tmax, a.rmin, a.rmax, aarr[j].name)
   end
   S.jobx = nil
   return true
end

-- game_master: base = reach without entering stopped encounters; excl = what only stopped encounters add
local function ph_gm(S, deadline)
   local G = S.gm
   local gm = S.roots[4].t
   if not (G and gm) then
      S.log:always('RESPROBE HSPLIT GM run=%d shape=unknown', S.run)
      return true
   end
   if not G.stopped then
      G.stopped, G.n_run, G.n_unstarted, G.started = {}, 0, 0, 0
      G.per_arc = {}
      for _, e in ipairs(G.enc) do
         if e.started then
            G.started = G.started + 1
            local a = e.arc and G.per_arc[e.arc]
            if e.arc and not a then
               local asv = sv_of(e.arc)
               a = { name = tostring(svget(asv, 'name') or svget(asv, 'node_name') or '?'), running = 0, stopped = 0 }
               G.per_arc[e.arc] = a
            end
            if G.running[e.t] then
               G.n_run = G.n_run + 1
               if a then a.running = a.running + 1 end
            else
               G.stopped[#G.stopped + 1] = e.t
               if a then a.stopped = a.stopped + 1 end
            end
         else
            G.n_unstarted = G.n_unstarted + 1
         end
      end
      local seen = {}
      for _, s in ipairs(G.stopped) do seen[s] = true end
      G.W = W_new(S, { seen = seen, root = gm })
      W_push(G.W, gm, '', 0)
      G.phase = 'base'
   end
   local res = W_run(G.W, S, deadline)
   if not res then return false end
   if G.phase == 'base' then
      G.base, G.base_res = G.W.tables, res
      local seen = G.W.seen
      G.W = W_new(S, { seen = seen, root = gm })
      for i = #G.stopped, 1, -1 do
         seen[G.stopped[i]] = nil
         W_push(G.W, G.stopped[i], '', 0)
      end
      G.phase = 'excl'
      return ph_gm(S, deadline)
   end
   local excl, excl_e = G.W.tables, G.W.entries
   local check = (G.res ~= 'done' or G.base_res ~= 'done' or res ~= 'done') and 'cap'
      or ((G.base + excl == G.reach) and 'ok' or ('delta:' .. tostring(G.base + excl - G.reach)))
   S.log:always('RESPROBE HSPLIT GM run=%d arcs=%d encounters=%d started=%d running=%d stopped=%d unstarted=%d reach_tables=%d base_tables=%d stopped_excl_tables=%d stopped_excl_entries=%d check=%s',
      S.run, G.arcs, #G.enc, G.started, G.n_run, #G.stopped, G.n_unstarted, G.reach or 0, G.base, excl, excl_e, check)
   local arcs = {}
   for arc, a in next, G.per_arc do arcs[a.name .. '#' .. tostring(arc)] = a end
   local arr = ranked(arcs, function(a) return a.stopped * 1e6 + a.running end)
   for j = 1, math.min(10, #arr) do
      local a = arr[j].s
      S.log:always('RESPROBE HSPLIT GMARC run=%d i=%d running=%d stopped=%d arc=%s', S.run, j, a.running, a.stopped, a.name)
   end
   S.gm = nil
   return true
end

-- catalog: entries by shape (root: root_entity_uri is the entry itself; form: an iconic/ghost copy naming its root;
-- plain: no entity_forms). FIELD rows book each entry's tables to kind.<field>.
local function ph_cat_snap(S)
   local cat = S.roots[5].t
   local c = cat and (rawget(cat, '_catalog') or svget(sv_of(cat), '_catalog')) or nil
   if type(c) ~= 'table' then
      S.log:always('RESPROBE HSPLIT CAT run=%d shape=unknown', S.run)
      return true
   end
   local items, kinds = {}, {}
   for uri, cd in next, c do
      if type(cd) == 'table' then
         local r = rawget(cd, 'root_entity_uri')
         local kind = (r == uri) and 'root' or (r ~= nil) and 'form' or 'plain'
         items[#items + 1] = { cd, kind }
         kinds[kind] = (kinds[kind] or 0) + 1
      end
   end
   if #items > S.max_entries then S.max_entries = #items end
   S.units = S.units + #items
   S.catx = { items = items, kinds = kinds }
   return true
end
local function ph_cat_walk(S, deadline)
   local C = S.catx
   if not C then return true end
   if not C.W then
      C.W = W_new(S, { depth = 1, collapse = math.huge, track = true })
      for i = #C.items, 1, -1 do W_push(C.W, C.items[i][1], C.items[i][2], 0) end
   end
   local res = W_run(C.W, S, deadline)
   if not res then return false end
   local W = C.W
   S.log:always('RESPROBE HSPLIT CAT run=%d catalog_entries=%d tables=%d entries=%d walk=%s', S.run, #C.items, W.tables, W.entries, res)
   local per = {}
   each(W.labels, function(k, v)
      local kind = k:match('^[^.]+')
      local p = per[kind]
      if not p then p = { 0, 0 }; per[kind] = p end
      p[1], p[2] = p[1] + v[1], p[2] + v[2]
   end)
   for _, kind in ipairs({ 'root', 'form', 'plain' }) do
      local p = per[kind] or { 0, 0 }
      S.log:always('RESPROBE HSPLIT CATK run=%d kind=%s entries=%d tables=%d table_entries=%d', S.run, kind, C.kinds[kind] or 0, p[1], p[2])
   end
   local arr = ranked_map(W.labels, function(s) return s[1] end)
   for j = 1, math.min(15, #arr) do
      S.log:always('RESPROBE HSPLIT CATF run=%d i=%d tables=%d entries=%d field=%s', S.run, j, arr[j].s[1], arr[j].s[2], arr[j].name)
   end
   W_edges(S, W, 'catalog.entries')
   S.catx = nil
   return true
end

local function ph_done(S)
   local dt = S.now() - S.tick_t0
   if dt > S.max_tick_ms then S.max_tick_ms = dt end
   if S.units - S.tick_u0 > S.max_units then S.max_units = S.units - S.tick_u0 end
   S.log:always('RESPROBE HSPLIT DONE ctx=%s run=%d reason=complete ticks=%d wall_s=%.1f max_tick_ms=%.1f max_units_tick=%d max_table_entries=%d budget_ms=%d depth=%d kb=%.0f',
      tostring(S.ctx), S.run, S.ticks, (S.now() - S.t0) / 1000, S.max_tick_ms, S.max_units, S.max_entries, S.ms, S.depth, S.heap_kb())
   S.finished = true
   S.barrier, S.roots = nil, nil
   return true
end

function HS.start(cfg, env)
   local S = { run = cfg.runs, log = env.log, now = env.now_ms, heap_kb = env.heap_kb, ctx = env.ctx, reasons = env.reasons,
               ms = cfg.ms, depth = cfg.depth, cap = cfg.cap, units = 0, max_entries = 0, max_units = 0, max_tick_ms = 0,
               ticks = 0, pi = 1 }
   S.t0 = S.now()
   S.phases = { ph_prep }
   for i = 1, #HS_ROOTS do S.phases[#S.phases + 1] = ph_reach(i) end
   for _, p in ipairs({ ph_cal_snap, ph_cal_scan, ph_cal_owners, ph_alarms, ph_job_snap, ph_job_trees, ph_gm, ph_cat_snap,
                        ph_cat_walk, ph_done }) do
      S.phases[#S.phases + 1] = p
   end
   return S
end
-- one tick's slice; true when the run has finished
function HS.step(S)
   S.tick_t0 = S.now()
   S.tick_u0 = S.units
   local deadline = S.tick_t0 + S.ms
   S.ticks = S.ticks + 1
   while not S.finished do
      local ph = S.phases[S.pi]
      if not ph(S, deadline) then break end
      S.pi = S.pi + 1
      if S.finished or S.now() >= deadline then break end
   end
   if not S.finished then
      local dt = S.now() - S.tick_t0
      if dt > S.max_tick_ms then S.max_tick_ms = dt end
      if S.units - S.tick_u0 > S.max_units then S.max_units = S.units - S.tick_u0 end
   end
   return S.finished == true
end

function ResProbe.install(ctx)
   local flag = '__aoc_res_probe_' .. tostring(ctx)
   if rawget(_G, flag) then return end
   rawset(_G, flag, true)
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('resprobe'))
   if radiant.util.get_config('res_probe', false) ~= true then
      return
   end
   local host = rawget(_G, '_host')
   if not (host and type(host.get_realtime_us) == 'function') then
      log:always('RESPROBE SKIPPED ctx=%s (no microsecond clock)', tostring(ctx))
      return
   end
   local function now_ms() return host:get_realtime_us() / 1000 end
   local function heap_kb()
      local ok, kb = pcall(collectgarbage, 'count')
      return ok and kb or -1
   end
   local min_ms = tonumber(radiant.util.get_config('res_probe_ms', 20)) or 20
   -- control leg of the V-744 cell only: the former strong per-method cache
   local strong_cache = radiant.util.get_config('res_probe_strong_cache', false) == true
   local tick = {}
   local tick_gc = {}         -- spans of this tick that contained a GC atomic phase
   local call_rows, tick_rows, gc_rows = 0, 0, 0
   local ticks_seen = 0       -- CALL rows start after the load's first res_probe_call_after ticks (default 100)
   local call_after = tonumber(radiant.util.get_config('res_probe_call_after', 100)) or 100
   local WEAK_V = { __mode = 'v' }

   local function timed(key, fn, ...)
      local t0 = now_ms()
      local r = { pcall(fn, ...) }
      local ms = now_ms() - t0
      tick[key] = (tick[key] or 0) + ms
      if ms >= min_ms and call_rows < 300 and ticks_seen >= call_after then
         call_rows = call_rows + 1
         log:always('RESPROBE CALL ctx=%s key=%s ms=%.1f fn=%s from=%s < %s', tostring(ctx), key, ms, _src_of(fn), _caller(5), _caller(6))
      end
      if not r[1] then error(r[2], 0) end
      return unpack(r, 2, table.maxn(r))
   end
   -- the open radiant.events._update (see the wrapper below) and its top-level listener accounting
   local upd = { active = false, t0 = 0, gl_first = nil, s_update = nil, s_gameloop = nil, depth = 0, lis_ms = 0, calls = 0 }
   -- timed for event listeners: inside _update, a top-level call also books lis/calls and the gameloop split point
   local function timed_ev(key, fn, ...)
      local top = upd.active and upd.depth == 0
      if top and key == 'ev:radiant:gameloop' and upd.gl_first == nil then
         upd.gl_first = now_ms()
         if upd.s_update and upd.s_update[1] == nil then tick_gc[#tick_gc + 1] = 'update' end
         upd.s_gameloop = setmetatable({ {} }, WEAK_V)
      end
      upd.depth = upd.depth + 1
      local t0 = now_ms()
      local r = { pcall(fn, ...) }
      local ms = now_ms() - t0
      upd.depth = upd.depth - 1
      tick[key] = (tick[key] or 0) + ms
      if top then
         upd.lis_ms = upd.lis_ms + ms
         upd.calls = upd.calls + 1
      end
      if ms >= min_ms and call_rows < 300 and ticks_seen >= call_after then
         call_rows = call_rows + 1
         log:always('RESPROBE CALL ctx=%s key=%s ms=%.1f fn=%s from=%s < %s', tostring(ctx), key, ms, _src_of(fn), _caller(5), _caller(6))
      end
      if not r[1] then error(r[2], 0) end
      return unpack(r, 2, table.maxn(r))
   end
   -- timed, plus the atomic-phase sentinel around the span
   local function timed_gc(key, fn, ...)
      local s = setmetatable({ {} }, WEAK_V)
      local t0 = now_ms()
      local r = { pcall(fn, ...) }
      local ms = now_ms() - t0
      tick[key] = (tick[key] or 0) + ms
      if s[1] == nil then
         tick_gc[#tick_gc + 1] = string.format('%s:%.0f', key, ms)
      end
      if not r[1] then error(r[2], 0) end
      return unpack(r, 2, table.maxn(r))
   end

   local res = rawget(_G, '_radiant') and _radiant.res
   local wrapped = {}
   if type(res) == 'table' then
      for _, name in ipairs({ 'load_json', 'load_manifest', 'apply_manifest', 'remove_from_json_cache', 'convert_to_canonical_path' }) do
         local orig = res[name]
         if type(orig) == 'function' then
            res[name] = function(uri, ...) return timed('res:' .. name .. ' ' .. tostring(uri), orig, uri, ...) end
            ResProbe.res_originals[res[name]] = orig   -- exact owner proof for consumers that pin native entry points
            wrapped[#wrapped + 1] = name
         end
      end
   end
   local sim = rawget(_G, '_radiant') and _radiant.sim
   if type(sim) == 'table' and type(sim.create_entity) == 'function' then
      local orig = sim.create_entity
      sim.create_entity = function(uri, ...) return timed('create:' .. tostring(uri), orig, uri, ...) end
      wrapped[#wrapped + 1] = 'create_entity'
   end

   -- Timers. The TimeTracker class (unclasslib: an instance's metatable is its class) is reached from the game
   -- tracker at the first set_now, which on a load is radiant:init -- before any service restores its timers.
   local reasons = setmetatable({}, { __mode = 'k' })
   local fire_hooked, trackers_hooked = false, false
   local function hook_fire(C)
      if fire_hooked or type(C) ~= 'table' or type(rawget(C, 'fire')) ~= 'function' or type(rawget(C, 'is_active')) ~= 'function' then
         return
      end
      fire_hooked = true
      local orig_fire = rawget(C, 'fire')
      rawset(C, 'fire', function(self, ...)
         local key = reasons[self]
         if not key then
            local sv = rawget(self, '_sv')
            key = _fn_label(type(sv) == 'table' and rawget(sv, '_fn') or nil)
         end
         return timed('tm:' .. key, orig_fire, self, ...)
      end)
      log:always('RESPROBE TIMERS ctx=%s persistent fire hooked', tostring(ctx))
   end
   local function hook_trackers()
      trackers_hooked = true
      local sv = rawget(radiant, '_sv')
      local tr = type(sv) == 'table' and sv.game_state_time_tracker or nil
      local C = tr and getmetatable(tr)
      if type(C) ~= 'table' or type(rawget(C, 'set_timer')) ~= 'function' or type(rawget(C, 'set_now')) ~= 'function' then
         log:always('RESPROBE TIMERS SKIPPED ctx=%s (time tracker class shape)', tostring(ctx))
         return
      end
      local orig_set_timer = rawget(C, 'set_timer')
      rawset(C, 'set_timer', function(self, reason, duration, fn, repeating, persistent)
         if not persistent and type(fn) == 'function' then
            local key, f = 'tm:' .. tostring(reason), fn
            fn = function(...) return timed(key, f, ...) end
         end
         local timer = orig_set_timer(self, reason, duration, fn, repeating, persistent)
         if persistent and type(timer) == 'table' then
            reasons[timer] = tostring(reason)
            if not fire_hooked then hook_fire(getmetatable(timer)) end
         end
         return timer
      end)
      -- a persistent timer restored from the save gives the controller class before any new one is set
      local buckets = rawget(rawget(tr, '_sv') or {}, '_buckets')
      if type(buckets) == 'table' then
         for _, bucket in pairs(buckets) do
            for _, timer in ipairs(bucket) do
               if type(timer) == 'table' then
                  hook_fire(getmetatable(timer))
                  break
               end
            end
            if fire_hooked then break end
         end
      end
      -- 'fire realtime timers' (radiant.tick_realtime, registered before AOC loads) advances the realtime tracker here
      local orig_inc = rawget(C, 'increment_now')
      if type(orig_inc) == 'function' then
         rawset(C, 'increment_now', function(...) return timed_gc('rt:increment_now', orig_inc, ...) end)
      end
      log:always('RESPROBE TIMERS ctx=%s set_timer hooked fire_hooked=%s', tostring(ctx), tostring(fire_hooked))
   end

   -- Heap census (gate res_probe_heapwalk, default off): an incremental walk over every table reachable from
   -- package.loaded and _G, about 25 ms per tick, so the game keeps running. Lua 5.1's atomic phase re-traverses every
   -- weak table twice and every table written during marking once, so the largest weak tables and the modules owning
   -- most tables are what the census reports (RESPROBE HEAP rows). The walk holds strong references to what it has
   -- seen until it finishes; a node cap bounds that.
   ---@class ResProbeWalk
   ---@field roots table
   ---@field ri integer
   ---@field stack table
   ---@field paths table
   ---@field seen table
   ---@field nodes integer
   ---@field per table
   ---@field weak table
   ---@field t0 number
   ---@field cap integer
   ---@field cur string|nil
   ---@type ResProbeWalk|nil
   local walk = nil
   local function walk_start()
      local roots = {}
      local pl = rawget(_G, 'package') and package.loaded
      if type(pl) == 'table' then
         for name, m in pairs(pl) do
            if type(m) == 'table' and m ~= _G and m ~= rawget(_G, 'package') then roots[#roots + 1] = { name = tostring(name), t = m } end
         end
      end
      -- modules first (a table reachable from several is booked to the first in name order), _G last: _G reaches
      -- package.loaded, so walking it first would book every module to _G
      table.sort(roots, function(a, b) return a.name < b.name end)
      -- then the services/modules under the big globals one level down, then every top-level global table
      local sub, top = {}, {}
      local split = { stonehearth = true, stonehearth_ace = true, radiant = true }
      for k, v in pairs(_G) do
         if type(v) == 'table' and v ~= _G and v ~= rawget(_G, 'package') then
            if split[k] then
               for k2, v2 in pairs(v) do
                  if type(v2) == 'table' then sub[#sub + 1] = { name = tostring(k) .. '.' .. tostring(k2), t = v2 } end
               end
            end
            top[#top + 1] = { name = tostring(k), t = v }
         end
      end
      table.sort(sub, function(a, b) return a.name < b.name end)
      table.sort(top, function(a, b) return a.name < b.name end)
      for _, r in ipairs(sub) do roots[#roots + 1] = r end
      for _, r in ipairs(top) do roots[#roots + 1] = r end
      roots[#roots + 1] = { name = '_G', t = _G }
      walk = { roots = roots, ri = 0, stack = {}, paths = {}, seen = {}, nodes = 0, per = {}, weak = {}, t0 = now_ms(), cap = 5000000 }
      log:always('RESPROBE HEAP START ctx=%s roots=%d', tostring(ctx), #roots)
   end
   local function walk_finish(reason)
      local per = {}
      for name, c in pairs(walk.per) do per[#per + 1] = { name = name, tables = c.tables, entries = c.entries } end
      table.sort(per, function(a, b) return a.tables > b.tables end)
      for i = 1, math.min(20, #per) do
         log:always('RESPROBE HEAP ROOT %d %s tables=%d entries=%d', i, per[i].name, per[i].tables, per[i].entries)
      end
      table.sort(walk.weak, function(a, b) return a.n > b.n end)
      local wn, we = 0, 0
      for _, w in ipairs(walk.weak) do wn = wn + 1; we = we + w.n end
      for i = 1, math.min(20, #walk.weak) do
         local w = walk.weak[i]
         log:always('RESPROBE HEAP WEAK %d n=%d mode=%s path=%s', i, w.n, w.mode, w.path)
      end
      log:always('RESPROBE HEAP DONE ctx=%s reason=%s nodes=%d weak_tables=%d weak_entries=%d wall_s=%.0f kb=%.0f', tostring(ctx), reason,
         walk.nodes, wn, we, (now_ms() - walk.t0) / 1000, heap_kb())
      walk = nil
   end
   local function walk_step(budget_ms)
      ---@type ResProbeWalk
      local w = walk
      local t_end = now_ms() + budget_ms
      local seen, stack, paths = w.seen, w.stack, w.paths
      local n = 0
      while true do
         if #stack == 0 then
            w.ri = w.ri + 1
            local r = w.roots[w.ri]
            if not r then return walk_finish('complete') end
            if not seen[r.t] then
               stack[1], paths[1] = r.t, r.name
               w.cur = r.name
               w.per[r.name] = w.per[r.name] or { tables = 0, entries = 0 }
            end
         else
            local t = stack[#stack]
            local p = paths[#paths]
            stack[#stack], paths[#paths] = nil, nil
            if not seen[t] then
               seen[t] = true
               w.nodes = w.nodes + 1
               local c = w.per[w.cur]
               local mt = getmetatable(t)
               local mode = type(mt) == 'table' and rawget(mt, '__mode') or nil
               local cnt = 0
               for k, v in next, t do
                  cnt = cnt + 1
                  if type(v) == 'table' and not seen[v] then
                     stack[#stack + 1] = v
                     paths[#paths + 1] = #p < 100 and (p .. '.' .. tostring(k)) or p
                  end
                  if type(k) == 'table' and not seen[k] then
                     stack[#stack + 1] = k
                     paths[#paths + 1] = #p < 100 and (p .. '.<key>') or p
                  end
               end
               c.tables = c.tables + 1
               c.entries = c.entries + cnt
               if mode then w.weak[#w.weak + 1] = { n = cnt, mode = tostring(mode), path = p } end
               if w.nodes >= w.cap then return walk_finish('node cap') end
            end
         end
         n = n + 1
         if n % 256 == 0 and now_ms() >= t_end then return end
      end
   end
   local heapwalk_at = radiant.util.get_config('res_probe_heapwalk', false) == true and 600 or nil
   -- split census (HS above): run 1 at res_probe_heapsplit_at, optional run 2 at res_probe_heapsplit_again
   local split_cfg, hsplit = nil, nil
   if radiant.util.get_config('res_probe_heapsplit', false) == true then
      local function num(key, default, lo, hi)
         local v = tonumber(radiant.util.get_config(key, default)) or default
         return math.max(lo, math.min(hi, v))
      end
      split_cfg = { at = num('res_probe_heapsplit_at', 600, 0, 1e9), again = num('res_probe_heapsplit_again', 0, 0, 1e9),
                    ms = num('res_probe_heapsplit_ms', 25, 1, 50), depth = math.floor(num('res_probe_heapsplit_depth', 2, 1, 6)),
                    cap = num('res_probe_heapsplit_cap', 2000000, 1000, 1e8), runs = 0 }
   end

   -- Game-loop listeners registered before AOC loads cannot be wrapped, but the service methods they call are looked
   -- up at every call: 'calendar service poll' -> CalendarService:_on_event_loop, 'ai service poll' ->
   -- AiService:_on_game_loop. Hooked once the services exist (tick 50), on their classes.
   local services_hooked = false
   local function hook_services()
      services_hooked = true
      local done = {}
      for svc_name, method in pairs({ calendar = '_on_event_loop', ai = '_on_game_loop' }) do
         local ok = pcall(function()
            local svc = stonehearth[svc_name]
            local C = svc and getmetatable(svc)
            local orig_m = type(C) == 'table' and rawget(C, method)
            assert(type(orig_m) == 'function', 'shape')
            rawset(C, method, function(...) return timed_gc('svc:' .. svc_name, orig_m, ...) end)
         end)
         done[#done + 1] = svc_name .. '=' .. tostring(ok)
      end
      log:always('RESPROBE SERVICES ctx=%s %s', tostring(ctx), table.concat(done, ' '))
   end

   -- set_now is the first Lua work of every tick (radiant.update): the previous tick -- its timers, events, listeners
   -- and the native work between -- is complete here, so its row is written before this tick starts.
   local last = now_ms()
   local tick_sentinel = setmetatable({ {} }, WEAK_V)
   local kb0 = heap_kb()
   local stats = { ticks = 0, atomic = 0, long = 0, long_atomic = 0, n_async = 0, long_async = 0 }
   local n_async = 0
   local function close_tick()
      local t = now_ms()
      local dt = t - last
      last = t
      ticks_seen = ticks_seen + 1
      local atomic = tick_sentinel[1] == nil
      local kb1 = heap_kb()
      stats.ticks = stats.ticks + 1
      if atomic then stats.atomic = stats.atomic + 1 end
      if dt >= 200 then
         stats.long = stats.long + 1
         stats.long_async = stats.long_async + n_async
         if atomic then stats.long_atomic = stats.long_atomic + 1 end
      end
      if dt >= 200 and tick_rows < 60 then
         tick_rows = tick_rows + 1
         local arr = {}
         for k, ms in pairs(tick) do arr[#arr + 1] = { k = k, ms = ms } end
         table.sort(arr, function(x, y) return x.ms > y.ms end)
         local parts = {}
         for i = 1, math.min(12, #arr) do parts[#parts + 1] = string.format('%s=%.0f', arr[i].k, arr[i].ms) end
         log:always('RESPROBE TICK ctx=%s dt_ms=%d atomic=%s gc=[%s] kb=%.0f->%.0f upd=%.0f glwin=%.0f lis=%.0f calls=%d top=[%s]', tostring(ctx), dt,
            tostring(atomic), table.concat(tick_gc, ','), kb0, kb1, tick['events:update'] or 0, tick['events:gameloop'] or 0,
            upd.lis_ms, upd.calls, table.concat(parts, ' | '))
      end
      if stats.ticks % 600 == 0 and gc_rows < 40 then
         gc_rows = gc_rows + 1
         log:always('RESPROBE GC ctx=%s ticks=%d atomic=%d long=%d long_atomic=%d long_async_avg=%.0f kb=%.0f', tostring(ctx),
            stats.ticks, stats.atomic, stats.long, stats.long_atomic, stats.long_async / math.max(1, stats.long), kb1)
      end
      tick = {}
      tick_gc = {}
      n_async = 0
      upd.lis_ms = 0
      upd.calls = 0
      kb0 = kb1
      tick_sentinel = setmetatable({ {} }, WEAK_V)
   end
   if type(radiant.gamestate) == 'table' and type(radiant.gamestate.set_now) == 'function' then
      local orig = radiant.gamestate.set_now
      radiant.gamestate.set_now = function(...)
         if not trackers_hooked then hook_trackers() end
         close_tick()
         if not services_hooked and ticks_seen >= 50 and ctx == 'server' then hook_services() end
         if heapwalk_at and ticks_seen >= heapwalk_at and ctx == 'server' then
            heapwalk_at = nil
            walk_start()
         end
         if split_cfg and split_cfg.at and not hsplit and not walk and not heapwalk_at and ctx == 'server' and ticks_seen >= split_cfg.at then
            split_cfg.runs = split_cfg.runs + 1
            split_cfg.at = (split_cfg.runs == 1 and split_cfg.again > 0) and split_cfg.again or nil
            hsplit = HS.start(split_cfg, { log = log, now_ms = now_ms, heap_kb = heap_kb, ctx = ctx, reasons = reasons })
         end
         if walk then
            local ok, err = pcall(walk_step, 25)
            if not ok then
               log:always('RESPROBE HEAP FAIL ctx=%s err=%s', tostring(ctx), tostring(err))
               walk = nil
            end
         end
         if hsplit then
            local ok, done = pcall(HS.step, hsplit)
            if not ok then
               log:always('RESPROBE HSPLIT FAIL ctx=%s run=%d err=%s', tostring(ctx), hsplit.run, tostring(done))
               hsplit = nil
            elseif done then
               hsplit = nil
            end
         end
         return timed_gc('timers', orig, ...)
      end
      wrapped[#wrapped + 1] = 'set_now'
   end
   local ev = radiant.events
   if type(ev) == 'table' and type(ev._update) == 'function' then
      local orig = ev._update
      -- Under mods.radiant.use_cpp_events (the default) _update is the native event_manager:update (async deliveries,
      -- pruning) followed by a native radiant:gameloop trigger; neither step is reachable from Lua. The split is the
      -- first wrapped gameloop callback: events:update until then, events:gameloop after. lis/calls count the
      -- top-level wrapped listener time and calls inside _update, so the rest of each part is native or unwrapped.
      ev._update = function(...)
         upd.t0 = now_ms()
         upd.gl_first = nil
         upd.active = true
         upd.s_update = setmetatable({ {} }, WEAK_V)
         upd.s_gameloop = nil
         local r = { pcall(orig, ...) }
         local t1 = now_ms()
         upd.active = false
         local split = upd.gl_first or t1
         tick.events = (tick.events or 0) + (t1 - upd.t0)
         tick['events:update'] = (tick['events:update'] or 0) + (split - upd.t0)
         tick['events:gameloop'] = (tick['events:gameloop'] or 0) + (t1 - split)
         if upd.gl_first == nil then
            if upd.s_update[1] == nil then tick_gc[#tick_gc + 1] = 'update' end
         elseif upd.s_gameloop and upd.s_gameloop[1] == nil then
            tick_gc[#tick_gc + 1] = 'gameloop'
         end
         if not r[1] then error(r[2], 0) end
         return unpack(r, 2, table.maxn(r))
      end
      wrapped[#wrapped + 1] = '_update'
      -- the stock _update calls its steps through the module table, so the steps are wrapped there
      for key, name in pairs({ async = '_fire_async_triggers', gameloop = '_trigger_gameloop', prune = '_prune_dead_listeners' }) do
         local step = ev[name]
         if type(step) == 'function' then
            if key == 'async' then
               ev[name] = function(...)
                  local q = rawget(ev, '_async_triggers')
                  n_async = n_async + (type(q) == 'table' and #q or 0)
                  return timed_gc(key, step, ...)
               end
            else
               ev[name] = function(...) return timed_gc(key, step, ...) end
            end
            wrapped[#wrapped + 1] = name
         end
      end
   end
   if type(ev) == 'table' and type(ev.trigger) == 'function' then
      local orig_trigger = ev.trigger
      ev.trigger = function(object, event, ...) return timed('trig:' .. tostring(event), orig_trigger, object, event, ...) end
      wrapped[#wrapped + 1] = 'trigger'
   end
   if type(ev) == 'table' and type(ev.listen) == 'function' then
      local orig_listen = ev.listen
      local dispatch = {}                                   -- event -> function(cb, ...) for closure listeners
      local methods = setmetatable({}, { __mode = 'k' })    -- method -> event -> wrapper
      ev.listen = function(object, event, a, b, ...)
         local key = 'ev:' .. tostring(event)
         if type(a) == 'function' and b == nil then
            local d = dispatch[key]
            if not d then
               d = function(cb, ...) return timed_ev(key, cb, ...) end
               dispatch[key] = d
            end
            return orig_listen(object, event, a, d, ...)
         elseif type(b) == 'function' then
            local per = methods[b]
            if not per then
               -- weak values (V-744): the native registry holds each registered wrapper strongly, so identity holds
               -- while any registration owns it; after the last retirement the wrapper and its method can be collected
               per = strong_cache and {} or setmetatable({}, { __mode = 'v' })
               methods[b] = per
            end
            local w = per[key]
            if not w then
               local m = b
               w = function(...) return timed_ev(key, m, ...) end
               per[key] = w
            end
            return orig_listen(object, event, a, w, ...)
         end
         return orig_listen(object, event, a, b, ...)
      end
      wrapped[#wrapped + 1] = 'listen'
   end
   if type(radiant.on_game_loop) == 'function' then
      local orig_loop = radiant.on_game_loop
      radiant.on_game_loop = function(reason, cb, ...)
         if type(cb) == 'function' then
            local key = 'loop:' .. tostring(reason)
            local f = cb
            return orig_loop(reason, function(...) return timed(key, f, ...) end, ...)
         end
         return orig_loop(reason, cb, ...)
      end
      wrapped[#wrapped + 1] = 'on_game_loop'
   end

   -- The AI thread scheduler: threads_service registers 'thread poll' (Thread.loop()) before AOC loads, so its listener
   -- is never wrapped; Thread.loop is looked up on the native class at every call, so the static field is wrapped
   -- instead when luabind allows it (ai:thread_loop, with its own atomic-phase sentinel).
   local LT = rawget(_G, '_radiant') and _radiant.ai and _radiant.ai.LuaThread
   if LT then
      local ok, err = pcall(function()
         local orig_loop = LT.loop
         assert(type(orig_loop) == 'function', 'LuaThread.loop missing')
         LT.loop = function(...) return timed_gc('ai:thread_loop', orig_loop, ...) end
         assert(LT.loop ~= orig_loop, 'assignment had no effect')
      end)
      if ok then
         wrapped[#wrapped + 1] = 'LuaThread.loop'
      else
         log:always('RESPROBE THREADS SKIPPED ctx=%s err=%s', tostring(ctx), tostring(err))
      end
   end

   log:always('RESPROBE INSTALLED ctx=%s wrapped=%s min_ms=%s clock=realtime_us', tostring(ctx), table.concat(wrapped, ','), tostring(min_ms))
end

return ResProbe
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file d9cba8d5
