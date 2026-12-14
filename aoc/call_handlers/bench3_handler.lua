--[[
   Benchmark v3 RPC (routes aoc:bench3_server and aoc:bench3_client; gate mods.aoc.bench3). Commands:
     list                    registered scenarios of this VM as "name:kind:group:ops;..." plus pack load failures
     run   { name, reps, warmup }   one sync scenario, synchronously; returns its summary
     run_all { only, skip, reps }   every sync scenario (only = comma names, skip = comma name prefixes); rows as
                             "name|ok|ops|reps|med|min|p10|mad|bytes|gc_mid|fp|err;..."
     start { name, ... }     begin a ticks scenario;  poll  -> progress, then its summary when done
   Replies carry only flat values (numbers and strings) so a degraded remoting encoder cannot drop a field.
]]

local Core = require 'benchmark.bench3.core'
local Packs = require 'benchmark.bench3.packs'

local Bench3 = class()
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('bench3'))

local function _dispatch(vm, cmd, arg)
   local report = Packs.load(Core, vm)
   local out = { vm = vm, cmd = tostring(cmd), err = '' }
   if cmd == 'list' then
      local parts = {}
      for _, s in ipairs(Core.list()) do parts[#parts + 1] = string.format('%s:%s:%s:%d', s.name, s.kind, s.group, s.ops) end
      out.scenarios = table.concat(parts, ';')
      out.count = #parts
      out.pack_failures = table.concat(report.failed, ' | ')
      out.packs_loaded = #report.loaded
      return out
   elseif cmd == 'run' then
      local r = Core.run(arg and arg.name, arg or {})
      for k, v in pairs(r) do out[k] = v end
      return out
   elseif cmd == 'run_all' then
      -- every sync scenario of this VM in registration order, in one call: the host's per-call round trip
      -- (~8 s through CEF) would otherwise dwarf the measured work
      local only, skip = {}, {}
      for n in tostring(arg and arg.only or ''):gmatch('[^,]+') do only[n] = true end
      for p in tostring(arg and arg.skip or ''):gmatch('[^,]+') do skip[#skip + 1] = p end
      local rows, bad = {}, {}
      for _, s in ipairs(Core.list()) do
         local take = s.kind == 'sync' and (next(only) == nil or only[s.name])
         for _, p in ipairs(skip) do
            if take and s.name:sub(1, #p) == p then take = false end
         end
         if take then
            local r = Core.run(s.name, { reps = arg and arg.reps })
            if r.ok ~= 1 then bad[#bad + 1] = s.name end
            local err = tostring(r.err or ''):gsub('[;|\r\n]', ',')
            rows[#rows + 1] = table.concat({ s.name, r.ok, tostring(r.ops), tostring(r.reps), tostring(r.us_op_med),
               tostring(r.us_op_min), tostring(r.us_op_p10), tostring(r.mad_pct), tostring(r.bytes_op),
               tostring(r.gc_mid), tostring(r.fp), err }, '|')
         end
      end
      out.rows = table.concat(rows, ';')
      out.count = #rows
      out.bad = table.concat(bad, ',')
      return out
   elseif cmd == 'start' then
      local r = Core.start(arg and arg.name, arg or {})
      out.started = r.started and 1 or 0
      out.name = r.name
      return out
   elseif cmd == 'poll' then
      local r = Core.poll_ticks()
      for k, v in pairs(r) do
         if type(v) == 'boolean' then out[k] = v and 1 or 0 elseif type(v) ~= 'table' then out[k] = v end
      end
      return out
   end
   error('unknown bench3 command ' .. tostring(cmd))
end

local function _handle(vm, response, cmd, arg)
   if radiant.util.get_config('bench3', false) ~= true then
      response:reject({ error = 'bench3 gate off' })
      return
   end
   local ok, res = pcall(_dispatch, vm, cmd, arg)
   if not ok then
      log:always('BENCH3 RPC %s %s FAILED err=%s', vm, tostring(cmd), tostring(res))
      response:resolve({ vm = vm, cmd = tostring(cmd), ok = 0, err = tostring(res) })
      return
   end
   if res.ok == nil then res.ok = 1 end
   response:resolve(res)
end

function Bench3:bench3_server(session, response, cmd, arg)
   _handle('server', response, cmd, arg)
end

function Bench3:bench3_client(session, response, cmd, arg)
   _handle('client', response, cmd, arg)
end

return Bench3
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5239964e
