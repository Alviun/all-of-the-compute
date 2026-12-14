--[[
   V-671 (gate v671_fix, default ON since 2026-09-11 after the batch130 fix/control cells;
   kill switch mods.aoc.v671_fix=false; the native boundary stays yellow): stock
   rabbit_biped_fur_brown2/gray2/pink2_material_map.json key the blush colour as
   stonehearth:stonehearth:rabbit_biped:skin:blush_2 (doubled namespace) while the skin_2
   palette tags it stonehearth:rabbit_biped:skin:blush_2, so the blush entry of the three _2
   fur styles never matches a palette tag.

   Fix: AOC ships byte-equal copies of the three maps with only that key corrected
   (aoc/data/materials/, verified against the stock files at install: same key count, every
   other entry identical). CustomizationComponent:_add_style (customization_component.lua:
   209-231, span and body hash pinned) is replaced by a replica that calls the instance's
   get_style_info once, as stock does, and adds and records the AOC copy for exactly those
   three stock material maps; the recorded style_info names the added path, so _remove_style
   (every caller passes the recorded path) removes it. No instance slot is ever written
   (G1081/G-1220: the earlier temporary get_style_info slot read the getter twice and could
   delete a foreign slot installed during the native callback). Every other style, model
   variants and the customization indices are stock. MPGate.latched() is the first branch.
   One bounded `V671 DELIVERED #1` receipt on the first natural substitution.
   V-664 wraps this replica (V671.replica/V671.stock_add_style), not the stock body.
]]

local MPGate = require 'lib.mp_gate'

local V671 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v671'))
local clog = require('lib.quiet_log').wrap(radiant.log.create_logger('customization'))   -- the stock body's logger
local _installed = false
local _c = { adds = 0, substituted = 0, cell_substituted = 0, delivered = 0, err = 0 }
V671.counters = _c
V671._cell_active = false

local WRONG_KEY = 'stonehearth:stonehearth:rabbit_biped:skin:blush_2'
local RIGHT_KEY = 'stonehearth:rabbit_biped:skin:blush_2'
local MAP = {
   ['/stonehearth/data/materials/material_maps/rabbit_biped_fur_brown2_material_map.json'] = '/aoc/data/materials/rabbit_biped_fur_brown2_material_map.json',
   ['/stonehearth/data/materials/material_maps/rabbit_biped_fur_gray2_material_map.json'] = '/aoc/data/materials/rabbit_biped_fur_gray2_material_map.json',
   ['/stonehearth/data/materials/material_maps/rabbit_biped_fur_pink2_material_map.json'] = '/aoc/data/materials/rabbit_biped_fur_pink2_material_map.json',
}
V671.MAP = MAP

