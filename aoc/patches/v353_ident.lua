--[[
   V-353 identity/bytes census (gate v353_ident, default OFF). G-503
   step 3: bind EXACT cache/closure identities and bytes before, per
   cycle, and after the six owned removals.

   - filter_from_key (instance owner, same seam as v353_census, the
     two coexist -- this wrap layers on top): every returned filter_fn
     is registered in a WEAK-VALUE registry per namespace:key. After a
     collectgarbage at a snapshot point, entries that survive are REAL
     retained identities (nothing else can hold them but ALL_FILTERS /
     consumers); per-namespace survivor counts expose exactly which
     merchant keys persist.
   - create_spatial_cache (instance seam): counts calls and unique
     filter_keys, so cache identity growth is bound to the same keys.
   - V353IDENT.snapshot(tag): full GC + lua heap KB + survivor counts
     for merchant-related namespaces + spatial totals. v353_cycles v3.1
     calls it at PEACE-baseline, each TEARDOWN, PLATEAU and after
     save/load; it is also safe to call from cef/manual legs.
   - v3 (G-505 save/load leg): secondary gate v353_postload arms
     settle-curve snapshots at 60/180/300 s after install on a boot
     that loads the plateau save. Registries start empty in the new
     VM, so the postload counts measure exactly what the restored
     world RECREATES: departed merchants' keys reappearing would mean
     save-persistent retention; only live-citizen keys means the leak
     is session-scoped.
]]

local V353IDENT = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v353'))
local _installed = false
local _c = { ffk_calls = 0, ffk_new = 0, sc_calls = 0, sc_new_keys = 0,
             err = 0 }
V353IDENT.counters = _c

-- _reg[namespace] = setmetatable({ [filter_key] = filter_fn }, weak-v)
local _reg = {}
-- G-504: the REAL spatial-cache identity is the filter_fn, and the
-- probe must not retain anything itself -- weak-KEY ledger on the
-- actual functions; survivors after GC are genuine retained caches.
local _sc_fns = setmetatable({}, { __mode = 'k' })

local function _ns_table(namespace)
   local t = _reg[namespace]
   if t == nil then
      t = setmetatable({}, { __mode = 'v' })
      _reg[namespace] = t
   end
   return t
end

function V353IDENT.snapshot(tag)
   local ok, err = pcall(function()
      -- Full GC so weak entries only survive through REAL strong refs.
      collectgarbage('collect')
      local heap_kb = math.floor(collectgarbage('count') + 0.5)
      local total, merch_total = 0, 0
      local merch_rows = {}
      for ns, t in pairs(_reg) do
         local n = 0
         for _ in pairs(t) do n = n + 1 end
         total = total + n
         if ns:find('merchant', 1, true) or ns:find('stall', 1, true) then
            merch_total = merch_total + n
            merch_rows[#merch_rows + 1] = ns .. '=' .. n
         end
      end
      table.sort(merch_rows)
      local sc_live = 0
      for _ in pairs(_sc_fns) do sc_live = sc_live + 1 end
      log:always('V353IDENT SNAP tag=%s heap_kb=%d live_filters=%d merch_filters=%d [%s] sc_live_fns=%d ffk[calls=%d new=%d] sc[calls=%d new=%d] err=%d (heap=endast lua, inget bytesclaim)',
         tostring(tag), heap_kb, total, merch_total,
         table.concat(merch_rows, ' '), sc_live,
         _c.ffk_calls, _c.ffk_new, _c.sc_calls, _c.sc_new_keys, _c.err)
   end)
   if not ok then
      _c.err = _c.err + 1
      log:always('V353IDENT SNAP FAIL tag=%s err=%s', tostring(tag), tostring(err))
   end
end

local function _install()
   local AI = stonehearth and stonehearth.ai
   assert(AI ~= nil, 'stonehearth.ai saknas')
   assert(rawget(AI, '_sperf_v353i') == nil, 'already identity-censused')
   local old_ffk = AI.filter_from_key
   local old_csc = AI.create_spatial_cache
   assert(type(old_ffk) == 'function' and type(old_csc) == 'function',
      'filter_from_key/create_spatial_cache saknas')
   AI._sperf_v353i = true

   AI.filter_from_key = function(self, namespace, filter_key, filter_impl_fn, ...)
      local fn = old_ffk(self, namespace, filter_key, filter_impl_fn, ...)
      local okR = pcall(function()
         _c.ffk_calls = _c.ffk_calls + 1
         if type(fn) == 'function' and type(namespace) == 'string' then
            local t = _ns_table(namespace)
            if t[tostring(filter_key)] == nil then
               _c.ffk_new = _c.ffk_new + 1
            end
            t[tostring(filter_key)] = fn
         end
      end)
      if not okR then _c.err = _c.err + 1 end
      return fn
   end

   AI.create_spatial_cache = function(self, filter_fn, filter_key, description, ...)
      local okR = pcall(function()
         _c.sc_calls = _c.sc_calls + 1
         if type(filter_fn) == 'function' and _sc_fns[filter_fn] == nil then
            _sc_fns[filter_fn] = true
            _c.sc_new_keys = _c.sc_new_keys + 1
         end
      end)
      if not okR then _c.err = _c.err + 1 end
      return old_csc(self, filter_fn, filter_key, description, ...)
   end

   log:always('PATCH v353_ident INSTALLED (weak-ref identity + spatial-key census)')
end

function V353IDENT.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v353_ident', false) ~= true then
      log:always('PATCH v353_ident SKIPPED (gate off; census-first)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v353_ident SKIPPED err=' .. tostring(err))
      return
   end
   -- G-505 postload leg: only meaningful when the boot loads the
   -- plateau save; harness passes both gates on the load boot only.
   if radiant.util.get_config('v353_postload', false) == true then
      for _, sec in ipairs({ 60, 180, 300 }) do
         radiant.set_realtime_timer('sperf v353 postload ' .. sec,
            sec * 1000, function()
               V353IDENT.snapshot('postload-' .. sec)
            end)
      end
      log:always('V353IDENT postload settle-curve armed (60/180/300 s)')
   end
end

return V353IDENT
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 04699076
