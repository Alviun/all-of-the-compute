--[[
   V-1154 The paint tool leaves an unchanged hover preview as it is (opt-in: mods.aoc.v1154_fix=true, off by default;
   client-local, so no MP gate). A player's report, 2026-11-15: a large stall with the paint brush picked in a heavily modded town.
   Not reproduced (no building under edit was under the cursor in the measurement), so this is a candidate: it runs
   stock in every case it cannot show to be unchanged, and it stays off until the stall is reproduced or a cell paints a
   real building.

   With no button held PaintTool:_on_mouse_event (paint_tool.lua:34-73) calls _draw_cursor_paint (:101-124) for every
   mouse event over a building widget. The body paints the owner structure's data again (mutation_utils.lua:1077-1082,
   data:paint():deferred_build()), runs a commit pair on the client building service and hands the result to the
   structure's widget, which rebuilds its voxel nodes and, for a room or a roof, those of every wall. Many events fall
   in the same brick.

   A repeat with the same inputs leaves what the first call left. mutate_data takes the bid out of the flush set and
   end_commit puts it back without resetting a widget (building_client_service.lua:1274-1286, :1220-1231); the presence
   region is set to an equal region (:1210-1217; the server keeps the last one, client_state.lua:196-200); every
   preview_data gets equal data and takes the same branch, because painted data is marked flushed and so never equals
   the widget's last preview (building_data.lua:187-201, :283-286; room_widget.lua:204-210, roof_widget.lua:181-193,
   stairs_widget.lua:135-143, perimeter_wall_widget.lua:123-128).

   Fix: a wrapper on the pinned stock body. A call is skipped when the last call that ran to its end had the same
   brick, hit entity, hit widget data object (replaced whenever the widget is given other data: an undo, another
   player, a stroke that landed), brush colour and brush, region and bid objects of this tool; nothing was painted,
   committed or re-brushed on this tool since; and that call ended less than MAX_AGE_US of realtime ago. Everything
   else, an input that cannot be read included, runs the body that was installed before with the caller's arguments.
   The memo is a weak-keyed side table (nothing is written on the tool) of numbers and weak references.
]]

local V1154 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1154'))
local _installed = false
-- skipped counts real play only; a cell's calls (the flag below, raised around them) are booked in cell_skipped
local _c = { asked = 0, ran = 0, skipped = 0, cell_skipped = 0, aged = 0, data_changed = 0, resets = 0, faults = 0, delivered = 0 }
V1154.counters = _c
V1154._cell_active = false

