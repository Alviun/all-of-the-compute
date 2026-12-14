--[[
   V-535 (CPU #26, C; server and client VM; gate mods.aoc.v535_fix, default ON since its fix/control cells (C-720);
   kill switch mods.aoc.v535_fix=false):
   FilteredTrace's change callback (radiant/modules/filtered_trace.lua:7-15) packs every filter result into a
   fresh table, `{ filter_fn(...) }`, before it looks at the first result, and unpacks it again for the consumer.
   A filtered-out change (the grid location did not change, the gold count did not change) still allocates that
   table; offline it is 80 bytes per dispatch on the game's Lua 5.1.

   The three producers in stock, ACE and AOC each pass a filter that returns at most one value:
     server  radiant.entities.trace_grid_location (radiant/modules/entities.lua:1315-1332, filter :1318-1327)
             Inventory:trace_gold (stonehearth/services/server/inventory/inventory.lua:948-962, filter :953-959)
     client  radiant.entities.trace_grid_location = client_entities (radiant/modules/client_entities.lua:140-156,
             filter :142-151)

   Fix: FilteredTrace.__init (a radiant.class, so commons.lua:15-25 calls the class slot for every new object) is
   wrapped. A new object whose filter is a closure of one of those exact filter prototypes gets the same body with
   a callback that keeps the single result in a local instead of a table; every other filter (callable table,
   unknown function, C function, undumpable, a replaced global unpack) runs the original __init once. The
   certificate is the filter's complete string.dump, compared byte for byte with the prototype dumped out of the
   pinned producer in this VM; it is taken once per object, never per change. The global unpack is read again at
   every delivery (stock evaluates it there): a replacement installed after the object was built receives stock's
   packed form of the one result, without a second filter run (G-1077). Kept as stock: one native
   on_changed registration per object, the _changed_cb read before the filter and again after it, error
   propagation, on_changed/on_destroyed/push_object_state/destroy, objects built before the install.

   Server: MPGate.latched() first -> the original __init; a trace built before a later MP latch switches its
   callback to the stock packing body. Client-local objects need no gate (CLAUDE.md fix-closure rule 6).

   Receipt: one bounded `V535 DELIVERED #1` per VM on the first real (non-cell) dispatch of a certified object.
   Objects the cell marks with _aoc_v535_cell book cell_* counters and never consume it. Dispatch counting is off
   in normal play; V535.set_census(true) turns it on for a cell.
]]

local MPGate = require 'lib.mp_gate'

local V535 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v535'))
local _installed = false
local _c = { certified = 0, stock_unknown = 0, stock_mp = 0,
             dispatch = 0, filtered_out = 0, delivered_n = 0, cell_dispatch = 0, cell_filtered_out = 0,
             late_unpack = 0, delivered = 0 }
V535.counters = _c
V535.by_kind = {}

local FT_MOD = 'radiant.modules.filtered_trace'
local INV_MOD = 'stonehearth.services.server.inventory.inventory'
local FT_SRC = 'radiant/modules/filtered_trace.lua'
local PINS = {
   init = { FT_SRC, 4, 16, 'd61270a5:561' },
   on_changed = { FT_SRC, 18, 21, 'cdbfab04:129' },
   on_destroyed = { FT_SRC, 23, 26, '72ebd2f9:177' },
   push_object_state = { FT_SRC, 28, 31, '26890b7e:145' },
   destroy = { FT_SRC, 33, 38, '7343e0c3:160' },
   entities = { 'radiant/modules/entities.lua', 1315, 1332, 'a127ce0a:708' },
   gold = { 'services/server/inventory/inventory.lua', 948, 962, '8d5d7a7d:590' },
   client_entities = { 'radiant/modules/client_entities.lua', 140, 156, 'e5bd38ce:771' },
}
-- The producers' filter prototypes: span and body hash of the extracted dump (V-489 fingerprints).
local FILTERS = {
   entities = { 1318, 1327, '746e2986:232' },
   gold = { 953, 959, 'ec34e501:186' },
   client_entities = { 142, 151, '18fbf1fb:267' },
}
V535.PINS = PINS
V535.FILTERS = FILTERS

