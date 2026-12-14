--[[
   V-372 (gate v372_fix, default ON since 2026-09-12 after the batch178b/178c fix+control cells and the batch182 fired-shot carrier; kill switch mods.aoc.v372_fix=false; blue contract G928 /
   P678 package V372, 2026-09-11): stock AttributesComponent:_get_default_value (attributes_component.lua:293-296)
   answers 0 for any attribute without a constants default. ACE's holding_net_trapped buff (data/buffs/
   holding_net_trapped/holding_net_trapped_buff.json:20-23) adds 0.2 to multiplicative_dmg_received_modifier on
   whatever it lands on; a net thrower (entities/gizmos/net_thrower/net_thrower.json:36-45 defines only max_health
   and menace) therefore materializes base 0 and an effective multiplier of 0.2 where the neutral 1 (1.2) was
   meant -- ace_combat_service.lua:166-169 multiplies received damage by it.

   Fix (the contract's exact seam): a wrapper on the live class's _get_default_value that returns 1 only for the
   admitted absent-attribute default -- name multiplicative_dmg_received_modifier, live entity with the exact URI
   stonehearth_ace:gizmos:net_thrower, the pinned first-party attribute JSON (max_health basic 120, menace basic
   13, no entry for the name), no saved definition (_sv._attribute_data[name] == nil), no entry of any kind in
   _incoming_json or _json for the name, and still no constants default. Every other branch delegates once to the
   captured stock body. Nothing else is wrapped: modify_attribute still runs has_attribute -> default ->
   set_attribute -> modifier -> recalculate unchanged, get_attribute's read stays nonmutating, saved or incoming
   definitions (including a legitimate or historical 0) are never overridden, no migration of stored 0.

   Receipt (C-720 rule 3): one bounded `V372 DELIVERED #1` only when the admitted 1 is MATERIALIZED -- the caller
   is modify_attribute's default line (:335, bound through debug.getinfo on the calling frame); the nonmutating
   read from get_attribute (:288) never books it. Cell provenance goes to cell_admitted under V372._cell_active.
]]

local MPGate = require 'lib.mp_gate'

local V372 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v372'))
local _installed = false
local _c = { calls = 0, delegated_mp = 0, foreign = 0, defined = 0, admitted_read = 0, admitted_materialize = 0,
             cell_admitted = 0, delivered = 0 }
V372.counters = _c
V372._cell_active = false

local NAME = 'multiplicative_dmg_received_modifier'
local URI = 'stonehearth_ace:gizmos:net_thrower'
local SRC = 'attributes_component'
-- the exact stock lines that call _get_default_value: modify_attribute's materializing default and get_attribute's read
local LINE_MATERIALIZE = 335
local LINE_READ = 288

local function _basename(short_src)
   local s = tostring(short_src):gsub('\\', '/')
   return s:match('([^/]+)%.lua$') or s
end

