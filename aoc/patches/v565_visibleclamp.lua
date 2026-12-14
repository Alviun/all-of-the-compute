--[[
   V-565 (P13; default ON since 2026-10-02 after its fix/control cells (C-720 rule 1), kill switch mods.aoc.v565_fix=false; SP-only via lib.mp_gate):
   stock AttributesComponent:_recalculate (attributes_component.lua:421-517) copies the COMBINED min/max into
   user_visible_min/max whenever a public modifier is processed (:468, :480). A private clamp processed before a public
   one therefore leaks into the shown value (private max 30, then public max 50: the sheet shows 30), while the reverse
   order shows 50. The effective value is right in both orders.

   Fix: a pinned replica of :421-517 whose only algorithm change is that the visible min/max accumulate from public
   modifiers alone (max(user_visible_min, min_modifier) / min(user_visible_max, max_modifier)). Effective value,
   multiply/add, min-before-max, the floor, the dynamic _on_attribute_data_changed / _recalculate_dependencies calls
   and the dirty mark are the original's; nothing new is saved. MPGate.latched() first -> the captured original.
   V-972 (v972_attrmark.lua, gate v972_fix) may set V565.skip_unchanged_mark: then a recalculation whose value,
   effective value and shown value are all unchanged sends no dirty mark (the datastore is saved whole either way).

   Receipt: one bounded `V565 DELIVERED #1` the first time a real (non-cell) recalculation completed its whole chain
   (publish, dependencies, dirty mark) and published a shown value that differs from the one the original would have
   shown; a throw anywhere in the chain books nothing. Recalculations under V565._cell_active book cell_changed.
]]

local MPGate = require 'lib.mp_gate'
local ErrCtx = require 'lib.err_ctx'

local V565 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v565'))
local _installed = false
local _c = { calls = 0, changed = 0, cell_changed = 0, delegated_mp = 0, delivered = 0, typeless = 0, typeless_delivered = 0 }
V565.counters = _c
V565._cell_active = false
V565.orig = nil

local AC = 'components/attributes/attributes_component.lua'
local AM = 'components/attributes/attribute_modifier.lua'
local PINS = {
   recalculate = { AC, 421, 517, '021dcde2:2369' },
   modify_attribute = { AC, 333, 358, '75c3b382:1064' },
   remove_modifier = { AC, 377, 387, '94250859:527' },
   get_private = { AM, 9, 11, '5453885e:99' },
   get_min = { AM, 33, 35, 'a8d59317:122' },
   get_max = { AM, 41, 43, '703d5dc9:122' },
}
V565.PINS = PINS
-- V-1093: soft pins; a drifted getter is called instead of read in place, nothing is refused
local SOFT_PINS = {
   get_multiply_by = { AM, 17, 19, '469b96d5:130' },
   get_add_by = { AM, 25, 27, 'fdce9949:125' },
}
V565.SOFT_PINS = SOFT_PINS
-- V-1093: the pinned stock getters, filled at install; a sentinel never equals a real getter
local function _no_getter() end
local _get = { private = _no_getter, multiply_by = _no_getter, add_by = _no_getter, min = _no_getter, max = _no_getter }
V565._get = _get

