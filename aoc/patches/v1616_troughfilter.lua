--[[
   V-1616 (CPU/AI; default on, kill switch mods.aoc.v1616_fix=false; server).

   Every time a pasture trough empties, ACE makes its feed task with a new filter function
   (pasture_item_component.lua:6-18 make_feed_filter_fn, called at :66 in _create_restock_tasks). The AI service keys
   its spatial and fast-call caches on the function (stock ai_service.lua:568-583, 632-642) and never drops them, so
   each emptying builds a fresh spatial cache, and the engine fills it by asking the new filter about the town's items.
   Census cells_fix_20261217_071811 (Rhekholm, speed 4, 42 game hours): 18 new filters, each called about 28 000 times,
   almost all at once: about 40 ms of server work per emptying, 8 emptyings per game day.

   Fix: a wrapper on the live Town.create_task_for_group touches only ACE's trough feed task. When the same trough
   asks again with the same feed material and the same owner, the task gets the filter ACE made for it last time:
   ACE's own closure over the same two values, so it answers every item as the new one would, and the caches it keys
   already exist. A trough that asks with another material or owner, a material that is not a string, an unknown
   shape or an MP latch keeps the new filter. ACE destroys the trough's old task before it makes the next one
   (_create_restock_tasks :54), so two tasks never share a filter; troughs never share one with each other.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1616'))

V.FEED = 'stonehearth_ace:feed_pasture_trough'
V.PIN = { 'stonehearth_ace/components/pasture_item/pasture_item_component.lua', 53, 83, '04df2cbc:1418' }
V.MAX = 512

local _installed, _on = false, false
local _by = {}         -- trough id -> { material, owner, fn }
local _n = 0
local _c = { fresh = 0, reused = 0, changed = 0, other_shape = 0, mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

local function _matches(fn)
   local p = V.PIN
   if type(fn) ~= 'function' then return false end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower()
   local cut = #src - #p[1]
   if src:sub(-#p[1]) ~= p[1] or (cut > 0 and src:sub(cut, cut) ~= '/') then return false end
   if d.linedefined ~= p[2] or d.lastlinedefined ~= p[3] then return false end
   return require('patches.v691_qualityoptout').body_hash(fn) == p[4]
end
V._matches = _matches

-- The filter for this task: the one made last time for the same trough, material and owner, or the new one.
-- The two values are read the way ACE read them a moment earlier (_create_restock_tasks :58, :66).
function V.choose(args)
   local fn, trough, pasture = args.feed_filter_fn, args.trough, args.pasture
   if type(fn) ~= 'function' or not (trough and trough:is_valid()) or not (pasture and pasture:is_valid()) then
      _c.other_shape = _c.other_shape + 1
      return fn
   end
   local sp = pasture:get_component('stonehearth:shepherd_pasture')
   if sp == nil then
      _c.other_shape = _c.other_shape + 1
      return fn
   end
   local material = sp:get_animal_feed_material()
   local owner = trough:get_player_id()
   if type(material) ~= 'string' or type(owner) ~= 'string' then
      _c.other_shape = _c.other_shape + 1
      return fn
   end
   local id = trough:get_id()
   local e = _by[id]
   if e and e.material == material and e.owner == owner then
      _c.reused = _c.reused + 1
      if _c.delivered == 0 and not V._cell_active then
         _c.delivered = 1
         pcall(function() log:always('V1616 DELIVERED #1 an emptied trough asked for feed with the filter it had before (no new search cache)') end)
      end
      return e.fn
   end
   if e then _c.changed = _c.changed + 1 else
      if _n >= V.MAX then _by, _n = {}, 0 end
      _n = _n + 1
   end
   _by[id] = { material = material, owner = owner, fn = fn }
   _c.fresh = _c.fresh + 1
   return fn
end

local function _wrap(orig)
   return function(self, group, action, args, ...)
      if action == V.FEED and _on and type(args) == 'table' then
         if MPGate.latched() then
            _c.mp = _c.mp + 1
         else
            local ok, fn = pcall(V.choose, args)
            if ok and fn ~= nil then args.feed_filter_fn = fn end
         end
      end
      return orig(self, group, action, args, ...)
   end
end
V._wrap = _wrap

local function _install()
   local PIC = radiant.mods.require('stonehearth_ace.components.pasture_item.pasture_item_component')
   assert(type(PIC) == 'table' and _matches(rawget(PIC, '_create_restock_tasks')), 'ACE _create_restock_tasks drifted or wrapped')
   local Town = radiant.mods.require('stonehearth.services.server.town.town')
   assert(type(Town) == 'table', 'Town class missing')
   local orig = rawget(Town, 'create_task_for_group')
   assert(type(orig) == 'function', 'Town.create_task_for_group missing')
   rawset(Town, 'create_task_for_group', _wrap(orig))
   V._orig = orig
   _on = true
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1616_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1616_fix', true) == false then
      log:always('PATCH v1616_fix SKIPPED (kill switch mods.aoc.v1616_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      _on = false
      log:always('PATCH v1616_fix SKIPPED err=%s', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v1616', _c) end)
   log:always('PATCH v1616_fix INSTALLED (an emptied trough asking again with the same feed material and owner gets the feed filter ACE made for it before, so no new search cache is built; MP keeps the new one)')
end

function V.on() return _on end

function V._reset()
   _installed, _on, _by, _n = false, false, {}, 0
   for k in pairs(_c) do _c[k] = 0 end
   V._cell_active = false
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e13b5f76
