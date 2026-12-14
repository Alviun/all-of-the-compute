--[[
   V-484 diagnostic capture (gate mods.aoc.v484_diag, default OFF; G-737:
   "add one bounded diagnostic generation ... do not implement a fix yet").

   Loading a saved starting roster (ACE "Load roster") shows the wrong
   citizen on some slots (R304 rescue roster: 4/5 exact, slot 4 random).
   G-737 asks for the ownership capture: saved slot -> server
   generated_citizens[index] (gender copies + current gender) before and
   after the load -> RPC-returned entity -> child view binding (client half
   in v484_roster_diag.js). This wrapper logs exactly that around ACE's
   generate_citizens_for_reembark_command; it mutates nothing, delegates
   exactly once, passes the original return/error through and records the
   response through a transparent proxy. Every load gets a monotone token so
   the client rows can be joined to the server rows.
]]

local M = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v484'))
local _c = { loads = 0, slots = 0, err = 0 }
M.counters = _c
M.ACE_SPAN = { from = 284, to = 330, file = 'ace_game_creation_service.lua' }
M.LOG_CAP_SLOTS = 32   -- bounded rows per load

local _installed = false

local function _id(e)
   if e == nil then return '-' end
   local ok, id = pcall(function() return e:get_id() end)
   return ok and tostring(id) or '?'
end

-- index -> "cg|male_id|female_id" for the population's generated roster.
function M.snapshot(pop)
   local out = {}
   local okg, gen = pcall(function() return pop:get_generated_citizens() end)
   if not okg or type(gen) ~= 'table' then return out, false end
   for i, entry in pairs(gen) do
      if type(entry) == 'table' then
         out[i] = string.format('%s|%s|%s', tostring(entry.current_gender), _id(entry.male), _id(entry.female))
      end
   end
   return out, true
end

local function _count(t)
   local n = 0
   if type(t) == 'table' then for _ in pairs(t) do n = n + 1 end end
   return n
end

-- The wrapper body, exposed for the offline cell.
function M.wrap(orig, get_population)
   return function(self, session, response, spec, ...)
      _c.loads = _c.loads + 1
      local token = _c.loads
      local okp, pidv = pcall(function() return session.player_id end); local pid = okp and pidv ~= nil and tostring(pidv) or '?'
      local pop = nil
      pcall(function() pop = get_population(pid) end)
      local before, okb = {}, false
      if pop then before, okb = M.snapshot(pop) end
      local n_spec = type(spec) == 'table' and type(spec.citizens) == 'table' and #spec.citizens or 0
      log:always('V484DIAG load#%d player=%s spec_citizens=%d roster=%s generated_ok=%s', token, pid, n_spec,
         tostring(type(spec) == 'table' and spec.name or '?'), tostring(okb))
      if type(spec) == 'table' and type(spec.citizens) == 'table' then
         for i, c in ipairs(spec.citizens) do
            if i > M.LOG_CAP_SLOTS then break end
            _c.slots = _c.slots + 1
            log:always('V484DIAG load#%d spec slot=%d name=%s gender=%s uri=%s', token, i,
               tostring(type(c) == 'table' and c.name or '?'), tostring(type(c) == 'table' and c.model_variant or '?'),
               tostring(type(c) == 'table' and c.uri or '?'))
         end
      end
      -- Transparent response proxy: record what the command resolves with,
      -- then forward the very same table to the real response.
      local rpc_ids = {}
      local proxy = setmetatable({
         resolve = function(_, r)
            if type(r) == 'table' and type(r.citizens) == 'table' then
               for i, e in pairs(r.citizens) do rpc_ids[i] = _id(e) end
            end
            log:always('V484DIAG load#%d rpc resolve citizens=%d num_reembarked=%s', token, _count(type(r) == 'table' and r.citizens or nil),
               tostring(type(r) == 'table' and r.num_reembarked or '?'))
            return response:resolve(r)
         end,
         reject = function(_, e)
            log:always('V484DIAG load#%d rpc reject %s', token, tostring(e))
            return response:reject(e)
         end,
      }, { __index = function(_, k) return response[k] end })
      -- Exactly one delegation; errors propagate after the receipt row.
      local ret = { pcall(orig, self, session, proxy, spec, ...) }
      local after = {}
      if pop then after = M.snapshot(pop) end
      local keys = {}
      for i in pairs(before) do keys[i] = true end
      for i in pairs(after) do keys[i] = true end
      for i in pairs(rpc_ids) do keys[i] = true end
      local sorted = {}
      for i in pairs(keys) do sorted[#sorted + 1] = i end
      table.sort(sorted, function(a, b) return tostring(a) < tostring(b) end)
      for n, i in ipairs(sorted) do
         if n > M.LOG_CAP_SLOTS then break end
         log:always('V484DIAG load#%d slot=%s before=%s after=%s rpc=%s', token, tostring(i),
            tostring(before[i] or '-'), tostring(after[i] or '-'), tostring(rpc_ids[i] or '-'))
      end
      if not ret[1] then
         _c.err = _c.err + 1
         log:always('V484DIAG load#%d ERROR %s', token, tostring(ret[2]))
         error(ret[2], 0)
      end
      return unpack(ret, 2, #ret)
   end
end

function M.install()
   if _installed then return end
   _installed = true
   if radiant.util.get_config('v484_diag', false) ~= true then
      return   -- default off: telemetry-quiet, no row
   end
   local ok, err = pcall(function()
      local GC = radiant.mods.require('stonehearth.services.server.game_creation.game_creation_service')
      assert(type(GC) == 'table', 'GameCreationService missing')
      assert(rawget(GC, '_sperf_v484') == nil, 'already installed')
      local orig = rawget(GC, 'generate_citizens_for_reembark_command')
      assert(type(orig) == 'function', 'generate_citizens_for_reembark_command missing')
      local d = debug.getinfo(orig, 'S')
      local src = tostring(d.source or ''):gsub('\\', '/')
      assert(src:find(M.ACE_SPAN.file, 1, true) and d.linedefined == M.ACE_SPAN.from and d.lastlinedefined == M.ACE_SPAN.to,
         string.format('generate_citizens_for_reembark_command foreign/moved: %s@%d-%d', src, d.linedefined, d.lastlinedefined))
      GC._sperf_v484 = true
      GC.generate_citizens_for_reembark_command = M.wrap(orig, function(pid)
         return stonehearth.population:get_population(pid)
      end)
   end)
   if ok then
      log:always('PATCH v484_diag INSTALLED (roster-load capture around ACE generate_citizens_for_reembark_command %d-%d; diagnostics only)', M.ACE_SPAN.from, M.ACE_SPAN.to)
   else
      _c.err = _c.err + 1
      log:always('PATCH v484_diag SKIPPED err=%s', tostring(err))
   end
end

function M.report()
   log:always('V484DIAG counters loads=%d slots=%d err=%d', _c.loads, _c.slots, _c.err)
end

return M
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 819cbcaf
