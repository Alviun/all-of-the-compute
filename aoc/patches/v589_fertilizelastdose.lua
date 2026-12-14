--[[
   V-589 (P8; blue verdict 2026-09-11 with a bounded movement GO for this guard; default ON since 2026-10-02 after its fix/control
   cells (C-720 rule 1); kill switch mods.aoc.v589_fix=false): ACE's FertilizeCropAdjacent:run (fertilize_crop_adjacent.lua:89-108) consumes the dose
   (:84), notifies, unreserves and then calls _move_to_next_available_crop (:137-171), which searches the field within 8
   voxels, reserves the next crop and walks there -- even when the hand is now empty. Only the next
   _fertilize_one_time (:45-49) notices, so the last dose of a stack is followed by a wasted search/reservation/walk.

   Fix: a wrapper on _move_to_next_available_crop only. MPGate.latched() first -> the original. Otherwise read the
   CURRENT carrying (after the caller's consume/notify/unreserve; a refill during notify keeps the search) and, when it
   is missing or the pinned _fertilizer_has_stacks says no, do exactly the original's first statement
   (self._crop = nil, :138) and return; the run loop then exits as it would after the empty-hand check. Otherwise the
   original runs once. No run/refill/backpack replica, no path fault capture or replay, no new state or owner. The
   shorter empty-handed trip is the intended change.

   Receipt: one bounded `V589 DELIVERED #1` the first time the guard skipped the empty-handed search while the field's
   destination region still had unreserved area. That proves a skipped search, not a saved walk or reservation: whether
   a reachable crop lay within the search radius is not checked. Calls while V589._cell_active is set book cell_skips
   and never consume it.
]]

local MPGate = require 'lib.mp_gate'

local V589 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v589'))
local _installed = false
local _c = { calls = 0, skipped = 0, cell_skips = 0, passed = 0, delegated_mp = 0, delivered = 0 }
V589.counters = _c
V589._cell_active = false
V589.orig = nil

local ALIAS = 'stonehearth_ace:actions:fertilize_crop_adjacent'
local PINS = {
   _move_to_next_available_crop = { 'fertilize_crop_adjacent.lua', 137, 171, 'f50cb20d:1216' },
   _fertilizer_has_stacks = { 'fertilize_crop_adjacent.lua', 114, 123, 'bb5895c8:483' },
   run = { 'fertilize_crop_adjacent.lua', 89, 108, '2afe3fac:1082' },
   get_carrying = { 'entities.lua', 736, 742, 'ec223dd3:253' },
}

-- whether the field's destination region still has unreserved area (more field tiles; not a reachability check)
local function _field_has_more(args)
   local more = false
   pcall(function()
      local dest = args.field_layer:get_component('destination')
      local region = dest and dest:get_region()
      local reserved = dest and dest:get_reserved()
      if region then
         local r = region:get()
         if reserved then r = r - reserved:get() end
         more = not r:empty()
      end
   end)
   return more
end

function V589._wrap(C)
   assert(type(C) == 'table', 'FertilizeCropAdjacent missing')
   assert(rawget(C, '_aoc_v589') == nil, 'already patched')
   local old = rawget(C, '_move_to_next_available_crop')
   assert(type(old) == 'function', '_move_to_next_available_crop missing')
   V589.orig = old
   C._aoc_v589 = true
   C._move_to_next_available_crop = function(self, ai, entity, args)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(self, ai, entity, args)
      end
      _c.calls = _c.calls + 1
      local carrying = radiant.entities.get_carrying(entity)
      if carrying and self:_fertilizer_has_stacks(carrying) then
         _c.passed = _c.passed + 1
         return old(self, ai, entity, args)
      end
      self._crop = nil   -- the original's first statement (:138); the run loop exits on it
      if V589._cell_active then
         _c.cell_skips = _c.cell_skips + 1
      else
         _c.skipped = _c.skipped + 1
         if _c.delivered == 0 and _field_has_more(args) then
            _c.delivered = 1
            log:always('V589 DELIVERED #1 last fertilizer dose used: skipped the empty-handed next-crop search (field %s still has unreserved area)',
               tostring(args and args.field_layer))
         end
      end
   end
end

function V589.body_hash(fn)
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

local function _basename(short_src)
   local s = tostring(short_src):gsub('\\', '/')
   return (s:match('([^/]+)%.lua$') or s) .. '.lua'
end

local function _pin(fn, name)
   local p = PINS[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(_basename(d.short_src) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3],
      name .. ' drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = V589.body_hash(fn)
   assert(h == p[4], name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. p[4])
end

local function _install()
   local C = radiant.mods.load_script(ALIAS)
   assert(type(C) == 'table', 'FertilizeCropAdjacent class missing')
   assert(rawget(C, '_aoc_v589') == nil, 'already patched')
   for _, name in ipairs({ '_move_to_next_available_crop', '_fertilizer_has_stacks', 'run' }) do _pin(rawget(C, name), name) end
   _pin(radiant.entities.get_carrying, 'get_carrying')
   V589._wrap(C)
end

function V589.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v589_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v589_fix', true) == false then
      log:always('PATCH v589_fix SKIPPED (kill switch mods.aoc.v589_fix=false)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v589_fix SKIPPED (ACE not present)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v589_fix %s', ok and 'INSTALLED (an empty hand after the last fertilizer dose skips the search/walk to the next crop; MP delegates to stock)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v589', _c) end)
   end
end

return V589
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 06885cc1
