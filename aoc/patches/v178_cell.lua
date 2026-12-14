--[[
   V-178 census cell, server half (route aoc:drive_v178 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only). Needs the v178 census installed. Read-only.

   'probe'  census state and counters, and the canonical measurement of the live payload (full and first-party
            projection bytes, per-part sizes, counts, digests) -- the numbers the page half's V178UI row is compared
            with (same canonical form on both sides).
   'call'   one call of the wrapped get_all_mercantile_data_command with a capturing response object (no RPC, no
            client): the census must count it once and the handler must still resolve the live tables themselves.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v178_cell'))

local function V()
   local m = require 'patches.v178_census'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

local function svc()
   local ace = rawget(_G, 'stonehearth_ace')
   return type(ace) == 'table' and rawget(ace, 'mercantile') or nil
end

function CELL.probe()
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local Vm = V()
      out.nonce = tostring(radiant.util.get_config('v178_nonce', 'none'))
      out.census_live_n = Vm.is_armed() and 1 or 0
      out.owner = tostring(Vm._st.owner)
      out.unreturned = Vm.unreturned()
      for k, v in pairs(Vm.counters) do out['c_' .. k] = v end
      local s = svc()
      assert(s, 'stonehearth_ace.mercantile missing')
      local m = Vm.measure(s)
      for k, v in pairs(m) do out['m_' .. k] = v end
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V178CELL probe ok=%d nonce=%s live=%s owner=%s calls=%s wall_us=%s full_bytes=%s proj_bytes=%s categories_bytes=%s shop_info_bytes=%s merchants=%s exclusives=%s with_shop=%s categories=%s full_digest=%s proj_digest=%s err=%s',
      out.ok_n, tostring(out.nonce), tostring(out.census_live_n), tostring(out.owner), tostring(out.c_calls),
      tostring(out.c_handler_wall_us), tostring(out.m_full_bytes), tostring(out.m_proj_bytes), tostring(out.m_categories_bytes),
      tostring(out.m_shop_info_bytes), tostring(out.m_merchants), tostring(out.m_exclusives), tostring(out.m_with_shop_info),
      tostring(out.m_categories), tostring(out.m_full_digest), tostring(out.m_proj_digest), out.err)
   return out
end

function CELL.call()
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local Vm = V()
      assert(Vm.is_armed(), 'v178 census not installed')
      local s = svc()
      assert(s, 'stonehearth_ace.mercantile missing')
      local before = Vm.counters.calls
      local captured, resolves, rejects = nil, 0, 0
      local response = {
         resolve = function(self, t) resolves = resolves + 1; captured = t end,
         reject = function() rejects = rejects + 1 end,
      }
      s:get_all_mercantile_data_command({ player_id = 'player_1' }, response)
      out.counted = Vm.counters.calls - before
      out.resolves, out.rejects = resolves, rejects
      out.same_categories_n = (captured and rawequal(captured.categories, s._categories)) and 1 or 0
      out.same_merchants_n = (captured and rawequal(captured.merchants, s._all_merchants)) and 1 or 0
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V178CELL call ok=%d counted=%s resolves=%s same[categories=%s merchants=%s] err=%s', out.ok_n,
      tostring(out.counted), tostring(out.resolves), tostring(out.same_categories_n), tostring(out.same_merchants_n), out.err)
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v178_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e2c24e04
