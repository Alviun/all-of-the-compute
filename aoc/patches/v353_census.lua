--[[
   V-353 census probe (shadow-only, gate v353_census, default OFF).
   work_at_stall keys both its tier and URI filters on
   owner|merchant|stall requirements, filter_from_key retains every
   closure globally (ai_service.lua:548-565) and ItemFinder creates a
   spatial cache per filter identity that is never torn down
   (V-353 Verified). Contract: census FIRST -- unique filter keys per
   namespace over merchant cycles. This wrap maintains a mirror
   registry (ALL_FILTERS is file-local and unreachable) and counts
   lookups vs first-seen keys per namespace; growth after the mirror
   warmup equals live filter growth. No behavior change: pure
   pass-through delegation.
]]

local V353 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v353'))
local _installed = false
local _c = { lookups = 0, new_keys = 0, namespaces = 0, err = 0 }
V353.counters = _c

local _seen = {}    -- namespace -> { key -> true }
local _ns = {}      -- namespace -> { lookups, new_keys }

local function _install()
   -- Instance-level wrap (first Ottoman run saw lookups=0 with the
   -- class-level wrap -- SS54: a silent detector is a broken detector.
   -- The live singleton is patched directly; the class stays untouched).
   local AI = stonehearth and stonehearth.ai
   assert(AI ~= nil, 'stonehearth.ai saknas (installeras via required_loaded)')
   assert(rawget(AI, '_sperf_v353') == nil, 'already installed')
   local old = AI.filter_from_key
   assert(type(old) == 'function', 'filter_from_key saknas')
   local d = debug.getinfo(old, 'S')
   -- Known owners: the stock body OR our own v290 z4 filter mirror,
   -- which wraps the live instance method (this is exactly why the
   -- class-level wrap counted zero -- the singleton's method is v290's
   -- wrapper and never resolves through the class).
   assert(d.short_src:find('ai_service', 1, true)
      or d.short_src:find('v290_wins', 1, true),
      'filter_from_key flyttad: ' .. tostring(d.short_src))
   AI._sperf_v353 = true

   AI.filter_from_key = function(self, namespace, filter_key, filter_impl_fn, ...)
      local okC = pcall(function()
         _c.lookups = _c.lookups + 1
         local ns = _seen[namespace]
         local b = _ns[namespace]
         if not ns then
            ns = {}
            _seen[namespace] = ns
            b = { lookups = 0, new_keys = 0 }
            _ns[namespace] = b
            _c.namespaces = _c.namespaces + 1
         end
         b.lookups = b.lookups + 1
         if not ns[filter_key] then
            ns[filter_key] = true
            _c.new_keys = _c.new_keys + 1
            b.new_keys = b.new_keys + 1
         end
      end)
      if not okC then
         _c.err = _c.err + 1
      end
      return old(self, namespace, filter_key, filter_impl_fn, ...)
   end

   radiant.set_realtime_interval('sperf v353 census', 60000, function()
      local parts = {}
      for name, b in pairs(_ns) do
         if b.new_keys > 0 then
            parts[#parts + 1] = string.format('%s:l=%d nya=%d',
               tostring(name):sub(1, 28), b.lookups, b.new_keys)
         end
      end
      table.sort(parts)
      log:always('V353CENSUS SUMMARY lookups=%d nya_nycklar=%d namespaces=%d err=%d | %s',
         _c.lookups, _c.new_keys, _c.namespaces, _c.err,
         table.concat(parts, ' | '))
   end)
   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('v353', _c)
   end)
end

function V353.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v353_census', false) ~= true then
      log:always('PATCH v353_census SKIPPED (gate off; census-first per Verified)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v353_census %s%s',
      ok and 'INSTALLED (filter key census, no behavior change)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
end

return V353
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e3c8b8ea
