--[[
   V-417 FAST-census (gate v417_census, default OFF; the A-tier row's
   named first step). fast_call_filter_fn creates one immortal
   FilterResultCache per distinct filter_fn (ai_service.lua:570-585,
   the author's own "how do these go away? they don't!!!"), and
   _add_reconsidered_entity iterates EVERY cache synchronously per
   reconsider (:499-501). ACE restock builds a process-unique filter
   key per director instance (restock_director.lua:53-54), so each
   watchdog reboot grows the population for the process lifetime.

   Measured read-only from boot (this installs before any AI traffic,
   so distinct-seen equals the true cache population):

     fc_calls / distinct_fns / reuse    fast-call traffic and population
     ffk_calls / ffk_created            filter_from_key traffic and truly
                                        new (namespace, key) pairs
     recon_calls / recon_wall_us        _add_reconsidered_entity count and
                                        tight wall (t0 immediately before
                                        the original; the clear loop
                                        dominates as population grows)

   Named limits: native FilterResultCache wall/heap is out of Lua
   reach, and a census cannot see clears' per-cache cost split. Those
   need the roadmap row's later legs, not this one.
]]

local V417Census = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v417census'))
local _installed = false

local _c = { fc_calls = 0, distinct_fns = 0, ffk_calls = 0, ffk_created = 0,
             recon_calls = 0, recon_wall_s = 0, err = 0 }

local _clock, _clock_name = nil, 'none'

local function _install()
   local ok = pcall(function()
      local SP = require 'lib.sub_profiler'
      local now, name = SP.pick_clock()
      if now then _clock, _clock_name = now, name end
   end)
   if not ok then _clock, _clock_name = nil, 'none' end
   assert(_clock, 'no raw clock')

   local AiService = require 'stonehearth.services.server.ai.ai_service'
   assert(rawget(AiService, '_sperf_v417c') == nil, 'already censused')
   -- Known owners per method: stock spans, or AOC's OWN wrappers
   -- (v061_census wraps fast_call_filter_fn/_add_reconsidered_entity;
   -- v165_profile/v165_fix wrap fast_call_filter_fn; o2 in
   -- lua_optimizations owns reconsider_entity, not these). The first
   -- leg SKIPPED on v061's wrapper at 110-134 -- the grep-aoc/patches
   -- rule, third time it pays. Record-only stacking on a known own
   -- wrapper is safe; anything else is foreign and skips loudly.
   local OWN = { 'v061_census', 'v165_profile', 'v165_fix' }
   for name, span in pairs({
      fast_call_filter_fn = { 570, 585 },
      _add_reconsidered_entity = { 493, 512 },
      filter_from_key = { 548, 565 },
   }) do
      local fn = AiService[name]
      assert(type(fn) == 'function', name .. ' missing')
      local d = debug.getinfo(fn, 'S')
      local src = tostring(d.short_src):gsub('\\', '/')
      local ok_owner = src:find('ai_service', 1, true)
         and d.linedefined == span[1] and d.lastlinedefined == span[2]
      if not ok_owner then
         for _, own in ipairs(OWN) do
            if src:find(own, 1, true) then ok_owner = true; break end
         end
      end
      assert(ok_owner, name .. ' foreign: ' .. src .. ':'
         .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   end
   AiService._sperf_v417c = true

   -- Weak keys: a collectable filter_fn must not be pinned by the
   -- census (immortality is the finding, not something we add to).
   local seen_fns = setmetatable({}, { __mode = 'k' })
   local old_fc = AiService.fast_call_filter_fn
   AiService.fast_call_filter_fn = function(self, filter_fn, entity)
      _c.fc_calls = _c.fc_calls + 1
      if filter_fn ~= nil and not seen_fns[filter_fn] then
         seen_fns[filter_fn] = true
         _c.distinct_fns = _c.distinct_fns + 1
      end
      return old_fc(self, filter_fn, entity)
   end

   local seen_keys = {}
   local ns_counts = {}
   V417Census.ns_counts = ns_counts
   local old_ffk = AiService.filter_from_key
   AiService.filter_from_key = function(self, namespace, filter_key, filter_impl_fn)
      _c.ffk_calls = _c.ffk_calls + 1
      local pair = tostring(namespace) .. '\0' .. tostring(filter_key)
      if not seen_keys[pair] then
         seen_keys[pair] = true
         _c.ffk_created = _c.ffk_created + 1
         ns_counts[namespace] = (ns_counts[namespace] or 0) + 1
      end
      return old_ffk(self, namespace, filter_key, filter_impl_fn)
   end

   local old_add = AiService._add_reconsidered_entity
   AiService._add_reconsidered_entity = function(self, entity, reason)
      _c.recon_calls = _c.recon_calls + 1
      local t0 = _clock()
      local r = old_add(self, entity, reason)
      _c.recon_wall_s = _c.recon_wall_s + (_clock() - t0)
      return r
   end
end

local function _row(tag)
   log:always('V417CENSUS %s clock=%s fc_calls=%d distinct_fns=%d reuse=%d ffk_calls=%d ffk_created=%d recon_calls=%d recon_wall_us=%d err=%d',
      tag, _clock_name, _c.fc_calls, _c.distinct_fns,
      _c.fc_calls - _c.distinct_fns, _c.ffk_calls, _c.ffk_created,
      _c.recon_calls, math.floor(_c.recon_wall_s * 1000000 + 0.5), _c.err)
end

function V417Census.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v417_census', false) ~= true then
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v417_census SKIPPED err=' .. tostring(err))
      return
   end
   log:always('PATCH v417_census INSTALLED (FAST-cache population census; stock untouched)')
   _row('SUMMARY')
   radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
      _row('FINAL')
      -- Per-namespace creation sample (not a v087 family row).
      local n = 0
      for ns, count in pairs(V417Census.ns_counts or {}) do
         n = n + 1
         if n <= 8 then
            log:always('V417NS %s=%d', tostring(ns), count)
         end
      end
   end)
end

return V417Census
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e2f245b3
