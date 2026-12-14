--[[
   V-152 census (gate mods.aoc.v152_census, default off; client; observation only). The decoration tool rebuilds its
   fixture preview on every raw mouse event: _on_mouse_event (decoration_tool.lua:88-114) stabs a placement point and
   _location_filter (:131-145) runs _set_fixture_data (:177-260: FixtureData, blueprint update, begin/end commit,
   mutation_utils.create and a preview per modified/added widget) even when the stabbed brick, owner, normal and
   rotation equal the previous event's. Per tool it books the handler's wall time (lib.host_clock, -1 when unavailable),
   the events that reached _set_fixture_data, how many repeated the previous input exactly, the slowest event and the
   busiest second. The input capture binds the handler at construction (radiant.fix), so only tools opened after the
   install are measured. One `V152CENSUS` row per 30 s after a window with events.
]]

local V152 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v152'))
local HC = require 'lib.host_clock'
local _installed = false
V152.SPANS = { mouse = { 88, 114 }, filter = { 131, 145 } }
local _c = { tools = 0, events = 0, filtered = 0, repeats = 0, wall_us = 0, max_us = 0, max_sec_us = 0, max_sec_events = 0, faults = 0 }
V152.counters = _c
local _last = setmetatable({}, { __mode = 'k' })   -- tool -> previous filter input key
local _sec, _sec_us, _sec_n = nil, 0, 0
local _dirty = false

local function _key(brick, entity, normal, rotation)
   local ok, k = pcall(function()
      return string.format('%s|%s|%s|%s', tostring(brick), entity and tostring(entity:get_id()) or '-', tostring(normal), tostring(rotation))
   end)
   return ok and k or nil
end

local function _book(t0, us)
   _c.wall_us = _c.wall_us + us
   if us > _c.max_us then _c.max_us = us end
   local s = math.floor(t0 / 1000000)
   if s ~= _sec then _sec, _sec_us, _sec_n = s, 0, 0 end
   _sec_us = _sec_us + us
   _sec_n = _sec_n + 1
   if _sec_us > _c.max_sec_us then _c.max_sec_us = _sec_us; _c.max_sec_events = _sec_n end
end
V152._book = _book

function V152.report(tag)
   local timed = HC.available()
   log:always('V152CENSUS %s tools=%d events=%d filtered=%d repeats=%d wall_us=%d max_us=%d max_sec_us=%d max_sec_events=%d clock=%s faults=%d',
      tag, _c.tools, _c.events, _c.filtered, _c.repeats, timed and _c.wall_us or -1, timed and _c.max_us or -1,
      timed and _c.max_sec_us or -1, _c.max_sec_events, timed and 'ok' or HC.reason(), _c.faults)
end

local function _pack(...) return { n = select('#', ...), ... } end

-- destroy is not wrapped (unclasslib owns that slot); the interval reports.
function V152.wrap(DT)
   local o_mouse, o_filter = DT._on_mouse_event, DT._location_filter
   DT._on_mouse_event = function(self, e, ...)
      local t0 = HC.now_us()
      local r = _pack(o_mouse(self, e, ...))
      if not pcall(function()
         _c.events = _c.events + 1
         _dirty = true
         local us = HC.elapsed_us(t0)
         if us then _book(t0, us) end
      end) then _c.faults = _c.faults + 1 end
      return unpack(r, 1, r.n)
   end
   DT._location_filter = function(self, brick, entity, normal, rotation, ...)
      if not pcall(function()
         local k = _key(brick, entity, normal, rotation)
         if _last[self] == nil then _c.tools = _c.tools + 1 end
         if k and _last[self] == k then _c.repeats = _c.repeats + 1 end
         _last[self] = k or false
      end) then _c.faults = _c.faults + 1 end
      local r = _pack(o_filter(self, brick, entity, normal, rotation, ...))
      if r[1] == true then _c.filtered = _c.filtered + 1 end
      return unpack(r, 1, r.n)
   end
end

local function _span(fn, span)
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d and d.source or ''):gsub('\\', '/')
   return src:find('services/client/building/decoration_tool.lua', 1, true) ~= nil and not src:find('stonehearth_ace/', 1, true)
      and d.linedefined == span[1] and d.lastlinedefined == span[2]
end
V152._span = _span

function V152.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('v152_census', false) ~= true then return end
   local ok, err = pcall(function()
      local DT = radiant.mods.require('stonehearth.services.client.building.decoration_tool')
      assert(type(DT) == 'table' and rawget(DT, '_aoc_v152') == nil, 'DecorationTool missing or observed')
      assert(_span(DT._on_mouse_event, V152.SPANS.mouse), '_on_mouse_event foreign/moved')
      assert(_span(DT._location_filter, V152.SPANS.filter), '_location_filter foreign/moved')
      HC.certify()
      rawset(DT, '_aoc_v152', true)
      V152.wrap(DT)
      radiant.set_realtime_interval('v152 census', 30000, function()
         if _dirty then _dirty = false; pcall(V152.report, 'SUMMARY') end
      end)
   end)
   log:always('PATCH v152_census %s', ok and 'INSTALLED (decoration tool: per-event wall, preview rebuilds, exact repeats; observation only)' or ('SKIPPED err=' .. tostring(err)))
end

return V152
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 12bcf1e1
