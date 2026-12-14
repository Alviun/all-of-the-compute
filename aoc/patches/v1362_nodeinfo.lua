--[[
   V-1362 A save leaves out the copy of each game master node's file that the node rebuilds on load (gate v1362_fix,
   default on; kill switch mods.aoc.v1362_fix=false; server, ACE only; MP runs stock: MPGate.latched_for first).

   ACE's Node:load_json (stonehearth_ace/.../game_master/controllers/node.lua:372-379) sets _sv._info to a deep copy of
   the node's file, and every node class calls it first thing in activate: Node:activate (:32-34, mixed into Arc,
   Campaign and GameMaster) and ACE's Encounter:activate (ace_encounter.lua:13-23). A load therefore decodes the saved
   _info and activate replaces it before anything reads it (restore reads no node's info; post_activate runs after
   every activate). V-1125's loader (patches/v1125_jsonpack.lua) sets _sv._info on every call as well. In Ottoman
   2 873 nodes held 6.8 MB of such copies.

   As V-1221: inside radiant:save every registered node whose loader is one of those two and whose _sv has a json_path
   and no metatable gets its _info moved into a stash; the serializer walks raw keys only. A metatable on the _sv
   answers a read of _info from the stash and a write lands raw, so Lua code between the save and the put-back sees
   the same data. The next radiant:gameloop:start (or :end) puts every value back and removes the metatables. Nodes
   register in a wrapper around their class's activate, installed only on the pinned bodies. Not stripped: a save while
   no game loop ran for LIVE_S host seconds (a load-paused world would never put it back), multiplayer.

   Addendum 2026-12-10 (final-review lead L7, under v1362_fix): as V-1221, the time of the last loop comes from
   lib/loop_clock (radiant.get_realtime() with an offset fixed on the first loops) instead of a host clock read every
   server step; a save reads the host clock once.
]]

local MPGate = require 'lib.mp_gate'
local Clock = require 'lib.clock_us'
local LoopClock = require 'lib.loop_clock'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1362'))
local KEY = 'v1362_fix'
V.LIVE_S = 5

V.PATHS = { 'stonehearth.services.server.game_master.controllers.node',
            'stonehearth.services.server.game_master.controllers.encounter',
            'stonehearth.services.server.game_master.controllers.arc',
            'stonehearth.services.server.game_master.controllers.campaign',
            'stonehearth.services.server.game_master.controllers.game_master' }
-- release-949 ACE 0.9.6.22 bodies (patches.thought_icon_guard.body_hash)
V.PIN_LOAD = { 'services/server/game_master/controllers/node.lua', 372, 379, '07385179:367' }
V.PIN_ACTIVATE = {
   { 'services/server/game_master/controllers/node.lua', 32, 34, '47607935:100' },     -- ACE Node (mixed into Arc, Campaign, GameMaster)
   { 'monkey_patches/ace_encounter.lua', 13, 23, '75df5a63:441' },                       -- ACE Encounter
   { 'services/server/game_master/controllers/encounter.lua', 43, 45, '72b4e0ac:100' },  -- stock Encounter
}

