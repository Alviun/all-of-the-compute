--[[
   V-558 (green C; client-local; gate mods.aoc.v558_fix, default ON since its fix/control cells, kill switch false;
   census gate mods.aoc.v558_census, default OFF, only with the kill switch). BuildEditorService installs a permanent mouse capture while
   enable_wall_dragging is true, the default (stonehearth/services/client/build_editor/build_editor_service.lua:52-56);
   it sits above the selection and camera captures (client SERVICE_CREATION_ORDER) and returns nil, so every mouse
   event the UI and later captures leave reaches _on_mouse_event (:122-212). Past the tool guard (:125-127) it queries
   the scene at the cursor, walks the results to the first selectable entity and resolves its legacy blueprint and
   building (:129-155). Only a left-button down can act (:157-171, the legacy fixture pickup); the drag block :173-211
   is commented out, so for every other event that work is discarded.

   Fix: a wrapper on the live class. For a native mouse event of the certified class it runs stock's first statement
   (the tool guard, unchanged) and then returns nil when e:down(1) is false -- the value stock returns on that path,
   so InputService propagation is unchanged. A left-down event, an event of any other shape (scripted Lua tables from
   autotests or cells, another userdata class) and everything after the guard go to the original body unchanged, so
   the whole left-down chain is stock's. The InputService presence query is not touched. Note the composition: the
   client E11 memo (v120_client.lua) already answers the handler's query from the presence query of the same
   dispatch; what the fix removes per non-left-down event is that call, the result walk and the lookups.

   Certification: the first native event's metatable is accepted when e.down(e, 1) answers a boolean under pcall;
   later events with the same metatable are trusted. Native reads are stock's (tool guard, e:down(1)); for a left-down
   the guard and down(1) are read once by the wrapper and again by the original body.

   Census (v558_census, no fix): the same wrapper without the early return; both modes book per-event counters and,
   while a cell window is open, the event class, the coordinates and an alternating stock/fix wall series.

   Receipt: one bounded `V558 DELIVERED #1` the first time, outside a cell window, a native non-left-down event
   returned before the scene query.
]]

local TXN = require 'lib.txn_install'

local V558 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v558'))
local _installed = false
local _c = { events = 0, native = 0, unknown = 0, tool = 0, early = 0, full = 0, down = 0, delivered = 0, receipt_err = 0,
             cert = 0, cert_reject = 0,
             w_events = 0, w_native = 0, w_unknown = 0, w_tool = 0, w_early = 0, w_full = 0, w_down = 0, w_up = 0,
             w_wheel = 0, w_move = 0, w_down_twice_mismatch = 0, w_full_us = 0, w_early_us = 0,
             alt_stock_n = 0, alt_stock_us = 0, alt_fix_n = 0, alt_fix_us = 0 }
V558.counters = _c
V558.mode = 'none'
V558._cell_window = false
V558._cell_alternate = false
V558._coords = {}
V558.orig = nil

local SRC = 'services/client/build_editor/build_editor_service.lua'
local CAP_SRC = 'services/client/input/input_capture.lua'
local SEL_SRC = 'services/client/selection/selection_service.lua'
local PINS = {
   on_mouse_event = { SRC, 122, 212, 'f2fb2ef3:2368' },
   dispatch = { CAP_SRC, 47, 63, '3f959661:718' },
   is_tool_active = { SEL_SRC, 358, 365, '9a235386:330' },
}
V558.PINS = PINS

local _cert_mt = nil
local _alt = 0

