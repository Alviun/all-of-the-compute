--[[
   V-563 (gate v563_fix, default ON since 2026-09-11 after the batch143 fix/control cells; kill switch
   mods.aoc.v563_fix=false; blue contract 2026-09-11): ACE's HarvestCropAdjacent:start_thinking
   (ace_harvest_crop_adjacent.lua:8-43) recovers from a missing or invalid crop by calling
   farmer_field:notify_crop_destroyed(self._crop_x, self._crop_z) (:20) -- two fields nothing
   ever assigns -- so the recovery indexes stock contents[nil][nil]
   (farmer_field_component.lua:388) and throws instead of clearing the stale harvestable point.
   Passing the real plot offsets alone would be unsafe: notify_crop_destroyed also decrements
   num_crops for an already empty plot (:399), so every repeated repair drives the count below
   the truth.

   Fix: a wrapper on the live HarvestCropAdjacent.start_thinking (MPGate.latched() is the first
   branch and delegates to the shipped body). The wrapper reads the crop the shipped body reads
   at :15; a valid crop hands the whole call to the shipped body, untouched. Only the missing-crop
   branch (:18-22) is replaced: the plot offsets are derived as stock crop_at derives them
   (args.location - field._location + 1); the field must be alive with contents, the layer in
   args must be the field's own current _sv._harvestable_layer and the dirt plot must exist --
   then ACE notify_crop_unharvestable(x, z) (:617-620 -> _remove_from_harvestable :608-615)
   subtracts exactly that harvestable point. A Region.modify error propagates and nothing is
   retried. Every other shape (destroyed field, foreign layer, non-integer or out-of-range offsets,
   untilled plot) mutates nothing and returns without think output, like a rejected think.
   num_crops, score, fertilizer marks, destroy notifications, ready output, argument protection
   and the compound's reservation are untouched (the Reserve action that acquired the block
   releases it). No new saved fields or listeners. The known shape of the shipped body and of the
   four field methods is certified by pinned spans at install; a drifted shape keeps the shipped
   behaviour with one SKIPPED row.

   One bounded `V563 DELIVERED #1` receipt the first time a natural missing-crop recovery clears
   a point; cell provenance goes to cell_recovered instead.

   V-1010 (gate v1010_fix, default on; kill switch mods.aoc.v1010_fix=false restores the hand-over):
   for a healthy crop the wrapper handed the whole call to the shipped body, which reads the field,
   the crop and its validity a second time (:12-18). While the shipped body and the stock crop_at
   have their pinned hashes the wrapper runs the shipped healthy path (:9-16, :24-42) itself on the field and crop it already
   read: the same instance fields in the same order, the same calls through self, the same log
   lines, argument protection and think output. Any other body and a latched multiplayer session
   keep the hand-over. The missing-crop branch is untouched. An error raised inside the healthy
   path now names this file instead of ACE's in its position prefix.
]]

local MPGate = require 'lib.mp_gate'

local V563 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v563'))
local _installed = false
local _c = { thinks = 0, healthy = 0, recoveries = 0, recovered = 0, recovered_cleared = 0, recovered_noop = 0, unknown_shape = 0, cell_recovered = 0, delivered = 0, delegated_mp = 0, err = 0 }
local Point3 = _radiant.csg.Point3
V563.counters = _c
V563._cell_active = false
-- V-1010: healthy thinks that ran the shipped healthy path without the second field and crop read
local _c1010 = { inlined = 0 }
V563.counters_v1010 = _c1010
V563.HEALTHY_PIN = '08122a09:1635'   -- ACE start_thinking (:8-43), the body the healthy path below replicates
V563.CROP_AT_PIN = 'b3883bcb:407'    -- stock crop_at (:438-447), the read the healthy path no longer repeats
V563._healthy_inline = false
V563._deps = {
   body_hash = function(fn) return require('patches.thought_icon_guard').body_hash(fn) end,
}

local ACTION_SRC = 'ace_harvest_crop_adjacent'
local ACE_FIELD_SRC = 'ace_farmer_field_component'
local STOCK_FIELD_SRC = 'farmer_field_component'

