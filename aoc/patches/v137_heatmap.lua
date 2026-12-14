
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3
local Region3 = _radiant.csg.Region3

local V137 = {}

local RF = require 'lib.runtime_fault'
local _installed = false
local _c = {
   minmax_skipped = 0,
   share_calls = 0,
   share_items = 0,
   hilights = 0,
   hilights_skipped = 0,
   appeal_hits = 0,
   appeal_misses = 0,
   stale_unhilights = 0,
}

V137._dep = {
   get_entities_in_cube = function(cube) return radiant.terrain.get_entities_in_cube(cube) end,
   is_temporary_entity = function(item) return radiant.entities.is_temporary_entity(item) end,
   hilight = function(item, color) _radiant.client.hilight_entity(item, color) end,
   unhilight = function(id) _radiant.client.unhilight_entity(id) end,
}

local BUILTIN_FILES = {
   appeal = 'file(appeal_heatmap.lua)',
   ore = 'file(ore_heatmap.lua)',
   wilderness = 'file(wilderness_heatmap.lua)',
}
local BUILTIN_NAMES = {
   appeal = 'appeal_heatmap',
   ore = 'ore_heatmap',
   wilderness = 'wilderness_heatmap',
}

-- keys.json names each file as file(<name>.lua); the game's JSON loader hands it out resolved
-- ('/stonehearth_ace/services/client/heatmap/data/<name>.lua'), so the delivered builtin phase never matched in the game
-- (CR-624: V-1037's first leg with the raw comparison adopted nothing, the resolved form at once). Both forms count.
local BUILTIN_DIR = 'stonehearth_ace/services/client/heatmap/data/'
function V137._is_builtin_file(f, raw)
   if type(f) ~= 'string' then return false end
   if f == raw then return true end
   local name = raw:match('^file%((.+)%)$')
   if not name then return false end
   local want = BUILTIN_DIR .. name
   local n = f:gsub('\\', '/'):lower()
   return #n >= #want and n:sub(-#want) == want and (#n == #want or n:sub(-#want - 1, -#want - 1) == '/')
end

function V137._classify_builtin(self)
   local ok, key = pcall(function()
      for k, file in pairs(BUILTIN_FILES) do
         local kd = self._heatmap_keys and self._heatmap_keys[k]
         local s = self._heatmaps and self._heatmaps[k]
         if kd and V137._is_builtin_file(kd.settings_file, file) and s ~= nil
               and rawequal(s, self._settings)
               and s.name == BUILTIN_NAMES[k] then
            return k
         end
      end
      return nil
   end)
   if ok then
      return key
   end
   RF.once('v137.classify', key)
   return nil
end

-- G-325 release fix: on show of a builtin map, seed the private delta
-- state from stock's still-live _hilighted_item_ids (a direct map
-- switch skips hide_heatmap_command, so the previous map's highlights
-- survive). The list is consumed by the first _update_item_highlights
-- pass, stock-order, before any new highlight.
function V137._seed_stale(self)
   local stale = nil
   local old = self._hilighted_item_ids
   if type(old) == 'table' and #old > 0 then
      stale = {}
      for i = 1, #old do
         stale[i] = old[i]
      end
   end
   self._sperf_v137_stale = stale
   self._sperf_v137_hl = {}
end

-- V-302 adoption: the whole install is one transaction body. Every
-- slot write goes through t:mut so a mid-install failure rolls back to
-- clean stock, and the client fault matrix can drive each fault point.
local TXN = require 'lib.txn_install'
local REG = require 'lib.txn_registry'

-- G-1333: the ids whose native mark the hover highlight set or removed since the last delta update, while a builtin map
-- is shown (nil otherwise); the update sets their appeal mark again instead of trusting its remembered colour
local _touched = nil
V137._touched = function() return _touched end

