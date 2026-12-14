--[[
   V-353 S1 (G-1103/G-1108): the merchant's stall search. No body replica: every method runs the LIVE
   FindBestReachableEntityByType (release-949 class with ACE's monkey patch and, when installed, V-599's generation
   guards), looked up at call time on this instance. The only addition is args.accept_fn, the merchant's full
   query-local predicate (static stall filter + "free for this merchant"):
     - start_thinking hands the live body a proxy of the entity whose item finder wraps found_cb and opts.reappraise_cb
       so accept_fn runs FIRST: an occupied stall is rejected before the live consider can count it against
       max_items_to_examine, rate it or make it a result; the same opts table is passed through (V-599 keys its
       private registration capability on it);
     - start checks accept_fn on the result before the live start (which re-checks the static filter and the world).
   args.filter_fn is the merchant-independent static filter that keys the native search. Rating, order, leases, the
   delayed start, result/clear semantics and teardown are the live ones. Only the AOC V-353 module points WorkAtStall's
   first step at this activity, and only while mods.aoc.v353_fix is on; with accept_fn always true this action is the
   live finder step for step.
]]

local Entity = _radiant.om.Entity
local FindBestFreeStall = radiant.class()

FindBestFreeStall.name = 'aoc find best free stall'
FindBestFreeStall.does = 'aoc:find_best_free_stall'
FindBestFreeStall.args = {
   filter_fn = 'function',             -- static stall filter: keys the native search and its spatial cache
   accept_fn = 'function',             -- full query-local predicate, checked before budget/result and at start
   rating_fn = {
      type = 'function',
      default = stonehearth.ai.NIL,
   },
   description = 'string',
   ignore_leases = {
      default = false,
      type = 'boolean'
   },
   max_items_to_examine = {
      default = 200,
      type = 'number'
   },
   owner_player_id = {
      type = 'string',
      default = stonehearth.ai.NIL,
   },
}
FindBestFreeStall.think_output = {
   item = Entity,
   rating = 'number',                  -- ACE's live _set_result publishes the rating too
}
FindBestFreeStall.priority = {0, 1}

local FB_PATH = 'stonehearth.ai.actions.find_best_reachable_entity_by_type'
local _fb = nil
local function FB()
   if _fb == nil then _fb = radiant.mods.require(FB_PATH) end
   return _fb
end

-- tag names the delivery path for the cell's event log; the stock predicate takes one argument and ignores it
local function _guard(accept, cb, tag)
   return function(item, ...)
      if not accept(item, tag) then
         return false
      end
      return cb(item, ...)
   end
end

local function _forward(target)
   return function(_, k)
      local v = target[k]
      if type(v) == 'function' then
         return function(_, ...) return v(target, ...) end
      end
      return v
   end
end

local function _finder_proxy(ifc, accept)
   return setmetatable({
      find_reachable_entity_type = function(_, location, filter_fn, found_cb, opts)
         if type(opts) == 'table' and opts.reappraise_cb ~= nil then
            opts.reappraise_cb = _guard(accept, opts.reappraise_cb, 'reappraise')
         end
         return ifc:find_reachable_entity_type(location, filter_fn, _guard(accept, found_cb, 'found'), opts)
      end,
   }, { __index = _forward(ifc) })
end

local function _entity_proxy(entity, accept)
   return setmetatable({
      add_component = function(_, name, ...)
         local c = entity:add_component(name, ...)
         if name == 'stonehearth:item_finder' then
            return _finder_proxy(c, accept)
         end
         return c
      end,
   }, { __index = _forward(entity) })
end

function FindBestFreeStall:start_thinking(ai, entity, args)
   assert(args.accept_fn)
   return FB().start_thinking(self, ai, _entity_proxy(entity, args.accept_fn), args)
end

function FindBestFreeStall:stop_thinking(ai, entity, args)
   return FB().stop_thinking(self, ai, entity, args)
end

function FindBestFreeStall:start(ai, entity, args)
   if radiant.entities.exists(self._result) and not args.accept_fn(self._result, 'start') then
      ai:abort(string.format('destination %s is no longer free at start. filter description: %s', tostring(self._result), tostring(self._description)))
      return
   end
   return FB().start(self, ai, entity, args)
end

function FindBestFreeStall:stop(ai, entity, args)
   return FB().stop(self, ai, entity, args)
end

function FindBestFreeStall:_set_result(item, rating, args, entity)
   return FB()._set_result(self, item, rating, args, entity)
end

return FindBestFreeStall
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file fc1147c6
