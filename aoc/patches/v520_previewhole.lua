--[[
   V-520 client half (gate v520_preview_fix, default ON; client VM only, kill switch
   mods.aoc.v520_preview_fix=false). The server half (patches.v520_stairshole, v520_fix) is a separate module
   and is not touched here.

   The template preview (BuildingService:load_building_command, building_client_service.lua:907 ->
   template_utils.load_template_as_temp, ACE :405-436 / stock :402-433) converts every JSON entry with the
   file's own StairsData_FromJson (ACE :121-150 / stock :118-147). That helper reads the hole through
   BuildingData_FromJson and drops it at the constructor call, so the StairsData handed to
   TempBuilding:add_data (:30-33) has an empty hole. TempBuilding:finish (:55-133) builds the temp structures and
   the region the placement tool tests from get_world_real_region() = shape - hole_region: the preview shows the
   stairs whole while the placed building has the hole.

   The sandbox has no getfenv/debug.getupvalue, so the helper itself is not reached. Form: three narrow wrappers
   on public seams, no replica:
     - load_template_as_temp runs inside one owned frame (a stack: a nested load gets its own frame);
     - load_template_data (ACE :618-624 / stock :615-621), first call inside a frame: the returned template is
       noted. It is the table the stock body converts; nothing is read twice;
     - TempBuilding.add_data inside a frame: a StairsData whose hole is empty gets the hole of its own JSON
       entry before the stock body registers it. The entry is found through the bid map the stock body builds
       (_bidmap_from_json: every data bid plus room/roof wall ids, sorted, base_id + i).
   Outside a frame each wrapper is the stock call. Every body is pinned by its compiled hash before the first
   write; an unknown body keeps stock. A failing restore is counted, logged (bounded) and leaves the stock data;
   an error of the stock load is rethrown unchanged after the frame is popped, so the V-348 guard, which wraps
   this slot afterwards, classifies and cleans up as before.

   One bounded `V520 DELIVERED #1` receipt (client log) when a preview with a non-empty stairs hole has been
   built to the end; cell traffic (V520P._cell_active) is booked as cell_kept.
]]

local V520P = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v520p'))
local _installed = false
local _c = { loads = 0, nested = 0, templates_seen = 0, stairs_seen = 0, kept = 0, cell_kept = 0, already = 0,
             no_json_hole = 0, empty_json_hole = 0, restore_errors = 0, load_errors = 0, delivered = 0 }
V520P.counters = _c
V520P._cell_active = false

local STAIRS_URI = 'stonehearth:build2:entities:stairs_blueprint'
local TU_TAIL = 'lib/building/template_utils.lua'
local TB_TAIL = 'components/building2/temp_building.lua'
-- { file tail, first line, last line, compiled-body hash (thought_icon_guard.body_hash) }; ACE's file first, stock second
V520P.PINS = {
   load_template_as_temp = { { TU_TAIL, 405, 436, '690000b9:1576' }, { TU_TAIL, 402, 433, '0bb07ebd:1576' } },
   load_template_data = { { TU_TAIL, 618, 624, '367419cf:515' }, { TU_TAIL, 615, 621, 'd8edc338:515' } },
   add_data = { { TB_TAIL, 30, 33, '9800f3ec:247' } },
   -- read only: the consumer that turns the registered data into the preview. Lostems replaces it with a copy of
   -- :55-133 that only adds a skin to each fixture entity; its structures read the data as stock does.
   finish = { { TB_TAIL, 55, 133, 'c6d396d1:4599' }, { 'lostems/monkey_patches/lostems_temp_building.lua', 14, 103, 'd379aa2f:4963' } },
}

V520P._deps = {
   body_hash = function(fn) return require('patches.thought_icon_guard').body_hash(fn) end,
}

local _stack = {}   -- one frame per load_template_as_temp in flight

local function _pack(...)
   return { n = select('#', ...), ... }
end

