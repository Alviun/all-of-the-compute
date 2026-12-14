--[[
   V-556 (blue contract 2026-09-11 G913, research/BLUE20_ROUND4_ROOT_2026-09-11.json entries[V-556]; default ON since
   its fix/control cells 2026-10-08, kill switch mods.aoc.v556_fix=false; SP-only via lib.mp_gate): the Empathetic trait script
   (data/traits/empathetic/empathetic_trait.lua) follows its citizen's player id (:15-21), but
   _create_town_happiness_trace (:57-72) only acts on a nonempty id. PopulationFaction:remove_citizen
   (population_faction.lua:598-602) sets the owner to '' and leaves the entity alive, so the trait keeps town A's score
   trace and _score_data: every later A score update still compares the ownerless citizen with A's median (:74-110)
   and adds or keeps an empathetic thought. An ownerless activation (also a load of such a citizen) has no score data,
   and its first _update_thoughts indexes a nil median (:75-76).

   Fix: wrappers on the live class's _create_town_happiness_trace, _update_thoughts and effective destroy slot,
   installed together after every pin passed:
     - every owner change first invalidates the bound owner and clears _score_data
     - nonempty: the captured stock create runs under a binding fence (a synchronous callback no-ops); the owner is
       bound only after it returned and only if the entity still has that owner; one update follows
     - empty: only the current town trace is retired, its field cleared only after its destroy returned; the trait's
       own _remove_empathetic_thoughts runs either way; a failed destroy keeps the handle and propagates
     - _update_thoughts no-ops on a destroyed controller or invalid entity, inside a binding fence or its own cleanup;
       an empty or unbound owner gets the trait's own helper; missing thought descriptors or a nil median return; a
       bound, matching owner runs the captured stock body unchanged (A/B ties, threshold and deltas)
     - destroy marks the controller dead and invalidates the binding before the original cleanup
   Controllers of another class, without an entity, with non-table thought descriptors, or never seen by the create
   wrapper (activated before the install) run the originals. MPGate.latched() first -> the captured originals.
   State is transient (weak-keyed tables); nothing is saved.

   Receipt: one bounded `V556 DELIVERED #1` the first time a real (non-cell) controller retired a live town trace for
   an empty owner (stock keeps it), or updated with an empty owner before any binding (stock indexes the nil median).
   Controllers under V556._cell_active, whose entity id is in V556.cell_ids or whose saved variables carry
   _aoc_v556_cell (a cell fixture that survived a save/load) book cell counters.
]]

local MPGate = require 'lib.mp_gate'

local V556 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v556'))
local _installed = false
local _c = { binds = 0, bind_faults = 0, bind_moved = 0, retired = 0, retire_faults = 0, empty_noop = 0,
             empty_updates = 0, stale_owner = 0, cleanups = 0, cleanup_faults = 0, unbound = 0, updates = 0,
             fenced = 0, reentrant_noop = 0, dead_noop = 0, undefined = 0, nil_median = 0, destroys = 0,
             foreign_stock = 0, delegated_mp = 0, cell_retired = 0, cell_unbound = 0, delivered = 0 }
V556.counters = _c
V556._cell_active = false
V556.cell_ids = {}   -- entity ids a cell created: their later outcomes stay cell-booked
V556.orig = {}

local CLASS = 'stonehearth.data.traits.empathetic.empathetic_trait'
local ET = 'data/traits/empathetic/empathetic_trait.lua'
local PINS = {
   create = { ET, 8, 11, '63804120:184' },
   activate = { ET, 13, 34, '00bf203f:1416' },
   post_activate = { ET, 36, 38, 'c86ece6e:107' },
   destroy = { ET, 40, 55, '9eed12d0:385' },
   create_trace = { ET, 57, 72, '44851c68:680' },
   update_thoughts = { ET, 74, 110, 'fbe78512:1237' },
   remove_thoughts = { ET, 112, 115, '1ba7e32d:349' },
}
V556.PINS = PINS

-- live class and the captured thought helper, bound at install
local _C, _old_remove = nil, nil
-- per script controller (weak keys: the controller owns its lifetime)
local _seen = setmetatable({}, { __mode = 'k' })      -- passed through the create wrapper at least once
local _bound = setmetatable({}, { __mode = 'k' })     -- committed owner of the current binding
local _ever = setmetatable({}, { __mode = 'k' })      -- had a binding (or a booked unbound update) this session
local _binding = setmetatable({}, { __mode = 'k' })   -- fence around the captured stock create
local _own = setmetatable({}, { __mode = 'k' })       -- update called from the empty branch of the create wrapper
local _clearing = setmetatable({}, { __mode = 'k' })  -- the trait's own thought removal is running
local _dead = setmetatable({}, { __mode = 'k' })