-- Bound at install.
local _orig_init = nil
local _cert = nil        -- exact filter dump -> producer kind
local _unpack = nil
local _dump = string.dump
local _server = false
local _mp = false
local _census = false
local _quiet = false     -- true only when no receipt is pending, no census runs and the session is not MP

local function _requiet()
   _quiet = not (_mp or _census or _c.delivered == 0)
end

function V535.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil, 'no dump' end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil, 'dump failed' end
   return V535.dump_hash(d)
end

-- djb2 over a dump after its header and top-level source string (V-489 form).
function V535.dump_hash(d)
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

-- Lua 5.1 dump reader (ldump.c): little-endian header '\27Lua' 0x51 0 1 int size_t Instruction lua_Number.
local function _uint(d, pos, n)
   local v = 0
   for k = n, 1, -1 do v = v * 256 + d:byte(pos + k - 1) end
   return v, pos + n
end

local function _skip_string(d, pos, H)
   local len
   len, pos = _uint(d, pos, H.sizet)
   return pos + len
end

-- Returns the position after one dumped function and the byte ranges of its direct nested prototypes.
local function _skip_function(d, pos, H)
   pos = _skip_string(d, pos, H)                 -- source
   pos = pos + 2 * H.int + 4                     -- linedefined, lastlinedefined, nups, numparams, is_vararg, maxstack
   local n
   n, pos = _uint(d, pos, H.int)
   pos = pos + n * H.instr                       -- code
   n, pos = _uint(d, pos, H.int)                 -- constants
   for _ = 1, n do
      local t = d:byte(pos)
      pos = pos + 1
      if t == 1 then
         pos = pos + 1
      elseif t == 3 then
         pos = pos + H.num
      elseif t == 4 then
         pos = _skip_string(d, pos, H)
      elseif t ~= 0 then
         error('dump constant type ' .. tostring(t))
      end
   end
   n, pos = _uint(d, pos, H.int)                 -- nested prototypes
   local protos = {}
   for i = 1, n do
      local s = pos
      pos = _skip_function(d, pos, H)
      protos[i] = { s, pos - 1 }
   end
   n, pos = _uint(d, pos, H.int)
   pos = pos + n * H.int                         -- lineinfo
   n, pos = _uint(d, pos, H.int)                 -- locvars
   for _ = 1, n do
      pos = _skip_string(d, pos, H) + 2 * H.int
   end
   n, pos = _uint(d, pos, H.int)                 -- upvalue names
   for _ = 1, n do
      pos = _skip_string(d, pos, H)
   end
   return pos, protos
end

