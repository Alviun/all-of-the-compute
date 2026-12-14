--[[
   V-1599 Player toggle eat_spoiling_food_first, "Eat food that spoils first" (Codex G-1455, Alviun's order 2026-12-14;
   default ON on his word «ska va på by default om testerna visar att dem borde det»; off is ACE's choice; kill switch
   mods.aoc.v1599_fix=false; server; ACE only; MPGate first).

   A hearthling that eats from storage first picks the storage (find_reachable_storage_containing_best_entity_type),
   then ACE's FindEntityTypeInStorage (monkey_patches/ace_find_entity_type_in_storage_action.lua:6-61) takes the first
   item with the best food rating (ace_eating_lib.lua:42-128, which knows nothing of shelf life) and stops at the
   rating 1; the storage walks its cache in table order (ace_storage_component.lua:401-440). Two equal portions of the
   same dish are taken in that order, whichever spoils first.

   Fix, with the toggle on (the default): EatingLib.make_food_rater's raters are remembered (weak keys). A FindEntityTypeInStorage
   think whose rating_fn is such a rater gets a pass-through of its ai whose set_think_output looks once more through
   the same storage (eval_best_passing_item with the step's own filter, the walk ACE just made) for another portion of
   the same uri and item quality with the same rating, that this worker may take as ACE's step does (not
   self-reserved, can_acquire_ai_lease with the step's owner), and with less decay left (food_decay_service's value
   for its id; the same uri in the same storage decays at the same rate, ace food_decay_service.lua:241-273). The one
   with the least decay left replaces ACE's pick; equal, unknown or missing decay keeps ACE's pick. The storage, the
   path to it, the rating, preferences, intolerances and reservations are ACE's. No other search is touched: a think
   without a food rater, the toggle off or multiplayer runs ACE's step as it is.
   Installed after V-1048, whose wrapper on the same start_thinking is pinned to ACE's body; V-1048's retry calls the
   body with the pass-through it was given, so a retried food search is judged the same way.
   Counters: thinks, swapped, kept, no_decay, candidates (extra portions looked at), us / us_max (time of the look).
   Receipt: one bounded `V1599 DELIVERED #1` at the first portion taken in place of a fresher one, never in a cell.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1599'))

local CLASS = 'stonehearth.ai.actions.find_entity_type_in_storage_action'
local LIB = 'stonehearth.ai.lib.eating_lib'

local _installed, _wrapped = false, false
local _raters = setmetatable({}, { __mode = 'k' })
local _c = { raters = 0, thinks = 0, swapped = 0, kept = 0, no_decay = 0, candidates = 0, us = 0, us_max = 0, mp = 0,
             off = 0, faults = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V._raters = _raters

V.enabled = function() return radiant.util.get_global_config('mods.aoc.eat_spoiling_food_first', true) ~= false end

local function _now_us()
   local h = rawget(_G, '_host')
   if h and h.get_realtime_us then return h:get_realtime_us() end
   return radiant.get_realtime() * 1e6
end

local function _decay(id)
   local fd = stonehearth.food_decay
   local t = fd and fd._sv and fd._sv._decaying_food
   local d = t and t[id]
   if d and type(d.decay) == 'number' then return d.decay end
   return nil
end

local function _quality(e)
   local q = e:get_component('stonehearth:item_quality')
   return q and q:get_quality() or 1
end

-- another portion in the step's storage to take instead of ACE's pick, or nil to keep it
function V.pick(ai, entity, args, item)
   if not (item and item:is_valid()) then return nil end
   local best_decay = _decay(item:get_id())
   if not best_decay then
      _c.no_decay = _c.no_decay + 1
      return nil
   end
   local storage = args.storage
   local sc = storage and storage:is_valid() and storage:get_component('stonehearth:storage')
   if not (sc and sc.eval_best_passing_item) then return nil end
   local loc = radiant.entities.get_world_grid_location(storage)
   local uri, q0 = item:get_uri(), _quality(item)
   local rate = args.rating_fn
   local r0 = rate(item, entity, nil, loc)
   local self_reserved = args.ignore_reserved_from_self and ai.CURRENT and ai.CURRENT.self_reserved
   local ai_service = stonehearth.ai
   local best = nil
   sc:eval_best_passing_item(args.filter_fn, function(id, it)
      if it ~= item and it:is_valid() and it:get_uri() == uri then
         _c.candidates = _c.candidates + 1
         local d = _decay(id)
         if d and d < best_decay
            and not (self_reserved and self_reserved[id] ~= nil)
            and _quality(it) == q0
            and ai_service:can_acquire_ai_lease(it, entity, args.owner_player_id)
            and rate(it, entity, nil, loc) == r0 then
            best, best_decay = it, d
         end
      end
   end)
   return best
end

local function _receipt(from, to)
   if V._cell_active or _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function()
      log:always('V1599 DELIVERED #1 a hearthling took the equal portion that spoils first (decay %s left instead of %s)',
                 tostring(_decay(to:get_id())), tostring(_decay(from:get_id())))
   end)
end

-- the step's ai with set_think_output judged by V.pick; every other member is the ai's own
function V._proxy(ai, entity, args)
   local p = {}
   setmetatable(p, { __index = function(t, k)
      local v = ai[k]
      if type(v) == 'function' then
         local f = function(self, ...)
            if self == t then return v(ai, ...) end
            return v(self, ...)
         end
         rawset(t, k, f)
         return f
      end
      return v
   end })
   p.set_think_output = function(_, out)
      local item = type(out) == 'table' and out.item or nil
      local alt = nil
      if item then
         local t0 = _now_us()
         local ok, r = pcall(V.pick, ai, entity, args, item)
         local dt = _now_us() - t0
         _c.us = _c.us + dt
         if dt > _c.us_max then _c.us_max = dt end
         if ok then alt = r else _c.faults = _c.faults + 1 end
         if alt then
            _c.swapped = _c.swapped + 1
            _receipt(item, alt)
            out = { item = alt }
         else
            _c.kept = _c.kept + 1
         end
      end
      return ai:set_think_output(out)
   end
   return p
end

function V._wrap(start)
   return function(self, ai, entity, args)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return start(self, ai, entity, args)
      end
      local rf = args and args.rating_fn
      if not (rf and _raters[rf]) then
         return start(self, ai, entity, args)
      end
      if not V.enabled() then
         _c.off = _c.off + 1
         return start(self, ai, entity, args)
      end
      _c.thinks = _c.thinks + 1
      return start(self, V._proxy(ai, entity, args), entity, args)
   end
end

function V._wrap_rater(make)
   return function(...)
      local fn = make(...)
      if type(fn) == 'function' then
         _raters[fn] = true
         _c.raters = _c.raters + 1
      end
      return fn
   end
end

function V._install(C, EL)
   assert(type(C) == 'table' and C.does == 'stonehearth:find_entity_type_in_storage', 'FindEntityTypeInStorage missing')
   assert(type(C.start_thinking) == 'function', 'start_thinking missing')
   assert(type(EL) == 'table' and type(EL.make_food_rater) == 'function', 'EatingLib.make_food_rater missing')
   assert(rawget(C, '_aoc_v1599') == nil, 'already patched')
   C._aoc_v1599 = true
   C.start_thinking = V._wrap(C.start_thinking)
   EL.make_food_rater = V._wrap_rater(EL.make_food_rater)
end

function V.state()
   local out = { installed = _wrapped and 1 or 0, enabled = V.enabled() and 1 or 0 }
   for k, v in pairs(_c) do out[k] = v end
   return out
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1599_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1599_fix', true) == false then
      log:always('PATCH v1599_fix SKIPPED (kill switch mods.aoc.v1599_fix=false)')
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.require(CLASS), radiant.mods.require(LIB)) end)
   _wrapped = ok
   if ok then pcall(function() require('lib.perf_counters').register('v1599', _c) end) end
   log:always('PATCH v1599_fix %s', ok and ('INSTALLED (eat_spoiling_food_first=' .. tostring(V.enabled())
      .. ': among equal portions in the chosen storage the one that spoils first; MP keeps ACE)')
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 57f32fc5
