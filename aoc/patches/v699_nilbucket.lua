--[[
   V-699 (CPU #30, red; G-1034 narrow first phase; default on since 0.95.0: gate mods.aoc.v699_fix, kill switch
   mods.aoc.v699_fix=false; SP only: it rides V-617's replica, whose first branch MPGate.latched() runs the captured
   ACE original, so nothing here acts in MP).

   ACE WaterSignalService:_on_tick (water_signal_service.lua:264-479) walks every chunk of a changed water's full X/Z
   bounds and every chunk it left, reading `pairs(self._signals_by_chunk[chunk_id] or {})` (:330/:355/:382/:404): each
   chunk without a signal bucket allocates a new empty table that the same pairs call iterates zero times. V-617's
   replica (v617_departed.lua) owns the live tick and carries the same four reads.

   Fix: this module attaches the V-617 replica's V-699 hook. While attached, a tick the replica admits (global `pairs`
   is the builtin V-617 captured, its private stand-in is empty, the bucket index is a plain table) reads a nil/false
   bucket through that one read-only empty table instead of a new one. The outer pairs(chunks) walk, every existing
   bucket and its order, _get_chunks, bounds, memberships, V-617's revocation, the level event, callbacks, direct
   listeners, next-tick callbacks and reset are unchanged. There is no second tick replica and no global iterator
   change; a refused tick runs the replica's `or {}` reads, and every tick before attach, after a kill or in MP runs
   what it ran before.

   Admission (fail-closed; SKIPPED with the reason, nothing attached): ACE 0.9.6.22; V-617 installed on the
   WaterSignalService class (sentinel and slot identity) with exactly the replica this module was written for (pinned
   span and compiled-body hash) and hook version 1; _create_tick_listener at its pinned span/hash (natural-tick
   provenance below); no V-408 census; the live singleton, if present, resolves _on_tick to that replica without an
   instance override and holds a plain bucket index; V-617's captured `pairs` is the current global, a C function that
   returns (C iterator, the table, nil) and iterates an empty table zero times; the stand-in is empty. Published through
   lib.txn_install: the class sentinel _aoc_v699, then the hook (an injected fault after the hook detaches it).

   Measure (no gain claim): per site the missing buckets read through the stand-in (= tables the replica did not
   allocate), ticks that used it, refused ticks, the largest per-tick count and a histogram. Ticks run while
   V699._cell_active, V617._cell_active (the v617/v618/v699 cells raise it around their own ticks) or
   V663._cell_active (the v663 cell ticks the live service with only its own flag) is raised go to the cell book,
   everything else to the product book.

   Receipt: one bounded `V699 DELIVERED #1` the first time a product-book tick read a missing bucket through the
   stand-in AND the replica's caller is ACE's hydrology listener closure (water_signal_service.lua:61-63). A direct
   call from any other frame (a cell without one of those flags, a test) is held (receipt_held), never delivered. The
   stack is read only while the receipt is outstanding.
]]

local TXN = require 'lib.txn_install'
local V617 = require 'patches.v617_departed'

local V699 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v699fix'))
local _installed = false

local ACE_VERSION_LOCK = '0.9.6.22/0.9.6.22b'   -- lib/ace_version.lua decides
local SERVICE = 'stonehearth_ace.services.server.water_signal.water_signal_service'
local WSF = 'stonehearth_ace/services/server/water_signal/water_signal_service.lua'
local PINS = {
   replica = { 'aoc/patches/v617_departed.lua', 122, 363, 'c7a4e2c9:9726' },
   create_tick_listener = { WSF, 59, 65, '21dcb849:425' },
}
-- The closure _create_tick_listener hands radiant.events; it calls `self:_on_tick()` as a statement (no tail call).
local LISTENER = { WSF, 61, 63 }
V699.PINS, V699.LISTENER = PINS, LISTENER

local KEYS = { 'refused', 'used', 'skipped', 'miss_new', 'miss_left', 'miss_wf_new', 'miss_wf_left', 'skip_max',
               'h1', 'h2_8', 'h9_64', 'h65_512', 'h513' }
V699.KEYS = KEYS
local function _new_book()
   local t = {}
   for _, k in ipairs(KEYS) do t[k] = 0 end
   return t
end
local _c = _new_book()    -- product ticks
_c.delivered, _c.receipt_err, _c.receipt_held = 0, 0, 0
local _cc = _new_book()   -- cell ticks
V699.counters, V699.cell_counters = _c, _cc
V699._cell_active = false

