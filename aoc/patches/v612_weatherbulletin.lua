--[[
   V-612 (P10; default ON since 2026-10-02 after its fix/control cells (C-720 rule 1), kill switch mods.aoc.v612_fix=false; SP-only via lib.mp_gate):
   up to ACE 0.9.6.21b the whiteout (data/weather/whiteout/whiteout.lua:21-37) and meteor shower
   (data/weather/event_meteor_shower/event_meteor_shower.lua:22-36) weather controllers posted sticky bulletins whose
   data named notification_closed_callback = '_on_closed' with the controller as callback instance, but neither class
   defines _on_closed. ACE's base_notification.js:111-139 calls radiant.call_obj(instance, '_on_closed') when the
   notification closes: an RPC to a method the server object does not have. ACE 0.9.6.22 no longer writes the key
   (both producers post the title alone), so what remains is every such bulletin already in a save: its saved data
   still names the callback after the load.

   Fix: bulletins restored with the key are repaired on the first exposure of their board datastore
   (BulletinBoardService:get_datastore, stock :141-156, which both call-handler paths use before resolving to the
   client): the bulletin and the datastore are marked changed BEFORE the copy is assigned, so a throwing mark leaves
   no mutation and the next access retries. Bulletin:set_data (stock bulletin.lua:91-103) still hands exactly that
   tuple (callback instance whose class is the captured whiteout or meteor class, that class's title, the
   '_on_closed' key and no _on_closed on the instance) a shallow copy without the key, the caller's table untouched;
   no ACE 0.9.6.22 producer writes that tuple any more. Type, sticky, owner, timers, listeners, other data and other
   bulletins are untouched.

   Receipt: one bounded `V612 DELIVERED #1` the first time a real (non-cell) known bulletin lost the missing callback;
   bulletins created under V612._cell_active, listed in V612.cell_ids, or whose saved variables carry the cell marker
   _aoc_v612_cell (a cell-made bulletin that survives a save/load) book cell counters.
]]

local MPG = require 'lib.mp_gate'

local V612 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v612'))
local _installed = false
local _c = { set_data_fixed = 0, restored_fixed = 0, sweeps = 0, sweep_errors = 0, delegated_mp = 0,
             cell_set_data = 0, cell_restored = 0, delivered = 0 }
V612.counters = _c
V612._cell_active = false
V612.cell_ids = {}   -- bulletin ids a cell created: repaired later outside the cell flag, still cell-booked

local KEY = 'notification_closed_callback'
local METHOD = '_on_closed'
local W_CLASS = 'stonehearth_ace.data.weather.whiteout.whiteout'
local M_CLASS = 'stonehearth_ace.data.weather.event_meteor_shower.event_meteor_shower'
local W_TITLE = 'i18n(stonehearth_ace:data.weather.whiteout.bulletin_name)'
local M_TITLE = 'i18n(stonehearth_ace:data.weather.event.meteor_shower.bulletin_name)'
local PINS = {
   whiteout_start = { 'data/weather/whiteout/whiteout.lua', 21, 37, '49e47ac0:920' },
   meteor_start = { 'data/weather/event_meteor_shower/event_meteor_shower.lua', 22, 36, 'f39511fb:1094' },
   set_data = { 'services/server/bulletin_board/bulletin.lua', 91, 103, 'bb04786c:394' },
   get_datastore = { 'services/server/bulletin_board/bulletin_board_service.lua', 141, 156, 'cb009de7:582' },
   handler_direct = { 'call_handlers/bulletin_board_call_handler.lua', 4, 12, '84a6dfa8:550' },
   handler_queued = { 'call_handlers/bulletin_board_call_handler.lua', 42, 54, 'd447dc72:637' },
}
V612.PINS = PINS

function V612.body_hash(fn)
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
   local h, why = V612.body_hash(fn)
   assert(h == p[4], name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. p[4])
end

local W, M = nil, nil

-- 'whiteout' / 'meteor_shower' for exactly the defective tuple, else nil
function V612.known(instance, data)
   if type(data) ~= 'table' or data[KEY] ~= METHOD or type(instance) ~= 'table' then return nil end
   local cls = instance.__class   -- unclasslib classof()
   local kind, title
   if rawequal(cls, W) then kind, title = 'whiteout', W_TITLE
   elseif rawequal(cls, M) then kind, title = 'meteor_shower', M_TITLE
   else return nil end
   if data.title ~= title or instance[METHOD] ~= nil then return nil end
   return kind
end

local function _without_key(data)
   local c = {}
   for k, v in pairs(data) do
      if k ~= KEY then c[k] = v end
   end
   return c
