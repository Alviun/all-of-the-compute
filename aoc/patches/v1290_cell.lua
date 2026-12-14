--[[
   Realtime-interval census (route aoc:drive_v1290, pseudo-id 1290 = V-290 research; server; gated by mods.aoc.drive_rpc;
   harness only, read-only towards the game). The V-290 client probe found the live presence timer reporting
   get_duration() == 0 and firing on every client tick with both its 500 ms and its 33 ms period (boots 190952/191356).
   radiant.set_realtime_interval passes delay_ms / 1000 (seconds) to the time tracker (radiant/modules/timer.lua:31-33),
   which builds a native NonPersistentTimer (time_tracker_controller.lua:162). This probe binds the same facts on the
   server VM: one interval per requested period, its reported duration, and its fires against the realtime clock.
     start   { periods = { ms, ... } }: one radiant.set_realtime_interval per period, counting its own fires
     read    per period: reported duration, fires, wall seconds since start, game loops since start
     stop    destroys every probe interval
]]

local CELL = {}
local P = nil

local function now() return radiant.get_realtime() end

function CELL.start(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(P == nil, 'probe live: stop first')
      local periods = (arg and arg.periods) or { 1, 200, 500, 1500 }
      P = { t0 = now(), loops = 0, rows = {} }
      P.loop = radiant.on_game_loop('aoc v1290 loops', function() if P then P.loops = P.loops + 1 end end)
      for i, ms in ipairs(periods) do
         local row = { ms = ms, fires = 0 }
         row.timer = radiant.set_realtime_interval('aoc v1290 probe ' .. ms, ms, function() row.fires = row.fires + 1 end)
         local okd, d = pcall(function() return row.timer:get_duration() end)
         row.duration = okd and tonumber(d) or -1
         P.rows[i] = row
      end
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.read()
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(P, 'no probe')
      out.wall_s = math.floor((now() - P.t0) * 1000 + 0.5) / 1000
      out.loops = P.loops
      local parts = {}
      for _, row in ipairs(P.rows) do
         parts[#parts + 1] = string.format('%d:dur=%s:fires=%d', row.ms, tostring(row.duration), row.fires)
         out['fires_' .. row.ms] = row.fires
         out['dur_' .. row.ms] = row.duration
      end
      out.rows = table.concat(parts, ' ')
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.stop()
   local out = { ok_n = 0, err = '', destroyed = 0 }
   local ok, err = pcall(function()
      if P then
         for _, row in ipairs(P.rows) do
            if row.timer and pcall(function() row.timer:destroy() end) then out.destroyed = out.destroyed + 1 end
         end
         if P.loop then pcall(function() P.loop:destroy() end) end
      end
      P = nil
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.drive(cmd, arg)
   if cmd == 'start' then return CELL.start(arg) end
   if cmd == 'read' then return CELL.read() end
   if cmd == 'stop' then return CELL.stop() end
   error('unknown cmd ' .. tostring(cmd))
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 70179146
