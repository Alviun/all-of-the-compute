--[[
   V-350 census probe (shadow-only, gate v350_census, default OFF).
   ACE's collect orchestrator always supplies a rating_fn, which closes
   stock's first-item early-out (rating must be exactly 1.0 to stop;
   the distance branch rates normal items 0.5 --
   ace_find_best_reachable_entity_by_type.lua:45-87,
   ace_collect_ingredients_orchestrator.lua:38-139). Contract (Verified
   V-350): census FIRST on Ottoman -- searches, considers (rating_fn
   invocations), rating==1 hits, homogeneous candidate sets (every
   candidate rated identically -> early-out would have been eligible),
   bucketed per search description. NO behavior change: the wrapped
   rating_fn returns the original value untouched and the args table is
   copied, never mutated (the framework's own args reaches start()
   unchanged).
]]

local V350 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v350'))
local _installed = false
local _c = { searches = 0, rated = 0, considers = 0, ones = 0,
             homog_searches = 0, err = 0,
             cert_ok = 0, cert_bad = 0 }
V350.counters = _c

local _by_desc = {}
local _open = setmetatable({}, { __mode = 'k' })   -- action inst -> shadow

local function _bucket(desc)
   local b = _by_desc[desc]
   if not b then
      b = { searches = 0, considers = 0, ones = 0, homog = 0 }
      _by_desc[desc] = b
   end
   return b
end

local function _close_shadow(sh)
   -- A search whose every rated candidate got the SAME sub-1 rating is
   -- exactly the class where stock's early-out was lost for nothing.
   if sh.n > 1 and sh.homog and sh.first ~= nil and sh.first < 1 then
      _c.homog_searches = _c.homog_searches + 1
      sh.bucket.homog = sh.bucket.homog + 1
   end
end

local function _install()
   local FB = require 'stonehearth.ai.actions.find_best_reachable_entity_by_type'
   assert(type(FB) == 'table', 'finder saknas')
   assert(rawget(FB, '_sperf_v350') == nil, 'already installed')
   local old_st = FB.start_thinking
   assert(type(old_st) == 'function', 'start_thinking saknas')
   local d = debug.getinfo(old_st, 'S')
   assert(d.short_src:find('find_best_reachable_entity_by_type', 1, true),
      'start_thinking flyttad: ' .. tostring(d.short_src))
   FB._sperf_v350 = true

   -- Certificate verdict hook: when the search's final selection lands
   -- (_set_result on the ACE body), a search whose candidate set was
   -- homogeneous must have selected exactly its FIRST candidate --
   -- otherwise the certificate is NOT lossless and cert_bad counts it.
   local old_sr = FB._set_result
   if type(old_sr) == 'function' then
      FB._set_result = function(self, item, rating, args, entity, ...)
         local okS = pcall(function()
            local sh = _open[self]
            if sh and sh.homog and sh.n > 1 and sh.first ~= nil
               and sh.first < 1 and sh.first_item ~= nil and not sh.cert_done then
               sh.cert_done = true
               if item == sh.first_item then
                  _c.cert_ok = _c.cert_ok + 1
               else
                  _c.cert_bad = _c.cert_bad + 1
               end
            end
         end)
         if not okS then _c.err = _c.err + 1 end
         return old_sr(self, item, rating, args, entity, ...)
      end
   end

   FB.start_thinking = function(self, ai, entity, args)
      local ok, res = pcall(function()
         _c.searches = _c.searches + 1
         if type(args) == 'table' and type(args.rating_fn) == 'function' then
            _c.rated = _c.rated + 1
            local prev = _open[self]
            if prev then _close_shadow(prev) end
            local desc = tostring(args.description or '?')
            local sh = { n = 0, ones = 0, homog = true, first = nil,
                         bucket = _bucket(desc) }
            sh.bucket.searches = sh.bucket.searches + 1
            _open[self] = sh
            local orig = args.rating_fn
            local a2 = {}
            for k, v in pairs(args) do a2[k] = v end
            a2.rating_fn = function(item, e2)
               local r = orig(item, e2)
               _c.considers = _c.considers + 1
               sh.n = sh.n + 1
               sh.bucket.considers = sh.bucket.considers + 1
               if r ~= nil and r >= 1 then
                  _c.ones = _c.ones + 1
                  sh.ones = sh.ones + 1
                  sh.bucket.ones = sh.bucket.ones + 1
               end
               if sh.first == nil then
                  sh.first = r
                  -- Lossless-certificate shadow: remember the FIRST
                  -- candidate -- a certified homogeneous search must
                  -- end up selecting exactly this item for the
                  -- early-out to be lossless.
                  sh.first_item = item
               elseif r ~= sh.first then
                  sh.homog = false
               end
               return r
            end
            return { a2 }
         end
         return nil
      end)
      if not ok then
         _c.err = _c.err + 1
         return old_st(self, ai, entity, args)
      end
      if res then
         return old_st(self, ai, entity, res[1])
      end
      return old_st(self, ai, entity, args)
   end

   -- Periodic census + FINAL (shared counter pattern).
   local function summary(tag)
      local parts = {}
      for desc, b in pairs(_by_desc) do
         parts[#parts + 1] = string.format('%s:s=%d c=%d ones=%d homog=%d',
            desc:sub(1, 24), b.searches, b.considers, b.ones, b.homog)
      end
      log:always('V350CENSUS %s searches=%d rated=%d considers=%d ones=%d homog=%d cert_ok=%d cert_bad=%d err=%d | %s',
         tag, _c.searches, _c.rated, _c.considers, _c.ones,
         _c.homog_searches, _c.cert_ok, _c.cert_bad, _c.err,
         table.concat(parts, ' | '))
   end
   radiant.set_realtime_interval('sperf v350 census', 60000, function()
      summary('SUMMARY')
   end)
   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('v350', _c)
   end)
   V350._summary = summary
end

function V350.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v350_census', false) ~= true then
      log:always('PATCH v350_census SKIPPED (gate off; census-first per Verified)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v350_census %s%s',
      ok and 'INSTALLED (shadow rating census, no behavior change)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
end

return V350
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7c09e811