end

local function _note(kind, path, id, sv)
   if V612._cell_active or (id ~= nil and V612.cell_ids[id]) or (type(sv) == 'table' and sv._aoc_v612_cell == true) then
      if path == 'set_data' then _c.cell_set_data = _c.cell_set_data + 1 else _c.cell_restored = _c.cell_restored + 1 end
      return
   end
   if path == 'set_data' then _c.set_data_fixed = _c.set_data_fixed + 1 else _c.restored_fixed = _c.restored_fixed + 1 end
   if _c.delivered == 0 then
      _c.delivered = 1
      log:always('V612 DELIVERED #1 %s bulletin %s (%s) no longer names the missing %s close callback', kind, tostring(id), path, METHOD)
   end
end

-- Dirty marks before the assignment; replaced by the cell to inject a failing mark.
function V612.mark_dirty(bulletin, datastore)
   bulletin.__saved_variables:mark_changed()
   datastore:mark_changed()
end

local function _sweep(datastore)
   local data = datastore:get_data()
   if type(data) ~= 'table' then return end
   for _, key in ipairs({ 'alerts', 'bulletins' }) do
      local map = data[key]
      if type(map) == 'table' then
         for id, bulletin in pairs(map) do
            local sv = type(bulletin) == 'table' and bulletin._sv or nil ---@type table|nil
            local kind = sv and V612.known(sv.callback_instance, sv.data) or nil
            if kind then
               V612.mark_dirty(bulletin, datastore)
               sv.data = _without_key(sv.data)
               _note(kind, 'restore', id, sv)
            end
         end
      end
   end
end

local _checked = setmetatable({}, { __mode = 'k' })
local _busy = false
function V612.forget(datastore) _checked[datastore] = nil end   -- cell: a datastore exposed for the first time again

local function _install()
   W = radiant.mods.require(W_CLASS)
   M = radiant.mods.require(M_CLASS)
   assert(type(W) == 'table' and type(M) == 'table', 'weather controller classes missing')
   assert(rawget(W, METHOD) == nil and W[METHOD] == nil and M[METHOD] == nil, 'a weather class now defines ' .. METHOD)
   _pin(W._start_whiteout, 'whiteout_start')
   _pin(M.start, 'meteor_start')
   local B = radiant.mods.require('stonehearth.services.server.bulletin_board.bulletin')
   local BS = radiant.mods.require('stonehearth.services.server.bulletin_board.bulletin_board_service')
   local H = radiant.mods.require('stonehearth.call_handlers.bulletin_board_call_handler')
   assert(type(B) == 'table' and type(BS) == 'table' and type(H) == 'table', 'bulletin classes missing')
   assert(rawget(B, '_aoc_v612') == nil and rawget(BS, '_aoc_v612') == nil, 'already patched')
   _pin(B.set_data, 'set_data')
   _pin(BS.get_datastore, 'get_datastore')
   _pin(H.get_bulletin_board_datastore, 'handler_direct')
   _pin(H._on_game_ready, 'handler_queued')

   local old_set, old_get = B.set_data, BS.get_datastore
   V612.orig_set_data = old_set
   B._aoc_v612, BS._aoc_v612 = true, true

   B.set_data = function(self, data, ...)
      if MPG.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old_set(self, data, ...)
      end
      local kind = V612.known(self._sv and self._sv.callback_instance, data)
      if kind == nil then
         return old_set(self, data, ...)
      end
      local r = old_set(self, _without_key(data), ...)
      _note(kind, 'set_data', self._sv.id, self._sv)
      return r
   end

   BS.get_datastore = function(self, player_id, ...)
      if MPG.latched() then
         return old_get(self, player_id, ...)
      end
      local datastore = old_get(self, player_id, ...)
      if datastore == nil or _busy or _checked[datastore] then
         return datastore
      end
      _busy = true
      _c.sweeps = _c.sweeps + 1
      local ok, err = pcall(_sweep, datastore)
      _busy = false
      if not ok then
         _c.sweep_errors = _c.sweep_errors + 1
         error(err, 0)
      end
      _checked[datastore] = true
      return datastore
   end
end

function V612.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v612_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v612_fix', true) == false then
      log:always('PATCH v612_fix SKIPPED (kill switch mods.aoc.v612_fix=false)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v612_fix SKIPPED (ACE not present)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v612_fix %s', ok and 'INSTALLED (whiteout/meteor bulletins drop the close callback their controllers lack; restored ones on first board exposure; MP delegates to stock)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v612', _c) end)
   end
end

return V612
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 0b6e2e2f
