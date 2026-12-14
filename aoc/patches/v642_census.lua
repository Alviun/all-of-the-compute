--[[
   V-642 read-only census (gate v642_census, default OFF; no product change, no receipt).

   Every effect start reaches EffectManager:_add_effect (radiant/modules/effects/effect_manager.lua:156-168), which
   builds one EffectTracks (effect_tracks.lua:16-191). The constructor reads the cached effect JSON (get_effect_json
   :71-81 -> resources.load_json, cached per uri, resources.lua:23-40) and walks every track: an animation track calls
   the native load_animation, get_duration and get_reposition (:45-80); the other tracks are arithmetic on the cached
   JSON; trigger tracks arm timers (:102-115); attach_item reads equipment (:131-138); a finite total arms the finish
   timer (:165-187). Repeated starts of one definition on one rig repeat that walk.

   Recorded per start by one pass-through wrapper on _add_effect (the original runs unprotected; bookkeeping runs
   after it inside a pcall):
     - wall time of the whole start, split by track shape (animation tracks or none) and bucketed;
     - the key: effect path + the manager's animation_root after the start (a root change during the start counted);
     - the resource generation: identity of the cached JSON table for the path (a new table is a new generation);
     - the would-be cache outcome: hit = known key, same JSON table, same physics blink state and no missing animation
       seen for the key; otherwise the miss reason (first, generation, blink, missing animation, key overflow);
     - the dynamic work any cache must still do: args, trigger handlers, trigger tracks, item_in_slot, unbounded totals.
   The JSON shape is read from the cached table: radiant.resources.load_json(path) after the start is a cache hit.
   V-640's get_effect_json wrapper is not touched. Native getter cost is measured by the cell (v642_cell bench).
   Bounded: at most KEYS_MAX keys (overflow counted) and a RING-row ring.
]]

local V642 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v642'))
local _installed = false

local EM_FILE = 'modules/effects/effect_manager.lua'
local PINS = {
   _add_effect = { EM_FILE, 156, 168, '1a00a65c:415' },
}
V642.PINS = PINS
local KEYS_MAX = 512
local PATHS_MAX = 4096
local RING = 2000
local BUCKETS = { 25, 50, 100, 200, 500, 1000, 2000 }   -- upper bounds in us; one more open bucket

local _c = { starts = 0, returned = 0, hits = 0, miss_first = 0, miss_generation = 0, miss_blink = 0, miss_missing = 0,
             miss_overflow = 0, us_sum = 0, us_max = 0, starts_anim = 0, us_anim_sum = 0, starts_noanim = 0,
             us_noanim_sum = 0, us_hit_sum = 0, anim_tracks = 0, missing_anim = 0, root_changed = 0, with_args = 0,
             with_handler = 0, trigger_tracks = 0, item_in_slot = 0, unbounded = 0, finite = 0, keys = 0, paths = 0,
             generations = 0, path_overflow = 0, ring_dropped = 0, no_path = 0, no_json = 0, cell_starts = 0, err = 0 }
V642.counters = _c
local _hist = {}
for i = 1, #BUCKETS + 1 do _hist[i] = 0 end
V642.hist = _hist

local _keys = {}      -- key -> record
local _gens = {}      -- path -> { json = <table>, gen = n }
local _shapes = setmetatable({}, { __mode = 'k' })   -- JSON table -> shape
local _rows = {}
V642._keys, V642._gens, V642._rows = _keys, _gens, _rows
V642._in_cell = false
V642._class = nil

function V642.body_hash(fn)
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

local function _src(fn)
   local d = debug.getinfo(fn, 'S')
   return tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower(), d
end

-- 'stock' for the pinned body; nil plus the reason otherwise.
local function _owner(fn, p)
   if type(fn) ~= 'function' then return nil, 'missing' end
   local src, d = _src(fn)
   local n = #p[1]
   if src:sub(-n) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3] and V642.body_hash(fn) == p[4] then
      return 'stock'
   end
   return nil, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(V642.body_hash(fn))
end
V642._owner = _owner

local _clock = function() return 0 end
local function _bind_clock()
   local h = rawget(_G, '_host')
   if h and type(h.get_realtime_us) == 'function' then
      _clock = function() return h:get_realtime_us() end
      return true
   end
   return false
end

local function _game_now() return radiant.gamestate.now() end
local function _now()
   local ok, v = pcall(_game_now)
   return (ok and tonumber(v)) or -1
end

-- stonehearth.physics._blink zeroes animation durations (effect_tracks.lua:75-77); part of any reuse key.
local function _blink_now() return stonehearth.physics._blink == true end