local function _pin(fn, name, lo, hi)
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(_basename(d.short_src) == SRC and d.linedefined == lo and d.lastlinedefined == hi,
      name .. ' drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   return fn
end

-- The pinned first-party attribute JSON of the carrier: exactly max_health basic 120 and menace basic 13.
local function _pinned_json(js)
   if type(js) ~= 'table' then return false end
   local n = 0
   for _ in pairs(js) do n = n + 1 end
   if n ~= 2 then return false end
   local mh, me = js.max_health, js.menace
   return type(mh) == 'table' and mh.type == 'basic' and mh.value == 120
      and type(me) == 'table' and me.type == 'basic' and me.value == 13
end

-- Read-only admission on the live component; every failure delegates to stock.
local function _admitted(self, name, defaults)
   if name ~= NAME then return false end
   if defaults and defaults[NAME] ~= nil then _c.defined = _c.defined + 1; return false end
   local e = rawget(self, '_entity')
   if not (e and type(e.is_valid) == 'function' and e:is_valid() and e:get_uri() == URI) then
      _c.foreign = _c.foreign + 1
      return false
   end
   local sv = rawget(self, '_sv')
   if type(sv) ~= 'table' or type(sv._attribute_data) ~= 'table' then _c.foreign = _c.foreign + 1; return false end
   if sv._attribute_data[NAME] ~= nil then _c.defined = _c.defined + 1; return false end
   local inc = rawget(self, '_incoming_json')
   if type(inc) == 'table' and inc[NAME] ~= nil then _c.defined = _c.defined + 1; return false end
   local js = rawget(self, '_json')
   if type(js) == 'table' and js[NAME] ~= nil then _c.defined = _c.defined + 1; return false end
   -- the effective attribute JSON must be the pinned first-party shape (whichever of the two tables holds it)
   if not (_pinned_json(js) or _pinned_json(inc)) then _c.foreign = _c.foreign + 1; return false end
   return true
end

-- Receipt postcondition (G-931): the admitted 1 counts as materialized only when the same component holds a basic
-- attribute with value 1 after modify_attribute's set_attribute ran. The check is deferred one game loop; the
-- pending entry is dropped (counted as receipt_unconfirmed) when the postcondition never appears.
V372._pending = {}
V372._pending_n = 0
_c.receipt_unconfirmed = 0

function V372._check_pending()
   local list = V372._pending
   V372._pending = {}
   V372._pending_n = 0
   for _, p in ipairs(list) do
      local ac = p.component
      local sv = ac and rawget(ac, '_sv')
      local data = sv and type(sv._attribute_data) == 'table' and sv._attribute_data[NAME] or nil
      local holds = type(data) == 'table' and data.value == 1
      if holds and _c.delivered == 0 then
         _c.delivered = 1
         local id = -1
         pcall(function() id = ac._entity:get_id() end)
         log:always('V372 DELIVERED #1 net thrower %d materialized %s at the neutral base 1 where the shipped default would have created 0 (modify_attribute :335; postcondition: basic value 1 present on the same component)', id, NAME)
      elseif not holds then
         _c.receipt_unconfirmed = _c.receipt_unconfirmed + 1
      end
   end
end

function V372._queue_receipt(component)
   if V372._pending_n >= 8 then return end
   V372._pending_n = V372._pending_n + 1
   V372._pending[V372._pending_n] = { component = component }
   if V372._pending_n == 1 then
      local ok = pcall(function() radiant.on_game_loop_once('v372 receipt postcondition', V372._check_pending) end)
      if not ok then V372._check_pending() end
   end
end

-- Exposed for the offline test: wraps the live class in place.
function V372._wrap(C, constants_defaults)
   assert(type(C) == 'table', 'AttributesComponent missing')
   assert(rawget(C, '_aoc_v372') == nil, 'already patched')
   local old = _pin(C._get_default_value, '_get_default_value', 293, 296)
   -- The composition the admission relies on, in the shapes it was written against.
   _pin(C._get_attribute_data, '_get_attribute_data', 259, 269)
   _pin(C.get_attribute, 'get_attribute', 274, 291)
   _pin(C.has_attribute, 'has_attribute', 298, 301)
   _pin(C.set_attribute, 'set_attribute', 305, 331)
   _pin(C.modify_attribute, 'modify_attribute', 333, 358)
   _pin(C.create, 'create', 80, 90)
   _pin(C.restore, 'restore', 92, 125)
   C._aoc_v372 = true
   C._get_default_value = function(self, name)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(self, name)
      end
      _c.calls = _c.calls + 1
      if not _admitted(self, name, constants_defaults) then
         return old(self, name)
      end
      -- Which stock line asked: only modify_attribute's default (:335) materializes the value.
      local caller = debug.getinfo(2, 'Sl')
      local from_stock = caller and _basename(caller.short_src) == SRC
      local line = caller and caller.currentline or -1
      if V372._cell_active then
         _c.cell_admitted = _c.cell_admitted + 1
      elseif from_stock and line == LINE_MATERIALIZE then
         _c.admitted_materialize = _c.admitted_materialize + 1
         -- G-931: the getter runs before set_attribute completes, so the receipt is booked only once the
         -- postcondition holds on the same entity (base 1 present), checked on the next game loop
         if _c.delivered == 0 then
            V372._queue_receipt(self)
         end
      elseif from_stock and line == LINE_READ then
         _c.admitted_read = _c.admitted_read + 1
      else
         -- an unknown caller of the seam: still the admitted default, counted apart
         _c.admitted_read = _c.admitted_read + 1
      end
      return 1
   end
end

local function _install()
   local C = radiant.mods.require('stonehearth.components.attributes.attributes_component')
   -- the stock component reads stonehearth's constants module (exposed as stonehearth.constants); a bare require of that
   -- name from this mod resolves aoc's own tree instead (batch178 v178a: "constants.attributes.defaults missing")
   local constants = type(stonehearth) == 'table' and stonehearth.constants or nil
   if type(constants) ~= 'table' then constants = radiant.mods.require('stonehearth.constants') end
   local defaults = type(constants) == 'table' and type(constants.attributes) == 'table' and constants.attributes.defaults or nil
   assert(type(defaults) == 'table', 'stonehearth.constants.attributes.defaults missing')
   assert(defaults[NAME] == nil, 'stock now defines a default for ' .. NAME)
   V372._wrap(C, defaults)
end

function V372.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v372_fix', true) == false then
      log:always('PATCH v372_fix SKIPPED (kill switch mods.aoc.v372_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v372_fix %s', ok and 'INSTALLED (net thrower multiplicative_dmg_received_modifier defaults to the neutral 1 when absent; saved/incoming/json definitions untouched; MP runs stock)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v372', _c) end)
   end
end

return V372
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1c9ffc8c