function V556.body_hash(fn)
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
   local h, why = V556.body_hash(fn)
   assert(h == p[4], name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. p[4])
end

-- unclasslib keeps a user destroy as raw __user_destroy behind its dispatcher; radiant.class keeps it raw as destroy
local function _destroy_slot(C)
   return type(rawget(C, '__user_destroy')) == 'function' and '__user_destroy' or 'destroy'
end

local function _admitted(self)
   if type(self) ~= 'table' or not rawequal(self.__class, _C) then return false end
   local sv = self._sv
   if type(sv) ~= 'table' or sv._entity == nil then return false end
   local h, s = self._happy_thought, self._sad_thought
   return (h == nil or type(h) == 'table') and (s == nil or type(s) == 'table')
end

-- current owner, alive
local function _owner(self)
   local e = self._sv._entity
   local ok, pid = pcall(function()
      if not e:is_valid() then return false end
      return radiant.entities.get_player_id(e)
   end)
   if not ok or pid == false then return nil, false end
   return pid, true
end

local function _is_cell(self)
   if V556._cell_active then return true end
   local sv = self._sv
   if type(sv) == 'table' and sv._aoc_v556_cell == true then return true end
   local ok, id = pcall(function() return sv._entity:get_id() end)
   return ok and id ~= nil and V556.cell_ids[id] == true
end

local function _thoughts(self)
   local out = '?'
   pcall(function()
      local e = self._sv._entity
      out = string.format('happy=%d sad=%d', radiant.entities.has_thought(e, self._happy_thought.thought_key) and 1 or 0,
         radiant.entities.has_thought(e, self._sad_thought.thought_key) and 1 or 0)
   end)
   return out
end

local function _deliver(kind, self, detail, before)
   if _c.delivered ~= 0 then return end
   _c.delivered = 1
   log:always('V556 DELIVERED #1 %s %s %s; empathetic thoughts %s -> %s', kind, tostring(self._sv._entity), detail,
      tostring(before), _thoughts(self))
end

-- empty or unbound owner: no town comparison; the trait's own helper removes its two thoughts
local function _ownerless(self, owner)
   local empty = owner == nil or owner == ''
   if empty then _c.empty_updates = _c.empty_updates + 1 else _c.stale_owner = _c.stale_owner + 1 end
   if self._happy_thought == nil or self._sad_thought == nil then
      _c.undefined = _c.undefined + 1
      return
   end
   -- an empty owner that never had a binding: the shipped body indexes the nil median here
   local unbound = empty and not _ever[self] and not _own[self] and self._score_data == nil
   local cell = unbound and _is_cell(self)
   local before = (unbound and not cell and _c.delivered == 0) and _thoughts(self) or nil
   _clearing[self] = true
   local ok, err = pcall(_old_remove, self)
   _clearing[self] = nil
   if not ok then
      _c.cleanup_faults = _c.cleanup_faults + 1
      error(err, 0)
   end
   _c.cleanups = _c.cleanups + 1
   if unbound then
      _ever[self] = true
      if cell then
         _c.cell_unbound = _c.cell_unbound + 1
      else
         _c.unbound = _c.unbound + 1
         if before then _deliver('unbound', self, 'updated with an empty owner and no town binding (the shipped body indexes a nil median)', before) end
      end
   end
end

