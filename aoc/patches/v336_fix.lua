--[[
   V336FIX -- placement-tag filter-key separation (V-336). ACE's tagged
   placement action registers its pickup closure under EXACTLY the
   untagged action's namespace+key (place_item_type_tag_on_structure.lua
   :150-154 vs place_item_type_on_structure_2.lua:144-148) although the
   tagged closure additionally enforces _required_placement_tag.
   AiService:filter_from_key returns the FIRST registered closure for a
   key (ai_service.lua:548-562), so whichever action registers first
   controls later tagged/untagged/other-tag pickups (259 live
   collisions verified, C-276).

   Fix (gate v336_fix, default OFF): wrap the tag action's
   _try_next_entry (:120-188) so that DURING the call,
   filter_from_key appends ':tag=<placement_tag>' to pickup keys
   (':p' suffix) in the shared namespace. The ghost key (':g') is
   left shared -- its closure carries no tag semantics (:156-160).
   Closure bodies are untouched; only the registry key stops
   colliding. The swap is synchronous and restored in all paths.

   Cell (gate v336_cell): registry-level arms on the live AiService
   with unique probe keys -- scoped separation, tag-to-tag separation,
   ghost sharing, and the stock-collision must-alarm arm (54-regeln).
]]

local V336F = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v336f'))

local _installed = false
local _c = { scoped_calls = 0, keys_tagged = 0 }
V336F.counters = _c

local NS = 'stonehearth:place_item_type_on_structure'

-- Run fn with filter_from_key key-tagging active for `tag`.
function V336F._scoped(tag, fn)
   local ai = stonehearth.ai
   local old = ai.filter_from_key
   ai.filter_from_key = function(self, namespace, filter_key, ...)
      if namespace == NS and type(filter_key) == 'string'
            and filter_key:sub(-2) == ':p' and tag ~= nil then
         _c.keys_tagged = _c.keys_tagged + 1
         filter_key = filter_key .. ':tag=' .. tostring(tag)
      end
      return old(self, namespace, filter_key, ...)
   end
   local ok, err = pcall(fn)
   ai.filter_from_key = old
   if not ok then
      error(err, 0)
   end
end