function V565.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil, 'no dump' end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil, 'dump failed' end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil, 'unexpected size_t ' .. tostring(sizet) end
   local len = 0
   for k = sizet, 1, -1 do len = len * 256 + d:byte(12 + k) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil, 'empty body' end
   local h = 5381
   for k = 1, #body do
      h = (h * 33 + body:byte(k)) % 4294967296
   end
   return string.format('%08x:%d', h, #body)
end

local function _pin(fn, name)
   local p = PINS[name] or SOFT_PINS[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower()
   assert(src:sub(-#p[1]) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3],
      name .. ' drifted: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = V565.body_hash(fn)
   assert(h == p[4], name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. p[4])
end

local function _changed(self, name, shown, original)
   if V565._cell_active then
      _c.cell_changed = _c.cell_changed + 1
      return
   end
   _c.changed = _c.changed + 1
   if _c.delivered == 0 then
      _c.delivered = 1
      log:always('V565 DELIVERED #1 %s %s shows %s (a private clamp made the original show %s)', tostring(self._entity), tostring(name), tostring(shown), tostring(original))
   end
end

-- stock attributes_component.lua:421-517; the visible min/max accumulate from public modifiers only (:468, :480)
function V565._fixed(self, name)
   local attribute_data = self._sv._attribute_data[name]
   if not attribute_data then
      log:detail('Trying to recalculate attribute: %s on entity: %s but there was no attribute data. ignoring', name, self._entity)
      return
   end

   local mult_factor = 1.0
   local add_factor = 0.0

   local user_visible_mult_factor = 1.0
   local user_visible_add_factor = 0.0

   local min = nil
   local max = nil
   local user_visible_max = max
   local user_visible_min = min
   local original_visible_min, original_visible_max = nil, nil   -- the original's values, for the receipt only

   -- V-972 (v972_fix sets V565.skip_unchanged_mark): the trio before, so an unchanged recalculation sends no mark
   local pre_v, pre_e, pre_u = attribute_data.value, attribute_data.effective_value, attribute_data.user_visible_value

   local modifier_list = self._modifiers[name]
   if modifier_list then
      for _, modifier in ipairs(modifier_list) do
         local g = modifier.get_private   -- V-1093: a pinned stock getter is its field read; any other is called
         local user_visible
         if g == _get.private then user_visible = not modifier._private else user_visible = not g(modifier) end

         g = modifier.get_multiply_by
         local multiply_by
         if g == _get.multiply_by then multiply_by = modifier._modifiers['multiply_by'] else multiply_by = g(modifier) end
         if multiply_by then
            mult_factor = mult_factor * multiply_by
            if user_visible then
               user_visible_mult_factor = user_visible_mult_factor * multiply_by
            end
         end

         g = modifier.get_add_by
         local add_by
         if g == _get.add_by then add_by = modifier._modifiers['add_by'] else add_by = g(modifier) end
         if add_by then
            add_factor = add_factor + add_by
            if user_visible then
               user_visible_add_factor = user_visible_add_factor + add_by
            end
         end

         g = modifier.get_min
         local min_modifier
         if g == _get.min then min_modifier = modifier._modifiers['min'] else min_modifier = g(modifier) end
         if min_modifier then
            if min then
               min = math.max(min, min_modifier)
            else
               min = min_modifier
            end
            if user_visible then
               user_visible_min = user_visible_min and math.max(user_visible_min, min_modifier) or min_modifier
               original_visible_min = min
            end
         end

         g = modifier.get_max
         local max_modifier
         if g == _get.max then max_modifier = modifier._modifiers['max'] else max_modifier = g(modifier) end
         if max_modifier then
            if max then
               max = math.min(max, max_modifier)
            else
               max = max_modifier
            end
            if user_visible then
               user_visible_max = user_visible_max and math.min(user_visible_max, max_modifier) or max_modifier
               original_visible_max = max
            end
         end
      end
   end

   -- careful, order is important here!
   -- Note: we assume that if this element is a derived element, it's value is already calculated.

   -- V-1276 (patches/v1276_gone.lua sets V565.skip_typeless): an entry stored without a type and without a value is
   -- not an attribute (a mod's JSON with other blocks inside "stonehearth:attributes"); the original raises on it
   -- at every load and the entity's other attributes are not restored. It is left as it is: nothing is computed,
   -- published or marked, as nothing was before the original raised.
   if attribute_data.value == nil and attribute_data.type == nil and V565.skip_typeless then
      _c.typeless = _c.typeless + 1
      if _c.typeless_delivered == 0 and not V565._cell_active then
         _c.typeless_delivered = 1
         log:always('V1276 DELIVERED #1 an attribute entry without type and value was left alone (%s of %s)', ErrCtx.word(name), ErrCtx.kind(self._entity))
      end
      return
   end
   -- V-1267: the original raises here on an attribute without a value (nil * factor, before anything is written);
   -- the same error at the same point, with which attribute of what kind of entity (the uri, never a name)
   if attribute_data.value == nil then
      error(string.format("attempt to perform arithmetic on field 'value' (a nil value) [attribute %s of %s]",
         ErrCtx.word(name), ErrCtx.kind(self._entity)), 1)
   end
   attribute_data.effective_value = attribute_data.value * mult_factor
   attribute_data.effective_value = attribute_data.effective_value + add_factor

   attribute_data.user_visible_value = attribute_data.value * user_visible_mult_factor
   attribute_data.user_visible_value = attribute_data.user_visible_value + user_visible_add_factor
   local original_visible = attribute_data.user_visible_value

   if min then
      attribute_data.effective_value = math.max(min, attribute_data.effective_value)
      if user_visible_min then
         attribute_data.user_visible_value = math.max(user_visible_min, attribute_data.user_visible_value)
      end
      if original_visible_min then
         original_visible = math.max(original_visible_min, original_visible)
      end
   end
   if max then
      attribute_data.effective_value = math.min(max, attribute_data.effective_value)
      if user_visible_max then
         attribute_data.user_visible_value = math.min(user_visible_max, attribute_data.user_visible_value)
      end
      if original_visible_max then
         original_visible = math.min(original_visible_max, original_visible)
      end
   end

   attribute_data.user_visible_value = math.floor(attribute_data.user_visible_value) -- floor the user visible value so we always get an int
   original_visible = math.floor(original_visible)
   local shown = attribute_data.user_visible_value

   -- update our public interface to javascript with the saved value
   self:_on_attribute_data_changed(name, attribute_data)

   --Recalculate all the attributes that depend on this one
   --TODO: hope there's no loops!
   self:_recalculate_dependencies(name)
   -- the public entry is rebuilt from this trio (_on_attribute_data_changed); dependencies mark for themselves
   if V565.skip_unchanged_mark and pre_v == attribute_data.value and pre_e == attribute_data.effective_value
         and pre_u == attribute_data.user_visible_value then
      V565.unchanged_marks_skipped = (V565.unchanged_marks_skipped or 0) + 1
   else
      self.__saved_variables:mark_changed()
   end

   -- receipt only after the whole chain returned, and only for the value it published (public attributes)
   if original_visible ~= shown then
      local published = self._sv.attributes and self._sv.attributes[name]
      if published and published.user_visible_value == shown then
         _changed(self, name, shown, original_visible)
      end
   end
end

function V565._wrap(C)
   local old = rawget(C, '_recalculate')
   V565.orig = old
   C._aoc_v565 = true
   C._recalculate = function(self, name)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(self, name)
      end
      _c.calls = _c.calls + 1
      return V565._fixed(self, name)
   end
end

local function _install()
   local C = radiant.mods.require('stonehearth.components.attributes.attributes_component')
   local M = radiant.mods.require('stonehearth.components.attributes.attribute_modifier')
   assert(type(C) == 'table' and type(M) == 'table', 'attribute classes missing')
   assert(rawget(C, '_aoc_v565') == nil, 'already patched')
   _pin(rawget(C, '_recalculate'), 'recalculate')
   _pin(rawget(C, 'modify_attribute'), 'modify_attribute')
   _pin(rawget(C, '_remove_modifier'), 'remove_modifier')
   _pin(rawget(M, 'get_private'), 'get_private')
   _pin(rawget(M, 'get_min'), 'get_min')
   _pin(rawget(M, 'get_max'), 'get_max')
   _get.private, _get.min, _get.max = rawget(M, 'get_private'), rawget(M, 'get_min'), rawget(M, 'get_max')
   if pcall(_pin, rawget(M, 'get_multiply_by'), 'get_multiply_by') then _get.multiply_by = rawget(M, 'get_multiply_by') end
   if pcall(_pin, rawget(M, 'get_add_by'), 'get_add_by') then _get.add_by = rawget(M, 'get_add_by') end
   V565._wrap(C)
end

function V565.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v565_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v565_fix', true) == false then
      log:always('PATCH v565_fix SKIPPED (kill switch mods.aoc.v565_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v565_fix %s', ok and 'INSTALLED (the shown attribute value takes its clamps from public modifiers only; effective value unchanged; MP delegates to stock)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v565', _c) end)
   end
end

return V565
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 76c89c50
