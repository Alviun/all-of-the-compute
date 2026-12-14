--[[
   V-1221 A save leaves out the command definitions the game rebuilds on every load (gate v1221_fix, default on; kill
   switch mods.aoc.v1221_fix=false; server; MP runs stock via lib.mp_gate).

   Every save serializes every entity command's whole JSON definition (CommandsComponent._sv.commands[uri]). Restore
   empties the table, re-adds every command from its JSON and copies only enabled, event_data, locked_value and
   previous_value from the save (commands_component.lua:20-44; V-661 reads the same four), so the rest is rebuilt
   whatever the save holds. Cyber's town: 9 250 commands with 106 700 fields beyond the four.

   radiant:save is fired by the native save (stonehearthd 0x77F200) before its Lua GC and the serializer. Inside it
   the module moves every other command field out of the raw tables into a stash; the serializer (LuaToProtobuf,
   0x7BE680) walks raw keys only. A shared metatable answers a read of a moved key from the stash and a write puts the
   key back raw, so Lua code between the save and the restore sees the same data. Nothing is marked changed. The save
   runs in the server's message step; the next radiant:gameloop:start (or radiant:gameloop:end, whichever comes first)
   puts every value back and removes the metatables.

   Not the crafters' recipe trees (JobInfoController._sv.recipe_list): activate rebuilds them, but ACE's geomancer
   unlocks recipes from its restore, before that, through the saved tree (load leg cells_fix_20261118_204924).
   Not stripped: a table that already has a metatable, a save while no game loop ran for LIVE_S seconds of the host
   clock (a load-paused world runs none, so nothing would put the values back; radiant.get_realtime() only moves with
   the game loop, so it cannot tell), multiplayer when MPGate latches.

   Addendum 2026-12-10 (final-review lead L7, under v1221_fix): the time of the last loop no longer costs a host clock
   read every server step (5 of the 6 samples of lib/clock_us in the Ottoman capture of 2026-12-09). lib/loop_clock
   takes it from radiant.get_realtime(), which stands still between loops, after fixing the offset to the host clock on
   the first loops of the VM; a save reads the host clock once.
]]

local MPGate = require 'lib.mp_gate'
local Clock = require 'lib.clock_us'
local LoopClock = require 'lib.loop_clock'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1221'))

-- host seconds without the 32-bit wrap, or nil
local function _now()
   local ok, us = pcall(Clock.now_us)
   if ok and type(us) == 'number' then return us / 1e6 end
   return nil
end

V.KEEP = { enabled = true, event_data = true, locked_value = true, previous_value = true }
V.LIVE_S = 5