local _installed, _on = false, false
local _nodes = setmetatable({}, { __mode = 'k' })   -- every node controller seen in activate
local _stash = setmetatable({}, { __mode = 'k' })   -- stripped _sv -> its _info
local _pending = nil                                  -- { list = { sv, ... } } until the next game loop
local _known = setmetatable({}, { __mode = 'k' })   -- function -> true when it is an accepted loader
local _c = { classes = 0, registered = 0, saves = 0, stripped = 0, nodes = 0, restored = 0, written = 0, skip_mt = 0,
             skip_loader = 0, skip_idle = 0, skip_mp = 0, faults = 0, strip_ms = 0, restore_ms = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V._hold = false   -- harness only: keeps a strip across a game loop

local function _now()
   local ok, us = pcall(Clock.now_us)
   if ok and type(us) == 'number' then return us / 1e6 end
   return nil
end

local function _pinned(fn, pin)
   if type(fn) ~= 'function' then return false end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   if src:sub(-#pin[1]) ~= pin[1] or d.linedefined ~= pin[2] or d.lastlinedefined ~= pin[3] then return false end
   return require('patches.thought_icon_guard').body_hash(fn) == pin[4]
end
V._pinned = _pinned

-- ACE's loader or V-1125's: both set _sv._info on every call
local function _loader_ok(fn)
   if type(fn) ~= 'function' then return false end
   if _known[fn] then return true end
   local w = nil
   pcall(function()
      local m = require 'patches.v1125_jsonpack'   -- not a tail call: env.lua resolves the requiring module from this frame
      w = type(m) == 'table' and m.node_wrapper or nil
   end)
   local k = (w ~= nil and fn == w) or _pinned(fn, V.PIN_LOAD)
   if k then _known[fn] = true end
   return k
end
V._loader_ok = _loader_ok

local MT = {
   __index = function(t, k)
      if k == '_info' then return _stash[t] end
   end,
   __newindex = function(t, k, v)
      if k == '_info' and _stash[t] ~= nil then
         _stash[t] = nil
         _c.written = _c.written + 1
      end
      rawset(t, k, v)
   end,
}
V.MT = MT

-- puts every moved _info back that nothing wrote meanwhile, then removes the metatables
function V.restore()
   local p = _pending
   if not p then return 0 end
   _pending = nil
   local t0 = _now()
   local n = 0
   for i = 1, #p.list do
      local sv = p.list[i]
      local s = _stash[sv]
      if getmetatable(sv) == MT then setmetatable(sv, nil) end
      if s ~= nil then
         _stash[sv] = nil
         if rawget(sv, '_info') == nil then rawset(sv, '_info', s) end
         n = n + 1
      end
   end
   _c.restored = _c.restored + n
   local t1 = _now()
   _c.restore_ms = (t0 and t1) and math.floor((t1 - t0) * 1000 + 0.5) or -1
   if n > 0 and _c.delivered == 0 and not V._cell_active then
      _c.delivered = 1
      pcall(function()
         log:always('V1362 DELIVERED #1 a save left out the file copies of %d game master nodes, which they rebuild on load; all put back before the next game loop', n)
      end)
   end
   return n
end

-- inside radiant:save: the moves for the serializer
function V.strip()
   _c.saves = _c.saves + 1
   if not _on then return 0 end
   if MPGate.latched_for(KEY) then
      _c.skip_mp = _c.skip_mp + 1
      return 0
   end
   local idle = LoopClock.idle_s()
   if idle == nil or idle > V.LIVE_S then
      _c.skip_idle = _c.skip_idle + 1
      return 0
   end
   local now = _now()
   local p = _pending or { list = {} }
   _pending = p
   local before = #p.list
   local ok, err = pcall(function()
      for ctrl in pairs(_nodes) do
         local sv = rawget(ctrl, '_sv')
         if type(sv) == 'table' and _stash[sv] == nil then
            local info = rawget(sv, '_info')
            if info ~= nil and type(rawget(sv, 'json_path')) == 'string' then
               if getmetatable(sv) ~= nil then
                  _c.skip_mt = _c.skip_mt + 1
               elseif not _loader_ok(ctrl.load_json) then
                  _c.skip_loader = _c.skip_loader + 1
               else
                  _stash[sv] = info
                  rawset(sv, '_info', nil)
                  setmetatable(sv, MT)
                  p.list[#p.list + 1] = sv
               end
            end
         end
      end
   end)
   if not ok then
      _c.faults = _c.faults + 1
      pcall(function() log:always('V1362 strip failed, all values put back: %s', tostring(err)) end)
      V.restore()
      return 0
   end
   _c.stripped = _c.stripped + 1
   _c.nodes = #p.list - before
   local t1 = _now()
   _c.strip_ms = t1 and math.floor((t1 - now) * 1000 + 0.5) or -1
   return #p.list - before
end

function V.set(on)
   _on = on == true
   if not _on then V.restore() end
end
function V.is_on() return _on end
function V.pending() return _pending ~= nil and #_pending.list or 0 end
function V.nodes() return _nodes end

function V.state()
   local out = { on = _on and 1 or 0, pending = V.pending() }
   for k, v in pairs(_c) do out[k] = v end
   local n = 0
   for _ in pairs(_nodes) do n = n + 1 end
   out.known_nodes = n
   return out
end

-- one class: its activate (a pinned body) registers the node, then runs as before
function V._install_class(C)
   assert(type(C) == 'table', 'node class missing')
   if rawget(C, '_aoc_v1362') then return false end
   local orig = rawget(C, 'activate')
   local ok = false
   for _, pin in ipairs(V.PIN_ACTIVATE) do
      if _pinned(orig, pin) then ok = true; break end
   end
   if not ok then return false end
   rawset(C, '_aoc_v1362', true)
   rawset(C, 'activate', function(self, ...)
      if _nodes[self] == nil then
         _nodes[self] = true
         _c.registered = _c.registered + 1
      end
      return orig(self, ...)
   end)
   _c.classes = _c.classes + 1
   return true
end

-- protected inside (LoopClock reads its clocks under pcall, the put-back here), so the loop listener calls it without
-- an outer pcall (Codex G-1391: one pcall less every server step)
function V._on_loop()
   LoopClock.on_loop()
   if _pending and not V._hold then pcall(V.restore) end
end
local _own_on_loop = V._on_loop

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1362_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config(KEY, true) == false then
      log:always('PATCH v1362_fix SKIPPED (kill switch mods.aoc.v1362_fix=false)')
      return
   end
   local ok, err = pcall(function()
      assert(type(_now()) == 'number', 'host clock missing')
      local Node = radiant.mods.require(V.PATHS[1])
      assert(type(Node) == 'table' and _loader_ok(rawget(Node, 'load_json')), 'Node:load_json is neither the ACE body nor V-1125\'s loader')
      for _, path in ipairs(V.PATHS) do
         local okc, C = pcall(radiant.mods.require, path)
         if okc and type(C) == 'table' then V._install_class(C) end
      end
      assert(_c.classes > 0, 'no node class with a pinned activate')
   end)
   if not ok then
      log:always('PATCH v1362_fix SKIPPED (%s)', tostring(err))
      return
   end
   _on = true
   pcall(function() MPGate.subscribe(KEY, function() pcall(V.restore) end) end)
   radiant.events.listen(radiant, 'radiant:gameloop:start', function()
      if V._on_loop == _own_on_loop then _own_on_loop() else pcall(V._on_loop) end   -- a wrapped method keeps the pcall
   end)
   radiant.events.listen(radiant, 'radiant:gameloop:end', function() if _pending and not V._hold then pcall(V.restore) end end)
   radiant.events.listen(radiant, 'radiant:save', function() pcall(V.strip) end)
   pcall(function() require('lib.perf_counters').register('v1362', _c) end)
   log:always('PATCH v1362_fix INSTALLED (a save leaves out the file copies game master nodes rebuild on load: %d node classes; all put back before the next game loop; MP runs stock)', _c.classes)
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3a6ef4f5
