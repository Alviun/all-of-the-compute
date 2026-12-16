--[[
   V-1608 v1608_fix (default on; server, MPGate first; with and without ACE)

   The game's entities.apply_item_quality_bonus (radiant/modules/entities.lua:691-707) asserts at :696 when the bonus
   table of the type (stonehearth.constants.item_quality.bonuses: qualities 1-4, ACE [0, 0.6, 1.5, 4]) has no entry for
   the item's quality. An item of quality 5 in a save (probably from ACE's old pollination above the town's cap, fixed
   by V-1400 and ACE 0.9.6.22b) then raises from get_net_worth (:709-730) inside Inventory:activate
   (inventory.lua:115-128, at :122), so :126 never installs the inventory's listeners: a later destroyed item stays in
   the tracker and ACE's maintenance order reads it ("invalid reference in native get_id", ace_craft_order.lua:583;
   groups b0cde1b3 and 44c2f2ff, Codex G-1494).

   A numeric quality outside the table is read as the nearest quality the table has (above the highest: the highest;
   below the lowest: 1) and the game's own body computes the bonus. A quality the table has, a fraction inside its
   range, a type without a table and every other argument reach the body unchanged. The item is never rewritten.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1608'))

local _installed = false
local _c = { clamped = 0, mp = 0, faults = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

V.PIN = { 'radiant/modules/entities.lua', 691, 707, '924368c7:834' }

V._deps = {
   body_hash = function(fn) return require('patches.thought_icon_guard').body_hash(fn) end,
   bonuses = function()
      local k = stonehearth and stonehearth.constants and stonehearth.constants.item_quality
      return k and k.bonuses
   end,
}

local function _pinned(fn)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = V._deps.body_hash(fn)
   local p = V.PIN
   if src:sub(-#p[1]) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3] and h == p[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end
V._pinned = _pinned

-- the quality the body should read instead, or nil when the body gets the call as it is
function V.nearest(bonus_type, quality)
   if type(quality) ~= 'number' then return nil end
   local all = V._deps.bonuses()
   local t = type(all) == 'table' and all[bonus_type] or nil
   if type(t) ~= 'table' or t[quality] ~= nil then return nil end
   local n = #t
   if n < 1 then return nil end
   if quality > n then return n end
   if quality < 1 then return 1 end
   return nil
end

function V.wrap(orig)
   return function(bonus_type, value, quality, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(bonus_type, value, quality, ...)
      end
      local ok, q = pcall(V.nearest, bonus_type, quality)
      if not ok then
         _c.faults = _c.faults + 1
      elseif q ~= nil then
         _c.clamped = _c.clamped + 1
         if not V._cell_active and _c.delivered == 0 then
            _c.delivered = 1
            pcall(function()
               log:always('V1608 DELIVERED #1 an item of quality %s got the %s bonus of quality %d instead of the error at entities.lua:696',
                  tostring(quality), tostring(bonus_type), q)
            end)
         end
         return orig(bonus_type, value, q, ...)
      end
      return orig(bonus_type, value, quality, ...)
   end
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
      log:always('PATCH v1608_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1608_fix', true) == false then
      log:always('PATCH v1608_fix SKIPPED (kill switch mods.aoc.v1608_fix=false)')
      return
   end
   local ok, err = pcall(function()
      local E = radiant.entities
      assert(type(E) == 'table' and rawget(E, '_aoc_v1608') == nil, 'radiant.entities missing or already patched')
      local fine, why = _pinned(rawget(E, 'apply_item_quality_bonus'))
      assert(fine, 'apply_item_quality_bonus is not the pinned body: ' .. tostring(why))
      rawset(E, '_aoc_v1608', rawget(E, 'apply_item_quality_bonus'))
      E.apply_item_quality_bonus = V.wrap(rawget(E, 'apply_item_quality_bonus'))
   end)
   if ok then
      log:always('PATCH v1608_fix INSTALLED (an item quality outside the bonus table is read as the nearest quality the table has instead of the error)')
   else
      log:always('PATCH v1608_fix SKIPPED err=%s', tostring(err))
   end
   pcall(function() require('lib.perf_counters').register('v1608', _c) end)
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 38e88e97
