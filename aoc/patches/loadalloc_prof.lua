--[[
   Load-peak probe (research only; a test module by name, so it is never read in a player's game; gate
   mods.aoc.loadalloc_prof=true; both VMs). The engine's script_host suspends the Lua GC from "Loading save" until
   after "finished loading game", apart from one full collection when the datastores are restored, so everything the
   load allocates after that collection is still in the heap at radiant:game_loaded. Logs the VM's Lua heap at install
   and at radiant:game_loaded, and there asks the engine for its Lua memory profile (radiant:write_lua_memory_profile,
   which writes lua_memory_profile_<vm>.txt in the game folder) through _radiant.call.

   Hold (gate loadalloc_hold, server only): at radiant:game_loaded the probe writes saved_objects/aoc/loadprof_hold.json
   with the address of a coroutine's lua_State (its l_G is this VM's global state) and then spins, reading
   saved_objects/aoc/loadprof_release.json every ~50 ms, until that file names the same address (or about eight minutes
   passed), so an outside reader can count the heap while the load's garbage is still in it. The spin allocates only the
   small decoded flag of each read.

   Count (gate loadalloc_count, server): from the install during the load until radiant:game_loaded, counts require
   calls that miss package.loaded (by module name), debug.getinfo calls (by calling function), logger creations, event
   triggers (by event name) and the calls of listeners registered in that window (by the listener's source line). The
   engine's event manager makes two C closures per listener call and radiant's require one getinfo table per miss; the
   load's garbage holds millions of both. The wrappers keep every caller's stack depth (tail calls into Lua; getinfo's
   level shifted by one), map one listener function to one wrapper (so duplicate checks still see one function), and
   are removed at game_loaded, where the counts are written to saved_objects/aoc/loadprof_counts.json.

   Collect (gate loadalloc_gc=<MB>, server; Alviun 2026-11-27: «mät 177 MB skräp vid laddtoppen»): from the install
   until radiant:game_loaded every event trigger compares the Lua heap with its size after the last collection and,
   when it grew by the given MB, orders a full collection. collectgarbage('collect') runs although the engine holds
   the collector suspended (its full collection never reads the suspension flag). 0 only tracks the peak, so a
   baseline start carries the same wrappers. One summary row at game_loaded: collections, MB freed, time spent, peak.
]]

local P = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('loadprof'))
local _installed = false
local _count

local function _site(o_getinfo, f)
   local info = o_getinfo(f, 'S')
   return (info and info.short_src or '?') .. ':' .. tostring(info and info.linedefined or 0)
end