local function _wrap(C, dslot)
   local old_create = rawget(C, '_create_town_happiness_trace')
   local old_update = rawget(C, '_update_thoughts')
   local old_destroy = rawget(C, dslot)
   _old_remove = rawget(C, '_remove_empathetic_thoughts')
   V556.orig._create_town_happiness_trace, V556.orig._update_thoughts, V556.orig.destroy = old_create, old_update, old_destroy

   rawset(C, '_create_town_happiness_trace', function(self, player_id, ...)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old_create(self, player_id, ...)
      end
      -- admitted at its activation call (activate :21 runs before the mood listener exists at :23); a controller
      -- activated before the install keeps the shipped body in its mood listener and stays stock
      if not _admitted(self) or (not _seen[self] and self._mood_listener ~= nil) then
         _c.foreign_stock = _c.foreign_stock + 1
         return old_create(self, player_id, ...)
      end
      if _dead[self] then
         _c.dead_noop = _c.dead_noop + 1
         return
      end
      _seen[self] = true
      _bound[self] = nil
      self._score_data = nil
      if player_id ~= nil and player_id ~= '' then
         _binding[self] = true
         local ok, err = pcall(old_create, self, player_id, ...)
         _binding[self] = nil
         if not ok then
            self._score_data = nil
            _c.bind_faults = _c.bind_faults + 1
            error(err, 0)
         end
         _c.binds = _c.binds + 1
         if _owner(self) == player_id then
            _bound[self] = player_id
            _ever[self] = true
         else
            _c.bind_moved = _c.bind_moved + 1
         end
         self:_update_thoughts()
         return
      end
      local h = self._town_happiness_trace
      local cell = h ~= nil and _is_cell(self)
      local before = (h ~= nil and not cell and _c.delivered == 0) and _thoughts(self) or nil
      local ok, err = true, nil
      if h ~= nil then
         ok, err = pcall(function() h:destroy() end)
         if ok then self._town_happiness_trace = nil end
         _ever[self] = true
      end
      _own[self] = true
      local ok2, err2 = pcall(self._update_thoughts, self)
      _own[self] = nil
      if not ok then
         _c.retire_faults = _c.retire_faults + 1
         error(err, 0)
      end
      if h == nil then
         _c.empty_noop = _c.empty_noop + 1
      elseif cell then
         _c.cell_retired = _c.cell_retired + 1
      else
         _c.retired = _c.retired + 1
      end
      if not ok2 then error(err2, 0) end
      if before then _deliver('retired', self, 'left its town for an empty owner: the old town trace is retired and its score data cleared', before) end
   end)

   rawset(C, '_update_thoughts', function(self, ...)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old_update(self, ...)
      end
      if not _seen[self] or not _admitted(self) then
         _c.foreign_stock = _c.foreign_stock + 1
         return old_update(self, ...)
      end
      if _dead[self] then
         _c.dead_noop = _c.dead_noop + 1
         return
      end
      if _binding[self] then
         _c.fenced = _c.fenced + 1
         return
      end
      if _clearing[self] then
         _c.reentrant_noop = _c.reentrant_noop + 1
         return
      end
      local owner, alive = _owner(self)
      if not alive then
         _c.dead_noop = _c.dead_noop + 1
         return
      end
      if owner == nil or owner == '' or owner ~= _bound[self] then
         return _ownerless(self, owner)
      end
      if self._happy_thought == nil or self._sad_thought == nil then
         _c.undefined = _c.undefined + 1
         return
      end
      local sd = self._score_data
      if type(sd) ~= 'table' or sd.median == nil then
         _c.nil_median = _c.nil_median + 1
         return
      end
      _c.updates = _c.updates + 1
      return old_update(self, ...)
   end)

   rawset(C, dslot, function(self, ...)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old_destroy(self, ...)
      end
      if _seen[self] and _admitted(self) then
         _dead[self] = true
         _bound[self] = nil
         self._score_data = nil
         _c.destroys = _c.destroys + 1
      else
         _c.foreign_stock = _c.foreign_stock + 1
      end
      return old_destroy(self, ...)
   end)
end

local function _install()
   local C = radiant.mods.require(CLASS)
   assert(type(C) == 'table', 'EmpatheticTrait class missing')
   assert(rawget(C, '_aoc_v556') == nil, 'already patched')
   assert(rawequal(rawget(C, '__class'), C), 'class identity missing')
   local dslot = _destroy_slot(C)
   assert(type(C.destroy) == 'function', 'destroy dispatcher missing')
   _pin(rawget(C, 'create'), 'create')
   _pin(rawget(C, 'activate'), 'activate')
   _pin(rawget(C, 'post_activate'), 'post_activate')
   _pin(rawget(C, dslot), 'destroy')
   _pin(rawget(C, '_create_town_happiness_trace'), 'create_trace')
   _pin(rawget(C, '_update_thoughts'), 'update_thoughts')
   _pin(rawget(C, '_remove_empathetic_thoughts'), 'remove_thoughts')
   _C = C
   rawset(C, '_aoc_v556', true)
   _wrap(C, dslot)
end

function V556.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v556_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   -- Default ON since 2026-10-08 (C-720: fix 13/0 cells_fix_20261008_070102, control 13/0 cells_control_20261008_072411);
   -- any explicit value other than true is the kill switch.
   local flag = radiant.util.get_config('v556_fix', nil)
   if flag ~= nil and flag ~= true then
      log:always('PATCH v556_fix SKIPPED (kill switch mods.aoc.v556_fix=%s)', tostring(flag))
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v556_fix SKIPPED (ACE not present)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v556_fix %s', ok and 'INSTALLED (Empathetic retires the old town trace and score data for an empty owner and binds a new town only after its create returned; MP delegates to stock)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v556', _c) end)
   end
end

return V556
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9ba40e71