local function _pinned(fn, name)
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = V520P._deps.body_hash(fn)
   -- another mod's copy (LostEms' finish) counts only with the re-seat on (mods.aoc.reseat_fix)
   local okr, RS = pcall(function() local m = require('lib.reseat'); return m end)
   local foreign_ok = okr and type(RS) == 'table' and RS._enabled() == true
   for _, pin in ipairs(V520P.PINS[name]) do
      local own = pin[1] == TU_TAIL or pin[1] == TB_TAIL
      if (own or foreign_ok) and src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return fn end
   end
   error(name .. ' is not a pinned body: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h), 0)
end

local function _non_empty(region)
   if region == nil then return false end
   -- V301-EXEMPT: read-only; a value without get_area reads as empty and the stock data is kept.
   local ok, area = pcall(function() return region:get_area() end)
   return ok and type(area) == 'number' and area > 0
end

-- The old-bid -> new-bid map exactly as template_utils._bidmap_from_json builds it.
local function _bidmap(json_root, base_id)
   local seen = {}
   for _, json in pairs(json_root) do
      if type(json) == 'table' then
         local bid = tonumber(json.bid)
         if bid ~= nil then seen[bid] = true end
         if (json.__classname == 'stonehearth:RoomData' or json.__classname == 'stonehearth:RoofData') and json.wall_map and json.wall_map.lookup then
            for pt, walls in pairs(json.wall_map.lookup) do
               if pt ~= 'size' then
                  for _, wall in ipairs(walls) do
                     local wall_id = tonumber(wall.wall_id)
                     if wall_id ~= nil then seen[wall_id] = true end
                  end
               end
            end
         end
      end
   end
   local keys = {}
   for k in pairs(seen) do keys[#keys + 1] = k end
   table.sort(keys, function(a, b) return a < b end)
   local map = {}
   for i, k in ipairs(keys) do map[k] = i + base_id end
   return map
end
V520P._bidmap = _bidmap

-- The JSON holes of the frame's template under the bids the stock body assigns; built once per frame.
local function _holes_of(frame)
   if frame.holes ~= nil then return frame.holes end
   local holes = {}
   frame.holes = holes
   local template = frame.template
   if type(template) ~= 'table' or type(template.data) ~= 'table' or type(frame.base_id) ~= 'number' then return holes end
   local map = _bidmap(template.data, frame.base_id)
   for _, json in pairs(template.data) do
      if type(json) == 'table' and json.__classname == 'stonehearth:StairsData' and json.hole_region ~= nil then
         local new_bid = map[tonumber(json.bid)]
         if new_bid ~= nil then holes[new_bid] = json.hole_region end
      end
   end
   return holes
end

local function _restore(frame, data, Region3)
   if type(data) ~= 'table' or type(data.get_uri) ~= 'function' or data:get_uri() ~= STAIRS_URI then return end
   _c.stairs_seen = _c.stairs_seen + 1
   local json_hole = _holes_of(frame)[data:get_bid()]
   if json_hole == nil then
      _c.no_json_hole = _c.no_json_hole + 1
      return
   end
   if _non_empty(data.hole_region) then
      _c.already = _c.already + 1
      return
   end
   local region = Region3()
   region:load(json_hole)
   if not _non_empty(region) then
      _c.empty_json_hole = _c.empty_json_hole + 1
      return
   end
   data.hole_region = region
   frame.kept = frame.kept + 1
end

local function _book(kept)
   if V520P._cell_active then
      _c.cell_kept = _c.cell_kept + kept
      return
   end
   _c.kept = _c.kept + kept
   if _c.delivered == 0 then
      _c.delivered = 1
      log:always('V520 DELIVERED #1 a template preview was built with the hole of its stairs (the shipped preview shows the stairs whole)')
   end
end

-- Wraps the three seams; exposed for the offline test. `TU` is the template_utils module table, `TB` the
-- TempBuilding class.
function V520P._wrap(TU, TB)
   assert(type(TU) == 'table', 'template_utils missing')
   assert(type(TB) == 'table', 'TempBuilding class missing')
   assert(rawget(TU, '_aoc_v520p') == nil and rawget(TB, '_aoc_v520p') == nil, 'already patched')
   local old_load = _pinned(rawget(TU, 'load_template_as_temp'), 'load_template_as_temp')
   -- the pinned body, or Building Template Fixer's listed wrapper over it (lib/reseat.lua): it returns the same template
   -- table after removing fixtures whose uri no longer exists, so this wrapper notes the table the stock body converts
   local old_data = rawget(TU, 'load_template_data')
   local btf = require('lib.reseat').known(old_data)
   V520P.where = ''
   if btf and btf.mod == 'building_template_fixer' then
      _pinned(rawget(TU, btf.backup), 'load_template_data')
      V520P.where = '; load_template_data over building_template_fixer\'s wrapper'
   else
      _pinned(old_data, 'load_template_data')
   end
   local old_add = _pinned(rawget(TB, 'add_data'), 'add_data')
   _pinned(rawget(TB, 'finish'), 'finish')
   local Region3 = _radiant.csg.Region3
   assert(Region3, 'Region3 missing')

   TU._aoc_v520p = true
   TB._aoc_v520p = true
   V520P._old = { load_template_as_temp = old_load, load_template_data = old_data, add_data = old_add }

   TU.load_template_as_temp = function(template_id, base_id, ...)
      _c.loads = _c.loads + 1
      if #_stack > 0 then _c.nested = _c.nested + 1 end
      local frame = { base_id = base_id, kept = 0 }
      _stack[#_stack + 1] = frame
      local rets = _pack(pcall(old_load, template_id, base_id, ...))
      -- this frame and anything a faulted nested load left above it
      for i = #_stack, 1, -1 do
         local top = _stack[i]
         _stack[i] = nil
         if top == frame then break end
      end
      if not rets[1] then
         _c.load_errors = _c.load_errors + 1
         error(rets[2], 0)
      end
      if frame.kept > 0 then _book(frame.kept) end
      return unpack(rets, 2, rets.n)
   end

   TU.load_template_data = function(...)
      local frame = _stack[#_stack]
      if frame == nil or frame.seen then return old_data(...) end
      frame.seen = true
      local rets = _pack(old_data(...))
      if type(rets[1]) == 'table' then
         frame.template = rets[1]
         _c.templates_seen = _c.templates_seen + 1
      end
      return unpack(rets, 1, rets.n)
   end

   require('lib.reseat').note('v520_preview_fix', TU, 'load_template_data', TU.load_template_data)

   TB.add_data = function(self, data)
      local frame = _stack[#_stack]
      if frame ~= nil and not frame.failed then
         local ok, err = pcall(_restore, frame, data, Region3)
         if not ok then
            frame.failed = true
            _c.restore_errors = _c.restore_errors + 1
            if _c.restore_errors <= 3 then
               log:always('V520 preview hole restore failed, the preview keeps the stock data: %s', tostring(err))
            end
         end
      end
      return old_add(self, data)
   end
end

function V520P._frame_depth()
   return #_stack
end

function V520P.state()
   local s = { installed = (V520P._old ~= nil) and 1 or 0, depth = #_stack }
   for k, v in pairs(_c) do s[k] = v end
   return s
end

local function _install()
   local TU = radiant.mods.require('stonehearth.lib.building.template_utils')
   local TB = radiant.mods.require('stonehearth.components.building2.temp_building')
   V520P._wrap(TU, TB)
end

function V520P.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true
   -- not a tail call: get_config finds the mod by the frame that calls it
   local on = radiant.util.get_config('v520_preview_fix', true)
   if on == false then
      log:always('PATCH v520_preview_fix SKIPPED (kill switch mods.aoc.v520_preview_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v520_preview_fix SKIPPED (%s)', tostring(err))
      return
   end
   log:always('PATCH v520_preview_fix INSTALLED (a template preview keeps the hole of its stairs; three pinned wrappers on load_template_as_temp, load_template_data and TempBuilding.add_data%s)',
      tostring(V520P.where or ''))
   pcall(function() require('lib.perf_counters').register('v520p', _c) end)
end

return V520P
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9b7dcfea
