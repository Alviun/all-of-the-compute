--[[
   V-447 lowq-water ambient continuity (kill switch v447_fix, default
   ON per G-643 after the R91 crossing pair; client-only).

   Stock SkyRenderer:_update interpolates every celestial's light but
   publishes lowq_waterAmbientLightScale from ONE discretely chosen
   most_important_light (sky_renderer_service.lua:347-393). At dawn
   and dusk the sun/moon importance curves cross while their ambient
   values differ, so the ownership swap can step the uniform -- and
   the low-quality water color -- in a single frame.

   Policy (G-631/G-633 redesign): leave the most_important_light
   choice, shadows and every other uniform untouched; ONLY re-publish
   the lowq water ambient scale as an importance-WEIGHTED MEAN of the
   celestials' post-update node ambient max components (weights
   max(importance, 0)). A dark celestial weighs exactly 0, so at pure
   noon/deep night the value IS the single dominant light's node
   ambient (endpoint identity); through dawn/dusk the value follows a
   continuous blend instead of the discrete ownership step.

   G-633 scope guard: the policy is proven for the first-party
   sun+moon pair only. A modded sky with EXTRA simultaneous celestials
   would get changed normal semantics, so install requires exactly the
   celestial set {sun, moon}; anything else refuses to the stock
   uniform path (fail-closed to stock).

   Composition: V110Client's e8 sky-frame gate (default on) already
   wraps _update and returns false when it skips recomputation; this
   wrapper stacks OUTERMOST, delegates to whatever is live, and only
   re-publishes after an inner run that did not short-circuit. Unknown
   shapes (missing _find_value/_celestials/sky_gradient or a throwing
   recompute) leave stock's published value standing -- fail-open.
]]

local V447LowqWater = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v447'))
local _installed = false

local function _fsrc(fn)
   local d = debug.getinfo(fn, 'S')
   local s = tostring(d.source or '')
   if s:sub(1, 1) == '@' then s = s:sub(2) end
   return s:gsub('\\', '/'):lower(), d.linedefined, d.lastlinedefined
end

local function _ends(s, suffix)
   return s:sub(-#suffix) == suffix
end

local function _install()
   local SkyRenderer = radiant.mods.require('stonehearth.services.client.sky_renderer.sky_renderer_service')
   assert(type(SkyRenderer) == 'table', 'SkyRenderer saknas')
   assert(rawget(SkyRenderer, '_sperf_v447') == nil, 'already patched')
   local upd = SkyRenderer._update
   assert(type(upd) == 'function', '_update saknas')
   -- Owner: stock 347-393 or V110Client's e8 frame gate (installs
   -- earlier in aoc_client; its wrapper preserves the return-false
   -- skip contract this wrapper relies on).
   local src, from, to = _fsrc(upd)
   local stock_ok = _ends(src, 'stonehearth/services/client/sky_renderer/sky_renderer_service.lua')
      and from == 347 and to == 393
   local own_ok = _ends(src, 'aoc/patches/v110_client.lua')
   assert(stock_ok or own_ok,
      '_update foreign: ' .. src .. ':' .. tostring(from) .. '-' .. tostring(to))
   assert(type(SkyRenderer._find_value) == 'function', '_find_value saknas')

   SkyRenderer._sperf_v447 = true
   SkyRenderer._sperf_v447_old__update = upd
   SkyRenderer._update = function(self, seconds)
      local r = upd(self, seconds)
      -- false = the e8 gate skipped recomputation; nothing changed.
      if r == false then
         return r
      end
      -- Stock publishes the uniform only once sky_gradient exists and
      -- celestials are present; mirror exactly that window. G-633
      -- scope guard: only the exact first-party set {sun, moon} may
      -- be re-published -- any extra/renamed celestial (modded sky)
      -- leaves stock's uniform untouched, checked PER UPDATE since
      -- add_celestial can run at any time.
      if self.sky_gradient and self._celestials
         and V447LowqWater._is_firstparty_set(self._celestials) then
         pcall(function()
            local v = V447LowqWater._policy(self._celestials)
            if v ~= nil then
               V447LowqWater._env.set_uniform('lowq_waterAmbientLightScale', v)
            end
         end)
      end
      return r
   end