-- Track shape of one cached effect JSON (read-only walk, memoized by table identity).
local function _shape(json)
   local s = _shapes[json]
   if s then return s end
   s = { tracks = 0, anim = 0, trigger = 0, item_in_slot = 0, loop = 0, anim_names = {} }
   local tracks = type(json) == 'table' and json.tracks
   if type(tracks) == 'table' then
      for _, info in pairs(tracks) do
         s.tracks = s.tracks + 1
         if type(info) == 'table' then
            local t = info.type
            if t == 'animation_effect' then
               s.anim = s.anim + 1
               if #s.anim_names < 4 and type(info.animation) == 'string' then s.anim_names[#s.anim_names + 1] = info.animation end
            elseif t == 'trigger_effect' then
               s.trigger = s.trigger + 1
            elseif t == 'attach_item_effect' and info.item_in_slot then
               s.item_in_slot = s.item_in_slot + 1
            end
            if info.loop then s.loop = s.loop + 1 end
         end
      end
   end
   _shapes[json] = s
   return s
end
V642._shape = _shape

local function _bucket(us)
   for i, b in ipairs(BUCKETS) do
      if us < b then return i end
   end
   return #BUCKETS + 1
end

local function _push(rec)
   if #_rows >= RING then
      table.remove(_rows, 1)
      _c.ring_dropped = _c.ring_dropped + 1
   end
   _rows[#_rows + 1] = rec
end

local function _note(mgr, effect, handler, args, us, root0)
   if V642._in_cell then _c.cell_starts = _c.cell_starts + 1 end
   us = tonumber(us) or 0
   if us < 0 then us = 0 end
   _c.us_sum = _c.us_sum + us
   if us > _c.us_max then _c.us_max = us end
   local bi = _bucket(us)
   _hist[bi] = _hist[bi] + 1
   if args ~= nil then _c.with_args = _c.with_args + 1 end
   if handler ~= nil then _c.with_handler = _c.with_handler + 1 end

   local path = type(effect) == 'table' and rawget(effect, '_effect_path') or nil
   if type(path) ~= 'string' then
      _c.no_path = _c.no_path + 1
      return
   end
   local root = rawget(mgr, '_animation_root')
   if root ~= root0 then _c.root_changed = _c.root_changed + 1 end
   local json = radiant.resources.load_json(path)
   if type(json) ~= 'table' then
      _c.no_json = _c.no_json + 1
      return
   end
   local s = _shape(json)
   _c.anim_tracks = _c.anim_tracks + s.anim
   _c.trigger_tracks = _c.trigger_tracks + s.trigger
   _c.item_in_slot = _c.item_in_slot + s.item_in_slot
   if s.anim > 0 then
      _c.starts_anim = _c.starts_anim + 1
      _c.us_anim_sum = _c.us_anim_sum + us
   else
      _c.starts_noanim = _c.starts_noanim + 1
      _c.us_noanim_sum = _c.us_noanim_sum + us
   end
   local missing = s.anim > 0 and rawget(effect, '_reposition') == nil
   if missing then _c.missing_anim = _c.missing_anim + 1 end
   if rawget(effect, '_finish_timer') == nil then _c.unbounded = _c.unbounded + 1 else _c.finite = _c.finite + 1 end

   local g = _gens[path]
   if not g then
      if _c.paths < PATHS_MAX then
         _c.paths = _c.paths + 1
         _c.generations = _c.generations + 1
         _gens[path] = { json = json, gen = 1 }
      else
         _c.path_overflow = _c.path_overflow + 1
      end
   elseif not rawequal(g.json, json) then
      g.json = json
      g.gen = g.gen + 1
      _c.generations = _c.generations + 1
   end

   local okB, blink = pcall(_blink_now)
   if not okB then blink = false end
   local key = path .. '|' .. tostring(root)
   local k = _keys[key]
   local outcome
   if not k then
      if _c.keys >= KEYS_MAX then
         outcome = 'overflow'
         _c.miss_overflow = _c.miss_overflow + 1
      else
         _c.keys = _c.keys + 1
         k = { path = path, root = root, starts = 0, hits = 0, us_sum = 0, us_max = 0, anim = s.anim, json = json,
               blink = blink, missing_seen = false, anim_names = s.anim_names, gen_changes = 0 }
         _keys[key] = k
         outcome = 'first'
         _c.miss_first = _c.miss_first + 1
      end
   elseif not rawequal(k.json, json) then
      outcome = 'generation'
      _c.miss_generation = _c.miss_generation + 1
      k.json = json
      k.anim = s.anim
      k.anim_names = s.anim_names
      k.gen_changes = k.gen_changes + 1
   elseif k.blink ~= blink then
      outcome = 'blink'
      _c.miss_blink = _c.miss_blink + 1
   elseif k.missing_seen then
      outcome = 'missing'
      _c.miss_missing = _c.miss_missing + 1
   else
      outcome = 'hit'
      _c.hits = _c.hits + 1
      _c.us_hit_sum = _c.us_hit_sum + us
   end
   if k then
      k.starts = k.starts + 1
      if outcome == 'hit' then k.hits = k.hits + 1 end
      k.us_sum = k.us_sum + us
      if us > k.us_max then k.us_max = us end
      k.blink = blink
      if missing then k.missing_seen = true end
   end
   _push({ seq = _c.starts, tick = _now(), key = key, us = us, outcome = outcome, anim = s.anim, missing = missing and 1 or 0,
           cell = V642._in_cell and 1 or 0 })
end
V642._note = _note

-- Read-only views for the cell.
function V642.snapshot()
   local c = {}
   for k, v in pairs(_c) do c[k] = v end
   local h = {}
   for i, v in ipairs(_hist) do h[i] = v end
   return c, h
end

-- The busiest keys: { key, path, root, starts, hits, us_sum, us_max, anim, anim_names }.
function V642.top_keys(n)
   local list = {}
   for key, k in pairs(_keys) do
      list[#list + 1] = { key = key, path = k.path, root = k.root, starts = k.starts, hits = k.hits, us_sum = k.us_sum,
                          us_max = k.us_max, anim = k.anim, anim_names = k.anim_names, missing = k.missing_seen and 1 or 0 }
   end
   table.sort(list, function(a, b) if a.starts ~= b.starts then return a.starts > b.starts end; return a.key < b.key end)
   local out = {}
   for i = 1, math.min(n or 10, #list) do out[i] = list[i] end
   return out
end

function V642.key(key)
   return _keys[key]
end

function V642.arm(C)
   assert(type(C) == 'table', 'EffectManager class missing')
   assert(rawget(C, '_aoc_v642c') == nil, 'already installed')
   local orig = rawget(C, '_add_effect')
   local o, why = _owner(orig, PINS._add_effect)
   assert(o, '_add_effect drifted: ' .. tostring(why))
   assert(type(radiant.resources) == 'table' and type(radiant.resources.load_json) == 'function', 'resources.load_json missing')
   assert(_bind_clock(), '_host:get_realtime_us missing')
   rawset(C, '_aoc_v642c', true)
   V642._class = C
   C._add_effect = function(self, name, when, trigger_handler, args)
      _c.starts = _c.starts + 1
      local root0 = rawget(self, '_animation_root')
      local t0 = _clock()
      local effect = orig(self, name, when, trigger_handler, args)
      local us = _clock() - t0
      _c.returned = _c.returned + 1
      if not pcall(_note, self, effect, trigger_handler, args, us, root0) then _c.err = _c.err + 1 end
      return effect
   end
   return o
end

-- The live EffectManager class: radiant.effects keeps it in a local, and requiring the file again compiles a second
-- copy, so the class is read off a throwaway manager's metatable (the V-640 route); the throwaway is released and the
-- release confirmed.
local function _live_class()
   local e = radiant.entities.create_entity('stonehearth:object:transient')
   local ok, C = pcall(function()
      local mgr = radiant.effects.get_effect_mgr(e)
      local cls = getmetatable(mgr)
      assert(type(cls) == 'table' and cls.__index == cls and type(rawget(cls, '_add_effect')) == 'function', 'EffectManager class not reachable through the instance')
      return cls
   end)
   local released, why = pcall(radiant.entities.destroy_entity, e)
   if not released or (e.is_valid and e:is_valid()) then
      _c.err = _c.err + 1
      log:always('V642 throwaway transient entity %s not released: %s', tostring(e), tostring(why))
   end
   if not ok then error(C, 0) end
   return C
end
V642._live_class = _live_class

function V642.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v642_census', false) ~= true then
      log:always('PATCH v642_census SKIPPED (default off; census only)')
      return
   end
   local ok, err = pcall(function() V642.arm(_live_class()) end)
   log:always('PATCH v642_census %s', ok and 'INSTALLED (read-only: effect starts, key/generation, would-hit outcome, start wall time)'
      or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v642', _c) end)
   end
end

return V642
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 86c5d3ab
