--[[
   V-1204 (gate v1204_fix, default on; kill switch false): a crafter whose finished item no storage takes drops it
   without first waiting 2 game minutes.

   A finished item leaves the workshop through one of two branches of stonehearth:drop_craftable: into a storage
   (priority 0.8; stonehearth:wait_for_closest_storage_space, then a path) or on the ground near the workshop
   (DropItemNearWorkshop, priority 0). The ground branch always waits `2m` of calendar time before it is ready
   (drop_item_near_workshop.lua:12-18, "to give the alternative async implementation time to find storage"): 1.08 s at
   speed 1, for every item. The storage branch's search is synchronous (ACE ace_wait_for_closest_storage_space.lua:7-83,
   the base game's :14-48) and gives no answer at all when no public storage takes the item; then there is nothing to
   wait for. Here the ground branch asks that same search, with a stand-in ai that only notes whether an answer came
   (the search uses its ai for nothing else), and is ready at once when none came; otherwise the base body's 2 minutes.
   Guard outside the pinned bodies; multiplayer latch first. Common in towns whose storage is full.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1204'))

local _installed = false
local _c = { calls = 0, none = 0, found = 0, faults = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

V.PIN_DROP = { 'stonehearth/ai/actions/crafting/drop_item_near_workshop.lua', 12, 18, 'b97f2bc4:436' }
V.PIN_SEARCH_ACE = { 'stonehearth_ace/monkey_patches/ace_wait_for_closest_storage_space.lua', 7, 83, '452619c1:2632' }
V.PIN_SEARCH_STOCK = { 'stonehearth/ai/actions/wait_for_closest_storage_space.lua', 14, 48, 'a1dac54f:1263' }

V._deps = {
   body_hash = function(fn) return require('patches.thought_icon_guard').body_hash(fn) end,
}

local function _pinned(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = V._deps.body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

-- true when the storage branch's own search finds no storage for the item (it calls set_think_output when it finds one)
function V._no_storage(search, entity, item)
   local answered = false
   local probe = { set_think_output = function() answered = true end }
   local ok = pcall(search, {}, probe, entity, { item = item })
   if not ok then
      _c.faults = _c.faults + 1
      return false
   end
   return not answered
end

function V.wrap(orig, search)
   return function(self, ai, entity, args)
      if not MPGate.latched() then
         _c.calls = _c.calls + 1
         if args and args.item and V._no_storage(search, entity, args.item) then
            _c.none = _c.none + 1
            if not V._cell_active and _c.delivered == 0 then
               _c.delivered = 1
               pcall(function() log:always('V1204 DELIVERED #1 a crafter whose item no storage takes put it down at once instead of waiting 2 game minutes') end)
            end
            ai:set_think_output()
            return
         end
         _c.found = _c.found + 1
      end
      return orig(self, ai, entity, args)
   end
end

-- C: the ground branch's class (the compound factory's _base_action); S: the storage search's live class
function V.install_on(C, S)
   assert(type(C) == 'table' and rawget(C, '_aoc_v1204') == nil, 'class missing or already patched')
   local orig = C.start_thinking
   local ok, why = _pinned(orig, V.PIN_DROP)
   assert(ok, 'DropItemNearWorkshop:start_thinking is not the pinned base body: ' .. tostring(why))
   local search = type(S) == 'table' and S.start_thinking or nil
   local which = 'ace'
   local oks, whys = _pinned(search, V.PIN_SEARCH_ACE)
   if not oks then
      which = 'stock'
      oks = _pinned(search, V.PIN_SEARCH_STOCK)
   end
   assert(oks, 'the storage search is neither the pinned ACE body nor the base body: ' .. tostring(whys))
   rawset(C, '_aoc_v1204', true)
   C.start_thinking = V.wrap(orig, search)
   return which
end

function V.state()
   local s = {}
   for k, v in pairs(_c) do s[k] = v end
   return s
end

function V._reset()
   _installed = false
   for k in pairs(_c) do _c[k] = 0 end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1204_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1204_fix', true) == false then
      log:always('PATCH v1204_fix SKIPPED (kill switch mods.aoc.v1204_fix=false)')
      return
   end
   local ok, which = pcall(function()
      local F = radiant.mods.require('stonehearth.ai.actions.crafting.drop_item_near_workshop')
      local C = type(F) == 'table' and (rawget(F, '_base_action') or F) or nil
      return V.install_on(C, radiant.mods.require('stonehearth.ai.actions.wait_for_closest_storage_space'))
   end)
   if ok then
      log:always('PATCH v1204_fix INSTALLED (a crafter whose item no storage takes puts it down at once instead of waiting 2 game minutes; search: %s)', tostring(which))
   else
      log:always('PATCH v1204_fix SKIPPED err=%s', tostring(which))
   end
   pcall(function() require('lib.perf_counters').register('v1204', _c) end)
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3927e421