-- Transactional install body (V-302 adoption).
function V336F.txn_body(t)
   local PT
   t:preflight(function()
      -- The module returns a compound action; the inner class is
      -- _base_action (V-113 precedent; mega6 lesson: the wrapper
      -- itself has no _try_next_entry).
      local CA = radiant.mods.require('stonehearth_ace.ai.actions.place_item_type_tag_on_structure')
      PT = (type(CA) == 'table' and CA._base_action) or CA
      assert(type(PT) == 'table', 'PlaceItemTypeTagOnStructure saknas')
      assert(type(PT._try_next_entry) == 'function', '_try_next_entry saknas')
      local d = debug.getinfo(PT._try_next_entry, 'S')
      assert(d.short_src:find('place_item_type_tag_on_structure', 1, true)
         and d.linedefined == 120 and d.lastlinedefined == 188,
         '_try_next_entry okand kropp: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined))
      -- Accept vanilla or a composed AOC diagnostics wrapper (v323_prof).
      local ds = debug.getinfo(stonehearth.ai.filter_from_key, 'S')
      assert((ds.short_src:find('ai_service', 1, true) and ds.linedefined == 548)
         or ds.short_src:find('aoc/patches/', 1, true),
         'filter_from_key okand agare: ' .. tostring(ds.short_src) .. ':' .. tostring(ds.linedefined))
      assert(rawget(PT, '_sperf_v336_old_try') == nil, 'already patched')
   end)

   local old_try = PT._try_next_entry
   t:mut(PT, '_sperf_v336_old_try', old_try)
   t:fault('after_sentinel')
   t:mut(PT, '_try_next_entry', function(self, ai, entity)
      _c.scoped_calls = _c.scoped_calls + 1
      local r
      V336F._scoped(self._required_placement_tag, function()
         r = self:_sperf_v336_old_try(ai, entity)
      end)
      return r
   end)
   t:fault('after_try')
   t:commit()
end

local function _install_fix()
   local TXN = require 'lib.txn_install'
   local ok, err = TXN.run('v336_fix', V336F.txn_body)
   if not ok then
      error(err, 0)
   end
end

pcall(function()
   require('lib.txn_registry').add{
      name = 'v336_fix',
      body = V336F.txn_body,
      faults = { 'after_sentinel', 'after_try' },
      is_stock = function()
         local CA = radiant.mods.require('stonehearth_ace.ai.actions.place_item_type_tag_on_structure')
         local PT = (type(CA) == 'table' and CA._base_action) or CA
         return rawget(PT, '_sperf_v336_old_try') == nil
            and debug.getinfo(PT._try_next_entry, 'S').linedefined == 120
      end,
      is_installed = function()
         local CA = radiant.mods.require('stonehearth_ace.ai.actions.place_item_type_tag_on_structure')
         local PT = (type(CA) == 'table' and CA._base_action) or CA
         return rawget(PT, '_sperf_v336_old_try') ~= nil
            and debug.getinfo(PT._try_next_entry, 'S').short_src:find('aoc/patches/', 1, true) ~= nil
      end,
   }
end)

local function _run_cell()
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   local ai = stonehearth.ai
   local base = 'aoc_v336_probe'

   -- Arm 1 (must-alarm, stock semantics): same key twice returns the
   -- FIRST closure -- the live collision.
   local f1 = function() return 1 end
   local f2 = function() return 2 end
   local c1 = ai:filter_from_key(NS, base .. ':p', f1)
   local c2 = ai:filter_from_key(NS, base .. ':p', f2)
   check(c1 == c2, 'arm1: stockkollisionen LARMAR (samma closure)')

   -- Arm 2: scoped tagging separates the tagged registration.
   local c3
   V336F._scoped('summon_stone', function()
      c3 = ai:filter_from_key(NS, base .. ':p', f2)
   end)
   check(c3 ~= nil and c3 ~= c1, 'arm2: taggad nyckel far egen closure')

   -- Arm 3: different tags separate from each other.
   local c4
   V336F._scoped('mechanical', function()
      c4 = ai:filter_from_key(NS, base .. ':p', f2)
   end)
   check(c4 ~= nil and c4 ~= c3 and c4 ~= c1, 'arm3: olika taggar separerar')

   -- Arm 4: ghost keys stay shared inside a scope.
   local g1 = ai:filter_from_key(NS, base .. ':g', f1)
   local g2
   V336F._scoped('summon_stone', function()
      g2 = ai:filter_from_key(NS, base .. ':g', f2)
   end)
   check(g1 == g2, 'arm4: ghostnyckeln forblir delad')

   -- Arm 5: idempotens -- same tag+key resolves to the same closure.
   local c5
   V336F._scoped('summon_stone', function()
      c5 = ai:filter_from_key(NS, base .. ':p', f1)
   end)
   check(c5 == c3, 'arm5: samma tagg aterger samma closure')

   log:always('V336FCELL %s arms=5 keys_tagged=%d%s',
      #fails == 0 and 'PASS' or 'FAIL', _c.keys_tagged,
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V336F.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   -- Default ON in 0.70.0 (cell 5/5 x2; retrospective regression coverage).
   local want_fix = radiant.util.get_config('v336_fix', true) == true
   local want_cell = radiant.util.get_config('v336_cell', false) == true
   if not want_fix and not want_cell then
      return
   end
   if want_fix then
      local ok, err = pcall(_install_fix)
      log:always('PATCH v336_fix %s%s',
         ok and 'INSTALLED (placement-tag nyckelseparation)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
   end
   if want_cell then
      radiant.set_realtime_timer('sperf v336f cell', 40000, function()
         local ok, err = pcall(_run_cell)
         if not ok then
            log:always('V336FCELL FAIL err=%s', tostring(err))
         end
      end)
   end
end

return V336F
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file fb5db192
