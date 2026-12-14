--[[
   Green-census pack (2026-08-23): read-only counters for green
   findings whose next verdict needs measured live data. Sections gate
   independently; nothing changes behavior.

   v367_census  ACE weather stop passes the ACE-normalized debuff LIST
                where stock expects a URI (weather_state.lua:125-154).
                A table key misses the URI-keyed ref_counts and returns
                silently. Count remove_buff calls whose uri argument is
                not a string; sample callers for attribution.
   v372_census  AttributesComponent:modify_attribute creates absent
                attributes at _get_default_value's unknown-fallback 0
                (:333-358, :293-296). Count creations, zero-default
                creations and multiplicative zero-creations; sample
                names.
   v358_census  every legacy Fabricator with remove_blocked_destinations
                installs its OWN global water-tight delta trace
                (fabricator_component.lua:1494-1508). Version-locked
                counting replica of _trace_terrain: fabricators, deltas,
                callbacks, intersection hit rate, region cubes and wall
                time. Same calls in the same order; counters only.
]]

local VGRON = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('vgron'))
local _installed = false
local _c = {
   -- v367
   rb_calls = 0, rb_list_args = 0,
   -- v372
   ma_calls = 0, ma_creations = 0, ma_zero_creations = 0,
   ma_zero_mult = 0,
   -- v358
   fb_traced = 0, fb_deltas = 0, fb_hits = 0, fb_misses = 0,
   fb_cubes = 0, fb_wall_us = 0,
   err = 0,
}
VGRON.counters = _c

local _clock = nil
pcall(function()
   local SP = require 'lib.sub_profiler'
   local picked = SP.pick_clock(2000, 0.0001)
   if type(picked) == 'function' then
      _clock = picked
   elseif type(picked) == 'table' and type(picked.now) == 'function' then
      _clock = picked.now
   end
end)

