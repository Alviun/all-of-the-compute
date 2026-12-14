--[[
   V-519 (P14, blue; client-local; gate mods.aoc.v519_fix, default ON since 0.95.0, kill switch v519_fix=false): the stairs tool's keyboard handler
   StairsTool:_on_keyboard_event (services/client/building/stairs_tool.lua:243-268) sets +90 in both branches
   (:249-252). StairsData.rotate_facing (lib/building/stairs_data.lua:33-46) steps EAST->SOUTH->WEST->NORTH for
   +90 and the other way for +270, so build:rotate:left (comma) turns the facing the same way as
   build:rotate:right (period), and left followed by right gives 180 degrees instead of the start.

   Fix: a pinned replica of the stock handler on the live class with exactly one change, the left branch's delta
   -90 (stock :250 has 90). Unchanged: the right branch (+90), the modulo normalisation, event_consumed, the
   _rotation_disabled lock, the start-state preview refresh and therefore the commit path. No hotkey data or
   StairsData change. StairsTool:__init (:32-49) binds the handler through radiant.fix over the class lookup, so
   every tool created after the install uses the replica; a tool that already exists keeps the stock binding.

   Guards (any failure keeps stock): source suffix, span and string.dump body hash of the stock handler, of
   __init and of StairsData.rotate_facing; the four facing constants and the helper's +90/+270 neighbours; both
   rotate actions in the hotkey data and a binding system that answers is_action_active. An unknown wrapper or a
   drifted body on any of them is a SKIPPED row naming what was read.

   Client-local: each client's own input in its own VM, so there is no MPGate branch and no multiplayer parity
   claim (CLAUDE.md fix-closure rule 6). Nothing is saved.

   Receipt: one bounded `V519 DELIVERED #1` the first time, outside a cell, rotate-left turns the facing
   counter-clockwise where stock would have turned it clockwise. Cell traffic books cell_* counters and never
   consumes it: calls while V519._cell_bindings is set (the cell's scripted binding stand-in, raised only around
   its own dispatch) or on a tool the cell marked with _aoc_v519_cell.
]]

local V519 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v519'))
local _installed = false
local _c = { calls = 0, left = 0, right = 0, locked = 0, idle = 0,
             cell_calls = 0, cell_left = 0, cell_right = 0, delivered = 0 }
V519.counters = _c
V519._cell_bindings = nil
V519.orig = nil

local CLASS = 'stonehearth.services.client.building.stairs_tool'
local DATA = 'stonehearth.lib.building.stairs_data'
local TOOL_SRC = 'services/client/building/stairs_tool.lua'
local DATA_SRC = 'lib/building/stairs_data.lua'
local LEFT = 'build:rotate:left'
local RIGHT = 'build:rotate:right'
local PINS = {
   on_keyboard_event = { TOOL_SRC, 243, 268, 'bc88b8eb:761' },
   init = { TOOL_SRC, 32, 49, 'a747e920:1119' },
   rotate_facing = { DATA_SRC, 33, 46, 'de22e72d:516' },
}
V519.PINS = PINS

