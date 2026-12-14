--[[
   V-152 DecorationTool placement key (gate mods.aoc.v152_fix, default OFF --
   green B; CLIENT only).

   Stock DecorationTool:_on_mouse_event (decoration_tool.lua:88-114) resolves
   every raw mouse event to a stab point and calls _location_filter (:131-145),
   which unconditionally runs _set_fixture_data (:177-260): FixtureData.Make,
   blueprint update, begin/end commit, mutation_utils.create and preview_data
   on every changed/added widget. Many raw mouse-move events resolve to the
   same grid point, normal, rotation and owner, so the same preview/presence
   work is repeated with no pixel or intent change.

   Form (the dossier's minimal change): a full placement key -- owner entity
   id, brick, normal, rotation, fixture URI, quality, current building id and
   the tool's own preview generation (blueprint identity). _location_filter
   is delegated to stock whenever the key differs, the previous stock call
   did not return cleanly, or the key was reset; only an identical key after
   a clean stock `true` is skipped (returning the same `true`). The key is
   reset on tool creation, every keyboard event (rotation), commit and
   destruction/self-destruct, so click, rotation, owner and validity
   transitions always run stock. Exact stock bodies are source-suffix + line
   locked; any other owner or drift skips the patch. Kill switch.
]]

local V152 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v152'))
local _installed = false
local _c = { events = 0, delegated = 0, skipped = 0, resets = 0, err = 0, unsettled = 0 }
V152.counters = _c

-- true when stock's output for this event is complete: no waiter on the tool's fixture widget, an empty flush set
function V152._settled(self)
   local ok, settled = pcall(function()
      local w = rawget(self, '_widget')
      if not (w and w:is_valid()) then return false end
      local fw = w:get_component('stonehearth:build2:fixture_widget')
      if not fw or rawget(fw, '_waiting_preview_listener') ~= nil or rawget(fw, '_waiting_listener') ~= nil then return false end
      local flush = rawget(stonehearth.building, '_to_flush')
      return type(flush) == 'table' and next(flush) == nil
   end)
   return ok and settled == true
end

local SRC = 'services/client/building/decoration_tool.lua'
local SPANS = { _location_filter = { 131, 145 }, _on_mouse_event = { 88, 114 }, _on_keyboard_event = { 66, 86 },
                _commit = { 116, 125 }, _self_destruct = { 147, 168 } }

local function _stock(fn, span)
   if type(fn) ~= 'function' then return false, 'not a function' end
   local d = debug.getinfo(fn, 'S')
   if type(d) ~= 'table' then return false, 'no debug info' end
   local src = tostring(d.source or ''):gsub('\\', '/')
   if src:sub(-#SRC) ~= SRC then return false, 'live body is not the stock one (' .. src .. ')' end
   if d.linedefined ~= span[1] or d.lastlinedefined ~= span[2] then
      return false, string.format('stock body moved (lines %s-%s, expected %d-%d)',
         tostring(d.linedefined), tostring(d.lastlinedefined), span[1], span[2])
   end
   return true
end

local function _p3(p)
   if p == nil then return 'nil' end
   return tostring(p.x) .. ',' .. tostring(p.y) .. ',' .. tostring(p.z)
end

local function _key(self, brick, entity, normal, rotation)
   local eid = 'nil'
   if entity then
      local ok, id = pcall(function() return entity:get_id() end)
      eid = ok and tostring(id) or 'err'
   end
   local bid = 'nil'
   pcall(function() bid = tostring(stonehearth.building:get_current_building_id()) end)
   return table.concat({
      eid, _p3(brick), _p3(normal), tostring(rotation), tostring(self._fixture_uri),
      tostring(self._quality), bid, tostring(self._blueprint ~= nil) }, '|')
end

function V152.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true
   if radiant.util.get_config('v152_fix', false) ~= true then
      return
   end
   local ok, err = pcall(function()
      local C = radiant.mods.require('stonehearth.services.client.building.decoration_tool')
      assert(type(C) == 'table', 'DecorationTool class is missing')
      assert(rawget(C, '_aoc_v152') == nil, 'already patched')
      for name, span in pairs(SPANS) do
         local okb, why = _stock(rawget(C, name), span)
         if not okb then error(name .. ': ' .. why) end
      end
      local stock_filter = C._location_filter
      local stock_key = C._on_keyboard_event
      local stock_commit = C._commit
      local stock_sd = C._self_destruct

      local function reset(self)
         if self._aoc_v152_key ~= nil then _c.resets = _c.resets + 1 end
         self._aoc_v152_key = nil
      end
      C._location_filter = function(self, brick, entity, normal, rotation)
         _c.events = _c.events + 1
         local key = _key(self, brick, entity, normal, rotation)
         if key == self._aoc_v152_key then
            _c.skipped = _c.skipped + 1
            -- One bounded receipt per VM at the first real delivery.
            if _c.skipped == 1 then
               log:always('V152 DELIVERED #1 identical decoration placement key skipped (preview reused)')
            end
            return true
         end
         self._aoc_v152_key = nil
         local r = stock_filter(self, brick, entity, normal, rotation)
         _c.delegated = _c.delegated + 1
         -- Only a clean stock `true` whose output is settled is cacheable (G1068): the tool's FixtureWidget has no
         -- pending preview or update waiter (fixture_widget.lua:157-173 replay on radiant:client:data_restored) and the
         -- client BuildingService has nothing left to flush (building_client_service.lua:113, :1227-1262). A pending
         -- callback leaves the key unpublished, so the next event runs stock again. FILTER_IGNORE stays uncached.
         if r == true then
            if V152._settled(self) then self._aoc_v152_key = key else _c.unsettled = _c.unsettled + 1 end
         end
         return r
      end
      C._on_keyboard_event = function(self, ...)
         reset(self)
         return stock_key(self, ...)
      end
      C._commit = function(self, ...)
         reset(self)
         return stock_commit(self, ...)
      end
      C._self_destruct = function(self, ...)
         reset(self)
         return stock_sd(self, ...)
      end
      C._aoc_v152 = true
      C._aoc_v152_orig = { _location_filter = stock_filter, _on_keyboard_event = stock_key, _commit = stock_commit, _self_destruct = stock_sd }
   end)
   if ok then
      log:always('PATCH v152_fix INSTALLED (DecorationTool skips repeated preview work while the full placement key is unchanged)')
   else
      log:always('PATCH v152_fix SKIPPED err=%s', tostring(err))
   end
end

function V152.report()
   log:always('V152 counters events=%d delegated=%d skipped=%d resets=%d err=%d', _c.events, _c.delegated, _c.skipped, _c.resets, _c.err)
end

return V152
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 0511f43f
