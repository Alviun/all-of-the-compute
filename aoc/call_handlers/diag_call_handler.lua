--[[
   Voluntary diagnostics endpoints (client; lib/diag.lua owns the records, ui/diag/aoc_diag.js asks and sends).
     aoc:diag_state(session)          the stored answer, install id, session id, harness flags, queue size and the
                                      previous run's abnormal end (session: the UI's id for this VM, kept on first call)
     aoc:diag_choice(choice, install) stores 'yes' (with the new install id), 'no' or 'closed'
     aoc:diag_queue_put(text)         keeps one undelivered report (bounded)
     aoc:diag_queue_take()            returns and clears the kept reports ({ ok_n, count, i1..iN })
     aoc:diag_cpu()                   the processor's script speed score ({ ok_n, us, bench })
   Replies carry numbers and strings only (no Lua booleans, V-446) and never a key n (the engine would send the
   table as a JSON array).
]]

local Diag = require 'lib.diag'

local DiagHandler = class()

function DiagHandler:diag_state(session, response, sess)
   local ok, out = pcall(Diag.state, sess)
   if not ok then
      response:resolve({ ok_n = 0, err = tostring(out) })
      return
   end
   response:resolve(out)
end

function DiagHandler:diag_choice(session, response, choice, install)
   local ok, r = pcall(Diag.set_choice, tostring(choice), install)
   response:resolve({ ok_n = (ok and r) and 1 or 0 })
end

function DiagHandler:diag_queue_put(session, response, text)
   local ok, r = pcall(Diag.queue_put, text)
   response:resolve({ ok_n = (ok and r) and 1 or 0 })
end

-- frame times over one window of `seconds` (5..120); answers when the window ends
function DiagHandler:diag_frames(session, response, seconds)
   local ok, err = pcall(Diag.frames, seconds, function(out) response:resolve(out) end)
   if not ok then response:resolve({ ok_n = 0, err = tostring(err) }) end
end

-- the processor's script speed score: the fastest of three runs of a fixed piece of Lua work ({ ok_n, us, bench })
function DiagHandler:diag_cpu(session, response)
   local ok, out = pcall(Diag.cpu)
   response:resolve(ok and out or { ok_n = 0, us = 0, bench = 0 })
end

function DiagHandler:diag_queue_take(session, response)
   local ok, out = pcall(Diag.queue_take)
   response:resolve(ok and out or { ok_n = 0, count = 0 })
end

return DiagHandler
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file bab87d83
