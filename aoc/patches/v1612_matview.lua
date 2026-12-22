--[[
   V-1612 (CPU/world; default on, kill switch mods.aoc.v1612_fix=false; server).

   The resource material tracker keeps one string-map row {count, items} per material (stock inventory_tracker.lua:
   24-33,51-95, resource_material_tracker.lua:43-73). Every add or remove re-adds the row, and the engine re-encodes
   the whole row for the remote stream (51E6A0 -> 58A650 -> 7C85E0), member list included, although a client reads
   the tracker only after asking for it (get_item_tracker_command, stock inventory_service.lua:84-95). Census
   cells_fix_20261216_215523 (Rhekholm, speed 1): 463 encodes walking 382 987 members in 65 s of game time.

   Fix: until a client asks for a player's material tracker, each row's items table carries a private metatable whose
   __index answers '__fields' with an empty table of its own and every other missing key with nil, as the bare table
   would. The encoder reads '__fields' only in remote mode (7C5E50:327-334) and then walks that table, so the stream
   carries {count, items = {}}. Server Lua (pairs, next, items[id]), quests, restocking and saves (store mode never
   reads '__fields'; trackers are rebuilt on load, inventory.lua:75) keep the full list. No game function is wrapped
   but the command: rows are masked by a sweep every SWEEP_MS, so a row made in between is the game's until then.
   The first get_item_tracker_command for the material tracker removes our metatables (only ours), re-adds every
   unmasked row once so the engine streams the full lists, and answers one game loop later; from then on that tracker
   is the game's for the session. An MP latch opens every tracker. A drifted pin, a foreign metatable on items or any
   error keeps the game's behaviour.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1612'))

V.MATERIAL = 'stonehearth:resource_material_tracker'
V.SWEEP_MS = 10000

local INV = 'stonehearth/services/server/inventory/'
local PINS = {
   cmd = { INV .. 'inventory_service.lua', 84, 95, '783f8b17:571' },
   get_data = { INV .. 'inventory_tracker.lua', 128, 130, 'b4cb20e3:125' },
   rmt_add = { INV .. 'resource_material_tracker.lua', 43, 57, '11245caa:353' },
}
V.PINS = PINS

