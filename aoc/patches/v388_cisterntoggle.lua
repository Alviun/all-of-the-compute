--[[
   V-388 wooden cistern toggle (gate v388_fix, default ON since 2026-09-05,
   SP-only via lib.mp_gate; kill switch mods.aoc.v388_fix=false). ACE's
   WaterSpongeComponent:initialize() copies its JSON fields but NEVER assigns
   `_use_toggle_enabled` (water_sponge_component.lua:15-33); the field is read
   only by the listener gate at :88, so the 'stonehearth_ace:enabled_changed'
   listener is never created for any sponge in the game.

   The wooden cistern carries toggle_enabled, a water_gate and a
   rainfall-based sponge (wooden_cistern.json:71-85). Closing the tap
   changes model and collision through the gate component, but the
   sponge never learns about it: the rainfall tick branch keeps
   creating and releasing water (:250-267, :303-356) while the UI says
   collection is off.

   Contract form (VERIFIED V-388): explicit JSON opt-in on the cistern
   (data/v388_cistern_toggle.json, mixed into the entity) that the
   component then reads -- never a blanket change for third-party
   sponges that merely happen to own a toggle. Exactly ONE listener,
   created through the component's existing lifecycle so its own
   destroy() tears it down; unknown URI/API/source shape runs stock.

   Actual-state rule (G-792 contract): an opted-in sponge follows the
   toggle component's REAL value. Stock `_on_enabled_changed` flips
   from the sponge's old flags and stock `_update_weather` re-enables
   both directions on rain, so an open tap collected again on every
   weather/startup/V-368 refresh and a repeated open event re-armed it.
   Here every refresh recomputes from rain/shelter and the flow is
   clamped to off while the tap is open; closing recomputes rain.

   G-873: every wrapper, initialize included, starts with the MPGate branch
   so a latched multiplayer session never arms the opt-in field that stock
   post_activate would later read; the DELIVERED receipt is bound to the
   first flow flag the clamp actually changed, not to the opt-in itself.
]]

local V388 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v388'))
local _installed = false
local _c = { inits = 0, opted_in = 0, listeners = 0, refreshes = 0, clamped = 0, cell_clamped = 0, delivered = 0, err = 0 }
V388.counters = _c
-- Cell provenance (G-849): clamps driven by the cell are booked in
-- cell_clamped and never consume the product receipt.
V388._in_cell = false

-- Tap state of an opted-in cistern: the toggle component's actual value
-- (toggle_enabled_component.lua:64-66), never the sponge's own flags. A
-- missing toggle reads as closed, which is the stock outcome.
local function _tap_open(self)
   local ok, open = pcall(function()
      local e = self._entity
      local tc = e and e:get_component('stonehearth_ace:toggle_enabled')
      return tc ~= nil and tc:get_enabled() == true
   end)
   return ok and open == true
end
V388._tap_open = _tap_open

