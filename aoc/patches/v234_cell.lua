--[[
   V-234 host cell (drive_v234 via the generic dispatcher; gate drive_rpc).
   The engine flag network.dump_data_object_byte_counts=true accumulates the
   per-data-object byte counts of the initial save stream, and the engine owns
   two exits for them: the sim API clear_data_object_byte_counts (exposed to
   Lua) and the file data_object_byte_counts.json (both names are strings in
   stonehearthd.dll; batch61 produced no file under the harness kill, so the
   write is bound to one of these). Commands:
     probe  -> which exits exist and whether the flag is on
     dump   -> call the sim API (pcall) and report every candidate file that
               appeared, with size and mtime, so the def can archive it
   Read-only for the game world; nothing is changed but the engine's own
   diagnostic counters.
]]

local V234CELL = {}

local CANDIDATES = {
   'data_object_byte_counts.json',
   'x64/data_object_byte_counts.json',
   '../data_object_byte_counts.json',
}

local function _stat(path)
   local ok, info = pcall(function()
      -- io is not sandboxed away for reads on the server; a failure is reported, never thrown.
      local f = io.open(path, 'rb')
      if not f then return nil end
      local size = f:seek('end')
      f:close()
      return size
   end)
   if ok and info then return info end
   return nil
end

function V234CELL.drive(cmd, arg)
   local sim = rawget(_radiant, 'sim') or {}
   if cmd == 'probe' then
      -- radiant.util.get_config reads mods.aoc.*; the engine flag is a top-level
      -- key, so it is read through the host config accessor when one exists.
      local flag = 'n/a'
      pcall(function()
         local host = rawget(_G, '_host')
         if host and type(host.get_config) == 'function' then
            flag = tostring(host:get_config('network.dump_data_object_byte_counts'))
         end
      end)
      return { has_clear = type(sim.clear_data_object_byte_counts) == 'function', flag = flag }
   elseif cmd == 'dump' then
      local out = { has_clear = type(sim.clear_data_object_byte_counts) == 'function', called = false, files = {} }
      if out.has_clear then
         local ok, err = pcall(sim.clear_data_object_byte_counts)
         out.called = ok
         if not ok then out.err = tostring(err) end
      end
      for _, p in ipairs(CANDIDATES) do
         local size = _stat(p)
         if size then out.files[#out.files + 1] = { path = p, size = size } end
      end
      out.count = #out.files
      return out
   end
   return { err = 'unknown cmd ' .. tostring(cmd) }
end

return V234CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file faaab4b2