local MARK = {}   -- private key on our metatables: removal touches only these
local _installed, _on = false, false
local _orig_cmd, _sweeper = nil, nil
local _open = setmetatable({}, { __mode = 'k' })   -- tracker -> true once it is the game's again
-- views/view_members count '__fields' reads; the encoder reads a truthy answer twice per row (7C5E50:328,334)
local _c = { sweeps = 0, masked = 0, foreign_mt = 0, views = 0, view_members = 0, opened = 0, republished = 0,
             deferred = 0, mp_open = 0, errors = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

local function _matches(fn, name)
   local p = PINS[name]
   if type(fn) ~= 'function' then return false end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower()
   local cut = #src - #p[1]
   if src:sub(-#p[1]) ~= p[1] or (cut > 0 and src:sub(cut, cut) ~= '/') then return false end
   if d.linedefined ~= p[2] or d.lastlinedefined ~= p[3] then return false end
   return require('patches.v691_qualityoptout').body_hash(fn) == p[4]
end
V._matches = _matches

-- A protected metatable (__metatable) makes getmetatable return that field, which may be false or a string: only a
-- table can be ours, anything else but nil is foreign (G-1570).
local function _is_ours(items)
   local mt = getmetatable(items)
   return type(mt) == 'table' and rawget(mt, MARK) == true
end
V._is_ours = _is_ours

-- One row: items gets our metatable unless it already has one (ours: nothing to do; foreign: left alone).
function V.mask_row(row)
   local items = type(row) == 'table' and rawget(row, 'items')
   if type(items) ~= 'table' then return false end
   if getmetatable(items) ~= nil then
      if not _is_ours(items) then _c.foreign_mt = _c.foreign_mt + 1 end
      return false
   end
   local view = {}
   setmetatable(items, {
      [MARK] = true,
      __index = function(_, k)
         if k == '__fields' then
            _c.views = _c.views + 1
            _c.view_members = _c.view_members + (tonumber(rawget(row, 'count')) or 0)
            return view
         end
         return nil
      end,
   })
   _c.masked = _c.masked + 1
   return true
end

local function _material_tracker(player_id)
   local inv = stonehearth.inventory:get_inventory(player_id)
   return inv and inv:get_item_tracker(V.MATERIAL)
end

-- Removes our metatables from every row of one tracker and re-adds those rows, once; the tracker stays the game's.
-- Rows are collected first: the map is not changed while it is iterated.
local function _open_rows(tracker, why)
   local map = tracker:get_tracking_data()
   local keys, rows = {}, {}
   for key, row in map:each() do
      local items = type(row) == 'table' and rawget(row, 'items')
      if type(items) == 'table' and _is_ours(items) then
         keys[#keys + 1] = key
         rows[#rows + 1] = row
      end
   end
   for i = 1, #rows do
      setmetatable(rawget(rows[i], 'items'), nil)
   end
   for i = 1, #keys do
      map:add(keys[i], rows[i])
   end
   if #keys > 0 then
      tracker:mark_changed()
   end
   _c.opened = _c.opened + 1
   _c.republished = _c.republished + #keys
   log:info('opened the material tracker (%s): %d rows streamed in full', tostring(why), #keys)
   return #keys
end

-- Marked open first (the re-adds must not be masked again) and unmarked when the opening fails, so a later request
-- tries again instead of leaving the rows masked (G-1570).
function V.open_tracker(tracker, why)
   if not tracker or _open[tracker] then return 0 end
   _open[tracker] = true
   local ok, n = pcall(_open_rows, tracker, why)
   if not ok then
      _open[tracker] = nil
      error(n, 0)
   end
   return n
end

local function _open_all(why)
   for pid in pairs(stonehearth.player:get_non_npc_players()) do
      pcall(V.open_tracker, _material_tracker(pid), why)
   end
end

function V.sweep()
   if not _on then return end
   if MPGate.latched() then
      _c.mp_open = _c.mp_open + 1
      _on = false
      _open_all('mp')
      return
   end
   _c.sweeps = _c.sweeps + 1
   for pid in pairs(stonehearth.player:get_non_npc_players()) do
      local tracker = _material_tracker(pid)
      if tracker and not _open[tracker] then
         local map = tracker:get_tracking_data()
         for _, row in map:each() do
            V.mask_row(row)
         end
      end
   end
   if _c.delivered == 0 and _c.views > 0 and not V._cell_active then
      _c.delivered = 1
      pcall(function() log:always('V1612 DELIVERED #1 the engine streamed a material row without its member list') end)
   end
end

-- The command: for the material tracker of a tracker still masked, open it and answer one game loop later, so the
-- full rows are on their way before the client can read the tracker. Everything else is the game's call.
local function _cmd(self, session, response, tracker_name)
   if tracker_name == V.MATERIAL and _on then
      local ok, n = pcall(function()
         return V.open_tracker(_material_tracker(session.player_id), 'request')
      end)
      if not ok then
         _c.errors = _c.errors + 1
         log:always('V1612 open failed: %s', tostring(n))
      elseif n > 0 then
         _c.deferred = _c.deferred + 1
         radiant.on_game_loop_once('aoc v1612 reply', function()
            local ok2, res = pcall(_orig_cmd, self, session, response, tracker_name)
            if not ok2 then
               pcall(response.reject, response, tostring(res))
            elseif res ~= nil then
               response:resolve(res)
            end
         end)
         return
      end
   end
   return _orig_cmd(self, session, response, tracker_name)
end

local function _install()
   local svc = stonehearth.inventory
   assert(svc ~= nil, 'inventory service missing')
   local IT = radiant.mods.require('stonehearth.services.server.inventory.inventory_tracker')
   local RMT = radiant.mods.require('stonehearth.services.server.inventory.resource_material_tracker')
   assert(_matches(svc.get_item_tracker_command, 'cmd'), 'get_item_tracker_command drifted or wrapped')
   assert(type(IT) == 'table' and _matches(IT.get_tracking_data, 'get_data'), 'InventoryTracker.get_tracking_data drifted')
   -- the row shape {count, items} comes from this body; ACE changes only the keys (V-691 pins it the same way)
   assert(type(RMT) == 'table' and _matches(RMT.add_entity_to_tracking_data, 'rmt_add'), 'resource material rows drifted')
   _orig_cmd = svc.get_item_tracker_command
   svc.get_item_tracker_command = _cmd
   _on = true
   MPGate.subscribe('v1612', function() pcall(V.sweep) end)
   _sweeper = radiant.set_realtime_interval('aoc v1612 sweep', V.SWEEP_MS, function()
      local ok, err = pcall(V.sweep)
      if not ok then
         _c.errors = _c.errors + 1
         _on = false
         pcall(_open_all, 'error')
         log:always('V1612 sweep failed, every tracker is the game\'s again: %s', tostring(err))
      end
   end)
   pcall(V.sweep)
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1612_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1612_fix', true) == false then
      log:always('PATCH v1612_fix SKIPPED (kill switch mods.aoc.v1612_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      _on = false
      log:always('PATCH v1612_fix SKIPPED err=%s', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v1612', _c) end)
   log:always('PATCH v1612_fix INSTALLED (material tracker rows are streamed without their member lists until a client asks for the tracker; then every row is streamed in full and the tracker is the game\'s)')
end

function V.on() return _on end

function V._reset()
   if _sweeper then pcall(function() _sweeper:destroy() end) end
   _installed, _on, _orig_cmd, _sweeper = false, false, nil, nil
   _open = setmetatable({}, { __mode = 'k' })
   for k in pairs(_c) do _c[k] = 0 end
   V._cell_active = false
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c3fe8128