end

-- G-631 redesign: read each celestial's POST-UPDATE node ambient
-- (transition-aware -- _update_light interpolates toward
-- _transition.target_sky before set_ambient_color, :438-451) and
-- combine with the EXPLICIT endpoint-preserving importance policy:
-- an importance-weighted mean with weights max(importance, 0).
-- importance is the light's direct-color max component (:459), so a
-- dark celestial weighs exactly 0 -- at pure noon/deep night the
-- value IS the single dominant light's node ambient (endpoint
-- identity), and through dawn/dusk crossings the value follows a
-- continuous blend instead of the discrete ownership step. Zero total
-- weight returns nil and the stock-published value stands (fail-open).
function V447LowqWater._policy(celestials)
   local num, den = 0, 0
   for _, o in pairs(celestials) do
      local imp = o.importance
      if type(imp) == 'number' and imp > 0 and o.node ~= nil then
         local c = o.node:get_ambient_color()
         local v = math.max(c.x, c.y, c.z)
         num = num + v * imp
         den = den + imp
      end
   end
   if den > 0 then
      return num / den
   end
   return nil
end

-- G-633: exactly the first-party pair {sun, moon} -- nothing more,
-- nothing less, no other names. _celestials is ARRAY-shaped with
-- o.name fields (add_celestial:254-270), so identity reads o.name.
function V447LowqWater._is_firstparty_set(celestials)
   local n = 0
   local sun, moon = false, false
   for _, o in pairs(celestials) do
      n = n + 1
      if o.name == 'sun' then sun = true
      elseif o.name == 'moon' then moon = true end
   end
   return n == 2 and sun and moon
end

-- Overridable seam for the source cell.
V447LowqWater._env = {
   set_uniform = function(name, v)
      _radiant.renderer.set_global_uniform(name, v)
   end,
}

