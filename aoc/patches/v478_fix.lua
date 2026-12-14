--[[
   V478FIX (gate v478_fix, default ON; kill switch v478_fix=false; SP-only via lib.mp_gate since 2026-09-11, G-914).
   V-478: stock Scaffolding allocates its native point2 maps only in
   create() (scaffolding.lua:35-38); initialize() nils them (:24,:28)
   and restore() (:40-41) is empty, so a scaffolding restored from a
   save where an empty native map was omitted keeps _sv._ladders nil
   and completion-destroy (:59-62) crashes. Live carrier 2026-09-01.

   Fix: during a genuine loading-activate, allocate a fresh empty map
   for each field that is EXACTLY nil, before the original activate
   body runs. A nil map is treated as the empty map (the only state
   the restored component can be in without one); this is the healed
   state, not a proof about every save form. Created instances are
   untouched (create ran first; fields are non-nil). Arguments,
   returns, error surface and wrapper order are preserved; stock and
   the V-100 replica see the same healed state.

   Owner/body guard (G-704 p3): activate/create/destroy must all be
   defined in the stock scaffolding file; any foreign or drifted owner
   logs a loud SKIP and leaves stock untouched.

   Receipt (C-720 rule 3): one bounded `V478 DELIVERED #1` the first time a REAL restored scaffolding had a nil map
   healed at loading-activate outside the harness cell (the lifecycle cell heals fake instances under
   V478._cell_active and books cell_healed instead). The first eight healed entity ids are kept for the harness census.
]]

local MPGate = require 'lib.mp_gate'

local V478 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v478'))
local _installed = false
local _c = { healed_ladders = 0, healed_masks = 0, cell_healed = 0, delivered = 0 }
V478.counters = _c
V478._cell_active = false
V478._healed_ids = {}

local STOCK_SRC = 'components/building2/scaffolding/scaffolding'
-- V-176 phase 1 (default on since 0.79.0) wraps Scaffolding.__user_destroy
-- and runs the stock body exactly once; that known AOC owner is accepted
-- for the destroy slot only when the class carries V-176's sentinel.
local KNOWN_AOC_SRC = 'v176_fix'

local function _owned_by_stock(fn, cls, label)
   if type(fn) ~= 'function' then
      return false, 'not a function'
   end
   local ok, d = pcall(debug.getinfo, fn, 'S')
   if not ok or type(d) ~= 'table' then
      return false, 'getinfo failed'
   end
   local src = tostring(d.short_src or '')
   if src:find(STOCK_SRC, 1, true) then
      return true
   end
   if label == 'destroy' and cls ~= nil and rawget(cls, '_sperf_v176') == true and src:find(KNOWN_AOC_SRC, 1, true) then
      return true
   end
   return false, src
end

-- Booked only AFTER the stock activate body returned (G-930): the receipt names exactly what was healed. Only a nil
-- _ladders is the scaffolding.lua:59-62 destroy crash; a nil _ladder_mask alone would first fail in the ladder
-- update paths (:256, :274), so the text never claims the :60 throw for a mask-only heal.
local function _receipt(self, healed_ladders, healed_mask)
   local id = -1
   pcall(function() id = self._entity and self._entity:get_id() or -1 end)
   if V478._cell_active then
      _c.cell_healed = _c.cell_healed + 1
      return
   end
   if #V478._healed_ids < 8 then V478._healed_ids[#V478._healed_ids + 1] = id end
   if _c.delivered == 0 then
      _c.delivered = 1
      local what = (healed_ladders and healed_mask) and '_ladders and _ladder_mask' or (healed_ladders and '_ladders' or '_ladder_mask')
      local consequence = healed_ladders and 'the shipped destroy would have thrown at scaffolding.lua:60' or 'the shipped ladder mask paths (scaffolding.lua:256/:274) would have indexed nil'
      log:always('V478 DELIVERED #1 restored scaffolding %d had nil %s at loading-activate; healed before the stock body, which then completed (%s)', id, what, consequence)
   end
end

