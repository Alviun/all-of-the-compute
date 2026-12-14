--[[
   Shared filter-registry lookups and transient mob-component caching.

   Registry misses fall back to stock closure construction. AI replicas preserve
   unconditional calls and exception behavior while caching only the component
   lookup.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v340'))

local V290 = require 'patches.v290_wins'

local V340 = {}

local _installed = false
local _c = {
   z19_hits = 0,
   z19_misses = 0,
   z19_shadow_ok = 0,
   z19_shadow_bad = 0,   -- must remain zero
   z20_cache_hits = 0,
   z20_lookups = 0,      -- first-time component lookups
   z20_nil_mob = 0,      -- entities without mob; expected zero for AI actors
}

local function _fix(name, fn)
   local ok, err = pcall(fn)
   if ok then
      log:always('PATCH %s INSTALLED', name)
   else
      log:always('PATCH %s SKIPPED err=%s', name, tostring(err))
   end
end

-- ==========================================================================
-- Reuse the shared filter registry mirror for three closure factories.
-- Only their start_thinking methods become mirror-first.
-- Shadow checks query the original registry, never the mirror itself.
-- ==========================================================================
local _shadow_every = 64

local function _patch_factory(mod_path, namespace, progress_prefix, build_key, build_desc, label)
   local Action = radiant.mods.require(mod_path)
   assert(type(Action) == 'table', label .. ': class is missing')
   assert(type(Action.start_thinking) == 'function', label .. ': start_thinking is missing')
   assert(type(V290.mirror_get) == 'function', label .. ': V290.mirror_get saknas')
   assert(rawget(Action, '_sperf_z19') == nil, label .. ': already patched')
   Action._sperf_z19 = true

   -- V-305 cell seam: the stock delegate lives on the class so the
   -- fixture can observe miss-path delegation without running stock.
   Action._sperf_z19_old = Action.start_thinking

   Action.start_thinking = function(self, ai, entity, args)
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local okk, key = pcall(build_key, args)
      if not okk or type(key) ~= 'string' then
         _c.z19_misses = _c.z19_misses + 1
         return Action._sperf_z19_old(self, ai, entity, args)
      end

      local existing = V290.mirror_get(namespace, key)
      if existing == nil then
         _c.z19_misses = _c.z19_misses + 1
         return Action._sperf_z19_old(self, ai, entity, args)
      end

      _c.z19_hits = _c.z19_hits + 1

      if (_c.z19_hits % _shadow_every) == 0 then
         -- V-305: the mirror keeps shadow reads free of writes.
         -- V301-EXEMPT: Failures are reported through the owning result channel.
         local ok2 = pcall(function()
            local again = V290.mirror_get(namespace, key)
            if rawequal(again, existing) then
               _c.z19_shadow_ok = _c.z19_shadow_ok + 1
            else
               _c.z19_shadow_bad = _c.z19_shadow_bad + 1
               log:always('Z19 SHADOW MISMATCH ns=%s key=%s', tostring(namespace), tostring(key))
            end
         end)
         if not ok2 then _c.z19_shadow_bad = _c.z19_shadow_bad + 1 end
      end

      if progress_prefix ~= nil then
         ai:set_debug_progress(progress_prefix .. key)
      end
      ai:set_think_output({
            filter_fn = existing,
            description = build_desc(args),
         })
   end
end

local function _z19_pickup_material()
   _patch_factory(
      'stonehearth_ace.ai.actions.material_to_filter_fn_for_pickup_action',
      'stonehearth_ace:material_to_filter_fn_for_pickup',
      'material key: ',
      function(args) return string.format('material:%s owner:%s', args.material, args.owner) end,
      function(args) return string.format('material is "%s"', args.material) end,
      'MaterialToFilterFnForPickup')
end

local function _z19_key_to_entity_data()
   _patch_factory(
      'stonehearth_ace.ai.actions.key_to_entity_data_filter_fn_action',
      'stonehearth:key_to_entity_data_filter_fn',
      nil,   -- Stock has no set_debug_progress at :20-34.
      function(args) return args.key .. '|' .. tostring(args.owner) end,
      function(args) return string.format('"%s" ed', args.key) end,
      'KeyToEntityDataFilter')
end

local function _z19_component_filter()
   _patch_factory(
      'stonehearth_ace.ai.actions.component_to_filter_fn_action',
      'stonehearth_ace:component_to_filter_fn',
      'component key: ',
      function(args) return string.format('component:%s owner:%s iconic:%s', args.component, args.owner, tostring(args.iconic_only)) end,
      function(args) return string.format('component is "%s"', args.component) end,
      'ComponentToFilterFn')
end

-- ==========================================================================
-- Cache the mob component transiently on the AI instance.
-- Preserve both methods (:691-697, :703-715), routing only the mob lookup
-- through the transient cache. Both live methods are certified as the stock
-- bodies before anything is changed (V-767): a foreign override or wrapper of
-- either leaves both untouched and z20 SKIPPED.
-- ==========================================================================
local AIC_SRC = 'stonehearth/components/ai/ai_component.lua'
-- span and canonical body hash per method (the hashes equal V-693's x64 stock certificates)
local Z20_STOCK = {
   set_entity_state_is_stale = { 691, 697, '9f7e3360:321' },
   _on_position_changed = { 703, 715, 'cea8ccf9:515' },
}

-- The body of a Lua 5.1 string.dump (everything after the header and the top-level source name) re-encoded with
-- every size_t field out_sizet bytes wide (default 8, the x64 form): a 32-bit and a 64-bit build then give the same
-- bytes for the same function (V-767). Only the layout this engine uses is accepted (int 4, Instruction 4,
-- lua_Number 8, little-endian); anything else returns nil and the caller refuses.
local function _canon_dump(d, out_sizet)
   out_sizet = out_sizet or 8
   if type(d) ~= 'string' or #d < 12 or d:sub(1, 6) ~= '\27Lua\81\0' then return nil, 'not a Lua 5.1 dump' end
   if d:byte(7) ~= 1 or d:byte(8) ~= 4 or d:byte(10) ~= 4 or d:byte(11) ~= 8 then return nil, 'unexpected dump layout' end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil, 'unexpected size_t ' .. tostring(sizet) end
   local pos, out = 13, {}
   local function take(n)
      local s = d:sub(pos, pos + n - 1)
      if #s ~= n then error('short dump', 0) end
      pos = pos + n
      return s
   end
   local function size()
      local s, v = take(sizet), 0
      for k = sizet, 1, -1 do v = v * 256 + s:byte(k) end
      return v
   end
   local function emit_size(v)
      local t = {}
      for k = 1, out_sizet do t[k] = string.char(v % 256); v = math.floor(v / 256) end
      out[#out + 1] = table.concat(t)
   end
   local function str(emit)
      local n = size()
      local s = n > 0 and take(n) or ''
      if emit then emit_size(n); out[#out + 1] = s end
   end
   local function count()
      local s = take(4)
      out[#out + 1] = s
      local b1, b2, b3, b4 = s:byte(1, 4)
      return b1 + b2 * 256 + b3 * 65536 + b4 * 16777216
   end
   local function func(top)
      str(not top)                         -- source (the top-level name is not part of the body)
      out[#out + 1] = take(12)             -- linedefined, lastlinedefined, nups, numparams, is_vararg, maxstacksize
      local ncode = count()                -- (count() appends its bytes first; the slot index is taken afterwards)
      local code = take(ncode * 4)
      out[#out + 1] = code
      for _ = 1, count() do                -- constants
         local t = take(1)
         out[#out + 1] = t
         local ty = t:byte(1)
         if ty == 1 then out[#out + 1] = take(1)
         elseif ty == 3 then out[#out + 1] = take(8)
         elseif ty == 4 then str(true)
         elseif ty ~= 0 then error('constant type ' .. ty, 0) end
      end
      for _ = 1, count() do func(false) end   -- nested prototypes
      local nline = count()
      local lines = take(nline * 4)           -- line info
      out[#out + 1] = lines
      for _ = 1, count() do str(true); out[#out + 1] = take(8) end   -- locals: name, startpc, endpc
      for _ = 1, count() do str(true) end     -- upvalue names
   end
   local ok, err = pcall(func, true)
   if not ok then return nil, tostring(err) end
   if pos ~= #d + 1 then return nil, 'trailing bytes' end
   return table.concat(out)
end
V340._canon_dump = _canon_dump

-- djb2 of the canonical body (format 'hash:length', as the V-693 pins)
local function _body_hash(fn)
   if type(string.dump) ~= 'function' then return nil, 'no string.dump' end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok then return nil, 'dump failed' end
   local body, why = _canon_dump(d)
   if not body then return nil, why end
   local h = 5381
   for k = 1, #body do h = (h * 33 + body:byte(k)) % 4294967296 end
   return string.format('%08x:%d', h, #body)
end

-- The class's own method is the stock body: path on a directory boundary, span and the canonical body hash on every
-- build (an unreadable dump refuses).
local function _z20_stock(C, name)
   local fn = rawget(C, name)
   local p = Z20_STOCK[name]
   if type(fn) ~= 'function' then return false, name .. ' is not a class function' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower()
   local cut = #src - #AIC_SRC
   if src:sub(-#AIC_SRC) ~= AIC_SRC or (cut > 0 and src:sub(cut, cut) ~= '/')
         or d.linedefined ~= p[1] or d.lastlinedefined ~= p[2] then
      return false, name .. ' is not the stock body: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
   end
   local h, why = _body_hash(fn)
   if h ~= p[3] then
      return false, name .. ' body differs: ' .. tostring(h or why) .. ' (pinned ' .. p[3] .. ')'
   end
   return true
end
V340._z20_stock = _z20_stock

local function _z20_mob_cache()
   local AIComponent = radiant.mods.require('stonehearth.components.ai.ai_component')
   assert(type(AIComponent) == 'table', 'AIComponent class is missing')
   assert(rawget(AIComponent, '_sperf_z20') == nil, 'already patched')
   -- every check before the first mutation
   for _, name in ipairs({ 'set_entity_state_is_stale', '_on_position_changed' }) do
      local ok, why = _z20_stock(AIComponent, name)
      assert(ok, why)
   end
   AIComponent._sperf_z20 = true

   -- MAX_ROAM_DISTANCE is file-local in the original (ai_component.lua:18)
   -- and debug.getupvalue is unavailable, so it cannot be inspected at runtime.
   -- The constant is file-local; method-shape assertions fail open for overrides.
   local MAX_ROAM_DISTANCE = 64

   local function _get_mob(self)
      local mob = rawget(self, '_sperf_mob_cache')
      if mob ~= nil then
         _c.z20_cache_hits = _c.z20_cache_hits + 1
         return mob
      end
      _c.z20_lookups = _c.z20_lookups + 1
      mob = self._entity:get_component('mob')
      if mob ~= nil then
         rawset(self, '_sperf_mob_cache', mob)
      else
         _c.z20_nil_mob = _c.z20_nil_mob + 1
      end
      return mob
   end

   -- Preserve stock's unconditional call and exception behavior.
   AIComponent.set_entity_state_is_stale = function(self, value)
      self._entity_state_is_stale = value
      if not self._entity_state_is_stale then
         self._last_captured_location = _get_mob(self):get_world_location()
      end
   end

   -- Preserve stock's unconditional call and exception behavior.
   AIComponent._on_position_changed = function(self)
      if self._last_captured_location then
         local entity_world_location = _get_mob(self):get_world_location()
         if entity_world_location and self._last_captured_location then
            if entity_world_location:distance_to(self._last_captured_location) > MAX_ROAM_DISTANCE then
               self:set_entity_state_is_stale(true)
            end
         else
            self:set_entity_state_is_stale(true)
         end
      end
   end
end

--[[
   V-305 cell (gate z19_cell, default OFF): proves the z19 read path
   never performs the forbidden nil registry probe. A spy wraps
   stonehearth.ai.filter_from_key and records nil-key calls; the stock
   delegate is swapped through the class seam so miss legs are observed
   without running stock. Legs: bad-key miss delegates, not-found miss
   delegates (the real micro carrier was two misses), hit returns the
   mirror function with the exact stock description, zero nil probes on
   every path. Control mutant: the OLD buggy probe form
   (filter_from_key(ns, nil)) MUST be seen by the spy.
]]
local function _run_z19_cell(clog)
   local Action = radiant.mods.require('stonehearth_ace.ai.actions.material_to_filter_fn_for_pickup_action')
   assert(type(Action) == 'table' and rawget(Action, '_sperf_z19') == true, 'z19 ej installerad')
   assert(type(Action._sperf_z19_old) == 'function', 'z19-seam saknas')

   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end

   local ai_svc = stonehearth.ai
   local saved_ffk = ai_svc.filter_from_key
   local saved_old = Action._sperf_z19_old
   local saved_mg = V290.mirror_get
   local nil_probes = 0
   local ok, err = pcall(function()
      ai_svc.filter_from_key = function(self2, ns, key, impl)
         if key == nil then nil_probes = nil_probes + 1 end
         return saved_ffk(self2, ns, key, impl)
      end
      local delegated = 0
      Action._sperf_z19_old = function() delegated = delegated + 1 return 'stockmark' end
      local out = nil
      local fake_ai = {
         set_debug_progress = function() end,
         set_think_output = function(_, o) out = o end,
      }

      -- LEG 1: bad key (format throws on nil args) -> stock delegation.
      local r1 = Action.start_thinking({}, fake_ai, nil, {})
      check(delegated == 1 and r1 == 'stockmark', 'badkey delegerar')

      -- LEG 2: valid key, mirror miss -> stock delegation.
      V290.mirror_get = function() return nil end
      local r2 = Action.start_thinking({}, fake_ai, nil, { material = 'wood', owner = 'p1' })
      check(delegated == 2 and r2 == 'stockmark', 'miss delegerar')

      -- LEG 3: hit -> mirror function + exact stock description, no
      -- delegation.
      local cellfn = function() end
      V290.mirror_get = function() return cellfn end
      Action.start_thinking({}, fake_ai, nil, { material = 'wood', owner = 'p1' })
      check(delegated == 2, 'hit delegerar inte')
      check(out ~= nil and rawequal(out.filter_fn, cellfn)
         and out.description == 'material is "wood"', 'hit-output exakt')

      -- The forbidden probe must have happened on NO path above.
      check(nil_probes == 0, 'noll nil-probes (' .. tostring(nil_probes) .. ')')

      -- Control mutant: the old buggy read form must be observable.
      pcall(function() ai_svc:filter_from_key('aoc:cell:v305', nil) end)
      check(nil_probes == 1, 'control_seen (forbjudna proben syns)')
   end)
   ai_svc.filter_from_key = saved_ffk
   Action._sperf_z19_old = saved_old
   V290.mirror_get = saved_mg
   if not ok then error(err) end
   clog:always('Z19CELL %s legs=6 mutant_units=1 control_seen=1%s',
      #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

--[[
   V-305 full matrix (gate z19_matrix, default OFF): unlike the stubbed
   Z19CELL this drives all THREE action families against the REAL stock
   delegates and the REAL registry/mirror, with aoc-marked unique keys
   (namespaced by synthetic material/key/component strings no game code
   ever builds; the registry never prunes, so the inert entries persist
   like the earlier aoc:cell mirror seeds). Legs per family:
     pre-miss -> first call delegates to stock EXACTLY once and returns
     a real filter_fn with the exact stock description -> the
     registration is visible in the mirror -> second call is a hit with
     NO delegation, rawequal filter_fn, identical description and debug
     parity -> repeated reads of a missing key stay clean (a read never
     mutates the keyset).
   Control mutant on the REAL registry: the old forbidden read form
   filter_from_key(ns, key, nil) on a missing key MUST throw
   (REVERSE_FILTER_LOOKUP[nil] write, ai_service.lua:557-561).
   F5/browser-reset and fault-injection remain residual (not reachable
   from a server-side cell).
]]
local function _run_z19_matrix(clog)
   assert(type(V290.mirror_get) == 'function', 'V290.mirror_get saknas')
   local ai_svc = stonehearth.ai
   assert(type(ai_svc) == 'table', 'stonehearth.ai saknas')

   local fails = {}
   local legs = 0
   local function check(cond, name)
      legs = legs + 1
      if not cond then fails[#fails + 1] = name end
   end
   local uniq = tostring({}):match('%x+$') or 'u0'

   local FAMILIES = {
      { path = 'stonehearth_ace.ai.actions.material_to_filter_fn_for_pickup_action',
        ns = 'stonehearth_ace:material_to_filter_fn_for_pickup',
        args = function(u) return { material = 'aoc_v305_' .. u, owner = 'aoc' } end,
        key = function(a) return string.format('material:%s owner:%s', a.material, a.owner) end,
        desc = function(a) return string.format('material is "%s"', a.material) end },
      { path = 'stonehearth_ace.ai.actions.key_to_entity_data_filter_fn_action',
        ns = 'stonehearth:key_to_entity_data_filter_fn',
        args = function(u) return { key = 'aoc_v305_' .. u, owner = 'aoc' } end,
        key = function(a) return a.key .. '|' .. tostring(a.owner) end,
        desc = function(a) return string.format('"%s" ed', a.key) end },
      { path = 'stonehearth_ace.ai.actions.component_to_filter_fn_action',
        ns = 'stonehearth_ace:component_to_filter_fn',
        args = function(u) return { component = 'aoc_v305_' .. u, owner = 'aoc', iconic_only = false } end,
        key = function(a) return string.format('component:%s owner:%s iconic:%s', a.component, a.owner, tostring(a.iconic_only)) end,
        desc = function(a) return string.format('component is "%s"', a.component) end },
   }

   local m0 = _c.z19_misses
   local h0 = _c.z19_hits
   local b0 = _c.z19_shadow_bad
   for i, fam in ipairs(FAMILIES) do
      local Action = radiant.mods.require(fam.path)
      assert(type(Action) == 'table' and rawget(Action, '_sperf_z19') == true,
         fam.path .. ': z19 ej installerad')
      local saved_old = Action._sperf_z19_old
      local delegated = 0
      Action._sperf_z19_old = function(...)
         delegated = delegated + 1
         return saved_old(...)
      end
      -- V301-EXEMPT: failure is appended to fails and carried by the
      -- Z19MATRIX FAIL line.
      local ok, err = pcall(function()
         local a = fam.args(uniq .. '_' .. i)
         local expected_key = fam.key(a)
         local out1, out2, dbg1, dbg2 = nil, nil, nil, nil
         local ai1 = { set_debug_progress = function(_, s) dbg1 = s end,
                       set_think_output = function(_, o) out1 = o end }
         local ai2 = { set_debug_progress = function(_, s) dbg2 = s end,
                       set_think_output = function(_, o) out2 = o end }

         check(V290.mirror_get(fam.ns, expected_key) == nil, i .. ':pre_miss')
         Action.start_thinking({}, ai1, nil, a)
         check(delegated == 1, i .. ':exakt_en_stockdelegering')
         check(out1 ~= nil and type(out1.filter_fn) == 'function'
            and out1.description == fam.desc(a), i .. ':stockoutput')
         local reg = V290.mirror_get(fam.ns, expected_key)
         check(rawequal(reg, out1.filter_fn), i .. ':registrypost_speglad')

         Action.start_thinking({}, ai2, nil, a)
         check(delegated == 1, i .. ':hit_delegerar_inte')
         check(out2 ~= nil and rawequal(out2.filter_fn, out1.filter_fn)
            and out2.description == out1.description, i .. ':identisk_output')
         check(dbg2 == dbg1, i .. ':debug_paritet')

         local missing = expected_key .. ':absent'
         check(V290.mirror_get(fam.ns, missing) == nil, i .. ':read_miss_ren')
         check(V290.mirror_get(fam.ns, missing) == nil, i .. ':read_muterar_inte')
      end)
      Action._sperf_z19_old = saved_old
      if not ok then
         fails[#fails + 1] = i .. ':korfel ' .. tostring(err)
      end
   end
   check(_c.z19_misses == m0 + 3 and _c.z19_hits == h0 + 3, 'raknare_exakta')
   check(_c.z19_shadow_bad == b0, 'shadow_bad_ororda')

   -- FAULT ARM (V-305 residual, G-363 reachable fault and error-ordering control):
   -- a throwing stock delegate must propagate EXACTLY (identical error
   -- ordering), pollute nothing, and the next call must delegate again.
   do
      local fam = FAMILIES[1]
      local Action = radiant.mods.require(fam.path)
      local saved_old = Action._sperf_z19_old
      local calls = 0
      Action._sperf_z19_old = function(...)
         calls = calls + 1
         if calls == 1 then
            error('aoc_v305_fault', 0)
         end
         return saved_old(...)
      end
      -- V301-EXEMPT: failure is appended to fails and carried by the
      -- Z19MATRIX FAIL line.
      local okf, errf = pcall(function()
         local a = fam.args(uniq .. '_fault')
         local ai = { set_debug_progress = function() end,
                      set_think_output = function() end }
         local okc, errc = pcall(Action.start_thinking, {}, ai, nil, a)
         check(okc == false and tostring(errc):find('aoc_v305_fault', 1, true) ~= nil,
            'fault:felet propagerar oforandrat')
         check(V290.mirror_get(fam.ns, fam.key(a)) == nil,
            'fault:ingen forgiftad registrering')
         Action.start_thinking({}, ai, nil, a)
         check(calls == 2, 'fault:nasta anrop delegerar igen')
         check(V290.mirror_get(fam.ns, fam.key(a)) ~= nil,
            'fault:frisk registrering efter recovery')
      end)
      Action._sperf_z19_old = saved_old
      if not okf then
         fails[#fails + 1] = 'fault:korfel ' .. tostring(errf)
      end
   end

   -- Control mutant on the REAL registry.
   -- V301-EXEMPT: the catch IS the assertion (okm==false is the leg).
   local okm = pcall(function()
      ai_svc:filter_from_key('aoc:cell:v305:matrix', 'missing_' .. uniq, nil)
   end)
   check(okm == false, 'control_seen (nil-write kastar i riktiga registryt)')

   clog:always('Z19MATRIX %s legs=%d mutant_units=1 control_seen=1%s',
      #fails == 0 and 'PASS' or 'FAIL', legs,
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V340.install(ctx)
   if ctx ~= 'server' or _installed then
      return
   end
   _installed = true

   log:always('v0.34.0 bundle installing (%s)', tostring(ctx))
   if rawget(_G, 'stonehearth_ace') then
      _fix('z19_pickup_material', _z19_pickup_material)
      _fix('z19_key_to_entity_data', _z19_key_to_entity_data)
      _fix('z19_component_filter', _z19_component_filter)
   else
      log:always('PATCH z19_* SKIPPED (ACE not present)')
   end
   if radiant.util.get_config('z19_cell', false) == true then
      local okc, errc = pcall(_run_z19_cell, log)
      if not okc then
         log:always('Z19CELL FAIL err=%s', tostring(errc))
      end
   end
   if radiant.util.get_config('z19_matrix', false) == true
         and rawget(_G, 'stonehearth_ace') then
      local okm, errm = pcall(_run_z19_matrix, log)
      if not okm then
         log:always('Z19MATRIX FAIL err=%s', tostring(errm))
      end
   end

   -- V-767 kill switch; with z20 off, V693Fix composes over the stock position callback
   if radiant.util.get_config('z20_fix', true) == false then
      log:always('PATCH z20_mob_cache SKIPPED (kill switch mods.aoc.z20_fix=false)')
   else
      _fix('z20_mob_cache', _z20_mob_cache)
   end

   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('v340', _c)
   end)
end

return V340
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 877b64dc
