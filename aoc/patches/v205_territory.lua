
local V205 = {}

local RF = require 'lib.runtime_fault'
local _installed = false
local _neg_uris = {}   -- Transient: URI -> true for statically negative entries.

local function _install()
   local T = radiant.mods.require('stonehearth.lib.player.territory')
   assert(type(T) == 'table', 'Territory saknas')
   assert(rawget(T, '_sperf_v205') == nil, 'already patched')
   local guards = {
      { T.add_entity, 62, 88, 'add_entity' },
      { T._trace_entity, 157, 179, '_trace_entity' },
      { T._get_footprint, 206, 248, '_get_footprint' },
   }
   for _, g in ipairs(guards) do
      local d = debug.getinfo(g[1], 'S')
      assert(d.short_src:find('territory', 1, true)
         and d.linedefined == g[2] and d.lastlinedefined == g[3],
         g[4] .. ' moved/wrapped: ' .. tostring(d.short_src)
         .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   end
   T._sperf_v205 = true

   local old_add = T.add_entity
   T.add_entity = function(self, entity)
      local okG, skip = pcall(function()
         local id = entity:get_id()
         if self._sv._structures[id] then
            return false   -- The stock ID guard handles this case.
         end
         if entity:get_component('stonehearth:building') ~= nil then
            return false
         end
         local uri = entity:get_uri()
         if uri == 'stonehearth:build2:entities:structure' then
            return false
         end
         if _neg_uris[uri] then
            return true
         end
         local entity_data = radiant.entities.get_entity_data(entity, 'stonehearth:territory', false)
         local marks = entity_data and entity_data.marks_territory
         if marks then
            return false
         end
         _neg_uris[uri] = true
         return true
      end)
      if okG and skip == true then
         return
      end
      if not okG then
         RF.once('v205.classify', skip)
      end
      return old_add(self, entity)
   end
end

-- ==== Cell ================================================================
local function _run_cell(k)
   local T = radiant.mods.require('stonehearth.lib.player.territory')
   assert(rawget(T, '_sperf_v205') == true, 'v205_fix ej installerad')

   local function mk_territory()
      local t = setmetatable({
         _sv = { _structures = {}, _region = false, _convex_hull = {} },
         _traces = {},
         __saved_variables = { mark_changed = function() end },
      }, { __index = T })
      return t
   end
   local function mk_ent(id, uri, comps, edata_uri)
      return {
         get_id = function() return id end,
         get_uri = function() return edata_uri or uri end,
         get_component = function(_, name) return comps and comps[name] end,
         get = function() return nil end,
      }
   end

   local t1 = mk_territory()
   local e1 = mk_ent(-205001, 'stonehearth:resources:wood:oak_log')
   T.add_entity(t1, e1)
   k.negative_early = (next(t1._sv._structures) == nil and next(t1._traces) == nil) and 1 or 0

   local e2 = mk_ent(-205002, 'stonehearth:resources:wood:oak_log')
   T.add_entity(t1, e2)
   k.same_uri_memo = (next(t1._sv._structures) == nil) and 1 or 0

   -- _trace_entity retains an inactive entry when its footprint is nil.
   local t3 = mk_territory()
   local bcomp = { is_active = function() return false end }
   local e3 = mk_ent(-205003, 'stonehearth:test:building', { ['stonehearth:building'] = bcomp })
   local ok3 = pcall(function() T.add_entity(t3, e3) end)
   k.building_stock = (ok3 and t3._traces[-205003] ~= nil) and 1 or 0

   local BANNER = 'stonehearth:camp_standard'
   local ed = radiant.entities.get_entity_data(BANNER, 'stonehearth:territory', false)
   if ed and ed.marks_territory then
      local t4 = mk_territory()
      local e4 = mk_ent(-205004, BANNER)
      local took_stock = false
      local old_fp = t4._get_footprint
      t4._get_footprint = function(self, s)
         took_stock = true
         return nil
      end
      t4._trace_entity = function() return false end
      T.add_entity(t4, e4)
      k.marks_stock = took_stock and 1 or 0
      local _ = old_fp
   else
      k.marks_stock = 0   -- The banner does not expose marks_territory.
   end

   local t5 = mk_territory()
   local e5 = mk_ent(-205005, 'stonehearth:build2:entities:structure')
   local took5 = false
   t5._get_footprint = function() took5 = true return nil end
   t5._trace_entity = function() return false end
   T.add_entity(t5, e5)
   k.build2_stock = took5 and 1 or 0

   local t6 = mk_territory()
   t6._sv._structures[-205006] = { structure = 'sentinel' }
   local e6 = mk_ent(-205006, 'stonehearth:resources:wood:oak_log')
   T.add_entity(t6, e6)
   k.id_gate = (t6._sv._structures[-205006].structure == 'sentinel') and 1 or 0

   local t7 = mk_territory()
   local e7 = {
      get_id = function() return -205007 end,
      get_uri = function() error('v205 injected') end,
      get_component = function() return nil end,
   }
   local took7 = false
   t7._get_footprint = function() took7 = true return nil end
   t7._trace_entity = function() return false end
   local ok7 = pcall(function() T.add_entity(t7, e7) end)
   k.fault_stock = ((not ok7) or took7) and 1 or 0
end

function V205.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v205'))
   if radiant.util.get_config('v205_fix', true) ~= true then
      log:always('PATCH v205_fix SKIPPED (kill switch)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v205_fix %s%s',
      ok and 'INSTALLED (static-negative territory gate)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end

   if radiant.util.get_config('v205_cell', false) == true then
      local nonce = tostring(radiant.util.get_config('v205_nonce', 'none'))
      radiant.set_realtime_timer('v205 cell start', 25000, function()
         local k = { negative_early = -1, same_uri_memo = -1, building_stock = -1,
                     marks_stock = -1, build2_stock = -1, id_gate = -1,
                     fault_stock = -1, err = 0 }
         local okc, errc = pcall(_run_cell, k)
         if not okc then
            k.err = k.err + 1
            log:always('V205CELL korfel: %s', tostring(errc))
         end
         log:always('V205CELL RESULT nonce=%s schema=1 negative_early=%d same_uri_memo=%d building_stock=%d marks_stock=%d build2_stock=%d id_gate=%d fault_stock=%d err=%d',
            nonce, k.negative_early, k.same_uri_memo, k.building_stock,
            k.marks_stock, k.build2_stock, k.id_gate, k.fault_stock, k.err)
      end)
   end
end

return V205
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file dc5485a3