-- Bound at install: the live StairsData class (stock's file-local, stairs_tool.lua:9) and the native binding
-- system (stock's file-local, stairs_tool.lua:27).
local StairsData = nil
local _bindings = nil

function V519.body_hash(fn)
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

local function _pin(fn, name)
   local p = PINS[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower()
   assert(src:sub(-#p[1]) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3],
      name .. ' drifted: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = V519.body_hash(fn)
   assert(h == p[4], name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. p[4])
end

-- Facing name for rows and replies; never throws.
function V519.facing_name(f)
   if f == nil then return 'nil' end
   local ok, s = pcall(function()
      local SD = StairsData or radiant.mods.require(DATA)
      if f == SD.EAST then return 'EAST' elseif f == SD.SOUTH then return 'SOUTH'
      elseif f == SD.WEST then return 'WEST' elseif f == SD.NORTH then return 'NORTH' end
      return string.format('(%s,%s)', tostring(f.x), tostring(f.y))
   end)
   return ok and s or '?'
end

local function _book(self, cell, branch, locked, from)
   if cell then
      _c.cell_calls = _c.cell_calls + 1
      if branch == 'left' then
         _c.cell_left = _c.cell_left + 1
      elseif branch == 'right' then
         _c.cell_right = _c.cell_right + 1
      end
      return
   end
   _c.calls = _c.calls + 1
   if locked then
      _c.locked = _c.locked + 1
   elseif branch == 'right' then
      _c.right = _c.right + 1
   elseif branch == 'left' then
      _c.left = _c.left + 1
      if _c.delivered == 0 then
         _c.delivered = 1
         local stock_to = '?'
         pcall(function() stock_to = V519.facing_name(StairsData.rotate_facing(from, 90)) end)
         log:always('V519 DELIVERED #1 stairs tool rotate-left turned the facing %s -> %s (stock turns it to %s, the same way as rotate-right)',
            V519.facing_name(from), V519.facing_name(self._facing), stock_to)
      end
   else
      _c.idle = _c.idle + 1
   end
end

-- stairs_tool.lua:243-268; the only behavioural change is the left delta (stock :250 has 90). The binding source
-- and the booking lines are additions; neither changes the facing, the return value or the preview call.
function V519.on_keyboard_event(self, e)
   local cell_bindings = V519._cell_bindings
   local cell = cell_bindings ~= nil or rawget(self, '_aoc_v519_cell') == true
   local bindings = cell_bindings or _bindings
   local event_consumed = false
   local deltaRot = 0
   local branch = nil
   local locked = true
   local from = self._facing

   -- period and comma rotate the cursor
   if not self._rotation_disabled then
      locked = false
      if bindings:is_action_active('build:rotate:left') then
         deltaRot = -90
         branch = 'left'
      elseif bindings:is_action_active('build:rotate:right') then
         deltaRot = 90
         branch = 'right'
      end

      if deltaRot ~= 0 then
         deltaRot = deltaRot % 360
         deltaRot = (deltaRot + 360) % 360
         self._facing = StairsData.rotate_facing(self._facing, deltaRot)
         event_consumed = true
      end
   end

   if self._state == 'start' and self._last_on_start then
      self:_on_start(self._last_on_start)
   end

   _book(self, cell, branch, locked, from)
   return event_consumed
end

local function _install()
   local C = radiant.mods.require(CLASS)
   assert(type(C) == 'table', 'StairsTool class missing')
   assert(rawget(C, '_aoc_v519') == nil, 'already patched')
   local SD = radiant.mods.require(DATA)
   assert(type(SD) == 'table', 'StairsData class missing')
   local stock = rawget(C, '_on_keyboard_event')
   _pin(stock, 'on_keyboard_event')
   _pin(rawget(C, '__init'), 'init')
   _pin(rawget(SD, 'rotate_facing'), 'rotate_facing')
   -- helper semantics the replica relies on: +90 is the clockwise neighbour, +270 the counter-clockwise one
   local E, S, W, N = SD.EAST, SD.SOUTH, SD.WEST, SD.NORTH
   assert(E ~= nil and S ~= nil and W ~= nil and N ~= nil, 'facing constants missing')
   assert(SD.rotate_facing(E, 90) == S and SD.rotate_facing(S, 90) == W and SD.rotate_facing(W, 90) == N
      and SD.rotate_facing(N, 90) == E and SD.rotate_facing(E, 270) == N and SD.rotate_facing(N, 270) == W,
      'rotate_facing neighbours changed')
   -- bindings: both actions exist in the hotkey data and the native system answers for them
   local hk = radiant.resources.load_json('stonehearth:hotkeys')
   local keys = type(hk) == 'table' and hk.keys or nil
   assert(type(keys) == 'table' and type(keys[LEFT]) == 'table' and type(keys[RIGHT]) == 'table',
      'rotate actions missing from stonehearth:hotkeys')
   local b = _radiant.client.get_binding_system()
   assert(b ~= nil, 'binding system missing')
   local okq, v = pcall(function() return b:is_action_active(LEFT) end)
   assert(okq and type(v) == 'boolean', 'binding query failed: ' .. tostring(v))

   -- Nothing published until every guard held; the marker last.
   StairsData = SD
   _bindings = b
   V519.orig = stock
   C._on_keyboard_event = V519.on_keyboard_event
   C._aoc_v519 = true
end

function V519.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   local master = radiant.util.get_config('patches_enabled', true)
   if master == false then
      log:always('PATCH v519_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v519_fix', true) == false then
      log:always('PATCH v519_fix SKIPPED (kill switch mods.aoc.v519_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v519_fix %s', ok and 'INSTALLED (stairs tool rotate-left turns -90, rotate-right stays +90; client-local)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v519', _c) end)
   end
end

return V519
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5dee6d82
