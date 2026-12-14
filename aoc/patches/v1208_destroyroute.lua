--[[
   V-1208 (gate v1208_fix, default on; kill switch false): one shared pre_destroy listener for all stockpiles instead of
   one per stockpile.

   Every StockpileComponent registers radiant:entity:pre_destroy on radiant (stockpile_component.lua:165; V-208's copy
   v208_dispatch.lua:491); the game's event manager (its handles are native EventHandles) calls each listener into Lua
   on its own (the Lua events.lua:344-383 does the same with a closure and xpcall each): N stockpiles cost N such calls
   for every entity destroyed anywhere. The handler
   (_on_item_destroyed :393-395 -> _remove_item :305-320) does nothing unless the id is in the stockpile's
   _item_locations or in its storage's passed or other items. Right after _install_traces each stockpile's own listener
   is replaced by membership in one shared listener, which calls the same live _on_item_destroyed, through radiant.xpcall
   with stock's rethrow rule, only on stockpiles holding the id in one of those three tables; a scan that cannot read a
   member calls every member, as stock does. With the multiplayer latch every member is called. The handle left in
   self._destroy_listener leaves on destroy, where the stock destroy calls it. With telemetry on, V-460's shadow
   (v460_wins.lua) wraps both handler bodies; it is accepted by pin, and its counters then see only the holders' calls.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1208'))