local function _caller_line()
   local out = {}
   for lvl = 3, 5 do
      local d = debug.getinfo(lvl, 'Sl')
      if not d then break end
      out[#out + 1] = tostring(d.short_src) .. ':' .. tostring(d.currentline)
   end
   return table.concat(out, ' <- ')
end

local function _install_v367()
   local BC = radiant.mods.require('stonehearth.components.buffs.buffs_component')
   assert(type(BC) == 'table', 'BuffsComponent saknas')
   assert(rawget(BC, '_sperf_v367') == nil, 'already censused')
   local old = BC.remove_buff
   assert(type(old) == 'function', 'remove_buff saknas')
   local d = debug.getinfo(old, 'S')
   -- Live body is ACE's (ace_buffs_component.lua:414-) or stock; both
   -- index ref_counts by uri, which is the seam the census measures.
   assert(d.short_src:find('buffs_component', 1, true)
      or d.short_src:find('aoc', 1, true),
      'remove_buff okand agare: ' .. tostring(d.short_src))
   BC._sperf_v367 = true
   BC.remove_buff = function(self, uri, ...)
      local okS = pcall(function()
         _c.rb_calls = _c.rb_calls + 1
         if uri ~= nil and type(uri) ~= 'string' then
            _c.rb_list_args = _c.rb_list_args + 1
            if _c.rb_list_args <= 5 then
               log:always('V367CENSUS LISTARG type=%s vid %s',
                  type(uri), _caller_line())
            end
         end
      end)
      if not okS then _c.err = _c.err + 1 end
      return old(self, uri, ...)
   end
end

local function _install_v372()
   local AC = radiant.mods.require('stonehearth.components.attributes.attributes_component')
   assert(type(AC) == 'table', 'AttributesComponent saknas')
   assert(rawget(AC, '_sperf_v372') == nil, 'already censused')
   local old = AC.modify_attribute
   assert(type(old) == 'function', 'modify_attribute saknas')
   local d = debug.getinfo(old, 'S')
   assert(d.short_src:find('attributes_component', 1, true)
         and d.linedefined == 333 and d.lastlinedefined == 358
      or d.short_src:find('aoc', 1, true),
      'modify_attribute driftad: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined))
   AC._sperf_v372 = true
   AC.modify_attribute = function(self, name, data, ...)
      local okS = pcall(function()
         _c.ma_calls = _c.ma_calls + 1
         if not self:has_attribute(name) then
            _c.ma_creations = _c.ma_creations + 1
            if self:_get_default_value(name) == 0 then
               _c.ma_zero_creations = _c.ma_zero_creations + 1
               local mult = (type(data) == 'table' and data.multiply ~= nil)
                  or (type(name) == 'string' and name:find('multiplicative', 1, true) ~= nil)
               if mult then
                  _c.ma_zero_mult = _c.ma_zero_mult + 1
                  if _c.ma_zero_mult <= 5 then
                     log:always('V372CENSUS ZERO-MULT-CREATION name=%s vid %s',
                        tostring(name), _caller_line())
                  end
               end
            end
         end
      end)
      if not okS then _c.err = _c.err + 1 end
      return old(self, name, data, ...)
   end
end

local function _install_v358()
   local FC = radiant.mods.require('stonehearth.components.fabricator.fabricator_component')
   assert(type(FC) == 'table', 'FabricatorComponent saknas')
   assert(rawget(FC, '_sperf_v358') == nil, 'already censused')
   local old = FC._trace_terrain
   assert(type(old) == 'function', '_trace_terrain saknas')
   local d = debug.getinfo(old, 'S')
   assert(d.short_src:find('fabricator_component', 1, true)
      and d.linedefined == 1494 and d.lastlinedefined == 1508,
      '_trace_terrain driftad: ' .. tostring(d.short_src) .. ':'
         .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   FC._sperf_v358 = true

   -- Counting replica of :1494-1508 -- identical calls in identical
   -- order, plus counters around the delta callback. The unread local
   -- water_tight_region (:1496) is reproduced exactly (stock parity).
   FC._trace_terrain = function(self)
      _c.fb_traced = _c.fb_traced + 1
      local terrain_component = radiant.terrain.get_terrain_component()
      local water_tight_region = terrain_component:get_water_tight_region()

      local terrain_changed_trace = terrain_component:trace_water_tight_region_delta('hydrology service')
         :on_changed(function(delta_region)
               local t0 = _clock and _clock() or nil
               local okS = pcall(function()
                  _c.fb_deltas = _c.fb_deltas + 1
               end)
               local location = radiant.entities.get_world_grid_location(self._entity)
               local fabricator_region = self._fabricator_rcs:get_region():get():translated(location)
               local hit = delta_region:intersects_region(fabricator_region)
               local okS2 = pcall(function()
                  pcall(function()
                     _c.fb_cubes = _c.fb_cubes + fabricator_region:get_num_rects()
                  end)
                  if hit then
                     _c.fb_hits = _c.fb_hits + 1
                  else
                     _c.fb_misses = _c.fb_misses + 1
                  end
                  if t0 then
                     _c.fb_wall_us = _c.fb_wall_us + (_clock() - t0) * 1000000
                  end
               end)
               if not (okS and okS2) then _c.err = _c.err + 1 end
               if hit then
                  self:_update_all_material_proxy_regions()
               end
            end)

      table.insert(self._traces, terrain_changed_trace)
   end
end

function VGRON.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local wants = {
      { 'v367_census', _install_v367, 'listarg-raknare pa remove_buff' },
      { 'v372_census', _install_v372, 'nollskapade attribut' },
      { 'v358_census', _install_v358, 'fabricator watertight-fanout' },
   }
   local any = false
   for _, w in ipairs(wants) do
      if radiant.util.get_config(w[1], false) == true then
         any = true
         local ok, err = pcall(w[2])
         log:always('PATCH %s %s%s', w[1],
            ok and ('INSTALLED (' .. w[3] .. ')') or 'SKIPPED',
            ok and '' or (' err=' .. tostring(err)))
      end
   end
   if not any then
      log:always('PATCH v_gron_census SKIPPED (alla gates av; census-first)')
      return
   end
   radiant.set_realtime_interval('sperf vgron census', 60000, function()
      log:always('VGRON SUMMARY v367[rb_calls=%d list_args=%d] v372[calls=%d creations=%d zero=%d zero_mult=%d] v358[traced=%d deltas=%d hits=%d misses=%d cubes=%d wall_us=%d] err=%d',
         _c.rb_calls, _c.rb_list_args,
         _c.ma_calls, _c.ma_creations, _c.ma_zero_creations, _c.ma_zero_mult,
         _c.fb_traced, _c.fb_deltas, _c.fb_hits, _c.fb_misses, _c.fb_cubes,
         math.floor(_c.fb_wall_us + 0.5), _c.err)
   end)
   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('vgron', _c)
   end)
end

return VGRON
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 256fbb50