local _installed, _on = false, false
local _comps = setmetatable({}, { __mode = 'k' })   -- every CommandsComponent seen in activate
local _stash = setmetatable({}, { __mode = 'k' })   -- shortened table -> its moved values
local _pending = nil                                 -- { tables = { t, ... } } until the next game loop
local _c = { activations = 0, saves = 0, stripped = 0, commands = 0, fields = 0, restored = 0, written = 0,
             skip_mt = 0, skip_idle = 0, skip_mp = 0, faults = 0, strip_ms = 0, restore_ms = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V._hold = false   -- harness only: the positive control keeps a strip across a client update

-- reads of a moved key come from the stash; any write of a missing key drops it from the stash and lands raw
local MT = {
   __index = function(t, k)
      local s = _stash[t]
      if s then return s[k] end
   end,
   __newindex = function(t, k, v)
      local s = _stash[t]
      if s and s[k] ~= nil then
         s[k] = nil
         _c.written = _c.written + 1
      end
      rawset(t, k, v)
   end,
}
V.MT = MT

local function _move(t, keys, p)
   local s = {}
   for i = 1, #keys do
      local k = keys[i]
      s[k] = rawget(t, k)
      rawset(t, k, nil)
   end
   _stash[t] = s
   setmetatable(t, MT)
   p.tables[#p.tables + 1] = t
   _c.fields = _c.fields + #keys
end

local function _strip_commands(p)
   local keep = V.KEEP
   for comp in pairs(_comps) do
      local sv = rawget(comp, '_sv')
      local cmds = type(sv) == 'table' and rawget(sv, 'commands')
      if type(cmds) == 'table' then
         for _, t in pairs(cmds) do
            if type(t) == 'table' then
               if getmetatable(t) ~= nil then
                  if getmetatable(t) ~= MT then _c.skip_mt = _c.skip_mt + 1 end
               else
                  local keys = {}
                  for k in pairs(t) do
                     if not keep[k] then keys[#keys + 1] = k end
                  end
                  if #keys > 0 then
                     _move(t, keys, p)
                     _c.commands = _c.commands + 1
                  end
               end
            end
         end
      end
   end
end

-- puts every moved value back that nothing wrote meanwhile, then removes the metatables
function V.restore()
   local p = _pending
   if not p then return 0 end
   _pending = nil
   local t0 = _now()
   local n = 0
   for i = 1, #p.tables do
      local t = p.tables[i]
      local s = _stash[t]
      if getmetatable(t) == MT then setmetatable(t, nil) end
      if s then
         _stash[t] = nil
         for k, v in pairs(s) do
            if rawget(t, k) == nil then rawset(t, k, v) end
         end
         n = n + 1
      end
   end
   _c.restored = _c.restored + n
   local t1 = _now()
   _c.restore_ms = (t0 and t1) and math.floor((t1 - t0) * 1000 + 0.5) or -1
   if n > 0 and _c.delivered == 0 and not V._cell_active then
      _c.delivered = 1
      log:always('V1221 DELIVERED #1 a save left out the definitions of %d commands; all put back before the next game loop', _c.commands)
   end
   return n
end

-- inside radiant:save: the moves for the serializer
function V.strip()
   _c.saves = _c.saves + 1
   if not _on then return 0 end
   if MPGate.latched() then
      _c.skip_mp = _c.skip_mp + 1
      return 0
   end
   local idle = LoopClock.idle_s()
   if idle == nil or idle > V.LIVE_S then
      _c.skip_idle = _c.skip_idle + 1
      return 0
   end
   local now = _now()
   local p = _pending or { tables = {} }
   local before = #p.tables
   local ok, err = pcall(function()
      _strip_commands(p)
   end)
   _pending = p
   if not ok then
      _c.faults = _c.faults + 1
      log:always('V1221 strip failed, all values put back: %s', tostring(err))
      V.restore()
      return 0
   end
   _c.stripped = _c.stripped + 1
   local t1 = _now()
   _c.strip_ms = t1 and math.floor((t1 - now) * 1000 + 0.5) or -1
   return #p.tables - before
end

function V.set(on)
   _on = on == true
   if not _on then V.restore() end
end

function V.is_on() return _on end
function V.pending() return _pending ~= nil and #_pending.tables or 0 end

function V.state()
   local out = { on = _on and 1 or 0, pending = V.pending() }
   for k, v in pairs(_c) do out[k] = v end
   local n = 0
   for _ in pairs(_comps) do n = n + 1 end
   out.comps = n
   return out
end

-- every CommandsComponent passes activate on creation and on load
function V._install_class(C)
   assert(type(C) == 'table', 'CommandsComponent missing')
   assert(rawget(C, '_aoc_v1221') == nil, 'already patched')
   local orig = rawget(C, 'activate')
   assert(orig == nil or type(orig) == 'function', 'activate is not a function')
   C._aoc_v1221 = true
   C.activate = function(self, ...)
      _comps[self] = true
      _c.activations = _c.activations + 1
      if orig then return orig(self, ...) end
   end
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
      log:always('PATCH v1221_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1221_fix', true) == false then
      log:always('PATCH v1221_fix SKIPPED (kill switch mods.aoc.v1221_fix=false)')
      return
   end
   local ok, err = pcall(function()
      assert(type(_now()) == 'number', 'host clock missing')
      V._install_class(radiant.mods.require('stonehearth.components.commands.commands_component'))
   end)
   if not ok then
      log:always('PATCH v1221_fix SKIPPED err=%s', tostring(err))
      return
   end
   _on = true
   pcall(function() MPGate.subscribe('v1221', function() pcall(V.restore) end) end)
   radiant.events.listen(radiant, 'radiant:gameloop:start', function()
      if V._on_loop == _own_on_loop then _own_on_loop() else pcall(V._on_loop) end   -- a wrapped method keeps the pcall
   end)
   radiant.events.listen(radiant, 'radiant:gameloop:end', function() if _pending and not V._hold then pcall(V.restore) end end)
   radiant.events.listen(radiant, 'radiant:save', function() pcall(V.strip) end)
   pcall(function() require('lib.perf_counters').register('v1221', _c) end)
   log:always('PATCH v1221_fix INSTALLED (a save leaves out the command definitions the game rebuilds on load; all put back before the next game loop; MP runs stock)')
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9e72c27b