function V558.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil, 'no dump' end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil, 'dump failed' end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil, 'unexpected size_t ' .. tostring(sizet) end
   local len = 0
   for k = sizet, 1, -1 do len = len * 256 + d:byte(12 + k) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil, 'empty body' end
   local h = 5381
   for k = 1, #body do
      h = (h * 33 + body:byte(k)) % 4294967296
   end
   return string.format('%08x:%d', h, #body)
end

local function _ends_with_path(src, suffix)
   if src == suffix then return true end
   local n = #suffix
   return #src > n and src:sub(-n) == suffix and src:sub(-n - 1, -n - 1) == '/'
end

local function _matches(fn, p)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   if not (_ends_with_path(src, p[1]) and d.linedefined == p[2] and d.lastlinedefined == p[3]) then
      return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
   end
   local h, why = V558.body_hash(fn)
   if h ~= p[4] then return false, 'body ' .. tostring(h or why) .. ' pinned ' .. p[4] end
   return true
end
V558._matches = _matches

local function _now_us()
   local h = rawget(_G, '_host')
   if h and type(h.get_realtime_us) == 'function' then
      local ok, v = pcall(require('lib.clock_us').now_us)   -- V-1197
      if ok and type(v) == 'number' then return v end
   end
   return nil
end

-- A native mouse event of the certified class; the class is learned once from a boolean down(1).
local function _certified(e)
   if type(e) ~= 'userdata' then return false end
   local mt = getmetatable(e)
   if mt == nil then return false end
   if _cert_mt ~= nil then return mt == _cert_mt end
   local ok, v = pcall(function() return e:down(1) end)
   if ok and type(v) == 'boolean' then
      _cert_mt = mt
      _c.cert = _c.cert + 1
      return true
   end
   _c.cert_reject = _c.cert_reject + 1
   return false
end
V558._certified = _certified

-- Cell-window bookkeeping, read after the handler decided; only reads of the event, never writes.
local function _classify(e, down)
   _c.w_events = _c.w_events + 1
   pcall(function()
      if down then _c.w_down = _c.w_down + 1
      elseif e:up(1) then _c.w_up = _c.w_up + 1
      elseif e.wheel ~= nil and e.wheel ~= 0 then _c.w_wheel = _c.w_wheel + 1
      else _c.w_move = _c.w_move + 1 end
      if e:down(1) ~= down then _c.w_down_twice_mismatch = _c.w_down_twice_mismatch + 1 end
      local co = V558._coords
      if #co < 64 then co[#co + 1] = { e.x, e.y } end
   end)
end

local function _receipt()
   log:always('V558 DELIVERED #1 a native mouse event without a left-button down returned from the build editor capture before its scene query, result walk and blueprint lookups (stock runs them and discards them)')
end

local function _run_full(self, e, window)
   local t0 = window and _now_us() or nil
   local r = V558.orig(self, e)
   if window then
      _c.w_full = _c.w_full + 1
      local t1 = t0 and _now_us()
      if t0 and t1 then _c.w_full_us = _c.w_full_us + (t1 - t0) end
   else
      _c.full = _c.full + 1
   end
   return r
end

local function _on_mouse_event(self, e)
   local window = V558._cell_window
   _c.events = _c.events + 1
   if not _certified(e) then
      _c.unknown = _c.unknown + 1
      if window then _c.w_unknown = _c.w_unknown + 1 end
      return V558.orig(self, e)
   end
   _c.native = _c.native + 1
   if window then _c.w_native = _c.w_native + 1 end

   if V558.mode == 'census' then
      -- stock order: the original runs first; the class is read afterwards and only in a cell window
      local r = _run_full(self, e, window)
      if window then _classify(e, e:down(1) == true) end
      return r
   end

   -- fix: stock's first statement, then the early return for everything but a left-button down
   local t0 = window and _now_us() or nil
   if stonehearth.selection:is_tool_active() then
      _c.tool = _c.tool + 1
      if window then _c.w_tool = _c.w_tool + 1 end
      return
   end
   local down = e:down(1)
   if window and V558._cell_alternate then
      _alt = _alt + 1
      if _alt % 2 == 0 then
         -- the stock path for this real event (pure for a non-left-down: the original returns nil after its reads)
         local s0 = _now_us()
         local r = V558.orig(self, e)
         local s1 = _now_us()
         if s0 and s1 then _c.alt_stock_us = _c.alt_stock_us + (s1 - s0) end
         _c.alt_stock_n = _c.alt_stock_n + 1
         _classify(e, down)
         return r
      end
   end
   if not down then
      if window then
         _c.w_early = _c.w_early + 1
         local t1 = t0 and _now_us()
         if t0 and t1 then
            _c.w_early_us = _c.w_early_us + (t1 - t0)
            if V558._cell_alternate then _c.alt_fix_us = _c.alt_fix_us + (t1 - t0); _c.alt_fix_n = _c.alt_fix_n + 1 end
         end
         _classify(e, false)
      else
         _c.early = _c.early + 1
         if _c.delivered == 0 then
            _c.delivered = 1
            if not pcall(_receipt) then _c.receipt_err = _c.receipt_err + 1 end
         end
      end
      return
   end
   if not window then _c.down = _c.down + 1 end
   local r = _run_full(self, e, window)
   if window then _classify(e, true) end
   return r
end
V558.on_mouse_event = _on_mouse_event

local function _install(mode)
   return TXN.run('v558_' .. mode, function(t)
      local BES, svc
      t:preflight(function()
         BES = radiant.mods.require('stonehearth.services.client.build_editor.build_editor_service')
         assert(type(BES) == 'table', 'BuildEditorService class missing')
         assert(rawget(BES, '_aoc_v558') == nil, 'already patched')
         local ok, why = _matches(rawget(BES, '_on_mouse_event'), PINS.on_mouse_event)
         assert(ok, '_on_mouse_event is not the pinned stock body: ' .. tostring(why))
         local IC = radiant.mods.require('stonehearth.services.client.input.input_capture')
         assert(type(IC) == 'table', 'InputCapture class missing')
         ok, why = _matches(rawget(IC, '_dispatch'), PINS.dispatch)
         assert(ok, 'InputCapture._dispatch is not the pinned stock body (the handler must receive e.mouse): ' .. tostring(why))
         local SS = radiant.mods.require('stonehearth.services.client.selection.selection_service')
         assert(type(SS) == 'table', 'SelectionService class missing')
         ok, why = _matches(SS.is_tool_active, PINS.is_tool_active)
         assert(ok, 'SelectionService.is_tool_active is not the pinned stock body: ' .. tostring(why))
         svc = rawget(stonehearth, 'build_editor')
         assert(type(svc) == 'table', 'stonehearth.build_editor missing')
         assert(rawget(svc, '_input_capture') ~= nil, 'no build editor capture (enable_wall_dragging is false): nothing to change')
         assert(rawget(svc, '_on_mouse_event') == nil, 'the build editor instance has its own _on_mouse_event')
      end)
      V558.orig = rawget(BES, '_on_mouse_event')
      V558.mode = mode
      t:mut(BES, '_on_mouse_event', _on_mouse_event)
      t:fault('after_on_mouse_event')
      t:sentinel(BES, '_aoc_v558', true)
      t:commit()
   end)
end

function V558.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v558_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   -- Default ON since 2026-10-08 (C-720: fix 11/0 cells_fix_20261008_071956, control 10/0 cells_control_20261008_072411);
   -- the census needs the kill switch (v558_fix=false, v558_census=true).
   local gate = radiant.util.get_config('v558_fix', true)
   local census = radiant.util.get_config('v558_census', false) == true
   local mode
   if gate ~= false then
      mode = 'fix'
   elseif census then
      mode = 'census'
   end
   if mode == nil then
      log:always('PATCH v558_fix SKIPPED (kill switch mods.aoc.v558_fix=false)')
      return
   end
   local ok, err = _install(mode)
   if not ok then
      log:always('PATCH v558_%s SKIPPED err=%s', mode == 'fix' and 'fix' or 'census', tostring(err))
      return
   end
   if mode == 'fix' then
      log:always('PATCH v558_fix INSTALLED (client-local: a native non-left-down mouse event returns from the build editor capture after its tool guard, before the scene query)')
   else
      log:always('PATCH v558_census INSTALLED (client-local: per-event counters around the unchanged build editor handler)')
   end
   pcall(function() require('lib.perf_counters').register('v558', _c) end)
end

return V558
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 39e1e23c