local function _count_start()
   local C = { req = {}, req_site = {}, req_miss = 0, gi = {}, gi_n = 0, trig = {}, trig_n = 0, lis = {}, lis_n = 0,
               reg = {}, reg_n = 0, logger_n = 0, modname_other = 0 }
   local o_getinfo, o_getlocal = debug.getinfo, debug.getlocal
   local o_require, o_modname = require, __get_current_module_name
   local ev, lg = radiant.events, radiant.log
   local o_logger = lg.create_logger
   local o = { trigger = ev.trigger, trigger_async = ev.trigger_async, listen = ev.listen, listen_once = ev.listen_once }
   local wrapped_of = setmetatable({}, { __mode = 'k' })
   C.restore = function()
      debug.getinfo = o_getinfo
      if o_modname then __get_current_module_name = o_modname end
      ev.trigger, ev.trigger_async, ev.listen, ev.listen_once = o.trigger, o.trigger_async, o.listen, o.listen_once
      C.on = false
   end
   C.o_getinfo = o_getinfo
   C.on = true
   -- Lua 5.1 counts a tail call as a stack level, so no wrapper may sit between radiant's require (or create_logger)
   -- and its caller. Both ask __get_current_module_name for the module three levels up; this wrapper names who asked
   -- (require's first local is the module name) and passes the depth on one deeper.
   if type(o_modname) == 'function' then
      __get_current_module_name = function(depth)
         local fi = o_getinfo(2, 'f')
         local caller = fi and fi.func
         if caller == o_require then
            local _, s = o_getlocal(2, 1)
            local k = type(s) == 'string' and s or '?'
            C.req_miss = C.req_miss + 1
            C.req[k] = (C.req[k] or 0) + 1
            -- who called require (V-1391): level 3 from here is require's caller
            local ci = o_getinfo(3, 'Sl')
            local site = k .. ' @ ' .. (ci and (tostring(ci.short_src) .. ':' .. tostring(ci.currentline)) or '?')
            C.req_site[site] = (C.req_site[site] or 0) + 1
         elseif caller == o_logger then
            C.logger_n = C.logger_n + 1
         else
            C.modname_other = C.modname_other + 1
         end
         local r = o_modname(type(depth) == 'number' and depth + 1 or depth)
         return r
      end
   end
   debug.getinfo = function(a, ...)
      C.gi_n = C.gi_n + 1
      local fi = o_getinfo(2, 'f')
      local f = fi and fi.func
      if f then C.gi[f] = (C.gi[f] or 0) + 1 end
      if type(a) == 'number' then return o_getinfo(a + 1, ...) end   -- a C callee keeps this frame on the stack
      return o_getinfo(a, ...)
   end
   local function trig(name, prefix)
      return function(obj, event, ...)
         C.trig_n = C.trig_n + 1
         local k = prefix .. (type(event) == 'string' and event or '?')
         C.trig[k] = (C.trig[k] or 0) + 1
         return o[name](obj, event, ...)
      end
   end
   ev.trigger = trig('trigger', '')
   ev.trigger_async = trig('trigger_async', 'async ')
   local function listen(name)
      return function(...)
         local n = select('#', ...)
         local args = { ... }
         local idx = (n >= 4 and type(args[4]) == 'function') and 4 or (type(args[3]) == 'function' and 3) or nil
         if not idx then return o[name](...) end
         local fn = args[idx]
         local w = wrapped_of[fn]
         if not w then
            local site = _site(o_getinfo, fn)
            w = function(...)
               if C.on then
                  C.lis_n = C.lis_n + 1
                  C.lis[site] = (C.lis[site] or 0) + 1
               end
               return fn(...)
            end
            wrapped_of[fn] = w
         end
         C.reg_n = C.reg_n + 1
         local rk = (type(args[2]) == 'string' and args[2] or '?') .. ' @ ' .. _site(o_getinfo, fn)
         C.reg[rk] = (C.reg[rk] or 0) + 1
         args[idx] = w
         return o[name](unpack(args, 1, n))
      end
   end
   ev.listen = listen('listen')
   ev.listen_once = listen('listen_once')
   return C
end

local function _top(t, n, keyfn)
   local rows = {}
   for k, v in pairs(t) do rows[#rows + 1] = { k = keyfn and keyfn(k) or tostring(k), n = v } end
   table.sort(rows, function(a, b) return a.n > b.n end)
   local out = {}
   -- rows as text: the engine's JSON writer turns a table with a field n into an array
   for i = 1, math.min(n, #rows) do out[i] = string.format('%d %s', rows[i].n, rows[i].k) end
   return out, #rows
end

local function _count_report(C, heap_kb)
   C.restore()
   local gi_named = {}
   for f, v in pairs(C.gi) do
      local s = _site(C.o_getinfo, f)
      gi_named[s] = (gi_named[s] or 0) + v
   end
   local r = { heap_kb = math.floor(heap_kb), req_miss = C.req_miss, gi_n = C.gi_n, logger_n = C.logger_n,
               modname_other = C.modname_other, trig_n = C.trig_n, lis_n = C.lis_n, reg_n = C.reg_n }
   local kinds
   r.req, kinds = _top(C.req, 60); r.req_kinds = kinds
   r.req_site, r.req_site_kinds = _top(C.req_site, 80)
   r.gi, kinds = _top(gi_named, 40); r.gi_kinds = kinds
   r.trig, kinds = _top(C.trig, 80); r.trig_kinds = kinds
   r.lis, kinds = _top(C.lis, 80); r.lis_kinds = kinds
   r.reg, kinds = _top(C.reg, 60); r.reg_kinds = kinds
   local okw = pcall(function() radiant.mods.write_object('loadprof_counts', r) end)
   log:always('LOADPROF server COUNT done heap_kb=%d require_miss=%d getinfo=%d loggers=%d modname_other=%d triggers=%d listener_calls=%d listens=%d written=%s',
              r.heap_kb, r.req_miss, r.gi_n, r.logger_n, r.modname_other, r.trig_n, r.lis_n, r.reg_n, tostring(okw))
   for _, sec in ipairs({ 'lis', 'trig', 'req', 'gi', 'reg' }) do
      for i = 1, math.min(15, #r[sec]) do log:always('LOADPROF server COUNT %s %s', sec, r[sec][i]) end
   end
end

local function _read_release()
   local o = radiant.mods.read_object('loadprof_release')   -- not a tail call: the mod is named from this frame
   return o
end

local function _hold(heap_kb)
   local co = coroutine.create(function() end)
   local L = tostring(co):match('(%x+)$')
   local okw = pcall(function()
      radiant.mods.write_object('loadprof_hold', { hold = true, L = L, heap_kb = math.floor(heap_kb) })
   end)
   log:always('LOADPROF server HOLD L=%s heap_kb=%d flag_written=%s', tostring(L), math.floor(heap_kb), tostring(okw))
   local reads, released = 0, false
   while okw and reads < 30000 do
      for _ = 1, 3000000 do end
      reads = reads + 1
      local ok, o = pcall(_read_release)
      if ok and type(o) == 'table' and o.release == true and o.L == L then released = true; break end
   end
   log:always('LOADPROF server RELEASED released=%s reads=%d heap_kb=%d', tostring(released), reads,
              math.floor(collectgarbage('count')))
   return co
end

local _gc

local function _gc_start(step_mb)
   local ev = radiant.events
   local o_trigger, o_async = ev.trigger, ev.trigger_async
   local cg = collectgarbage
   local step_kb = step_mb * 1024
   local function now()
      local ok, t = pcall(function() return _host:get_realtime() end)
      return ok and type(t) == 'number' and t or 0
   end
   local G = { step_mb = step_mb, n = 0, freed_kb = 0, spent = 0, checks = 0, peak_kb = cg('count'), last_kb = cg('count'),
               t0 = now() }
   local function check()
      G.checks = G.checks + 1
      local kb = cg('count')
      if kb > G.peak_kb then G.peak_kb = kb end
      if step_kb > 0 and kb - G.last_kb >= step_kb then
         local t0 = now()
         cg('collect')
         local after = cg('count')
         G.spent = G.spent + (now() - t0)
         G.n = G.n + 1
         G.freed_kb = G.freed_kb + (kb - after)
         G.last_kb = after
      end
   end
   ev.trigger = function(obj, event, ...) check(); return o_trigger(obj, event, ...) end
   ev.trigger_async = function(obj, event, ...) check(); return o_async(obj, event, ...) end
   G.now = now
   G.restore = function() ev.trigger, ev.trigger_async = o_trigger, o_async end
   return G
end

function P.install(ctx)
   if _installed then return end
   _installed = true
   if radiant.util.get_config('loadalloc_prof', false) ~= true then return end
   local h0 = collectgarbage('count')
   log:always('LOADPROF %s install heap_kb=%d', tostring(ctx), math.floor(h0))
   local hold = ctx == 'server' and radiant.util.get_config('loadalloc_hold', false) == true
   local count = ctx == 'server' and radiant.util.get_config('loadalloc_count', false) == true
   radiant.events.listen(radiant, 'radiant:game_loaded', function()
      local h1 = collectgarbage('count')
      if _gc then
         local g = _gc
         _gc = nil
         g.restore()
         log:always('LOADPROF server GC step_mb=%d collections=%d freed_mb=%d spent_ms=%d checks=%d peak_kb=%d loaded_kb=%d window_s=%d',
                    g.step_mb, g.n, math.floor(g.freed_kb / 1024), math.floor(g.spent * 1000), g.checks,
                    math.floor(math.max(g.peak_kb, h1)), math.floor(h1), math.floor(g.now() - g.t0))
         return
      end
      if _count then
         _count_report(_count, h1)
         _count = nil
         return
      end
      if hold then
         _hold(h1)
         return
      end
      local ok, res = pcall(function()
         local r = _radiant.call('radiant:write_lua_memory_profile')
         return r
      end)
      local h2 = collectgarbage('count')
      log:always('LOADPROF %s game_loaded heap_kb=%d call_ok=%s res=%s after_call_kb=%d', tostring(ctx), math.floor(h1),
                 tostring(ok), tostring(res), math.floor(h2))
   end)
   if count then _count = _count_start() end
   local step = ctx == 'server' and tonumber(radiant.util.get_config('loadalloc_gc', -1)) or -1
   if step >= 0 and not _count then _gc = _gc_start(step) end
end

return P
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 4a652c9d