-- The exact string.dump a closure of `fn`'s only nested prototype produces: the header, `fn`'s source string (a
-- nested prototype shares its chunk's source and is dumped with a null source inside its parent), then the
-- prototype's remaining bytes. Returns that dump and the prototype's linedefined/lastlinedefined.
function V535.nested_dump(fn)
   local d = _dump(fn)
   assert(d:sub(1, 4) == '\27Lua' and d:byte(5) == 0x51 and d:byte(6) == 0 and d:byte(7) == 1, 'unexpected dump header')
   local H = { int = d:byte(8), sizet = d:byte(9), instr = d:byte(10), num = d:byte(11) }
   assert(H.int == 4 and (H.sizet == 4 or H.sizet == 8) and H.instr == 4 and H.num == 8, 'unexpected dump sizes')
   local after, protos = _skip_function(d, 13, H)
   assert(after == #d + 1, 'dump not fully read: ' .. tostring(after) .. '/' .. tostring(#d + 1))
   assert(#protos == 1, 'expected one nested prototype, read ' .. tostring(#protos))
   local s, e = protos[1][1], protos[1][2]
   local nsrc = _uint(d, s, H.sizet)
   assert(nsrc == 0, 'nested prototype carries its own source')
   local srclen = _uint(d, 13, H.sizet)
   local full = d:sub(1, 12) .. d:sub(13, 12 + H.sizet + srclen) .. d:sub(s + H.sizet, e)
   local first = _uint(d, s + H.sizet, H.int)
   local last = _uint(d, s + H.sizet + H.int, H.int)
   return full, first, last
end

local function _pin(fn, name)
   local p = PINS[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower()
   assert(src:sub(-#p[1]) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3],
      name .. ' drifted: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = V535.body_hash(fn)
   assert(h == p[4], name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. p[4])
end

local function _certify_producer(fn, kind, cert)
   _pin(fn, kind)
   local full, first, last = V535.nested_dump(fn)
   local f = FILTERS[kind]
   assert(first == f[1] and last == f[2], kind .. ' filter span ' .. tostring(first) .. '-' .. tostring(last))
   local h = V535.dump_hash(require('lib.body_dump').widen(full) or full)   -- pin read in the 64-bit game; the certificate stays this VM's raw bytes
   assert(h == f[3], kind .. ' filter body ' .. tostring(h) .. ' pinned ' .. f[3])
   cert[full] = kind
end

-- Census and receipt; only reached while _quiet is false.
local function _observe(self, kind, first_result)
   if rawget(self, '_aoc_v535_cell') then
      _c.cell_dispatch = _c.cell_dispatch + 1
      if not first_result then _c.cell_filtered_out = _c.cell_filtered_out + 1 end
      return
   end
   _c.dispatch = _c.dispatch + 1
   if first_result then _c.delivered_n = _c.delivered_n + 1 else _c.filtered_out = _c.filtered_out + 1 end
   if _c.delivered == 0 then
      _c.delivered = 1
      _requiet()
      log:always('V535 DELIVERED #1 %s FilteredTrace (%s) dispatched a %s change without its per-change result table',
         _server and 'server' or 'client', kind, first_result and 'delivered' or 'filtered-out')
   end
end

-- The consumer call of a certified dispatch. Stock unpacks its result table with the global unpack at dispatch time
-- (filtered_trace.lua:12); while that is still the builtin bound at install the single result goes straight through,
-- otherwise the replacement gets stock's packed form of that one result. The filter never runs a second time.
local function _deliver(self, first_result)
   local up = rawget(_G, 'unpack')
   if rawequal(up, _unpack) then
      self._changed_cb(first_result)
   else
      _c.late_unpack = _c.late_unpack + 1
      self._changed_cb(up({ first_result }))
   end
end

local function _loud(self, filter_fn, kind, ...)
   if _mp then
      -- MP latched after this object was built: the stock body (filtered_trace.lua:9-13).
      local results = { filter_fn(...) }
      local first_result = results[1]
      if first_result then
         self._changed_cb(unpack(results))
      end
      return
   end
   local first_result = filter_fn(...)
   _observe(self, kind, first_result)
   if first_result then
      _deliver(self, first_result)
   end
end

-- filtered_trace.lua:4-16. Certified filters return at most one value, so the first result is the whole result.
function V535.init(self, trace_impl, filter_fn)
   if _server and MPGate.latched_for('v535_fix') then
      _c.stock_mp = _c.stock_mp + 1
      return _orig_init(self, trace_impl, filter_fn)
   end
   local kind = nil
   if type(filter_fn) == 'function' and rawequal(rawget(_G, 'unpack'), _unpack) then
      local ok, d = pcall(_dump, filter_fn)
      if ok then
         kind = _cert[d]
      end
   end
   if not kind then
      _c.stock_unknown = _c.stock_unknown + 1
      return _orig_init(self, trace_impl, filter_fn)
   end
   _c.certified = _c.certified + 1
   V535.by_kind[kind] = (V535.by_kind[kind] or 0) + 1

   self._trace_impl = trace_impl

   self._trace_impl:on_changed(function(...)
         if self._changed_cb then
            if _quiet then
               local first_result = filter_fn(...)
               if first_result then
                  _deliver(self, first_result)
               end
            else
               _loud(self, filter_fn, kind, ...)
            end
         end
      end)
end

-- Cell seam: count dispatches for the duration of a cell.
function V535.set_census(on)
   _census = on == true
   _requiet()
end

local function _install(ctx)
   local FT = radiant.mods.require(FT_MOD)
   assert(type(FT) == 'table', 'FilteredTrace module missing')
   assert(rawget(FT, '_aoc_v535') == nil, 'already patched')
   -- G-1343 census only: the early counter from aoc_server.lua comes off first, so the original constructor is pinned
   local early = rawget(FT, '_aoc_g1343_early')
   if type(early) == 'table' then
      FT.__init = early.orig
      FT._aoc_g1343_early = nil
      V535.early_inits = early.n
   end
   assert(rawget(FT, '__index') == FT and rawget(FT, '__class') == FT, 'FilteredTrace is not a radiant.class')
   local mt = getmetatable(FT)
   assert(type(mt) == 'table' and type(rawget(mt, '__call')) == 'function', 'FilteredTrace class has no constructor')
   local init = rawget(FT, '__init')
   _pin(init, 'init')
   for _, k in ipairs({ 'on_changed', 'on_destroyed', 'push_object_state', 'destroy' }) do
      _pin(rawget(FT, k), k)
   end
   local up = rawget(_G, 'unpack')
   assert(type(up) == 'function' and debug.getinfo(up, 'S').what == 'C', 'unpack is not the builtin')
   assert(type(_dump) == 'function', 'string.dump missing')

   local cert = {}
   if ctx == 'server' then
      _certify_producer(radiant.entities.trace_grid_location, 'entities', cert)
      local Inventory = radiant.mods.require(INV_MOD)
      assert(type(Inventory) == 'table', 'Inventory class missing')
      _certify_producer(rawget(Inventory, 'trace_gold'), 'gold', cert)
   else
      _certify_producer(radiant.entities.trace_grid_location, 'client_entities', cert)
   end

   -- Nothing published until every guard held; the marker last.
   _orig_init = init
   _cert = cert
   _unpack = up
   _server = ctx == 'server'
   V535.orig_init = init
   V535.class = FT
   if _server then
      MPGate.subscribe('v535', function()
         if not MPGate.latched_for('v535_fix') then return end; _mp = true   -- on in MP too (G-1258)
         _requiet()
      end)
   end
   _requiet()
   -- G-1343 census only: how many entities exist when the class is wrapped (their traces were built with the original
   -- __init and keep it), and the source of every filter that goes to the original __init from now on (uncertified, or
   -- MP stock). V535.init itself stays byte for byte: patches/v696_inactivemute.lua pins its body.
   if radiant.util.get_config('g1343_census', false) == true then
      local src = {}
      V535.unknown_src = src
      local okn, n = pcall(function()
         local k = 0
         for _ in pairs(_radiant.sim.get_all_entities()) do k = k + 1 end
         return k
      end)
      V535.entities_at_install = okn and n or -1
      _orig_init = function(self, trace_impl, filter_fn)
         local oks, info = pcall(debug.getinfo, filter_fn, 'S')
         local key = oks and type(info) == 'table' and (tostring(info.short_src) .. ':' .. tostring(info.linedefined)) or type(filter_fn)
         src[key] = (src[key] or 0) + 1
         return init(self, trace_impl, filter_fn)
      end
   end
   FT.__init = V535.init
   FT._aoc_v535 = true
end

function V535.install(ctx)
   if _installed or (ctx ~= 'server' and ctx ~= 'client') then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v535_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v535_fix', true) == false then
      log:always('PATCH v535_fix SKIPPED (kill switch mods.aoc.v535_fix=false)')
      return
   end
   local ok, err = pcall(_install, ctx)
   log:always('PATCH v535_fix %s', ok and ('INSTALLED (' .. ctx .. ': certified FilteredTrace filters dispatch without a per-change result table'
      .. (ctx == 'server' and '; MP delegates to stock)' or '; client-local)')) or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v535' .. (ctx == 'client' and 'c' or ''), _c) end)
   end
end

return V535
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 763b917b
