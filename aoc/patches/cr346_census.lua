--[[
   CR-346 read-only carrier census (gate cr346_census, default off; server; no product change). Counts, in a real town,
   the carriers three yellow findings still need before an exact fix form is worth building:
     V-1007  renewable-resource and herbalist-planter start_thinking (ACE harvest_renewable_resource.lua 45-65,
             harvest_herbalist_planter.lua 38-57): calls, calls with ai.CURRENT.carrying set (setup work whose output is
             then withheld) and their wall
     V-1030  CalendarService:parse_time (calendar_service.lua 332-355): calls, plain HH:MM strings and their wall
     V-1092  AttributesComponent:_recalculate on the live class (R-565's replica inside): calls, calls with modifiers,
             calls whose ordered modifier package (identity, multiply/add/min/max, privacy) equals the package of the
             previous recalculation of the same attribute on the same component, the modifiers folded on those calls,
             and the wall of calls with modifiers
   Every wrapper keeps the original call, arguments, returns and errors; bookkeeping runs under pcall after the call.
   One CR346SUM row every 60 real seconds with totals and the game seconds covered.
]]

local CR346 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('cr346'))
local HC = require 'lib.host_clock'
local _installed = false
local _c = { renew = 0, renew_carry = 0, renew_carry_us = 0, planter = 0, planter_carry = 0, planter_carry_us = 0,
             parse = 0, parse_plain = 0, parse_us = 0,
             recalc = 0, recalc_mods = 0, recalc_same = 0, same_mods = 0, mods_us = 0, max_mods = 0, faults = 0 }
CR346.counters = _c
local _sig = setmetatable({}, { __mode = 'k' })   -- attributes component -> attribute name -> last package signature

local function _wall(t0)
   local d = HC.elapsed_us(t0)
   return d or 0
end

local function _wrap_think(path, calls, carry, carry_us)
   local factory = radiant.mods.require(path)
   local cls = factory and factory._base_action
   assert(type(cls) == 'table' and type(rawget(cls, 'start_thinking')) == 'function', path .. ' start_thinking missing')
   local orig = rawget(cls, 'start_thinking')
   cls.start_thinking = function(self, ai, entity, args)
      local carrying = ai and ai.CURRENT and ai.CURRENT.carrying
      local t0 = carrying and HC.now_us() or nil
      local r = { orig(self, ai, entity, args) }
      pcall(function()
         _c[calls] = _c[calls] + 1
         if carrying then
            _c[carry] = _c[carry] + 1
            _c[carry_us] = _c[carry_us] + _wall(t0)
         end
      end)
      return unpack(r)
   end
end

-- the ordered package of one attribute's modifiers, as text: identity and every field the fold reads
local function _package(list)
   local parts = {}
   for i, m in ipairs(list) do
      local p = rawget(m, '_modifiers') or {}
      parts[i] = table.concat({ tostring(m), tostring(rawget(m, '_private')), tostring(p.multiply_by), tostring(p.add_by),
         tostring(p.min), tostring(p.max) }, ',')
   end
   return table.concat(parts, ';'), #list
end

local function _install()
   HC.certify()
   _wrap_think('stonehearth_ace.ai.actions.harvest_renewable_resource', 'renew', 'renew_carry', 'renew_carry_us')
   _wrap_think('stonehearth_ace.ai.actions.herbalist.harvest_herbalist_planter', 'planter', 'planter_carry', 'planter_carry_us')

   local cal = stonehearth.calendar
   local f_parse = cal and cal.parse_time
   assert(type(f_parse) == 'function', 'CalendarService.parse_time missing')
   -- wrap the class slot when the method lives there, else the service instance (the resolved method is the original)
   local CS = getmetatable(cal) and getmetatable(cal).__index
   local target = (type(CS) == 'table' and rawget(CS, 'parse_time')) and CS or cal
   local orig_parse = rawget(target, 'parse_time') or f_parse
   target.parse_time = function(self, str, ...)
      local t0 = HC.now_us()
      local r = { orig_parse(self, str, ...) }
      pcall(function()
         _c.parse = _c.parse + 1
         _c.parse_us = _c.parse_us + _wall(t0)
         if type(str) == 'string' and str:match('^%d%d?:%d%d$') then _c.parse_plain = _c.parse_plain + 1 end
      end)
      return unpack(r)
   end

   local Attr = radiant.mods.require('stonehearth.components.attributes.attributes_component')
   assert(type(Attr) == 'table' and type(rawget(Attr, '_recalculate')) == 'function', 'AttributesComponent._recalculate missing')
   local f_recalc = rawget(Attr, '_recalculate')
   Attr._recalculate = function(self, name, ...)
      local pkg, n
      pcall(function()
         local list = self._modifiers and self._modifiers[name]
         if list and #list > 0 then pkg, n = _package(list) end
      end)
      local t0 = pkg and HC.now_us() or nil
      local r = { f_recalc(self, name, ...) }
      pcall(function()
         _c.recalc = _c.recalc + 1
         local per = _sig[self]
         if not per then
            per = {}
            _sig[self] = per
         end
         if pkg then
            _c.recalc_mods = _c.recalc_mods + 1
            _c.mods_us = _c.mods_us + _wall(t0)
            if n > _c.max_mods then _c.max_mods = n end
            if per[name] == pkg then
               _c.recalc_same = _c.recalc_same + 1
               _c.same_mods = _c.same_mods + n
            end
         end
         per[name] = pkg or false
      end)
      return unpack(r)
   end

   local t0 = stonehearth.calendar:get_elapsed_time()
   radiant.set_realtime_interval('aoc cr346 census', 60000, function()
      pcall(function()
         log:always('CR346SUM game_s=%.0f renew=%d renew_carry=%d renew_carry_us=%d planter=%d planter_carry=%d planter_carry_us=%d parse=%d parse_plain=%d parse_us=%d recalc=%d recalc_mods=%d recalc_same=%d same_mods=%d mods_us=%d max_mods=%d clock_res_us=%d',
            stonehearth.calendar:get_elapsed_time() - t0, _c.renew, _c.renew_carry, _c.renew_carry_us, _c.planter,
            _c.planter_carry, _c.planter_carry_us, _c.parse, _c.parse_plain, _c.parse_us, _c.recalc, _c.recalc_mods,
            _c.recalc_same, _c.same_mods, _c.mods_us, _c.max_mods, HC.resolution_us())
      end)
   end)
end

function CR346.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('cr346_census', false) ~= true then return end
   local ok, err = pcall(_install)
   log:always('PATCH cr346_census %s', ok and 'INSTALLED (read-only: V-1007 carrying thinks, V-1030 time parses, V-1092 unchanged modifier packages)' or ('SKIPPED err=' .. tostring(err)))
end

return CR346
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file df21614b