local function _body(t)
   local H = radiant.mods.require('stonehearth_ace.services.client.heatmap.heatmap_service')
   local HS = radiant.mods.require('stonehearth.services.client.hilight.hilight_service')
   t:preflight(function()
      assert(type(HS) == 'table' and type(HS._hilight_entity) == 'function', 'HilightService._hilight_entity missing')
      assert(rawget(HS, '_sperf_v137_hover') == nil, 'hover already patched')
      assert(type(H) == 'table', 'HeatmapService saknas')
      assert(rawget(H, '_sperf_v137') == nil, 'already patched')
      -- Bodies verified against ACE 0.9.6.22 heatmap_service.lua.
      local guards = {
         { H.show_heatmap_command, 81, 110, 'show_heatmap_command' },
         { H.hide_heatmap_command, 124, 143, 'hide_heatmap_command' },
         { H._on_mouse_event, 197, 232, '_on_mouse_event' },
         { H._update_tiles, 257, 334, '_update_tiles' },
         { H._get_min_max_heat_values, 381, 392, '_get_min_max_heat_values' },
         { H._update_item_highlights, 394, 409, '_update_item_highlights' },
         { H._get_surrounding_items, 411, 424, '_get_surrounding_items' },
         { H._get_entity_heat_value, 451, 453, '_get_entity_heat_value' },
      }
      for _, g in ipairs(guards) do
         local d = debug.getinfo(g[1], 'S')
         assert(d.short_src:find('heatmap_service', 1, true)
            and d.linedefined == g[2] and d.lastlinedefined == g[3],
            g[4] .. ' moved/wrapped: ' .. tostring(d.short_src)
            .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
      end
   end)

   t:mut(H, '_sperf_v137', true)
   t:fault('after_flag')

   -- the hover highlight's own on/off of an entity's mark (hilight_service.lua:146-175), passed through
   local old_he = HS._hilight_entity
   local hover_wrapper = function(self, entity, hilighted)
      local r = old_he(self, entity, hilighted)
      local touched = _touched
      if touched then
         pcall(function() touched[entity:get_id()] = true end)
      end
      return r
   end
   -- published for V-723, which pins the original under this pass-through
   V137._hover_orig, V137._hover_wrapper = old_he, hover_wrapper
   t:mut(HS, '_sperf_v137_hover', true)
   t:mut(HS, '_hilight_entity', hover_wrapper)

   local old_show = H.show_heatmap_command
   t:mut(H, 'show_heatmap_command', function(self, session, response, settings_key)
      self._sperf_v137_builtin = nil
      self._sperf_v137_hl = nil
      self._sperf_v137_stale = nil
      local r = old_show(self, session, response, settings_key)
      self._sperf_v137_builtin = V137._classify_builtin(self)
      if self._sperf_v137_builtin then
         V137._seed_stale(self)
      end
      _touched = self._sperf_v137_builtin and {} or nil
      return r
   end)
   t:fault('after_show')

   local old_hide = H.hide_heatmap_command
   t:mut(H, 'hide_heatmap_command', function(self, session, response)
      old_hide(self, session, response)
      _touched = nil
      self._sperf_v137_builtin = nil
      self._sperf_v137_hl = nil
      self._sperf_v137_appeal_cache = nil
      self._saved_tiles = {}
      if self._saved_checkerboard ~= nil then
         self._saved_checkerboard = {}
      end
      self._hilighted_item_ids = {}
   end)
   t:fault('after_hide')

   local old_minmax = H._get_min_max_heat_values
   t:mut(H, '_get_min_max_heat_values', function(self)
      if self._sperf_v137_builtin then
         _c.minmax_skipped = _c.minmax_skipped + 1
         return nil, nil
      end
      return old_minmax(self)
   end)
   t:fault('after_minmax')

   local old_ome = H._on_mouse_event
   t:mut(H, '_on_mouse_event', function(self, e)
      if self._sperf_v137_builtin == 'appeal' then
         self._sperf_v137_appeal_cache = {}
      else
         self._sperf_v137_appeal_cache = nil
      end
      local r = old_ome(self, e)
      self._sperf_v137_appeal_cache = nil
      return r
   end)
   t:fault('after_mouse')

   local old_gehv = H._get_entity_heat_value
   t:mut(H, '_get_entity_heat_value', function(self, item, sampling_region)
      local cache = self._sperf_v137_appeal_cache
      if cache then
         local id = item:get_id()
         local v = cache[id]
         if v ~= nil then
            _c.appeal_hits = _c.appeal_hits + 1
            return v
         end
         v = old_gehv(self, item, sampling_region)
         cache[id] = v
         _c.appeal_misses = _c.appeal_misses + 1
         return v
      end
      return old_gehv(self, item, sampling_region)
   end)
   t:fault('after_gehv')

   local old_gsi = H._get_surrounding_items
   t:mut(H, '_get_surrounding_items', function(self, origin, extra_radius)
      if not self._sperf_v137_builtin then
         return old_gsi(self, origin, extra_radius)
      end
      local r = self._settings.radius + (extra_radius or 0)
      local raycast_origin = origin + self._settings.raycast_origin
      local sampling_cube = Cube3(Point3.zero):inflated(Point3(r, r, r)):translated(raycast_origin)
      local shared_region = Region3(sampling_cube)
      local result = {}
      local table_insert = table.insert
      local dep = V137._dep
      for _, item in pairs(dep.get_entities_in_cube(sampling_cube)) do
         if not dep.is_temporary_entity(item) and self:_is_entity_relevant(item, raycast_origin) then
            table_insert(result, {item = item, sampling_region = shared_region})
         end
      end
      _c.share_calls = _c.share_calls + 1
      _c.share_items = _c.share_items + #result
      return result
   end)
   t:fault('after_gsi')

   local old_uih = H._update_item_highlights
   t:mut(H, '_update_item_highlights', function(self, origin)
      if not self._sperf_v137_builtin then
         return old_uih(self, origin)
      end
      local dep = V137._dep
      -- V-137 G-325 release fix: on a direct map switch (show without
      -- hide) stock's _hilighted_item_ids can still hold the previous
      -- map's highlights while our private delta map starts empty --
      -- the delta pass would then never unhighlight them (stock's own
      -- body clears ALL of them every update, :394-398, and thereby
      -- self-heals; the delta form must do it explicitly). The show
      -- wrap seeds them as a stale list; consume it here FIRST, in
      -- stock's order (unhighlight-all-before-any-highlight), so call
      -- order and end state match stock exactly on the first update.
      local stale = self._sperf_v137_stale
      if stale then
         self._sperf_v137_stale = nil
         for i = 1, #stale do
            dep.unhilight(stale[i])
            _c.stale_unhilights = _c.stale_unhilights + 1
         end
         self._sperf_v137_hl = {}
      end
      local prev = self._sperf_v137_hl or {}
      -- G-1333: the hover highlight shares the item's native mark: it overwrites it while the mouse is on the item and
      -- removes it when the mouse leaves, also between two updates (a camera pan sweeps the hover over many items).
      -- Stock sets every mark again at each update; the delta form sets again every item the hover touched since the
      -- last update, instead of trusting its remembered colour for them.
      local touched = _touched
      if touched == nil then
         _touched = {}   -- a builtin map shown without the show wrapper's start: track from here on
      elseif next(touched) ~= nil then
         for id in pairs(touched) do prev[id] = nil end
         _touched = {}
         _c.hover_resets = (_c.hover_resets or 0) + 1
      end
      local new_hl = {}
      local new_ids = {}
      for _, sampled_item in ipairs(self:_get_surrounding_items(Point3(origin.x, origin.y, origin.z), 1)) do
         local item = sampled_item.item
         local heat_value = self:_get_entity_heat_value(item, sampled_item.sampling_region)
         local color = self:_heat_value_to_hilight(heat_value)
         local id = item:get_id()
         local ckey = tostring(color)
         new_hl[id] = ckey
         new_ids[#new_ids + 1] = id
         if prev[id] ~= ckey then
            if prev[id] ~= nil then
               dep.unhilight(id)
            end
            dep.hilight(item, color)
            _c.hilights = _c.hilights + 1
         else
            _c.hilights_skipped = _c.hilights_skipped + 1
         end
      end
      for id in pairs(prev) do
         if new_hl[id] == nil then
            dep.unhilight(id)
         end
      end
      self._sperf_v137_hl = new_hl
      self._hilighted_item_ids = new_ids
   end)
   t:fault('after_uih')
end

-- G-637 point 4: full-slot probes over the flag AND all seven wrapped
-- method slots, so a partial rollback can never read as stock/live.
local _v137_is_stock, _v137_is_installed = REG.slot_probes({
   { path = 'stonehearth_ace.services.client.heatmap.heatmap_service',
     sentinels = { '_sperf_v137' },
     methods = { 'show_heatmap_command', 'hide_heatmap_command',
                 '_get_min_max_heat_values', '_on_mouse_event',
                 '_get_entity_heat_value', '_get_surrounding_items',
                 '_update_item_highlights' } },
   { path = 'stonehearth.services.client.hilight.hilight_service',
     sentinels = { '_sperf_v137_hover' },
     methods = { '_hilight_entity' } },
}, 'v137_fix')
REG.add{
   name = 'v137_fix',
   body = _body,
   faults = { 'after_flag', 'after_show', 'after_hide', 'after_minmax',
              'after_mouse', 'after_gehv', 'after_gsi', 'after_uih' },
   is_stock = _v137_is_stock,
   is_installed = _v137_is_installed,
}

-- ==== Telemetry ==========================================================
local function _start_telemetry(log)
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('v137 telemetry', 60000, function()
      if done then
         return
      end
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      log:always('V137COUNTERS %s minmax_skip=%d share_calls=%d share_items=%d hl=%d hl_skip=%d appeal_hit=%d appeal_miss=%d',
         finished and 'FINAL' or 'SUMMARY',
         _c.minmax_skipped, _c.share_calls, _c.share_items,
         _c.hilights, _c.hilights_skipped, _c.appeal_hits, _c.appeal_misses)
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)
end

-- ==== Cell ================================================================
local function _run_cell(k)
   local H = radiant.mods.require('stonehearth_ace.services.client.heatmap.heatmap_service')
   assert(rawget(H, '_sperf_v137') == true, 'v137_fix ej installerad')

   local function mk(builtin)
      local fake = setmetatable({}, { __index = H })
      fake._sperf_v137_builtin = builtin
      fake._saved_tiles = {}
      fake._hilighted_item_ids = {}
      return fake
   end

   local S = { name = 'appeal_heatmap' }
   local f1 = mk(nil)
   f1._heatmap_keys = { appeal = { settings_file = 'file(appeal_heatmap.lua)' } }
   f1._heatmaps = { appeal = S }
   f1._settings = S
   local c1 = V137._classify_builtin(f1)
   f1._heatmap_keys.appeal.settings_file = '/other_mod/appeal_heatmap.lua'
   local c2 = V137._classify_builtin(f1)
   f1._heatmap_keys.appeal.settings_file = 'file(appeal_heatmap.lua)'
   S.name = 'other_map'
   local c3 = V137._classify_builtin(f1)
   S.name = 'appeal_heatmap'
   k.classify = (c1 == 'appeal' and c2 == nil and c3 == nil) and 1 or 0

   local f2 = mk('appeal')
   f2._settings = {}
   f2._saved_tiles = { a = 1, b = 5, c = 3 }
   local mn, mx = f2:_get_min_max_heat_values()
   f2._sperf_v137_builtin = nil
   local mn2, mx2 = f2:_get_min_max_heat_values()
   k.minmax = (mn == nil and mx == nil and mn2 == 1 and mx2 == 5) and 1 or 0

   local dep = V137._dep
   local saved = { gec = dep.get_entities_in_cube, ite = dep.is_temporary_entity,
                   hi = dep.hilight, un = dep.unhilight }
   local ok3, err3 = pcall(function()
      local items = {
         { get_id = function() return -13701 end },
         { get_id = function() return -13702 end },
      }
      dep.get_entities_in_cube = function() return { items[1], items[2] } end
      dep.is_temporary_entity = function() return false end
      local f3 = mk('wilderness')
      f3._settings = {
         radius = 2,
         raycast_origin = Point3(0, 1, 0),
         shape = 'square',
         MAX_SQUARED_RADIUS = 4,
         fn_is_entity_relevant = function() return true end,
      }
      local res = f3:_get_surrounding_items(Point3(0, 0, 0))
      k.shared_region = (#res == 2
         and rawequal(res[1].sampling_region, res[2].sampling_region)
         and res[1].sampling_region ~= nil) and 1 or 0

      local hil, unhil = {}, {}
      dep.hilight = function(item, color) hil[#hil + 1] = item:get_id() end
      dep.unhilight = function(id) unhil[#unhil + 1] = id end
      local f4 = mk('appeal')
      f4._settings = {
         radius = 1,
         raycast_origin = Point3(0, 1, 0),
         shape = 'square',
         MAX_SQUARED_RADIUS = 1,
         default_heat_value = 0,
         default_color = 'defcol',
         fn_is_entity_relevant = function() return true end,
         fn_get_entity_heat_value = function(_, item) return item:get_id() end,
         fn_heat_value_to_hilight = function(_, v) return 'color:' .. tostring(v) end,
      }
      f4._sperf_v137_hl = {}
      f4:_update_item_highlights(Point3(0, 0, 0))
      local first_hi = #hil
      f4:_update_item_highlights(Point3(0, 0, 0))
      local second_hi = #hil - first_hi
      dep.get_entities_in_cube = function() return { items[1] } end
      f4:_update_item_highlights(Point3(0, 0, 0))
      k.delta_hilight = (first_hi == 2 and second_hi == 0 and #unhil == 1
         and unhil[1] == -13702 and #f4._hilighted_item_ids == 1
         and f4._hilighted_item_ids[1] == -13701) and 1 or 0

      local f5 = mk(nil)
      f5._settings = f4._settings
      f5._get_surrounding_items = function() return {} end
      f5:_update_item_highlights(Point3(0, 0, 0))
      k.stock_passthrough = (f5._sperf_v137_hl == nil) and 1 or 0

      -- G-325 leg: four direct map switches WITHOUT hide. Each switch
      -- must unhighlight every previous highlight FIRST (stock order:
      -- all unhilights before any hilight in that update), and the end
      -- IDs/colors must equal a fresh stock pass.
      dep.get_entities_in_cube = function() return { items[1], items[2] } end
      local f6 = mk('appeal')
      f6._settings = f4._settings
      local ok_switch = true
      f6._hilighted_item_ids = { -900, -901 }   -- previous map's leftovers
      for round = 1, 4 do
         local calls = {}
         dep.hilight = function(item, color) calls[#calls + 1] = { 'hi', item:get_id(), color } end
         dep.unhilight = function(id) calls[#calls + 1] = { 'un', id } end
         local old_ids = {}
         for i, id in ipairs(f6._hilighted_item_ids) do old_ids[i] = id end
         V137._seed_stale(f6)   -- the show-wrap's switch path
         f6:_update_item_highlights(Point3(0, 0, 0))
         -- Expectation: first #old_ids calls are unhilights of exactly
         -- the old ids in order, then one hilight per surviving item,
         -- and no unhilight after the first hilight.
         local n_old = #old_ids
         for i = 1, n_old do
            if not (calls[i] and calls[i][1] == 'un' and calls[i][2] == old_ids[i]) then
               ok_switch = false
            end
         end
         local his = 0
         for i = n_old + 1, #calls do
            if calls[i][1] ~= 'hi' then
               ok_switch = false
            else
               his = his + 1
            end
         end
         if his ~= 2 or #f6._hilighted_item_ids ~= 2
            or f6._hilighted_item_ids[1] ~= -13701
            or f6._sperf_v137_hl[-13701] ~= 'color:-13701' then
            ok_switch = false
         end
      end
      k.switch_heals_x4 = ok_switch and 1 or 0

      -- Control mutant (the pre-fix bug): empty seed WITHOUT the stale
      -- list must leave the previous map's highlights untouched -- the
      -- defect the fix exists for MUST be observable.
      local m_calls = {}
      dep.hilight = function(item, color) m_calls[#m_calls + 1] = { 'hi', item:get_id() } end
      dep.unhilight = function(id) m_calls[#m_calls + 1] = { 'un', id } end
      local fm = mk('appeal')
      fm._settings = f4._settings
      fm._hilighted_item_ids = { -900, -901 }
      fm._sperf_v137_hl = {}          -- the old buggy seed
      fm._sperf_v137_stale = nil
      fm:_update_item_highlights(Point3(0, 0, 0))
      local mutant_left_stale = true
      for _, c in ipairs(m_calls) do
         if c[1] == 'un' and (c[2] == -900 or c[2] == -901) then
            mutant_left_stale = false
         end
      end
      k.mutant_units = 1
      k.control_seen = mutant_left_stale and 1 or 0
   end)
   dep.get_entities_in_cube = saved.gec
   dep.is_temporary_entity = saved.ite
   dep.hilight = saved.hi
   dep.unhilight = saved.un
   if not ok3 then
      error(err3)
   end

   local calls = 0
   local f6 = mk('appeal')
   f6._settings = {
      default_heat_value = 0,
      fn_get_entity_heat_value = function(_, item)
         calls = calls + 1
         return 42
      end,
   }
   local item6 = { get_id = function() return -13706 end }
   f6._sperf_v137_appeal_cache = {}
   local a = f6:_get_entity_heat_value(item6, nil)
   local b = f6:_get_entity_heat_value(item6, nil)
   local cached_calls = calls
   f6._sperf_v137_appeal_cache = nil
   f6:_get_entity_heat_value(item6, nil)
   f6:_get_entity_heat_value(item6, nil)
   k.appeal_cache = (a == 42 and b == 42 and cached_calls == 1 and calls == 3) and 1 or 0

   local f7 = mk('appeal')
   f7._heatmap_node = nil
   f7:_on_mouse_event({ down = function() return false end })
   k.event_scope = (f7._sperf_v137_appeal_cache == nil) and 1 or 0

   local f8 = mk('appeal')
   f8._saved_tiles = { x = 1 }
   f8._saved_checkerboard = { y = 2 }
   f8._sperf_v137_hl = { [-1] = 'c' }
   f8._sperf_v137_appeal_cache = {}
   f8._hilighted_item_ids = {}
   f8:hide_heatmap_command()
   k.hide_clears = (next(f8._saved_tiles) == nil and next(f8._saved_checkerboard) == nil
      and f8._sperf_v137_hl == nil and f8._sperf_v137_appeal_cache == nil
      and f8._sperf_v137_builtin == nil and next(f8._hilighted_item_ids) == nil) and 1 or 0

   -- LEG 9: classification errors fail open to stock behavior.
   local f9 = mk(nil)
   f9._heatmap_keys = setmetatable({}, { __index = function() error('v137 injected') end })
   f9._heatmaps = {}
   f9._settings = {}
   k.fault_stock = (V137._classify_builtin(f9) == nil) and 1 or 0
end

function V137.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v137'))
   if radiant.util.get_config('v137_fix', true) ~= true then
      log:always('PATCH v137_fix SKIPPED (kill switch)')
      return
   end
   local ok, err = TXN.run('v137_fix', _body)
   log:always('PATCH v137_fix %s%s',
      ok and 'INSTALLED (lossless heatmap phase 1, txn)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end

   if radiant.util.get_config('v137_telemetry', false) == true then
      _start_telemetry(log)
   end

   if radiant.util.get_config('v137_cell', false) == true then
      local nonce = tostring(radiant.util.get_config('v137_nonce', 'none'))
      radiant.set_realtime_timer('v137 cell start', 25000, function()
         local k = { classify = -1, minmax = -1, shared_region = -1,
                     delta_hilight = -1, stock_passthrough = -1, appeal_cache = -1,
                     event_scope = -1, hide_clears = -1, fault_stock = -1,
                     switch_heals_x4 = -1, mutant_units = -1, control_seen = -1,
                     err = 0 }
         local okc, errc = pcall(_run_cell, k)
         if not okc then
            k.err = k.err + 1
            log:always('V137CELL korfel: %s', tostring(errc))
         end
         log:always('V137CELL RESULT nonce=%s schema=2 classify=%d minmax=%d shared_region=%d delta_hilight=%d stock_passthrough=%d appeal_cache=%d event_scope=%d hide_clears=%d fault_stock=%d switch_heals_x4=%d mutant_units=%d control_seen=%d err=%d',
            nonce, k.classify, k.minmax, k.shared_region, k.delta_hilight,
            k.stock_passthrough, k.appeal_cache, k.event_scope, k.hide_clears,
            k.fault_stock, k.switch_heals_x4, k.mutant_units, k.control_seen, k.err)
      end)
   end
end

return V137
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 89613911