-- a change nothing here can see (another tool, a widget reset through someone else's commit) shows within this time
V1154.MAX_AGE_US = 250000

local CLASS = 'stonehearth.services.client.building.paint_tool'
local SRC = 'stonehearth/services/client/building/paint_tool.lua'
-- { first line, last line, compiled-body hash (thought_icon_guard.body_hash) }
V1154.PINS = {
   _draw_cursor_paint = { 101, 124, '9d0d66a2:1571' },
   _paint = { 126, 147, '94e84d63:1386' },
   _commit = { 75, 80, '2a718c6a:270' },
   maybe_set_brush = { 169, 174, 'd9151ea3:397' },
   _on_mouse_event = { 34, 73, '511f7bbc:1153' },   -- not wrapped: the only caller, read for the reasoning above
}

V1154._deps = {
   body_hash = function(fn) return require('patches.thought_icon_guard').body_hash(fn) end,
   now_us = function() return require('lib.clock_us').now_us() end,   -- V-1197
   widget_data = function(entity)
      -- the lookups of paint_tool.lua:109, asked for the widget's data instead of its bid
      return entity:get(radiant.entities.get_entity_data(entity, 'stonehearth:build2:widget').component):get_data()
   end,
}

local WEAK_K, WEAK_V = { __mode = 'k' }, { __mode = 'v' }
local _memo = setmetatable({}, WEAK_K)   -- tool -> the inputs of its last completed preview

function V1154._memo_count()
   local n = 0
   for _ in pairs(_memo) do n = n + 1 end
   return n
end

-- Every input of the stock body that can differ between two calls on one tool. Raises when one cannot be read.
local function _read(self, brick, entity)
   local x, y, z, id = brick.x, brick.y, brick.z, entity:get_id()
   local data = V1154._deps.widget_data(entity)
   local now = V1154._deps.now_us()
   local color, brush, region, bids = self._current_color, self._brush, self._paint_region_w, self._painted_bids
   assert(type(x) == 'number' and type(y) == 'number' and type(z) == 'number' and type(id) == 'number'
      and type(now) == 'number' and data ~= nil and color ~= nil and brush ~= nil and region ~= nil and bids ~= nil,
      'an input of the preview cannot be read')
   return x, y, z, id, data, now, color, brush, region, bids
end

function V1154._wrap_draw(prev)
   return function(self, brick, entity, ...)
      _c.asked = _c.asked + 1
      -- without an entity the stock body returns at once (:102-104)
      if type(self) ~= 'table' or not entity or brick == nil then
         return prev(self, brick, entity, ...)
      end
      local ok, x, y, z, id, data, now, color, brush, region, bids = pcall(_read, self, brick, entity)
      if not ok then
         _c.faults = _c.faults + 1
         _memo[self] = nil
         return prev(self, brick, entity, ...)
      end
      local m = _memo[self]
      if m ~= nil and m.x == x and m.y == y and m.z == z and m.id == id and rawequal(m.color, color) then
         local refs = m.refs
         if rawequal(refs[2], brush) and rawequal(refs[3], region) and rawequal(refs[4], bids) then
            if not rawequal(refs[1], data) then
               _c.data_changed = _c.data_changed + 1
            else
               local age = now - m.t
               if age >= 0 and age < V1154.MAX_AGE_US then
                  if V1154._cell_active then
                     _c.cell_skipped = _c.cell_skipped + 1
                     return
                  end
                  _c.skipped = _c.skipped + 1
                  if _c.delivered == 0 then
                     _c.delivered = 1
                     pcall(function() log:always('V1154 DELIVERED #1 the paint tool left an unchanged hover preview as it was') end)
                  end
                  return
               end
               _c.aged = _c.aged + 1
            end
         end
      end
      -- a body that raises leaves no memo: the next event runs it again, as stock does
      _memo[self] = nil
      prev(self, brick, entity, ...)
      _c.ran = _c.ran + 1
      -- the bound counts from the finished preview: events queued behind a slow body rest on it
      local okt, t = pcall(V1154._deps.now_us)
      if okt and type(t) == 'number' then
         _memo[self] = { x = x, y = y, z = z, id = id, color = color, t = t,
                         refs = setmetatable({ data, brush, region, bids }, WEAK_V) }
      else
         _c.faults = _c.faults + 1
      end
   end
end

-- _paint, _commit and maybe_set_brush change what the preview is made of: the next hover runs the body
function V1154._wrap_reset(prev)
   return function(self, ...)
      if type(self) == 'table' and _memo[self] ~= nil then
         _memo[self] = nil
         _c.resets = _c.resets + 1
      end
      return prev(self, ...)
   end
end

local function _src(fn)
   local d = debug.getinfo(fn, 'S')
   return tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower(), d
end

local function _pinned(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local src, d = _src(fn)
   local h = V1154._deps.body_hash(fn)
   if src:sub(-#SRC) == SRC and d.linedefined == pin[1] and d.lastlinedefined == pin[2] and h == pin[3] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

local function _aoc_owned(fn)
   return type(fn) == 'function' and _src(fn):find('aoc/patches/', 1, true) ~= nil
end

-- All five bodies are checked before a slot is written. Returns who holds _draw_cursor_paint.
function V1154._install(C)
   assert(type(C) == 'table', 'PaintTool missing')
   assert(rawget(C, '_aoc_v1154') == nil, 'already patched')
   local held, owner = {}, nil
   for _, name in ipairs({ '_draw_cursor_paint', '_paint', '_commit', 'maybe_set_brush', '_on_mouse_event' }) do
      local fn = rawget(C, name)
      local ok, why = _pinned(fn, V1154.PINS[name])
      assert(ok or _aoc_owned(fn), name .. ' is neither the pinned stock body nor an AOC wrapper: ' .. tostring(why))
      held[name] = fn
      if name == '_draw_cursor_paint' then owner = ok and 'stock' or 'AOC' end
   end
   rawset(C, '_aoc_v1154', true)
   rawset(C, '_draw_cursor_paint', V1154._wrap_draw(held._draw_cursor_paint))
   rawset(C, '_paint', V1154._wrap_reset(held._paint))
   rawset(C, '_commit', V1154._wrap_reset(held._commit))
   rawset(C, 'maybe_set_brush', V1154._wrap_reset(held.maybe_set_brush))
   return owner
end

function V1154.state()
   local s = {}
   for k, v in pairs(_c) do s[k] = v end
   s.max_age_us = V1154.MAX_AGE_US
   return s
end

function V1154._reset()
   _installed = false
   for k in pairs(_memo) do _memo[k] = nil end
   for k in pairs(_c) do _c[k] = 0 end
   V1154._cell_active = false
end

function V1154.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('v1154_fix', false) ~= true then
      log:always('PATCH v1154_fix SKIPPED (off by default: a candidate for a paint brush stall that is not reproduced; mods.aoc.v1154_fix=true turns it on)')
      return
   end
   local ok, owner = pcall(function() return V1154._install(radiant.mods.require(CLASS)) end)
   if ok then pcall(function() require('lib.perf_counters').register('v1154', _c) end) end
   log:always('PATCH v1154_fix %s', ok and ('INSTALLED (the paint tool leaves an unchanged hover preview as it is, for at most '
      .. tostring(V1154.MAX_AGE_US / 1000) .. ' ms; _draw_cursor_paint by ' .. tostring(owner) .. ')')
      or ('SKIPPED err=' .. tostring(owner)))
end

return V1154
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file bb892898
