--[[
   V-644 read-only census (gate v644_census, default OFF; no product change, no receipt).

   ACE's FindHealingItem (stonehearth_ace/ai/actions/health/find_healing_item_action.lua) filters every tracked healing
   item in _check_healing_item (:63-78) through healing_lib.filter_healing_item (ai/lib/healing_lib.lua:164-209) and
   then, in _check_ready (:80-99), rates every surviving candidate through make_healing_rater -> rate_healing_item
   (:211-...). Both bodies call ConsumablesLib.get_consumable_data (ACE's override of stonehearth/ai/lib/
   consumables_lib.lua:37-71), which for an item with consumable_qualities walks the quality rows, shallow-copies the
   chosen row and merges the base fields on EVERY call. A rated candidate is therefore projected once by the filter and
   again by the rater; that second projection is the work a fix could remove, and this census sizes it.

   Recorded through pass-through wrappers (originals run unprotected and see their own arguments and returns; the
   bookkeeping runs in pcall after the original returned and outside every wall):
     - every get_consumable_data call by caller (filter, rate, other), whether it projected (the result is not the
       cached entity-data table of the root), and the wall of the original call;
     - filter/rate calls, filter results and their inclusive walls; whether the call came from FindHealingItem
       (_check_healing_item/_check_ready) or another caller (AceTown, the ai filter_from_key filter);
     - items checked, candidates rated at _check_ready and selections.
   Extra reads, all after the original call: entity_forms get_forms of the item and the cached get_entity_data row.
   Composition: V517Fix (default on) replaces FindHealingItem.start_thinking/_check_all_tracker_items/
   _on_healing_item_added and pins _check_healing_item/_check_ready to ACE at its install; this census therefore
   wraps only those two and installs after V517Fix, so it neither refuses V517's wrappers nor makes V517 refuse.
]]

local V644 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v644'))
local _installed = false

local HL_FILE = 'ai/lib/healing_lib.lua'
local CL_FILE = 'ai/lib/consumables_lib.lua'
local FHI_FILE = 'ai/actions/health/find_healing_item_action.lua'
-- { file suffix, linedefined, lastlinedefined, body hash } as the game loads them (ACE 0.9.6.22)
local PINS = {
   filter_healing_item = { HL_FILE, 164, 209, 'f4ee5682:1211' },
   rate_healing_item = { HL_FILE, 211, 311, '03ec4dcc:3531' },
   get_consumable_data = { CL_FILE, 37, 71, 'c037fc3c:1115' },
   _check_healing_item = { FHI_FILE, 63, 78, 'aa99b2f3:720' },
   _check_ready = { FHI_FILE, 80, 99, 'dcd6bf26:783' },
}
V644.PINS = PINS
local CALLERS = { 'filter', 'rate', 'other' }
V644.CALLERS = CALLERS

local _c = { filter_n = 0, filter_true = 0, filter_us = 0, filter_find_n = 0, rate_n = 0, rate_us = 0, rate_find_n = 0,
             checked = 0, candidates = 0, selections = 0, clock_floor_us = -1, err = 0, read_err = 0 }
for _, k in ipairs(CALLERS) do
   _c['gcd_' .. k .. '_n'] = 0
   _c['gcd_' .. k .. '_proj_n'] = 0
   _c['gcd_' .. k .. '_us'] = 0
   _c['gcd_' .. k .. '_proj_us'] = 0
end
V644.counters = _c

-- Attribution context. Originals run unprotected, so a throw skips the wrapper's exit; every context is stamped with
-- the game tick and read only within that tick, so a fault cannot attribute calls in a later tick.
local _caller, _caller_tick = nil, -1   -- 'filter' | 'rate' while inside a wrapped healing_lib call
local _fhi, _fhi_tick = 0, -1           -- depth inside wrapped FindHealingItem methods
local _own_us = 0                       -- the census's own bookkeeping time, kept out of the enclosing walls
local _t_install_us, _t_install_game = -1, -1

function V644.body_hash(fn)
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