-- customization_component.lua:13-20
local CUSTOMIZATION = { NONE = '[none]', MATERIAL_MAP = 'material_map', MODEL = 'model', DEFAULT_VARIANT = 'default' }
local SRC = 'components/customization/customization_component.lua'
-- stonehearth release-949: span and string.dump body hash (V-630's body_hash form, the same pin as V-664)
local PIN_ADD_STYLE = { 209, 231, '83750d59:1178' }

local function _count(t)
   local n = 0
   for _ in pairs(t) do n = n + 1 end
   return n
end

-- True when the AOC copy is the stock map with only the blush key corrected.
function V671._is_corrected_copy(stock, aoc)
   if type(stock) ~= 'table' or type(aoc) ~= 'table' then
      return false, 'not tables'
   end
   if type(stock[WRONG_KEY]) ~= 'table' or stock[RIGHT_KEY] ~= nil then
      return false, 'stock map does not carry the doubled key'
   end
   if type(aoc[RIGHT_KEY]) ~= 'table' or aoc[WRONG_KEY] ~= nil then
      return false, 'aoc copy does not carry the corrected key'
   end
   if _count(stock) ~= _count(aoc) then
      return false, 'key count differs'
   end
   for k, v in pairs(stock) do
      local other = (k == WRONG_KEY) and aoc[RIGHT_KEY] or aoc[k]
      if type(v) ~= 'table' or type(other) ~= 'table' or v.color ~= other.color or _count(v) ~= _count(other) then
         return false, 'entry differs: ' .. tostring(k)
      end
   end
   return true
end

local function _pin(fn)
   assert(type(fn) == 'function', '_add_style missing')
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('\\', '/')
   assert(src:sub(-#SRC) == SRC and d.linedefined == PIN_ADD_STYLE[1] and d.lastlinedefined == PIN_ADD_STYLE[2],
      '_add_style drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = require('patches.v630_legacylist').body_hash(fn)
   assert(h == PIN_ADD_STYLE[3], '_add_style body differs: read ' .. tostring(h or why) .. ' pinned ' .. PIN_ADD_STYLE[3])
end

local function _booked(file_path)
   if V671._cell_active then
      _c.cell_substituted = _c.cell_substituted + 1
      return
   end
   _c.substituted = _c.substituted + 1
   if _c.delivered == 0 then
      _c.delivered = 1
      log:always('V671 DELIVERED #1 (%s -> corrected AOC copy with %s)', tostring(file_path), RIGHT_KEY)
   end
end

-- The replica of customization_component.lua:209-231; exposed for the offline test.
function V671._make(orig)
   return function(self, subcategory, style)
      if MPGate.latched() then
         return orig(self, subcategory, style)
      end
      _c.adds = _c.adds + 1
      local file_path, variant_type = self:get_style_info(subcategory, style)
      local stock_path = file_path
      local substitute = style ~= CUSTOMIZATION.NONE and variant_type == CUSTOMIZATION.MATERIAL_MAP
         and file_path and MAP[file_path]
      if substitute then
         file_path = substitute
      end

      if style ~= CUSTOMIZATION.NONE and file_path then
         if variant_type == CUSTOMIZATION.MATERIAL_MAP then
            self._entity:get_component('render_info'):add_material_map(file_path)
            clog:info('adding material map %s to entity %s', file_path, self._entity)
         elseif variant_type == CUSTOMIZATION.MODEL then
            self._entity:add_component('model_variants'):get_variant(CUSTOMIZATION.DEFAULT_VARIANT):add_model(file_path)
            clog:info('adding model variant %s to entity %s', file_path, self._entity)
         end
      end

      local style_info = {
         style = style,
         file_path = file_path,
         variant_type = variant_type,
         subcategory = subcategory,
      }

      self:_set_added_styles(subcategory, style_info)
      if substitute then
         _booked(stock_path)
      end
   end
end

-- Replaces _add_style on the customization class; exposed for the offline test.
function V671._wrap(C)
   assert(type(C) == 'table', 'CustomizationComponent missing')
   assert(rawget(C, '_aoc_v671') == nil, 'already patched')
   local old = rawget(C, '_add_style')
   _pin(old)
   local replica = V671._make(old)
   rawset(C, '_aoc_v671', true)
   rawset(C, '_add_style', replica)
   V671.replica, V671.stock_add_style = replica, old
end

local function _install()
   for stock_path, aoc_path in pairs(MAP) do
      local ok, why = V671._is_corrected_copy(radiant.resources.load_json(stock_path), radiant.resources.load_json(aoc_path))
      assert(ok, tostring(stock_path) .. ': ' .. tostring(why))
   end
   local C = radiant.mods.require('stonehearth.components.customization.customization_component')
   V671._wrap(C)
end

function V671.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v671_fix', true) ~= true then
      log:always('PATCH v671_fix SKIPPED (kill switch mods.aoc.v671_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v671_fix %s', ok and 'INSTALLED (three rabbit _2 fur material maps served from corrected AOC copies; _add_style replica, one get_style_info call; MP delegates to stock)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v671', _c) end)
   end
end

return V671
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 811359cd