-- hook, v617 module, class, replica, the recognised listener closure
local _st = {}

function V699.body_hash(fn)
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

local function _src(d)
   return tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
end

local function _matches(fn, p)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = _src(d)
   if not (_ends_with_path(src, p[1]) and d.linedefined == p[2] and d.lastlinedefined == p[3]) then
      return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
   end
   local h, why = V699.body_hash(fn)
   if h ~= p[4] then return false, 'body ' .. tostring(h or why) .. ' pinned ' .. p[4] end
   return true
end
V699._matches = _matches

-- V-617's captured iterator must be the current global and behave as the builtin pairs on plain tables.
local function _pairs_certified(p)
   if type(p) ~= 'function' or not rawequal(p, pairs) then return false, 'the global pairs is not the one V-617 captured' end
   local d = debug.getinfo(p, 'S')
   if not d or d.what ~= 'C' then return false, 'captured pairs is not a C function' end
   local probe = {}
   if select('#', p(probe)) ~= 3 then return false, 'captured pairs does not return three values' end
   local f, s, c = p(probe)
   local fd = type(f) == 'function' and debug.getinfo(f, 'S')
   if not fd or fd.what ~= 'C' or not rawequal(s, probe) or c ~= nil then return false, 'captured pairs returns an unexpected triple' end
   if f(probe, nil) ~= nil then return false, 'captured pairs iterates an empty table' end
   local one = { k = 1 }
   local k1, v1 = f(one, nil)
   if k1 ~= 'k' or v1 ~= 1 or f(one, 'k') ~= nil then return false, 'captured pairs iterator is not next' end
   return true
end

-- Natural: the replica was called by ACE's hydrology listener closure. Levels: 1 this function, 2 _flush, 3 the
-- replica's pcall, 4 the replica, 5 its caller; any other stack shape is not natural.
local function _natural()
   local r = debug.getinfo(4, 'f')
   if not r or not rawequal(r.func, _st.replica) then return false end
   local d = debug.getinfo(5, 'f')
   local f = d and d.func
   if f == nil then return false end
   if rawequal(f, _st.listener) then return true end
   local s = debug.getinfo(f, 'S')
   if s and s.linedefined == LISTENER[2] and s.lastlinedefined == LISTENER[3] and _ends_with_path(_src(s), LISTENER[1]) then
      _st.listener = f
      return true
   end
   return false
end

local function _receipt(n, m1, m2, m3, m4)
   log:always('V699 DELIVERED #1 a hydrology tick read %d missing signal buckets through the shared empty table instead of allocating %d new tables (water %d new / %d left, waterfall %d new / %d left)',
      n, n, m1, m2, m3, m4)
end

-- Called by the V-617 replica once per tick that used the stand-in or was refused; never raises on its own.
local function _flush(admitted, m1, m2, m3, m4)
   local v7 = _st.v617
   local cell = V699._cell_active or (v7 ~= nil and v7._cell_active == true)
   local book = _c
   if cell then book = _cc end
   if not admitted then
      book.refused = book.refused + 1
      return
   end
   local n = m1 + m2 + m3 + m4
   if n <= 0 then return end
   book.used = book.used + 1
   book.skipped = book.skipped + n
   book.miss_new = book.miss_new + m1
   book.miss_left = book.miss_left + m2
   book.miss_wf_new = book.miss_wf_new + m3
   book.miss_wf_left = book.miss_wf_left + m4
   if n > book.skip_max then book.skip_max = n end
   local h = (n == 1 and 'h1') or (n <= 8 and 'h2_8') or (n <= 64 and 'h9_64') or (n <= 512 and 'h65_512') or 'h513'
   book[h] = book[h] + 1
   if not cell and _c.delivered == 0 then
      if _natural() then
         _c.delivered = 1
         if not pcall(_receipt, n, m1, m2, m3, m4) then _c.receipt_err = _c.receipt_err + 1 end
      else
         _c.receipt_held = _c.receipt_held + 1
      end
   end
end
V699._flush = _flush

