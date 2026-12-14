--[[
   V-583 (P12; default ON since 2026-10-02 after its fix/control cells (C-720 rule 1), kill switch mods.aoc.v583_fix=false; server only, SP-only via lib.mp_gate):
   radiant.inc2d (radiant/lib/util.lua:609-616) creates a missing major row with `amount or 0` while an existing row
   adds `amount or 1`, so the first default increment per major key is lost. The opt-in TimeTracker timer stats
   (time_tracker_controller.lua:85-86) therefore count a reason's first fire as 0.

   Fix: a pinned replica of :609-616 whose only change is `amount or 1` on the new-row branch. Explicit amounts (0,
   negative, fractional) keep their value; the existing-row branch is untouched; no counter is pre-initialised and no
   diagnostic is enabled. MPGate.latched_for('v583_fix') first -> the captured original.

   Receipt: one bounded `V583 DELIVERED #1` the first time a real (non-cell) call created a row with the default
   increment (the original would have stored 0). Calls under V583._cell_active book cell_rows.
]]

local MPGate = require 'lib.mp_gate'

local V583 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v583'))
local _installed = false
local _c = { new_default_rows = 0, cell_rows = 0, delegated_mp = 0, delivered = 0 }
V583.counters = _c
V583._cell_active = false
V583.orig = nil

local PINS = {
   inc2d = { 'radiant/lib/util.lua', 609, 616, 'e209d514:319' },
}
V583.PINS = PINS

function V583.body_hash(fn)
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

local function _pin(fn, name)
   local p = PINS[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower()
   assert(src:sub(-#p[1]) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3],
      name .. ' drifted: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = V583.body_hash(fn)
   assert(h == p[4], name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. p[4])
end

-- radiant/lib/util.lua:609-616; the new-row branch defaults to 1 like the existing-row branch
function V583._fixed(t, major, minor, amount)
   local row = t[major]
   if not row then
      t[major] = { [minor] = (amount or 1) }
      if amount == nil then
         if V583._cell_active then
            _c.cell_rows = _c.cell_rows + 1
         else
            _c.new_default_rows = _c.new_default_rows + 1
            if _c.delivered == 0 then
               _c.delivered = 1
               log:always('V583 DELIVERED #1 inc2d counted the first default increment of %s/%s (the original stored 0)', tostring(major), tostring(minor))
            end
         end
      end
   else
      row[minor] = (row[minor] or 0) + (amount or 1)
   end
end

local function _install()
   assert(rawget(radiant, '_aoc_v583') == nil, 'already patched')
   local old = rawget(radiant, 'inc2d')
   _pin(old, 'inc2d')
   V583.orig = old
   radiant._aoc_v583 = true
   radiant.inc2d = function(t, major, minor, amount)
      if MPGate.latched_for('v583_fix') then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(t, major, minor, amount)
      end
      return V583._fixed(t, major, minor, amount)
   end
end

function V583.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v583_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v583_fix', true) == false then
      log:always('PATCH v583_fix SKIPPED (kill switch mods.aoc.v583_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v583_fix %s', ok and 'INSTALLED (radiant.inc2d counts the first default increment of a new major row; MP delegates to stock)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v583', _c) end)
   end
end

return V583
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 05d08cff
