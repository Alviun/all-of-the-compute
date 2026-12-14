--[[
   V-210 endpoints (manifest functions v210_store / v210_ack / v210_stock).
   The session is the authority: every call is served for session.player_id
   only; client-supplied player ids are ignored. Every fault is a resolved
   error, never a crash; the module itself decides stock/latch.
]]

local V210Handler = class()
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v210rpc'))

local function _mod()
   -- plain require in a Lua closure, NOT a tail call: env.lua resolves the
   -- owning mod from this frame, and a tail call erases it (batch60: nil).
   local m = require('patches.v210_recipecutover')
   return m
end

-- { ok, epoch, token, store, acked } or { ok = false, reason }.
function V210Handler:v210_store(session, response)
   local ok, err = pcall(function()
      local V210 = _mod()
      local payload, reason = V210.store_for(session.player_id)
      if payload == nil then
         response:resolve({ ok = false, reason = tostring(reason) })
         return
      end
      -- ok_n mirrors the boolean (V-360: booleans can arrive empty); the trees
      -- travel as one JSON string for the same reason.
      response:resolve({ ok = true, ok_n = 1, epoch = payload.epoch, token = payload.token, store = payload.store, acked = payload.acked, trees_json = payload.trees_json })
   end)
   if not ok then
      log:always('v210_store fault: %s', tostring(err))
      response:resolve({ ok = false, reason = 'fault' })
   end
end

-- aliases = { [alias] = { generation = n, digest = 'xxxxxxxx' } }
function V210Handler:v210_ack(session, response, epoch, token, aliases)
   local ok, err = pcall(function()
      local V210 = _mod()
      local okA, info = V210.ack(session.player_id, epoch, token, aliases)
      -- Strict numeric receipt (V-360) and the token it answers, so a late reply
      -- from an older page generation can be told apart on the client.
      if okA then
         response:resolve({ ok = true, ok_n = 1, count = info, token = token, epoch = epoch })
      else
         response:resolve({ ok = false, ok_n = 0, reason = tostring(info), token = token, epoch = epoch })
      end
   end)
   if not ok then
      log:always('v210_ack fault: %s', tostring(err))
      response:resolve({ ok = false, reason = 'fault' })
   end
end

-- The client could not keep its replacement model: republish and latch stock.
function V210Handler:v210_stock(session, response, reason)
   local ok, err = pcall(function()
      local V210 = _mod()
      local n, names, debt = V210.client_stock(session.player_id, reason)
      -- republished = trees put back into _sv by this call; aliases = every alias
      -- republished for this player since the latch (cumulative, so a retried or
      -- reordered reply still names the whole set); restore_debt = aliases whose
      -- restore has not succeeded yet (G-818: republished=0 with debt>0 is not
      -- "all restored"; the client keeps holding and retries).
      response:resolve({ ok = true, ok_n = 1, republished = tonumber(n) or 0, aliases = table.concat(names or {}, ','), restore_debt = tonumber(debt) or 0 })
   end)
   if not ok then
      log:always('v210_stock fault: %s', tostring(err))
      response:resolve({ ok = false, reason = 'fault' })
   end
end

-- Read-only state probe for the persistence legs (works with the fix off:
-- the module loads but nothing is installed). Counts the session player's
-- JobInfo controllers by where their recipe tree lives.
function V210Handler:v210_probe(session, response)
   local ok, err = pcall(function()
      local V210 = _mod()
      local pid = session.player_id
      local jobs, sv_trees, transient = 0, 0, 0
      local sv_aliases, tree_aliases = {}, {}
      local pjc = stonehearth.job:get_jobs_controller(pid)
      local list = pjc and pjc:get_jobs() or {}
      for _, jic in pairs(list) do
         jobs = jobs + 1
         local in_sv = jic._sv and jic._sv.recipe_list ~= nil
         local in_transient = rawget(jic, '_aoc_v210_tree') ~= nil
         if in_sv then
            sv_trees = sv_trees + 1
            sv_aliases[#sv_aliases + 1] = tostring(jic._sv.alias)
         end
         if in_transient then transient = transient + 1 end
         -- every recipe-bearing job, wherever its tree lives (the UI oracle's expected set; G-1003)
         if in_sv or in_transient then tree_aliases[#tree_aliases + 1] = tostring(jic._sv and jic._sv.alias) end
      end
      table.sort(sv_aliases)
      table.sort(tree_aliases)
      local c = V210.counters or {}
      local installed = rawget(V210, '_active') == true
      local latched = V210.stock_now() == true
      -- V-360 class: booleans can reach the client as null; numeric mirrors are authoritative.
      response:resolve({
         ok = true, ok_n = 1, installed = installed, latched = latched,
         installed_n = installed and 1 or 0, latched_n = latched and 1 or 0,
         jobs = jobs, sv_trees = sv_trees, transient = transient, cutovers = c.cutovers or 0,
         sv_aliases = table.concat(sv_aliases, ','),
         tree_aliases = table.concat(tree_aliases, ','),
      })
   end)
   if not ok then
      log:always('v210_probe fault: %s', tostring(err))
      response:resolve({ ok = false, reason = 'fault' })
   end
end

return V210Handler
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 617002d2
