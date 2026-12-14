--[[
   V-049 one-shot timer retirement mark (default on; kill switch mods.aoc.v049_fix=false; SP only via lib.mp_gate).

   Stock TimerController:fire (radiant/controllers/timer_controller.lua:58-83) clears a one-shot's _fn (:70) and marks
   the controller's datastore changed (:72) before the callback; when the callback leaves the timer inactive, fire
   retires it (:80-82) in the same call. DataStore.mark_changed reaches the native trace/stream publication with no
   equality gate (G-1148), for state that is retired before anything reads it: the class has a dynamic sv
   (persistence reads the live _sv, :4-9), TimeTracker and destroy skip the mark for that reason (:26-31,
   time_tracker_controller.lua:54-108), and nothing traces a timer's datastore.

   Fix, for a source-pinned callback cohort only (G-387, G-1148): a replica of fire that leaves out the pre-callback
   mark when the timer is a one-shot whose callback runs one of the producers in COHORT. Each of them re-arms through a
   NEW controller, never binds, resets or saves through the one that is firing, and server Lua has no synchronous
   save a callback could reach (producer audit for this module: happiness_component.lua:705-707,
   ace_growing_component.lua:155-186, ace_renewable_resource_node_component.lua:366/453-456, ace_evolve_component.lua:146/165,
   vine_component.lua:336/351, periodic_interaction_component.lua:762-772, ace_shepherd_pasture_component.lua:617-667,
   herbalist_planter_component.lua:405-470; saves start in the UI, save_view.js:180). The cohort is identified by the
   function the callback really runs -- the closure itself, or binding.obj[binding.fn] as radiant.invoke resolves it
   (commons.lua:192-194) -- by its module path and first line. A moved body leaves the cohort; an edited body that still
   starts on the same line stays in it, and is then covered by the two safety exits below.
   Every other fire is the stock body: repeating timers, the no-callback kill path, unknown callbacks, MP.
   Safety exits that restore stock's dirty state: a bind() of the firing controller inside its own callback marks
   before writing (the G-387 rebind, also when the callback throws later), and a cohort callback that leaves the timer
   active marks after it. The pinned producers do neither; both are counted.
   Installs after V-760, which admits only the stock fire body. Receipt: one bounded `V049 DELIVERED #1` the first time,
   outside a cell, a one-shot cohort timer retires without the mark.
]]

local MPGate = require 'lib.mp_gate'

local V049 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v049'))
local _installed = false
local _active = false
local _c = { fires = 0, cohort = 0, one_shot_stock = 0, repeating = 0, no_fn = 0, rebind_marks = 0, active_after = 0,
             delegated_mp = 0, faults = 0, delivered = 0 }
V049.counters = _c
V049.by_key = {}
V049._cell_active = false

V049.PINS = {
   fire = { 'radiant/controllers/timer_controller.lua', 58, 83, '836537fb:793' },
   bind = { 'radiant/controllers/timer_controller.lua', 33, 35, '4412c8c1:126' },
}

-- first line -> { module path the source must end with, counter key } of the function a cohort callback runs
V049.COHORT = {
   [733] = { 'stonehearth/components/happiness/happiness_component.lua', 'happiness_component:733' },                     -- expire thought (closure)
   [177] = { 'stonehearth_ace/monkey_patches/ace_growing_component.lua', 'ace_growing_component:177' },                   -- crop/plant growth (_grow)
   [441] = { 'stonehearth_ace/monkey_patches/ace_renewable_resource_node_component.lua', 'ace_renewable_resource_node_component:441' },   -- renew (closure)
   [449] = { 'stonehearth_ace/monkey_patches/ace_renewable_resource_node_component.lua', 'ace_renewable_resource_node_component:449' },   -- half-renew model (closure)
   -- ACE 0.9.6.22b: the same two closures ten lines down (set_custom_model_variant came in above them; no function
   -- starts on these lines in 0.9.6.22, nor on 441/449 in 0.9.6.22b); counted under the same keys
   [451] = { 'stonehearth_ace/monkey_patches/ace_renewable_resource_node_component.lua', 'ace_renewable_resource_node_component:441' },   -- renew (closure, 0.9.6.22b)
   [459] = { 'stonehearth_ace/monkey_patches/ace_renewable_resource_node_component.lua', 'ace_renewable_resource_node_component:449' },   -- half-renew model (closure, 0.9.6.22b)
   -- ACE 0.9.6.22c: the same two closures seven lines up from 0.9.6.22b (the attributes block left activate)
   [444] = { 'stonehearth_ace/monkey_patches/ace_renewable_resource_node_component.lua', 'ace_renewable_resource_node_component:441' },   -- renew (closure, 0.9.6.22c)
   [452] = { 'stonehearth_ace/monkey_patches/ace_renewable_resource_node_component.lua', 'ace_renewable_resource_node_component:449' },   -- half-renew model (closure, 0.9.6.22c)
   [145] = { 'stonehearth_ace/monkey_patches/ace_evolve_component.lua', 'ace_evolve_component:145' },                     -- evolve
   [335] = { 'stonehearth_ace/components/vine/vine_component.lua', 'vine_component:335' },                                -- vine try_grow
   [762] = { 'stonehearth_ace/components/periodic_interaction/periodic_interaction_component.lua', 'periodic_interaction_component:762' },   -- general cooldown
   [768] = { 'stonehearth_ace/components/periodic_interaction/periodic_interaction_component.lua', 'periodic_interaction_component:768' },   -- interaction cooldown
   [617] = { 'stonehearth_ace/monkey_patches/ace_shepherd_pasture_component.lua', 'ace_shepherd_pasture_component:617' },   -- spawn grass
   [405] = { 'stonehearth_ace/components/herbalist_planter/herbalist_planter_component.lua', 'herbalist_planter_component:405' },   -- planter growth
   [468] = { 'stonehearth_ace/components/herbalist_planter/herbalist_planter_component.lua', 'herbalist_planter_component:468' },   -- planter bonus growth
}