function V478.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v478_fix', true) == false then
      log:always('PATCH v478_fix SKIPPED (kill switch v478_fix=false)')
      return
   end
   local ok, err = pcall(function()
      local Scaffolding = radiant.mods.require(
         'stonehearth.components.building2.scaffolding.scaffolding')
      assert(type(Scaffolding) == 'table', 'class missing')
      assert(rawget(Scaffolding, '_sperf_v478') == nil, 'already patched')
      -- unclasslib renames user destroy to __user_destroy; the visible
      -- destroy key is unclasslib's wrapper. Guard the real bodies.
      local guard_keys = { activate = 'activate', create = 'create',
                           destroy = '__user_destroy' }
      for label, key in pairs(guard_keys) do
         local fn = Scaffolding[key] or (label == 'destroy' and Scaffolding.destroy)
         local owned, who = _owned_by_stock(fn, Scaffolding, label)
         if not owned then
            error(label .. ' not stock-owned (' .. tostring(who) .. ')', 0)
         end
      end
      -- G-705 p3 / G-706: owner + line-span guard. This is NOT an exact
      -- body fingerprint (the sandbox offers no bytecode hash): it binds
      -- the fix's precondition -- restore() has an empty span and only a
      -- short create() allocates -- and refuses when those spans change.
      -- A same-span edit inside those bodies is NOT detected; the
      -- compatibility claim is "pinned release-949 stock shape", nothing
      -- broader. If restore() ever gains a body the heal must SKIP.
      local function span(fn)
         local d = debug.getinfo(fn, 'S')
         return d.linedefined or -1, d.lastlinedefined or -1
      end
      local r0, r1 = span(Scaffolding.restore)
      if r0 < 0 or (r1 - r0) > 1 then
         error(string.format('restore body not empty (lines %d-%d)', r0, r1), 0)
      end
      local c0, c1 = span(Scaffolding.create)
      if c0 < 30 or c0 > 45 or (c1 - c0) > 6 then
         error(string.format('create shape drifted (lines %d-%d)', c0, c1), 0)
      end
      local i0, i1 = span(Scaffolding.initialize)
      if i0 < 15 or i0 > 30 or (i1 - i0) < 8 then
         error(string.format('initialize shape drifted (lines %d-%d)', i0, i1), 0)
      end
      Scaffolding._sperf_v478 = true

      local old_activate = Scaffolding.activate
      Scaffolding.activate = function(self, loading, ...)
         -- SP-only (G-914): a latched multiplayer session runs the stock body untouched.
         if MPGate.latched() then return old_activate(self, loading, ...) end
         -- Heal only on genuine loading-activate, before the stock body.
         if loading then
            local healed_ladders, healed_mask = false, false
            if self._sv._ladders == nil then
               self._sv._ladders = _radiant.sim.alloc_point2_map()
               _c.healed_ladders = _c.healed_ladders + 1
               if _c.healed_ladders <= 3 then
                  log:always('v478: healed nil _ladders (%d)', _c.healed_ladders)
               end
               self.__saved_variables:mark_changed()
               healed_ladders = true
            end
            if self._sv._ladder_mask == nil then
               self._sv._ladder_mask = _radiant.sim.alloc_point2_map()
               _c.healed_masks = _c.healed_masks + 1
               if _c.healed_masks <= 3 then
                  log:always('v478: healed nil _ladder_mask (%d)', _c.healed_masks)
               end
               self.__saved_variables:mark_changed()
               healed_mask = true
            end
            if healed_ladders or healed_mask then
               -- the stock body runs with its own error surface; the receipt is booked only after it returned
               local results = { old_activate(self, loading, ...) }
               _receipt(self, healed_ladders, healed_mask)
               return unpack(results)
            end
         end
         return old_activate(self, loading, ...)
      end
   end)
   if ok then
      log:always('PATCH v478_fix INSTALLED (nil scaffold maps healed on loading-activate; MP runs stock)')
      pcall(function() require('lib.perf_counters').register('v478', _c) end)
   else
      log:always('PATCH v478_fix SKIPPED err=%s', tostring(err))
   end
end

return V478
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9972d433