local function _owner(fn, p)
   if type(fn) ~= 'function' then return nil, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   if src:sub(-#p[1]) == p[1] and d.linedefined == p[2] and (p[3] == nil or d.lastlinedefined == p[3])
      and V644.body_hash(fn) == p[4] then
      return 'ace'
   end
   return nil, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(V644.body_hash(fn))
end
V644._owner = _owner

local _clock = function() return 0 end
local function _bind_clock()
   local h = rawget(_G, '_host')
   if h and type(h.get_realtime_us) == 'function' then
      _clock = function() return h:get_realtime_us() end
      return true
   end
   return false
end

local function _game_now()
   local ok, v = pcall(radiant.gamestate.now)
   return (ok and tonumber(v)) or -1
end

-- The smallest back-to-back clock delta: the floor every recorded wall carries.
local function _calibrate()
   local best = nil
   for _ = 1, 32 do
      local a = _clock()
      local b = _clock()
      local d = b - a
      if d >= 0 and (best == nil or d < best) then best = d end
   end
   return best or -1
end

local _forms = nil
local function _raw(item)
   local root = _forms and _forms.get_forms(item)
   return radiant.entities.get_entity_data(root or item, 'stonehearth:consumable')
end

local function _book_gcd(caller, item, result, us)
   local projected = false
   if type(result) == 'table' then
      local ok, raw = pcall(_raw, item)
      if ok then
         projected = not rawequal(result, raw)
      else
         _c.read_err = _c.read_err + 1
      end
   end
   if us < 0 then us = 0 end
   _c['gcd_' .. caller .. '_n'] = _c['gcd_' .. caller .. '_n'] + 1
   _c['gcd_' .. caller .. '_us'] = _c['gcd_' .. caller .. '_us'] + us
   if projected then
      _c['gcd_' .. caller .. '_proj_n'] = _c['gcd_' .. caller .. '_proj_n'] + 1
      _c['gcd_' .. caller .. '_proj_us'] = _c['gcd_' .. caller .. '_proj_us'] + us
   end
end

local function _in_find()
   return _fhi > 0 and _fhi_tick == _game_now()
end

local function _book_hl(kind, result, us)
   if us < 0 then us = 0 end
   if kind == 'filter' then
      _c.filter_n = _c.filter_n + 1
      _c.filter_us = _c.filter_us + us
      if result then _c.filter_true = _c.filter_true + 1 end
      if _in_find() then _c.filter_find_n = _c.filter_find_n + 1 end
   else
      _c.rate_n = _c.rate_n + 1
      _c.rate_us = _c.rate_us + us
      if _in_find() then _c.rate_find_n = _c.rate_find_n + 1 end
   end
end

-- Read-only views for the cell.
function V644.snapshot()
   local c = {}
   for k, v in pairs(_c) do c[k] = v end
   c.elapsed_us = (_t_install_us >= 0) and (_clock() - _t_install_us) or -1
   c.elapsed_game = (_t_install_game >= 0) and (_game_now() - _t_install_game) or -1
   return c
end

function V644.arm(HL, CL, FHI)
   assert(type(HL) == 'table', 'healing_lib missing')
   assert(type(CL) == 'table', 'consumables_lib missing')
   assert(type(FHI) == 'table', 'FindHealingItem missing')
   assert(rawget(HL, '_aoc_v644c') == nil, 'already installed')
   local f = {}
   for name, p in pairs(PINS) do
      local owner = (p[1] == HL_FILE and HL) or (p[1] == CL_FILE and CL) or FHI
      local fn = rawget(owner, name)
      local o, why = _owner(fn, p)
      assert(o, name .. ' drifted: ' .. tostring(why))
      f[name] = fn
   end
   _forms = radiant.mods.require('stonehearth.lib.entity_forms.entity_forms_lib')
   assert(type(_forms) == 'table' and type(_forms.get_forms) == 'function', 'entity_forms_lib.get_forms missing')
   assert(type(radiant.entities.get_entity_data) == 'function', 'radiant.entities.get_entity_data missing')
   assert(_bind_clock(), '_host:get_realtime_us missing')
   rawset(HL, '_aoc_v644c', true)
   _c.clock_floor_us = _calibrate()
   _t_install_us, _t_install_game = _clock(), _game_now()

   local gcd, filter, rate = f.get_consumable_data, f.filter_healing_item, f.rate_healing_item
   local check_item, check_ready = f._check_healing_item, f._check_ready

   local function after_gcd(caller, item, t0, ...)
      local b0 = _clock()
      local r = ...
      if not pcall(_book_gcd, caller, item, r, b0 - t0) then _c.err = _c.err + 1 end
      _own_us = _own_us + (_clock() - b0)
      return ...
   end
   CL.get_consumable_data = function(consumable, ...)
      local caller = (_caller ~= nil and _caller_tick == _game_now()) and _caller or 'other'
      local t0 = _clock()
      return after_gcd(caller, consumable, t0, gcd(consumable, ...))
   end

   local function after_hl(kind, prev, prev_tick, own0, t0, ...)
      local b0 = _clock()
      _caller, _caller_tick = prev, prev_tick
      local r = ...
      if not pcall(_book_hl, kind, r, (b0 - t0) - (_own_us - own0)) then _c.err = _c.err + 1 end
      _own_us = _own_us + (_clock() - b0)
      return ...
   end
   local function enter_hl(kind)
      local prev, prev_tick = _caller, _caller_tick
      _caller, _caller_tick = kind, _game_now()
      return prev, prev_tick
   end
   HL.filter_healing_item = function(...)
      local prev, prev_tick = enter_hl('filter')
      local own0 = _own_us
      local t0 = _clock()
      return after_hl('filter', prev, prev_tick, own0, t0, filter(...))
   end
   HL.rate_healing_item = function(...)
      local prev, prev_tick = enter_hl('rate')
      local own0 = _own_us
      local t0 = _clock()
      return after_hl('rate', prev, prev_tick, own0, t0, rate(...))
   end

   local function enter_fhi()
      local now = _game_now()
      if _fhi_tick ~= now then _fhi = 0 end
      local depth = _fhi
      _fhi, _fhi_tick = depth + 1, now
      return depth
   end
   local function leave(depth, ...)
      _fhi = depth
      return ...
   end
   FHI._check_healing_item = function(self, ...)
      _c.checked = _c.checked + 1
      return leave(enter_fhi(), check_item(self, ...))
   end
   FHI._check_ready = function(self, ...)
      if not self._ready and type(self._items) == 'table' and #self._items > 0 then
         _c.candidates = _c.candidates + #self._items
         _c.selections = _c.selections + 1
      end
      return leave(enter_fhi(), check_ready(self, ...))
   end
   return 'ace'
end

function V644.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v644_census', false) ~= true then
      log:always('PATCH v644_census SKIPPED (default off; census only)')
      return
   end
   local ok, err = pcall(function()
      V644.arm(radiant.mods.require('stonehearth_ace.ai.lib.healing_lib'),
               radiant.mods.require('stonehearth.ai.lib.consumables_lib'),
               radiant.mods.require('stonehearth_ace.ai.actions.health.find_healing_item_action'))
   end)
   log:always('PATCH v644_census %s', ok and ('INSTALLED (read-only: healing filter/rate quality projections by caller, walls, searches; clock floor ' .. tostring(_c.clock_floor_us) .. 'us)')
      or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v644', _c) end)
   end
end

return V644
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f3182924