-- deps = { service_class, version, service (live singleton or nil), v617 (default: the module), fault_arm }
function V699.arm(deps)
   local C, S, V7 = deps.service_class, deps.service, deps.v617 or V617
   local hook = { flush = _flush }
   local ok, err = TXN.run('v699_fix', function(t)
      t:preflight(function()
         assert(require('lib.ace_version').known(deps.version, 'v699_nilbucket'), 'ACE ' .. tostring(deps.version) .. ' != locked ' .. ACE_VERSION_LOCK)
         assert(type(C) == 'table', 'WaterSignalService class missing')
         assert(rawget(C, '_aoc_v699') == nil, 'already patched')
         assert(rawget(C, '_sperf_v408') == nil, 'V-408 census wrapper present on the signal service')
         assert(type(V7) == 'table' and V7.V699_HOOK == 1 and type(V7.v699_attach) == 'function'
            and type(V7.v699_detach) == 'function' and type(V7.v699_state) == 'function', 'V-617 module has no V-699 hook v1')
         local tick = rawget(C, '_on_tick')
         assert(rawget(C, '_aoc_v617') == true and V7.fixed ~= nil and rawequal(tick, V7.fixed),
            'the live tick is not the installed V-617 replica (v617_fix off or skipped)')
         local okR, whyR = _matches(tick, PINS.replica)
         assert(okR, 'V-617 replica drifted: ' .. tostring(whyR))
         local okL, whyL = _matches(rawget(C, '_create_tick_listener'), PINS.create_tick_listener)
         assert(okL, '_create_tick_listener drifted: ' .. tostring(whyL))
         local attached, p, empty = V7.v699_state()
         assert(attached == nil, 'V-699 hook already attached')
         assert(empty == true, 'V-617 stand-in table is not empty')
         local okP, whyP = _pairs_certified(p)
         assert(okP, whyP)
         if S ~= nil then
            assert(type(S) == 'table', 'live water_signal service is not a table')
            assert(rawget(S, '_on_tick') == nil and rawequal(S._on_tick, tick),
               'live water_signal service does not resolve _on_tick to the V-617 replica')
            local index = rawget(S, '_signals_by_chunk')
            assert(type(index) == 'table' and getmetatable(index) == nil, 'live water_signal service has no plain chunk index')
         end
      end)
      t:sentinel(C, '_aoc_v699', true)
      t:fault('after_sentinel')
      -- the flush context precedes the hook; it is inert while no hook is attached
      _st.v617, _st.C, _st.replica, _st.listener = V7, C, rawget(C, '_on_tick'), nil
      V7.v699_attach(hook)
      local okF, errF = pcall(t.fault, t, 'after_attach')
      if not okF then
         V7.v699_detach(hook)
         error(errF, 0)
      end
      t:commit()
   end, deps.fault_arm)
   if ok then _st.hook = hook end
   return ok, err
end

-- Owner-exact teardown (offline tests): detaches only this module's hook and clears only its own sentinel.
function V699.disarm()
   if not _st.hook then return false end
   local ok = _st.v617.v699_detach(_st.hook)
   if rawget(_st.C, '_aoc_v699') == true then rawset(_st.C, '_aoc_v699', nil) end
   _st.hook = nil
   return ok
end

local function _copy(t)
   local c = {}
   for k, v in pairs(t) do c[k] = v end
   return c
end
function V699.installed() return _st.hook ~= nil end
function V699.attached()
   if not _st.hook then return false end
   local h = _st.v617.v699_state()
   return rawequal(h, _st.hook)
end
function V699.snapshot() return _copy(_c) end
function V699.snapshot_cell() return _copy(_cc) end

function V699.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v699_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   local gate = radiant.util.get_config('v699_fix', true)
   if gate == false then
      log:always('PATCH v699_fix SKIPPED (kill switch mods.aoc.v699_fix=false)')
      return
   end
   if gate ~= true then
      log:always('PATCH v699_fix SKIPPED (gate is not a boolean)')
      return
   end
   local ok, err = pcall(function()
      local ace = rawget(_G, 'stonehearth_ace')
      assert(ace, 'ACE not present (vanilla mode)')
      local info = radiant.resources.load_json('/stonehearth_ace/version.json')
      local okA, errA = V699.arm({
         service_class = radiant.mods.require(SERVICE),
         version = info and tostring(info.version),
         service = rawget(ace, 'water_signal'),
      })
      assert(okA, errA)
   end)
   log:always('PATCH v699_fix %s', ok and 'INSTALLED (V-617 replica reads missing signal buckets through one shared empty table instead of a new one; MP delegates to stock)'
      or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v699fix', _c) end)
   end
end

return V699
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9cedb024
