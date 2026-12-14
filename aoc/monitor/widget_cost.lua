--[[
   Build-widget cost meter (diagnostic, client; gate mods.aoc.widget_cost, default off and silent). Research for
   "build widgets only in build mode" (2026-11-24): ClientBuilding creates a widget entity for every blueprint part of
   every building at load and keeps it hidden outside build mode; building them on the first entry into build mode
   would move that work from the load into one stall. This meter times the work from client init on:
     register   ClientBuilding:_register_widget_for (entity creation and from_blueprint)
     shape      WidgetRenderer:_update_shape (the widget's two voxel nodes)
     voxel:*    _radiant.client.create_voxel_node, split by caller: inside a widget shape, the structure renderer, other
   Per bucket: calls, total and largest single microseconds, and the most work inside one 250 ms window of wall time;
   each row also gives the outer work since the previous row (calls, ms, its fullest window), so one event can be read
   alone. A summary row WIDGETCOST is logged once the work has been quiet for 8 s (at most 12 rows). Read-only for the game:
   arguments, results and errors pass through; the wrappers stay until the process ends.
]]

local WC = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('widget_cost'))
local WINDOW_US = 250000
local QUIET_US = 8000000
local MAX_ROWS = 12

local function now_us()
   return require('lib.clock_us').now_us()
end

local S = { t0 = nil, last = 0, dirty = false, rows = 0, buckets = {}, windows = {}, depth = 0, outer = 0, hooked = {},
            recent = { n = 0, us = 0, windows = {} } }
WC.state = S

local function bucket(name)
   local b = S.buckets[name]
   if not b then
      b = { n = 0, us = 0, max = 0 }
      S.buckets[name] = b
   end
   return b
end

-- outer: true when no other register/shape call is running around this one, so a window counts work once
local function book(name, t1, t2, outer)
   local d = t2 - t1
   local b = bucket(name)
   b.n, b.us = b.n + 1, b.us + d
   if d > b.max then b.max = d end
   if outer then
      local w = math.floor((t1 - S.t0) / WINDOW_US)
      S.windows[w] = (S.windows[w] or 0) + d
      local r = S.recent
      r.n, r.us = r.n + 1, r.us + d
      r.windows[w] = (r.windows[w] or 0) + d
   end
   S.last, S.dirty = t2, true
end

-- register and shape: timed, and counted in the windows when outermost
local function timed(name, fn, is_shape)
   return function(...)
      local outer = S.outer == 0
      S.outer = S.outer + 1
      if is_shape then S.depth = S.depth + 1 end
      local t1 = now_us()
      local r = { pcall(fn, ...) }
      S.outer = S.outer - 1
      if is_shape then S.depth = S.depth - 1 end
      book(name, t1, now_us(), outer)
      if not r[1] then error(r[2], 0) end
      return unpack(r, 2)
   end
end

local function summary()
   local parts = {}
   for name, b in pairs(S.buckets) do
      parts[#parts + 1] = string.format('%s n=%d ms=%.1f max_ms=%.2f', name, b.n, b.us / 1000, b.max / 1000)
   end
   table.sort(parts)
   local wmax, wn, wfirst, wlast = 0, 0, nil, nil
   for w, us in pairs(S.windows) do
      wn = wn + 1
      if us > wmax then wmax = us end
      if not wfirst or w < wfirst then wfirst = w end
      if not wlast or w > wlast then wlast = w end
   end
   local r, rmax, rn = S.recent, 0, 0
   for _, us in pairs(r.windows) do
      rn = rn + 1
      if us > rmax then rmax = us end
   end
   local recent = string.format('since_last_row calls=%d ms=%.1f windows=%d max_window_ms=%.1f', r.n, r.us / 1000, rn, rmax / 1000)
   S.recent = { n = 0, us = 0, windows = {} }
   return string.format('WIDGETCOST %s | windows_with_work=%d max_window_ms=%.1f first_s=%.2f last_s=%.2f hooks=%s | %s',
      table.concat(parts, ' ; '), wn, wmax / 1000, (wfirst or 0) * WINDOW_US / 1e6, ((wlast or 0) + 1) * WINDOW_US / 1e6,
      table.concat(S.hooked, ','), recent)
end

function WC.install()
   if radiant.util.get_config('widget_cost', false) ~= true then return end
   if S.t0 then return end
   S.t0 = now_us()
   local ok, err = pcall(function()
      local WR = radiant.mods.require('stonehearth.services.client.widget.widget_renderer')
      if type(WR._update_shape) == 'function' then
         WR._update_shape = timed('shape', WR._update_shape, true)
         S.hooked[#S.hooked + 1] = 'shape'
      end
      local CB = radiant.mods.require('stonehearth.components.building2.client_building')
      if type(CB._register_widget_for) == 'function' then
         CB._register_widget_for = timed('register', CB._register_widget_for)
         S.hooked[#S.hooked + 1] = 'register'
      end
      local client = _radiant.client
      local cvn = client.create_voxel_node
      if type(cvn) == 'function' then
         client.create_voxel_node = function(...)
            local who = 'other'
            if S.depth > 0 then
               who = 'widget'
            else
               local info = debug.getinfo(2, 'S')
               if info and info.source and info.source:find('structure_renderer', 1, true) then who = 'structure' end
            end
            local t1 = now_us()
            local r = { pcall(cvn, ...) }
            book('voxel:' .. who, t1, now_us(), false)
            if not r[1] then error(r[2], 0) end
            return unpack(r, 2)
         end
         S.hooked[#S.hooked + 1] = (rawequal(client.create_voxel_node, cvn) and 'voxel_not_replaced' or 'voxel')
      end
   end)
   if not ok then
      log:always('WIDGETCOST install failed: %s', tostring(err))
      return
   end
   S.trace = _radiant.client.trace_render_frame():on_frame_start('aoc widget cost', function()
      if S.dirty and S.rows < MAX_ROWS and now_us() - S.last >= QUIET_US then
         S.dirty = false
         S.rows = S.rows + 1
         log:always('%s', summary())
      end
   end)
   log:always('WIDGETCOST ARMED hooks=%s', table.concat(S.hooked, ','))
end

WC._summary = summary
return WC
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ae4048b3
