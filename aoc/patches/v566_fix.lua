--[[
   V-566 lease-aware storage choice (default on; kill switch mods.aoc.v566_fix=false; SP only via lib.mp_gate).

   ACE's container step (find_reachable_storage_containing_best_entity_type_action.lua:61-97) rates a storage by the
   items in it that pass the item filter, without item leases. The next step, ACE's FindEntityTypeInStorage
   (monkey_patches/ace_find_entity_type_in_storage_action.lua:6-61), takes only an item this worker can lease and
   otherwise ends 'dead: no reservable matching items' with no rethink. Ottoman census (cells_fix_20261023_062123):
   540 of 5 791 storage thinks (9.3 %) picked a storage whose every match was leased, 73 % of them while another
   public storage held a leasable match.

   Fix. The step's per-think storage rating fn is composed (the storage filter fn, which stonehearth.ai caches for all
   workers, is left alone): the original rating runs unchanged, and a storage none of whose matching items this worker
   can lease (stonehearth.ai:can_acquire_ai_lease with the step's owner_player_id, as the next step tests; an item
   without a lease component has no holder and is not asked, so the test adds no component) rates 0.
   FindBestReachableEntityByType keeps its first candidate and replaces it only by a strictly higher rating, so any
   storage with a leasable match rated above 0 now wins; with none, a storage the next step also cannot use is picked
   once the finder is exhausted, as before. The gold-coin chain (description stonehearth:loot:gold) takes coins without
   an item lease and keeps the original rating.
   Receipt: one bounded `V566 DELIVERED #1` the first time, outside a cell, a storage is rated down.
]]

local MPGate = require 'lib.mp_gate'

local VF = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v566fix'))
local _installed = false
local _active = false
local _c = { thinks = 0, composed = 0, rated = 0, demoted = 0, kept = 0, gold = 0, unknown_shape = 0, delegated_mp = 0,
             faults = 0, delivered = 0 }
VF.counters = _c
VF._cell_active = false

local GOLD = 'stonehearth:loot:gold'

-- true when the storage holds a matching item this worker can lease, false when it holds none, nil when not a storage
function VF.has_leasable(storage_entity, item_filter, worker, owner)
   local sc = storage_entity:get_component('stonehearth:storage')
   if not sc then return nil end
   local found = false
   local ai = stonehearth.ai
   sc:eval_best_passing_item(item_filter, function(id, item)
      -- an item without a lease component has no lease holder; asking would add one to it (ai_service.lua:237)
      if item and item:is_valid() and (item:get_component('stonehearth:lease') == nil or ai:can_acquire_ai_lease(item, worker, owner)) then
         found = true
         return true
      end
   end)
   return found
end

local function _book_demote()
   _c.demoted = _c.demoted + 1
   if VF._cell_active or _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function()
      log:always('V566 DELIVERED #1 a storage whose matching items were all leased by others was rated below a usable one')
   end)
end

function VF.compose(rate, args)
   local item_filter, owner = args.filter_fn, args.owner_player_id
   return function(storage_entity, entity)
      local r = rate(storage_entity, entity)
      if not _active then return r end
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return r
      end
      _c.rated = _c.rated + 1
      local ok, leasable = pcall(VF.has_leasable, storage_entity, item_filter, entity, owner)
      if not ok then
         _c.faults = _c.faults + 1
         return r
      end
      if leasable == false and r ~= 0 then
         _book_demote()
         return 0
      end
      _c.kept = _c.kept + 1
      return r
   end
end

-- the original only calls ai:set_think_output; everything else on the proxy forwards to the real interface
local function _proxy(ai, args)
   return setmetatable({
      set_think_output = function(_, out)
         if type(out) == 'table' and type(out.storage_filter_fn) == 'function' and type(out.storage_rating_fn) == 'function' then
            local n = 0
            for _ in pairs(out) do n = n + 1 end
            if n == 2 then
               out.storage_rating_fn = VF.compose(out.storage_rating_fn, args)
               _c.composed = _c.composed + 1
            else
               _c.unknown_shape = _c.unknown_shape + 1
            end
         else
            _c.unknown_shape = _c.unknown_shape + 1
         end
         return ai:set_think_output(out)
      end,
   }, {
      __index = function(_, k)
         local v = ai[k]
         if type(v) == 'function' then
            return function(_, ...) return v(ai, ...) end
         end
         return v
      end,
   })
end

function VF._wrap(Action)
   local orig = Action.start_thinking
   rawset(Action, '_aoc_v566_fix', { original = orig })
   Action.start_thinking = function(self, ai, entity, args)
      if not _active or MPGate.latched() or type(args) ~= 'table' or args.description == GOLD then
         if _active and type(args) == 'table' and args.description == GOLD then _c.gold = _c.gold + 1 end
         return orig(self, ai, entity, args)
      end
      _c.thinks = _c.thinks + 1
      return orig(self, _proxy(ai, args), entity, args)
   end
end

local function _install()
   local F = radiant.mods.require('stonehearth.ai.actions.find_reachable_storage_containing_best_entity_type_action')
   assert(type(F) == 'table', 'container step factory missing')
   local Action = rawget(F, '_base_action')
   assert(type(Action) == 'table', '_base_action missing (compound form drifted)')
   assert(rawget(Action, '_aoc_v566_fix') == nil, 'already patched')
   local st = Action.start_thinking
   assert(type(st) == 'function', 'start_thinking missing')
   local d = debug.getinfo(st, 'S')
   local src = tostring(d.source):gsub('\\', '/'):lower()
   assert(src:find('find_reachable_storage_containing_best_entity_type_action.lua', 1, true) and d.linedefined == 89
      and d.lastlinedefined == 97, 'ACE container step drifted: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   assert(Action.does == 'stonehearth:find_reachable_storage_containing_best_entity_type', 'does drifted')
   assert(type(stonehearth.ai) == 'table' and type(stonehearth.ai.can_acquire_ai_lease) == 'function', 'can_acquire_ai_lease missing')
   VF._wrap(Action)
end

function VF.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v566_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v566_fix SKIPPED (ACE not present)')
      return
   end
   if radiant.util.get_config('v566_fix', true) == false then
      log:always('PATCH v566_fix SKIPPED (kill switch mods.aoc.v566_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if ok then _active = true end
   log:always('PATCH v566_fix %s', ok and 'INSTALLED (a storage whose matching items this worker cannot lease rates 0 in the container step; MP delegates to stock; kill switch mods.aoc.v566_fix=false)'
      or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v566f', _c) end)
      if radiant.util.get_config('v566_census', false) == true then
         radiant.set_realtime_interval('v566 fix sum', 60000, function()
            pcall(function()
               log:always('V566FIXSUM thinks=%d composed=%d rated=%d demoted=%d kept=%d gold=%d unknown_shape=%d mp=%d faults=%d',
                  _c.thinks, _c.composed, _c.rated, _c.demoted, _c.kept, _c.gold, _c.unknown_shape, _c.delegated_mp, _c.faults)
            end)
         end)
      end
   end
end

VF._set_active = function(on) _active = on == true end

return VF
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f09f51a8
