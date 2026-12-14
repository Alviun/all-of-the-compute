--[[
   Harness only (mods.aoc.drive_rpc): the client VM's side of the V-1129 cell (tools/cells/v1129.ps1).
     aoc:drive_v1129_client   runs the LIVE V110Client._attach_flag with a value that is not a store (a string, which
                              gives the players' own error text when it is traced) and with a store stand-in
]]

local Handler = class()

function Handler:drive_v1129_client(session, response)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:resolve({ ok_n = 0 })
      return
   end
   local out = { ok_n = 1 }
   local okM, V = pcall(function()
      local m = require 'patches.v110_client'   -- not a tail call: env.lua resolves the mod from this frame
      return m
   end)
   if not okM or type(V) ~= 'table' or type(V._attach_flag) ~= 'function' then
      out.ok_n = 0
      response:resolve(out)
      return
   end
   V._cell_active = true
   local u0 = V.v1129.unusable
   -- a value that is not a store
   local svc = {}
   local ok, err = pcall(V._attach_flag, svc, 'object://game/not_a_store')
   out.bad_ok = ok and 1 or 0
   out.bad_err = ok and '' or tostring(err):gsub('[\r\n]+', ' '):sub(-110)
   out.bad_kept = (svc._sperf_flag_store ~= nil or svc._sperf_flag_trace ~= nil) and 1 or 0
   out.bad_flag_unknown = svc._sperf_any_graphs == nil and 1 or 0
   out.unusable = V.v1129.unusable - u0
   -- a store stand-in with the surface the function uses: the trace is kept and the flag follows the data
   local data = { any_graphs = false }
   local trace = {}
   function trace:on_changed(fn) self.fn = fn; return self end
   function trace:push_object_state() self.fn(); return self end
   local store = { trace_data = function() return trace end, get_data = function() return data end }
   local svc2 = {}
   local ok2 = pcall(V._attach_flag, svc2, store)
   out.good_ok = ok2 and 1 or 0
   out.good_trace = svc2._sperf_flag_trace == trace and 1 or 0
   out.good_flag = svc2._sperf_any_graphs == false and 1 or 0
   V._cell_active = false
   response:resolve(out)
end

return Handler
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 0b7eadc3