-- The file name of a chunk source without directories or extension. short_src may be a
-- truncated "...tail" and may mix path separators; the basename survives both.
local function _basename(short_src)
   local s = tostring(short_src):gsub('\\', '/')
   return s:match('([^/]+)%.lua$') or s
end

-- lo2, hi2: the same body where a later ACE release moved it (0.9.6.22c: the field methods three lines down)
local function _pin(fn, name, src, lo, hi, lo2, hi2)
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(_basename(d.short_src) == src and ((d.linedefined == lo and d.lastlinedefined == hi)
         or (lo2 ~= nil and d.linedefined == lo2 and d.lastlinedefined == hi2)),
      name .. ' drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   return fn
end

-- The plot the shipped recovery meant: integer offsets from the field origin (stock crop_at
-- :439-440), an existing dirt plot and the field's own current harvestable layer. Returns
-- x, z for that shape and nothing for every other shape.
function V563._stale_plot(field, layer, location)
   local entity = field and field._entity
   if not (entity and entity:is_valid()) then
      return nil
   end
   local sv = field._sv
   local contents = sv and sv.contents
   if type(contents) ~= 'table' then
      return nil
   end
   local own_layer = sv._harvestable_layer
   if not (own_layer and own_layer:is_valid() and layer and layer:is_valid()) then
      return nil
   end
   if own_layer:get_id() ~= layer:get_id() then
      return nil
   end
   local origin = field._location
   if not (origin and location) then
      return nil
   end
   local x = location.x - origin.x + 1
   local z = location.z - origin.z + 1
   if x ~= math.floor(x) or z ~= math.floor(z) then
      return nil
   end
   local column = contents[x]
   local plot = column and column[z]
   if type(plot) ~= 'table' then
      return nil
   end
   return x, z
end

-- Whether the harvestable layer's destination region holds plot (x, z) right now; nil when the
-- region cannot be read. notify_crop_unharvestable returns no receipt, so the before/after
-- pair is the only proof that a point was actually removed (G-911).
function V563._has_point(layer, x, z)
   local ok, has = pcall(function()
      return layer:get_component('destination'):get_region():get():contains(Point3(x - 1, 0, z - 1))
   end)
   if not ok then
      return nil
   end
   return has == true
end

-- Replaces the shipped :18-22 branch. `crop` is what the shipped :15 read returned (nil or an
-- invalid entity). Sets the same instance fields the shipped :9-16 lines set.
function V563._recover(self, ai, entity, args, field, crop)
   self._log = ai:get_log()
   self._entity = entity
   self._farmer_field = field
   self._crop = crop
   self._origin = radiant.entities.get_world_grid_location(args.field_layer)
   _c.recoveries = _c.recoveries + 1
   local x, z = V563._stale_plot(field, args.field_layer, args.location)
   if not x then
      _c.unknown_shape = _c.unknown_shape + 1
      self._log:detail('no crop at %s (%s); field, layer or plot shape unknown, nothing changed', tostring(args.location), tostring(crop))
      return
   end
   self._log:detail('no crop at %s (%s); removing from harvestable region', tostring(args.location), tostring(crop))
   local had = V563._has_point(args.field_layer, x, z)
   local ok, err = pcall(field.notify_crop_unharvestable, field, x, z)
   if not ok then
      _c.err = _c.err + 1
      error(err, 0)   -- the region fault is the caller's to see; nothing is retried or receipted
   end
   -- The recovery completed without the shipped crash in every case; whether a harvestable
   -- point was actually removed is stated only from the before/after read.
   local removed = (had == true) and (V563._has_point(args.field_layer, x, z) == false)
   _c.recovered = _c.recovered + 1
   if removed then
      _c.recovered_cleared = _c.recovered_cleared + 1
   else
      _c.recovered_noop = _c.recovered_noop + 1
   end
   if V563._cell_active then
      _c.cell_recovered = _c.cell_recovered + 1
   elseif _c.delivered == 0 then
      _c.delivered = 1
      log:always('V563 DELIVERED #1 missing-crop recovery completed without the shipped crash at plot (%d,%d) of field %s; harvestable point removed=%s; crop count untouched',
         x, z, tostring(field._entity), tostring(removed))
   end
end

-- Wraps start_thinking on the live action class; exposed for the offline test.
function V563._wrap(C, FF)
   assert(type(C) == 'table', 'HarvestCropAdjacent missing')
   assert(type(FF) == 'table', 'FarmerFieldComponent missing')
   assert(rawget(C, '_aoc_v563') == nil, 'already patched')
   local old = _pin(C.start_thinking, 'start_thinking', ACTION_SRC, 8, 43)
   -- V-1010: the healthy path is replicated only on the exact shipped body, over the exact stock crop read
   local healthy_inline = radiant.util.get_config('v1010_fix', true) ~= false
      and V563._deps.body_hash(old) == V563.HEALTHY_PIN and V563._deps.body_hash(FF.crop_at) == V563.CROP_AT_PIN
   -- The field methods the recovery reads and calls, and the one it must never call, in the
   -- shapes this fix was written against.
   _pin(FF.crop_at, 'crop_at', STOCK_FIELD_SRC, 438, 447)
   _pin(FF.notify_crop_unharvestable, 'notify_crop_unharvestable', ACE_FIELD_SRC, 617, 620, 620, 623)
   _pin(FF._remove_from_harvestable, '_remove_from_harvestable', ACE_FIELD_SRC, 608, 615, 611, 618)
   _pin(FF.notify_crop_destroyed, 'notify_crop_destroyed', ACE_FIELD_SRC, 623, 626, 626, 629)
   C._aoc_v563 = true
   V563._healthy_inline = healthy_inline
   C.start_thinking = function(self, ai, entity, args)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(self, ai, entity, args)
      end
      _c.thinks = _c.thinks + 1
      local field = args.field_layer:get_component('stonehearth:farmer_field_layer'):get_farmer_field()
      local crop = field:crop_at(args.location)   -- the shipped :15 read; a field without contents throws here as shipped
      if crop and crop:is_valid() then
         _c.healthy = _c.healthy + 1
         if not healthy_inline then
            return old(self, ai, entity, args)
         end
         -- V-1010: the shipped healthy path (:9-16, :24-42) on the field and crop this call already read
         _c1010.inlined = _c1010.inlined + 1
         self._log = ai:get_log()
         self._entity = entity
         self._farmer_field = field
         self._crop = crop
         self._origin = radiant.entities.get_world_grid_location(args.field_layer)
         self._spawn_count = self:_get_num_to_increment(entity)
         local carrying = ai.CURRENT.carrying
         if carrying then
            if not self:_is_same_crop(carrying, self._crop) then
               self._log:detail('not the same')
               return
            end
            if not self:_can_carry_more(entity, carrying) then
               self._log:detail('cannot carry more')
               return
            end
         end
         self._location = args.location
         self._destination = args.field_layer:get_component('destination')
         ai:protect_argument(self._crop)
         ai:set_think_output()
         return
      end
      return V563._recover(self, ai, entity, args, field, crop)
   end
end

local function _install()
   local C = radiant.mods.require('stonehearth.ai.actions.harvest_crop_adjacent')
   local FF = radiant.mods.require('stonehearth.components.farmer_field.farmer_field_component')
   V563._wrap(C, FF)
end

function V563.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v563_fix', true) == false then
      log:always('PATCH v563_fix SKIPPED (kill switch mods.aoc.v563_fix=false)')
      log:always('PATCH v1010_fix SKIPPED (v563_fix is off: there is no pre-check to shorten)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v563_fix %s', ok and 'INSTALLED (missing-crop harvest recovery clears the stale harvestable plot instead of throwing; crop count untouched; MP delegates to stock)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v563', _c) end)
   end
   if radiant.util.get_config('v1010_fix', true) == false then
      log:always('PATCH v1010_fix SKIPPED (kill switch mods.aoc.v1010_fix=false)')
   elseif ok and V563._healthy_inline then
      pcall(function() require('lib.perf_counters').register('v1010', _c1010) end)
      log:always('PATCH v1010_fix INSTALLED (a healthy crop is read once per harvest think: the shipped healthy path runs on the field and crop the pre-check already read; MP keeps stock)')
   else
      log:always('PATCH v1010_fix SKIPPED err=%s', ok and 'start_thinking or crop_at is not the pinned body' or 'v563_fix did not install')
   end
end

return V563
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file dfc438bf
