--[[
   V-191 client frame ledger v2 (gate v191_ledger, default OFF; client
   context). G-500 contract: per renderer-instance AND flip-generation,
   with REAL line-emission counting.

   - FLIP: PathfinderRenderer.on_config_changed consumed (the stock
     settings pair set_config + stonehearth:on_client_config_changed is
     the only route here). Each flip bumps a generation counter.
   - Every render turn after a flip is classified PER INSTANCE: the
     stock _update_shape runs with the instance's _path_node swapped
     for a counting proxy (add_line counted, all calls forwarded), so
     emitted lines are MEASURED, not inferred.
   - EMPTY turns (0 lines) after a flip are logged (first per
     instance+generation) -- the earlier-empty-turns record G-500
     required.
   - DRAW: an instance's FIRST turn in the current generation that
     emitted >0 lines. Rows carry entity id, generation, dt from flip,
     and lines; the U17 driver correlates the server's REHYDRATED gen
     rows in the same log for the publish-generation binding.
   Read-only: stock runs exactly once; proxy restore is throw-safe.

   V-743 (sub-gate v743_fix, default ON inside the ledger since 2026-10-13, G-1154 after its fix/control cells; kill switch
   mods.aoc.v743_fix=false; latched at install; the ledger itself stays default OFF): the first-per-generation
   markers live in a module-private weak-key table renderer -> { draw_gen, empty_gen } holding the current generation
   number instead of one 'draw<gen>'/'empty<gen>' field per generation on the renderer. Same rows, counters, order
   (marker before the row) and pcall policy; a foreign self._sperf_led is left alone. Off: the historical branch.
]]

local V191L = {}

local _installed = false
local _c = { flips = 0, draws = 0, empty_turns = 0, turns = 0, err = 0 }
V191L.counters = _c
-- V-743: renderer -> { draw_gen = n, empty_gen = n }; scalars only, weak keys so a renderer can be collected
local _markers = setmetatable({}, { __mode = 'k' })
V191L._markers = _markers

local _clock = nil
pcall(function()
   local picked = require('lib.sub_profiler').pick_clock(2000, 0.0001)
   if type(picked) == 'function' then _clock = picked end
end)
local function _now_ms()
   if _clock then return _clock() * 1000 end
   return 0
end

function V191L.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v191l'))
   if radiant.util.get_config('v191_ledger', false) ~= true then
      log:always('PATCH v191_ledger SKIPPED (gate off)')
      return
   end
   local v743 = radiant.util.get_config('v743_fix', true) ~= false
   V191L.v743 = v743
   local ok, err = pcall(function()
      local PR = radiant.mods.require('stonehearth.renderers.pathfinder.pathfinder_renderer')
      assert(type(PR) == 'table', 'PathfinderRenderer saknas')
      assert(rawget(PR, '_sperf_v191l') == nil, 'already ledgered')
      assert(type(PR.on_config_changed) == 'function', 'on_config_changed saknas')
      assert(type(PR._update_shape) == 'function', '_update_shape saknas')
      local du = debug.getinfo(PR._update_shape, 'S')
      assert(du.short_src:find('pathfinder_renderer', 1, true),
         '_update_shape okand agare: ' .. tostring(du.short_src))
      PR._sperf_v191l = true

      local gen = 0
      local flip_t = nil

      local old_cfg = PR.on_config_changed
      PR.on_config_changed = function(...)
         pcall(function()
            _c.flips = _c.flips + 1
            gen = gen + 1
            flip_t = _now_ms()
            log:always('V191LEDGER FLIP gen=%d', gen)
         end)
         return old_cfg(...)
      end

      local old_upd = PR._update_shape
      PR._update_shape = function(self, ...)
         -- Count REAL add_line emission by swapping the node for a
         -- forwarding proxy during the stock call; restore is
         -- throw-safe.
         local real = self._path_node
         local lines = 0
         local swapped = false
         if real ~= nil and gen > 0 then
            local proxy = setmetatable({
               add_line = function(_, a, b, c)
                  lines = lines + 1
                  return real:add_line(a, b, c)
               end,
            }, { __index = function(_, k)
               local v = real[k]
               if type(v) == 'function' then
                  return function(_, ...) return v(real, ...) end
               end
               return v
            end })
            self._path_node = proxy
            swapped = true
         end
         local okU, r = pcall(old_upd, self, ...)
         if swapped then self._path_node = real end
         if not okU then error(r) end
         pcall(function()
            if gen == 0 then return end
            _c.turns = _c.turns + 1
            local eid = -1
            pcall(function() eid = self._entity:get_id() end)
            if v743 then
               local m = _markers[self]
               if m == nil then
                  m = {}
                  _markers[self] = m
               end
               if lines > 0 then
                  if m.draw_gen ~= gen then
                     m.draw_gen = gen
                     _c.draws = _c.draws + 1
                     log:always('V191LEDGER DRAW gen=%d entity=%d dt_ms=%.1f lines=%d',
                        gen, eid, _now_ms() - (flip_t or 0), lines)
                  end
               else
                  _c.empty_turns = _c.empty_turns + 1
                  if m.empty_gen ~= gen then
                     m.empty_gen = gen
                     log:always('V191LEDGER EMPTY-TURN gen=%d entity=%d dt_ms=%.1f',
                        gen, eid, _now_ms() - (flip_t or 0))
                  end
               end
               return
            end
            self._sperf_led = self._sperf_led or {}
            local led = self._sperf_led
            if lines > 0 then
               if led['draw' .. gen] == nil then
                  led['draw' .. gen] = true
                  _c.draws = _c.draws + 1
                  log:always('V191LEDGER DRAW gen=%d entity=%d dt_ms=%.1f lines=%d',
                     gen, eid, _now_ms() - (flip_t or 0), lines)
               end
            else
               _c.empty_turns = _c.empty_turns + 1
               if led['empty' .. gen] == nil then
                  led['empty' .. gen] = true
                  log:always('V191LEDGER EMPTY-TURN gen=%d entity=%d dt_ms=%.1f',
                     gen, eid, _now_ms() - (flip_t or 0))
               end
            end
         end)
         return r
      end
   end)
   log:always('PATCH v191_ledger %s%s',
      ok and ('INSTALLED (v2: per-instans generationstaggad add_line-ledger; v743=' .. tostring(v743) .. ')') or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
end

return V191L
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e4253a36