local _installed = false
local _c = { members = 0, joined = 0, left = 0, events = 0, calls = 0, skipped = 0, err = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

-- each slot is the base body, or V-460's diagnostics shadow (installed only with telemetry on, v460_wins.lua:476-483),
-- which wraps both and calls the base bodies; skipping a non-holder then only means its shadow counts fewer removals
V.PINS_REMOVE = {
   { 'stonehearth/components/stockpile/stockpile_component.lua', 305, 320, '16816bb5:542' },
   { 'aoc/patches/v460_wins.lua', 274, 300, '3a94063f:1319' },
}
V.PINS_DESTROYED = {
   { 'stonehearth/components/stockpile/stockpile_component.lua', 393, 395, '3ad14ec7:148' },
   { 'aoc/patches/v460_wins.lua', 168, 177, '0807bf9c:377' },
}
-- the live _install_traces may be the base body or one of AOC's attested owners of that slot
V.TRACE_OWNERS = { 'stonehearth/components/stockpile/stockpile_component.lua', 'v208_dispatch', 'v410_wins', 'v072_dispatch_shadow' }

V._deps = {
   body_hash = function(fn) return require('patches.thought_icon_guard').body_hash(fn) end,
   listen = function(fn) return radiant.events.listen(radiant, 'radiant:entity:pre_destroy', fn) end,
   xpcall = function(fn) return radiant.xpcall(fn) end,
}

local function _src(fn)
   local d = debug.getinfo(fn, 'S')
   return tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower(), d.linedefined, d.lastlinedefined
end

-- true when fn is one of the pinned bodies
local function _pinned(fn, pins)
   if type(fn) ~= 'function' then return false, 'missing' end
   local src, lo, hi = _src(fn)
   local h = V._deps.body_hash(fn)
   for _, pin in ipairs(pins) do
      if src:sub(-#pin[1]) == pin[1] and lo == pin[2] and hi == pin[3] and h == pin[4] then return true end
   end
   return false, src .. ':' .. tostring(lo) .. '-' .. tostring(hi) .. ' ' .. tostring(h)
end

local _members = {}                                  -- join order
local _in = setmetatable({}, { __mode = 'k' })       -- member -> true
local _listener = nil

-- false only when _remove_item(id) would find the id in none of the three tables it reads (:307, :312, :314)
function V._holds(m, id)
   local locs = m._sv._item_locations
   if locs[id] ~= nil then return true end
   local st = m._storage
   if st:get_passed_items()[id] ~= nil then return true end
   if st:get_items()[id] ~= nil then return true end
   return false
end

local function _call(m, e)
   _c.calls = _c.calls + 1
   local ok, err = V._deps.xpcall(function() return m:_on_item_destroyed(e) end)
   -- stock's synchronous trigger lets an error carrying this marker through (events.lua:369-376)
   if not ok and type(err) == 'string' and err:find('radiant_policy_rethrow', 1, true) then
      error(err, 0)
   end
end

local function _all()
   local t = {}
   for i = 1, #_members do t[i] = _members[i] end
   return t
end

-- the members holding id (nil for none); one protected scan per removal
local function _scan(id)
   local owners
   for i = 1, #_members do
      local m = _members[i]
      if V._holds(m, id) then
         owners = owners or {}
         owners[#owners + 1] = m
      end
   end
   return owners
end

function V._on_pre_destroy(e)
   _c.events = _c.events + 1
   local n = #_members
   if n == 0 then return end
   local id = e and e.entity_id
   local owners
   if MPGate.latched() then
      owners = _all()
   else
      local ok, res = pcall(_scan, id)
      -- a member whose tables cannot be read: every member is called, as stock calls every listener
      if ok then owners = res else owners = _all() end
      local skipped = n - (owners and #owners or 0)
      if skipped > 0 then
         _c.skipped = _c.skipped + skipped
         if not V._cell_active and _c.delivered == 0 then
            _c.delivered = 1
            pcall(function() log:always('V1208 DELIVERED #1 an entity removal reached only the stockpiles holding it (%d of %d skipped)', skipped, n) end)
         end
      end
   end
   if owners then
      for i = 1, #owners do
         local m = owners[i]
         -- a member that left during this dispatch is skipped, as stock skips a listener marked dead
         if _in[m] then _call(m, e) end
      end
   end
end

function V._join(m)
   if _in[m] then return end
   if _listener == nil then
      _listener = V._deps.listen(V._on_pre_destroy)
   end
   _in[m] = true
   _members[#_members + 1] = m
   _c.joined = _c.joined + 1
   _c.members = #_members
end

function V._leave(m)
   if not _in[m] then return end
   _in[m] = nil
   for i = #_members, 1, -1 do
      if rawequal(_members[i], m) then table.remove(_members, i) break end
   end
   _c.left = _c.left + 1
   _c.members = #_members
end

-- after the live _install_traces: the member's own listener is replaced by the shared one
function V._adopt(self)
   -- in the game the handle is the engine's EventHandle (userdata), in tests a table: only a callable destroy counts
   local own = self._destroy_listener
   local okd, d = pcall(function() return own.destroy end)
   assert(own ~= nil and okd and type(d) == 'function', 'no destroy listener after _install_traces')
   V._join(self)
   local ok, err = pcall(function() own:destroy() end)
   if not ok then
      V._leave(self)
      error(err, 0)
   end
   local left = false
   self._destroy_listener = {
      _aoc_v1208 = true,
      destroy = function()
         if left then return end
         left = true
         V._leave(self)
      end,
   }
end

function V.install_on(SP)
   assert(type(SP) == 'table' and rawget(SP, '_aoc_v1208') == nil, 'class missing or already patched')
   local ok, why = _pinned(SP._remove_item, V.PINS_REMOVE)
   assert(ok, '_remove_item is neither the pinned base body nor V-460 shadow: ' .. tostring(why))
   ok, why = _pinned(SP._on_item_destroyed, V.PINS_DESTROYED)
   assert(ok, '_on_item_destroyed is neither the pinned base body nor V-460 shadow: ' .. tostring(why))
   local inner = SP._install_traces
   assert(type(inner) == 'function', '_install_traces missing')
   local src = _src(inner)
   local known = false
   for _, o in ipairs(V.TRACE_OWNERS) do
      if src:find(o, 1, true) then known = true break end
   end
   assert(known, '_install_traces has an unknown owner: ' .. src)
   rawset(SP, '_aoc_v1208', true)
   SP._install_traces = function(self, ...)
      local r = inner(self, ...)
      local okj, errj = pcall(V._adopt, self)
      if not okj then
         _c.err = _c.err + 1
         V.last_err = tostring(errj)
         pcall(function() log:always('V1208 member kept its own listener: %s', tostring(errj)) end)
      end
      return r
   end
   return src
end

function V.state()
   local s = {}
   for k, v in pairs(_c) do s[k] = v end
   s.last_err = V.last_err or ''
   return s
end

function V._reset()
   _installed = false
   for k in pairs(_c) do _c[k] = 0 end
   for i = #_members, 1, -1 do _members[i] = nil end
   for k in pairs(_in) do _in[k] = nil end
   _listener = nil
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1208_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1208_fix', true) == false then
      log:always('PATCH v1208_fix SKIPPED (kill switch mods.aoc.v1208_fix=false)')
      return
   end
   local ok, res = pcall(function()
      return V.install_on(radiant.mods.require('stonehearth.components.stockpile.stockpile_component'))
   end)
   if ok then
      log:always('PATCH v1208_fix INSTALLED (an entity removal reaches only the stockpiles holding it, through one shared listener; _install_traces owner %s)', tostring(res):match('([^/]+)%.lua$') or tostring(res))
   else
      log:always('PATCH v1208_fix SKIPPED err=%s', tostring(res))
   end
   pcall(function() require('lib.perf_counters').register('v1208', _c) end)
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file be73c0a6