local function _install()
   local WS = radiant.mods.require('stonehearth_ace.components.water_tools.water_sponge_component')
   assert(type(WS) == 'table', 'WaterSpongeComponent missing')
   assert(rawget(WS, '_sperf_v388') == nil, 'already patched')
   -- Every wrapped method must still be the stock body this contract was
   -- written against; any drift leaves the component untouched.
   local function pin(name, first, last)
      local f = WS[name]
      assert(type(f) == 'function', name .. ' missing')
      local d = debug.getinfo(f, 'S')
      assert(d.short_src:find('water_sponge_component', 1, true)
         and d.linedefined == first and d.lastlinedefined == last,
         name .. ' drifted: ' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
      return f
   end
   local old_init = pin('initialize', 15, 33)
   local old_on_enabled_changed = pin('_on_enabled_changed', 269, 280)
   local old_set_enabled = pin('set_enabled', 282, 289)
   -- The gate this fix feeds must still be the one at :88; if ACE ever
   -- assigns the field itself, this patch must not double-arm it.
   assert(type(WS._update_weather) == 'function', '_update_weather missing')
   local MPG = require 'lib.mp_gate'
   WS._sperf_v388 = true

   WS.initialize = function(self, ...)
      -- SP-only from the first branch: a latched session never gains the
      -- opt-in field, so stock post_activate arms nothing extra there.
      if MPG.latched() then return old_init(self, ...) end
      local r = old_init(self, ...)
      local ok = pcall(function()
         _c.inits = _c.inits + 1
         -- Opt-in only: the field exists solely on entities our JSON
         -- mixinto touched, so third-party sponges are untouched.
         if self._json and self._json.use_toggle_enabled == true then
            self._use_toggle_enabled = true
            self._sperf_v388_optin = true
            _c.opted_in = _c.opted_in + 1
         end
      end)
      if not ok then _c.err = _c.err + 1 end
      return r
   end

   -- Opted-in rainfall sponge: a toggle event recomputes from the actual
   -- tap and weather instead of flipping the old flags (:269-280).
   WS._on_enabled_changed = function(self, enabled)
      if MPG.latched() or self._sperf_v388_optin ~= true or not self._rainfall_based then
         return old_on_enabled_changed(self, enabled)
      end
      _c.refreshes = _c.refreshes + 1
      return self:_update_weather()
   end

   -- Stock _update_weather/_startup keep deciding rate and rain; the clamp
   -- only forbids flow while the tap is open. Both-false requests and every
   -- non-opted sponge pass straight through.
   WS.set_enabled = function(self, input, output)
      if not MPG.latched() and self._sperf_v388_optin == true and self._rainfall_based
         and (input or output) and _tap_open(self) then
         if V388._in_cell then _c.cell_clamped = _c.cell_clamped + 1 else _c.clamped = _c.clamped + 1 end
         -- One bounded receipt per VM at the first flow flag the clamp
         -- actually changed: stock would have collected with the tap open.
         if _c.delivered == 0 and not V388._in_cell then
            _c.delivered = 1
            log:always('V388 DELIVERED #1 open-tap cistern flow clamped off (stock requested input=%s output=%s)',
               tostring(input), tostring(output))
         end
         return old_set_enabled(self, false, false)
      end
      return old_set_enabled(self, input, output)
   end

   log:always('PATCH v388_fix INSTALLED (cistern opts in to the sponge toggle gate ACE never fed; flow follows the actual tap; MP delegates to stock)')
end

-- V388CELL (gate v388_cell): proves the opt-in reaches the gate and stays
-- narrow, and that the clamp follows the real tap, without rain or a live
-- cistern.
local function _run_cell()
   local WS = radiant.mods.require('stonehearth_ace.components.water_tools.water_sponge_component')
   assert(rawget(WS, '_sperf_v388') == true, 'cell requires the fix installed')
   local fails = {}
   local function check(cond, name) if not cond then fails[#fails + 1] = name end end

   -- Stock initialize reads radiant.entities.get_json(self), which a
   -- synthetic table cannot satisfy; the wrapper's own post-step is
   -- what this cell proves, so the stock call is neutralised for the
   -- duration and restored immediately after.
   local real_get_json = radiant.entities.get_json
   local synth = nil
   radiant.entities.get_json = function(o)
      if synth ~= nil and o == synth then return o._json end
      return real_get_json(o)
   end
   local function init_synth(tbl)
      synth = tbl
      local ok, err = pcall(WS.initialize, tbl)
      synth = nil
      if not ok then error(err, 0) end
   end

   -- Leg 1: an opted-in JSON shape sets the flag the gate reads.
   local a = { _json = { use_toggle_enabled = true } }
   init_synth(a)
   check(a._use_toggle_enabled == true and a._sperf_v388_optin == true, 'opt-in sets the gate flag')

   -- Leg 2: a third-party sponge WITHOUT the field is untouched.
   local b = { _json = { rainfall_based = true } }
   init_synth(b)
   check(b._use_toggle_enabled ~= true and b._sperf_v388_optin == nil, 'sponge without opt-in stays stock')

   -- Leg 3: an explicit false is not an opt-in either.
   local c = { _json = { use_toggle_enabled = false } }
   init_synth(c)
   check(c._use_toggle_enabled ~= true, 'explicit false stays stock')
   radiant.entities.get_json = real_get_json

   -- Leg 4: the real cistern JSON carries the opt-in after our mixinto.
   local seen = false
   pcall(function()
      local j = radiant.resources.load_json('stonehearth_ace:gizmos:wooden_cistern')
      local comp = j and j.components and j.components['stonehearth_ace:water_sponge']
      seen = comp ~= nil and comp.use_toggle_enabled == true
   end)
   check(seen, 'wooden cistern JSON carries use_toggle_enabled')

   -- Legs 5-6: the clamp reads the real toggle. A synthetic opted-in
   -- rainfall sponge with a fake toggle component: open tap forces both
   -- flags off, closed tap passes the request through.
   local tap = { enabled = true }
   local fake = setmetatable({
      _sperf_v388_optin = true, _rainfall_based = true, _sv = {}, _json = {},
      __saved_variables = { mark_changed = function() end },
      _entity = { get_component = function(_, name)
         if name == 'stonehearth_ace:toggle_enabled' then
            return { get_enabled = function() return tap.enabled end }
         end
         return nil
      end },
   }, { __index = WS })
   local okc, errc = pcall(function()
      fake:set_enabled(true, true)
      check(fake._sv.input_enabled == false and fake._sv.output_enabled == false, 'open tap clamps flow off')
      tap.enabled = false
      fake:set_enabled(true, true)
      check(fake._sv.input_enabled == true and fake._sv.output_enabled == true, 'closed tap passes flow through')
   end)
   if not okc then fails[#fails + 1] = 'clamp legs threw: ' .. tostring(errc) end

   log:always('V388CELL %s legs=6 inits=%d opted_in=%d clamped=%d%s',
      #fails == 0 and 'PASS' or 'FAIL', _c.inits, _c.opted_in, _c.clamped,
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V388.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v388_fix', true) ~= true then
      log:always('PATCH v388_fix SKIPPED (kill switch mods.aoc.v388_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v388_fix SKIPPED err=' .. tostring(err))
      return
   end
   local want_cell = radiant.util.get_config('v388_cell', false)
   if want_cell == true or want_cell == 'true' then
      -- Cells in this install phase run INLINE in the world-ready
      -- callback. Install happens before the world exists, and
      -- anything scheduled in that phase -- realtime timers and
      -- gameloop listeners alike -- is discarded at world creation.
      -- The cell needs live services, not simulation.
      local fired = false
      local function arm_cell()
         if fired then return end
         fired = true
         V388._in_cell = true
         local okc, errc = pcall(_run_cell)
         V388._in_cell = false
         if not okc then log:always('V388CELL FAIL err=%s', tostring(errc)) end
      end
      -- The benchmark's synchronous world-ready hook is the event a cells_boot
      -- village boot actually fires (batch37: install + new_game listeners,
      -- no row); new_game/game_loaded stay for other boot paths.
      radiant.events.listen_once(radiant, 'aoc:benchmark:world_ready', arm_cell)
      radiant.events.listen_once(radiant, 'radiant:new_game', arm_cell)
      radiant.events.listen_once(radiant, 'radiant:game_loaded', arm_cell)
   end
end

return V388
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b3aea4d2