-- Source cell (gate v447_cell, default OFF): endpoint identity,
-- crossing continuity and the zero-weight fallback, on synthetic
-- celestials through the exact production policy function.
local function _run_cell()
   local fails = {}
   local function chk(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   -- Node methods are colon-called; the stub ignores self.
   local function mk2(imp, amb)
      local node = {}
      node.get_ambient_color = function(_) return { x = amb, y = amb * 0.8, z = amb * 0.5 } end
      return { importance = imp, node = node }
   end
   local P = V447LowqWater._policy
   -- Endpoint: single positive light => exactly its ambient max.
   chk(math.abs(P({ sun = mk2(1.0, 0.9) }) - 0.9) < 1e-9, 'endpoint-single')
   -- Endpoint with a dark second light (importance 0) => unchanged.
   chk(math.abs(P({ sun = mk2(1.0, 0.9), moon = mk2(0, 0.2) }) - 0.9) < 1e-9, 'endpoint-dark-second')
   -- Negative importance (below horizon, :456) weighs 0.
   chk(math.abs(P({ sun = mk2(1.0, 0.9), moon = mk2(-1, 0.2) }) - 0.9) < 1e-9, 'endpoint-negative-imp')
   -- Crossing continuity: sweep the ownership crossing and require the
   -- step between adjacent samples to stay far below the old discrete
   -- jump (|0.9-0.2|=0.7).
   local prev = nil
   local max_step = 0
   for i = 0, 100 do
      local t = i / 100
      local v = P({ sun = mk2(1 - t, 0.9), moon = mk2(t, 0.2) })
      if prev ~= nil then
         local d = math.abs(v - prev)
         if d > max_step then max_step = d end
      end
      prev = v
   end
   chk(max_step < 0.05, 'crossing-continuity (max_step=' .. tostring(max_step) .. ')')
   -- Midpoint sits strictly between the endpoints (blend, not max).
   local mid = P({ sun = mk2(0.5, 0.9), moon = mk2(0.5, 0.2) })
   chk(mid > 0.2 + 1e-9 and mid < 0.9 - 1e-9, 'crossing-blend')
   -- Zero total weight => nil (stock value stands).
   chk(P({ sun = mk2(0, 0.9), moon = mk2(-1, 0.2) }) == nil, 'zero-weight-fallback')

   -- G-633 scope guard: exact {sun, moon} accepted; extra or renamed
   -- celestial refused (stock uniform path).
   local G = V447LowqWater._is_firstparty_set
   local function named(name, imp, amb)
      local c = mk2(imp, amb); c.name = name; return c
   end
   chk(G({ named('sun',1,0.9), named('moon',0,0.2) }) == true, 'guard-firstparty')
   chk(G({ named('sun',1,0.9), named('moon',0,0.2), named('comet',1,0.5) }) == false, 'guard-extra-celestial')
   chk(G({ named('sun',1,0.9), named('blodmane',0,0.2) }) == false, 'guard-renamed')

   log:always('V447CELL %s arms=9%s', #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

-- G-637 p3 matrix instrument (gate v447_uniformlog, default OFF,
-- diagnostics only): log every published lowq_waterAmbientLightScale
-- with source attribution. The fix's own publishes go through
-- _env.set_uniform, which raises a flag so the global-seam logger tags
-- them src=fix; everything else on that uniform name is src=stock.
-- The global wrapper is Lua-called (stock sky code), filters on the
-- exact name, and delegates unchanged.
local _in_fix_publish = false
local function _install_unilog()
   local R = _radiant.renderer
   assert(type(R) == 'table' and type(R.set_global_uniform) == 'function',
      'set_global_uniform saknas')
   local old_env = V447LowqWater._env.set_uniform
   V447LowqWater._env.set_uniform = function(name, v)
      _in_fix_publish = true
      local ok, err = pcall(old_env, name, v)
      _in_fix_publish = false
      if not ok then
         error(err, 0)
      end
   end
   local old_global = R.set_global_uniform
   R.set_global_uniform = function(name, v, ...)
      if name == 'lowq_waterAmbientLightScale' then
         pcall(function()
            log:always('V447UNI src=%s rt=%.3f v=%.6f',
               _in_fix_publish and 'fix' or 'stock',
               radiant.get_realtime(), v)
         end)
      end
      return old_global(name, v, ...)
   end
end

function V447LowqWater.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true
   if radiant.util.get_config('v447_uniformlog', false) == true then
      local okU, errU = pcall(_install_unilog)
      log:always('PATCH v447_uniformlog %s%s',
         okU and 'INSTALLED (diagnostikläge: loggar lowq-uniformen per publicering)' or 'SKIPPED',
         okU and '' or (' err=' .. tostring(errU)))
   end
   -- Default ON per G-643 p6 (R91 crossing pair: stock step +0.150 at
   -- ~05:15 vs fix 0.0043). The kill switch stays mods.aoc.v447_fix.
   if radiant.util.get_config('v447_fix', true) ~= true then
      log:always('PATCH v447_fix SKIPPED (kill switch v447_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v447_fix SKIPPED err=' .. tostring(err))
      return
   end
   log:always('PATCH v447_fix INSTALLED (node ambient + importance-weighted endpoint-preserving policy; light selection untouched)')
end

function V447LowqWater.run_cell(ctx)
   if ctx ~= 'client' then
      return
   end
   if radiant.util.get_config('v447_cell', false) ~= true then
      return
   end
   local ok, err = pcall(_run_cell)
   if not ok then
      log:always('V447CELL FAIL korfel=' .. tostring(err))
   end
end

return V447LowqWater
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 99137fdd
