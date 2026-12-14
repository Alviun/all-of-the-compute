--[[
   V-664 (gate v664_fix, default on; kill switch mods.aoc.v664_fix=false; SP only via lib.mp_gate; Alviun 2026-10-29
   approved the cosmetic change). Human customization packages weight three style names the style index does not have:
   facial_hair `chin_beard` (index: beard_chin), facial_hair `na_beard_1` (index: na_beard) and skin_color `white2`
   (index: white_2). When the random pick lands on one, _add_style (customization_component.lua:209-231) finds no file
   and the hearthling gets no beard / keeps the base skin while its record says the missing style.

   Fix: two pass-throughs (pinned spans and body hashes; with v671_fix on, _add_style is V-671's pinned replica and
   the stock body it replaced is the one pinned here). _add_styles_from_package (:182-207) marks its own call;
   inside that call only, _add_style maps exactly those three missing names to their index names when the missing
   name has no file, the index name has one, and that file is the expected asset (chin_beard.qb, na_beard_1.qb,
   skin_white2_material_map.json). The random pick, its draws, package and category order, weights and locked
   categories are untouched; styles set any other way (change_customization, ACE's cache restore) and already saved
   citizens keep what they have.
]]

local MPGate = require 'lib.mp_gate'

local V664 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v664'))
local _installed = false
local _c = { packages = 0, mapped = 0, mp = 0, delivered = 0 }
V664.counters = _c
V664._cell_active = false
-- missing weighted name -> index name and the asset that index name must point at
V664.MAP = {
   facial_hair = { chin_beard = { 'beard_chin', 'chin_beard.qb' }, na_beard_1 = { 'na_beard', 'na_beard_1.qb' } },
   skin_color = { white2 = { 'white_2', 'skin_white2_material_map.json' } },
}

local CLASS = 'stonehearth.components.customization.customization_component'
local SRC = 'components/customization/customization_component.lua'
-- stonehearth release-949 customization_component.lua: span and string.dump body hash (V-630's body_hash form)
local PINS = {
   _add_styles_from_package = { 182, 207, '63dfa9bb:1194' },
   _add_style = { 209, 231, '83750d59:1178' },
   get_style_info = { 253, 267, '39353ace:537' },   -- the lookup both checks read
}

local _in_package = setmetatable({}, { __mode = 'k' })

function V664._wrap_package(orig)
   return function(self, packages, package_name, locked_subcategories)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, packages, package_name, locked_subcategories)
      end
      _c.packages = _c.packages + 1
      local outer = _in_package[self]
      _in_package[self] = true
      local ok, err = pcall(orig, self, packages, package_name, locked_subcategories)
      _in_package[self] = outer
      if not ok then error(err, 0) end
   end
end

function V664._wrap_style(orig)
   return function(self, subcategory, style)
      if _in_package[self] and not MPGate.latched() then
         local m = V664.MAP[subcategory] and V664.MAP[subcategory][style]
         if m and self:get_style_info(subcategory, style) == nil then
            local fp = self:get_style_info(subcategory, m[1])
            if type(fp) == 'string' and fp:find(m[2], 1, true) then
               _c.mapped = _c.mapped + 1
               if _c.delivered == 0 and not V664._cell_active then
                  _c.delivered = 1
                  pcall(function() log:always('V664 DELIVERED #1 %s style %s applied as %s', subcategory, style, m[1]) end)
               end
               style = m[1]
            end
         end
      end
      return orig(self, subcategory, style)
   end
end

local function _pin(fn, name)
   local p = PINS[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('\\', '/')
   assert(src:sub(-#SRC) == SRC and d.linedefined == p[1] and d.lastlinedefined == p[2],
      name .. ' drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = require('patches.v630_legacylist').body_hash(fn)
   assert(h == p[3], name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. p[3])
end

local function _install()
   local C = radiant.mods.require(CLASS)
   assert(type(C) == 'table', 'CustomizationComponent missing')
   assert(rawget(C, '_aoc_v664') == nil, 'already patched')
   local pkg, add = rawget(C, '_add_styles_from_package'), rawget(C, '_add_style')
   _pin(pkg, '_add_styles_from_package')
   -- V-671 installs first and replaces _add_style with its pinned replica; that replica is wrapped here, and the stock
   -- body it replaced must carry this module's pin.
   local V671
   pcall(function() V671 = require 'patches.v671_rabbitmaps' end)   -- the loaded module (its own name in the game's loader)
   if type(V671) == 'table' and add ~= nil and add == V671.replica then
      _pin(V671.stock_add_style, '_add_style')
   else
      _pin(add, '_add_style')
   end
   _pin(rawget(C, 'get_style_info'), 'get_style_info')
   rawset(C, '_aoc_v664', true)
   rawset(C, '_add_styles_from_package', V664._wrap_package(pkg))
   rawset(C, '_add_style', V664._wrap_style(add))
end

function V664.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v664_fix', true) == false then
      log:always('PATCH v664_fix SKIPPED (kill switch mods.aoc.v664_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v664_fix SKIPPED (fault: %s)', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v664', _c) end)
   log:always('PATCH v664_fix INSTALLED (new hearthlings get the beard or skin their random pick names when its style key was misspelled; MP keeps stock)')
end

return V664
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file feed25ea