local _method_key = setmetatable({}, { __mode = 'k' })   -- class method -> cohort key or false

local function _key_of(f)
   local d = debug.getinfo(f, 'S')
   local e = V049.COHORT[d.linedefined]
   if not e then return false end
   local src = tostring(d.source):gsub('\\', '/'):lower()
   return (src:sub(-#e[1]) == e[1]) and e[2] or false
end

-- the cohort key of a timer callback, or false
function V049.cohort_key(fn)
   if type(fn) == 'function' then
      return _key_of(fn)
   end
   if type(fn) == 'table' and fn.type == 'binding' and fn.obj ~= nil and type(fn.fn) == 'string' then
      local f = fn.obj[fn.fn]
      if type(f) ~= 'function' then return false end
      local k = _method_key[f]
      if k == nil then
         k = _key_of(f)
         _method_key[f] = k
      end
      return k
   end
   return false
end

local _firing = nil   -- the controller whose cohort callback runs without the pre-callback mark
local _rebound = false

local function _book(key)
   _c.cohort = _c.cohort + 1
   V049.by_key[key] = (V049.by_key[key] or 0) + 1
   if V049._cell_active or _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function() log:always('V049 DELIVERED #1 a one-shot %s timer retired without a datastore mark for its already retired state', key) end)
end

local function _matches(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local V760 = require 'patches.v760_timerreason'
   local h = V760.body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

function V049.wrap(TC)
   assert(type(TC) == 'table', 'TimerController missing')
   assert(rawget(TC, '_aoc_v049') == nil, 'already patched')
   for name, pin in pairs(V049.PINS) do
      local ok, why = _matches(rawget(TC, name), pin)
      assert(ok, 'TimerController.' .. name .. ' is not the pinned stock body: ' .. tostring(why))
   end
   local stock_fire, stock_bind = rawget(TC, 'fire'), rawget(TC, 'bind')
   rawset(TC, '_aoc_v049', { fire = stock_fire, bind = stock_bind })

   TC.bind = function(self, fn)
      if _firing ~= nil and rawequal(self, _firing) then
         -- a rebind of the firing controller: stock had marked before the callback
         _rebound = true
         _c.rebind_marks = _c.rebind_marks + 1
         self.__saved_variables:mark_changed()
      end
      return stock_bind(self, fn)
   end

   -- replica of fire :58-83 for a one-shot cohort callback; every other fire runs stock_fire
   TC.fire = function(self, now)
      _firing = nil   -- a cohort callback that threw last time left it set; fires never nest (set_now :55-56)
      if not _active then return stock_fire(self, now) end
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return stock_fire(self, now)
      end
      _c.fires = _c.fires + 1
      local fn = self._sv._fn
      if not fn then
         _c.no_fn = _c.no_fn + 1
         return stock_fire(self, now)
      end
      if self._sv._repeating then
         _c.repeating = _c.repeating + 1
         return stock_fire(self, now)
      end
      local ok, key = pcall(V049.cohort_key, fn)
      if not ok or not key then
         if not ok then _c.faults = _c.faults + 1 end
         _c.one_shot_stock = _c.one_shot_stock + 1
         return stock_fire(self, now)
      end

      self._sv._fn = nil
      -- :72 is not run: the state it would publish is retired below
      _firing, _rebound = self, false
      if type(fn) == 'function' then
         fn()
      else
         radiant.invoke(fn)
      end
      _firing = nil

      if not self._sv._fn then
         self:destroy()
         _book(key)
      elseif not _rebound then
         _c.active_after = _c.active_after + 1
         self.__saved_variables:mark_changed()
      end
   end
end

function V049.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v049_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v049_fix', true) == false then
      log:always('PATCH v049_fix SKIPPED (kill switch mods.aoc.v049_fix=false)')
      return
   end
   local ok, err = pcall(function() V049.wrap(radiant.mods.require('radiant.controllers.timer_controller')) end)
   if ok then _active = true end
   log:always('PATCH v049_fix %s', ok and 'INSTALLED (a one-shot timer of the pinned producer cohort retires without the pre-callback datastore mark; rebind and still-active callbacks mark; MP delegates to stock; kill switch mods.aoc.v049_fix=false)'
      or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v049', _c) end)
      if radiant.util.get_config('v049_census', false) == true then
         radiant.set_realtime_interval('v049 sum', 60000, function()
            pcall(function()
               local keys = {}
               for k, n in pairs(V049.by_key) do keys[#keys + 1] = k .. '=' .. n end
               table.sort(keys)
               log:always('V049SUM fires=%d cohort=%d one_shot_stock=%d repeating=%d no_fn=%d rebind_marks=%d active_after=%d mp=%d faults=%d keys=[%s]',
                  _c.fires, _c.cohort, _c.one_shot_stock, _c.repeating, _c.no_fn, _c.rebind_marks, _c.active_after, _c.delegated_mp, _c.faults, table.concat(keys, ' '))
            end)
         end)
      end
   end
end

V049._set_active = function(on) _active = on == true end
V049._reset_for_test = function()
   _installed, _active, _firing, _rebound = false, false, nil, false
   for k in pairs(_c) do _c[k] = 0 end
   V049.by_key = {}
end

return V049
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1adc3e1a
