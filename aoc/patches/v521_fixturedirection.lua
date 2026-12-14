--[[
   V-521 (gate v521_fix, default ON since 2026-09-23 after the fix/control cells and Codex's GO for the default path, G-957; kill switch
   mods.aoc.v521_fix=false). FixtureData's file-local _get_new_cw_direction(direction) (fixture_data.lua:24-42)
   aliases the Point3 it receives and writes x/z into it; dangerous_rotate (:172-202), translate_to_and_rotate
   (:358-369) and rotate (:372-384) pass self.direction, so a rotation mutates the direction object the fixture
   already shares with every earlier undo snapshot (MutateOp saves the data table without a deep copy) and, for a
   fixture created without an explicit direction, the class constant Point3.unit_z (:54).

   Form: wrappers on the three entry points of the live class, no body replica. Each hands the original a FRESH
   Point3 copy in self.direction for the duration of the call, so the shared helper mutates the copy; the two
   non-destructive entries put the original object back afterwards (they return a new FixtureData built from the
   mutated copy), dangerous_rotate keeps its intended self-mutation (its __init stores the mutated copy) while the
   shared object stays untouched. The helper itself is an upvalue (no debug.getupvalue in this VM) and is left alone.
   Installs in both VMs like V-365 (client preview and server commit); MPGate is the first branch in the server VM.
   Pins: the three bodies by file and line span; drift keeps stock. One bounded receipt at the first real rotation.
   2026-12-01: dangerous_rotate may also be LostEms' own copy (lib/reseat.lua RS.BODIES: stock's body plus the fixture's
   mod_options), which reads and turns self.direction the same way; the wrapper goes on top of it, also when LostEms
   mixes it in after AOC (RS.over). Off on 34 of 115 installs on 0.98.6+ before.
]]

local V521 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v521fix'))
local _installed = false
local _c = { rotates = 0, copies = 0, restored = 0, delegated_mp = 0, stock_fallback = 0, delivered = 0, cell_rotates = 0, errors = 0 }
V521.counters = _c
-- Provenance: the cell's disposable fixtures rotate through the live class; counted separately, never the receipt.
V521._in_cell = false

-- Server VM only: lib.mp_gate reads the session-server surface the client VM does not have.
local _mpg = nil

local RS = require 'lib.reseat'

local function _pin(FD, name, lo, hi)
   local fn = rawget(FD, name)
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(d.short_src:find('fixture_data', 1, true) and d.linedefined == lo and d.lastlinedefined == hi,
      name .. ' drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   return fn
end

-- A fresh Point3 with the same components; a missing direction stays missing (stock's own default then applies).
local function _copy(p)
   if p == nil then return nil end
   return _radiant.csg.Point3(p.x, p.y, p.z)
end

local function _receipt()
   if V521._in_cell then
      _c.cell_rotates = _c.cell_rotates + 1
   elseif _c.delivered == 0 then
      _c.delivered = 1
      log:always('V521 DELIVERED #1 fixture rotation turned a fresh copy of its direction; the direction object shared with earlier undo snapshots stayed unchanged (stock mutated it in place)')
   end
end

-- Wraps the live class; exposed for the offline suite.
function V521._wrap(FD)
   assert(type(FD) == 'table', 'FixtureData missing')
   assert(rawget(FD, '_aoc_v521') == nil, 'already patched')
   local old_dr, over = nil, nil
   if pcall(_pin, FD, 'dangerous_rotate', 172, 202) then
      old_dr = rawget(FD, 'dangerous_rotate')
   else
      over = RS.known_copy(rawget(FD, 'dangerous_rotate'))
      old_dr = over and rawget(FD, 'dangerous_rotate') or _pin(FD, 'dangerous_rotate', 172, 202)
   end
   V521._over = over
   local old_tr = _pin(FD, 'translate_to_and_rotate', 358, 369)
   local old_ro = _pin(FD, 'rotate', 372, 384)
   FD._aoc_v521 = true
   FD._aoc_v521_old = { dangerous_rotate = old_dr, translate_to_and_rotate = old_tr, rotate = old_ro }

   -- non-destructive entries: the helper turns the copy, the original object goes back to self afterwards
   local function _nondestructive(old)
      return function(self, ...)
         if _mpg ~= nil and _mpg.latched() then
            _c.delegated_mp = _c.delegated_mp + 1
            return old(self, ...)
         end
         local orig = self.direction
         local copy = _copy(orig)
         if copy == nil then
            _c.stock_fallback = _c.stock_fallback + 1
            return old(self, ...)
         end
         _c.rotates = _c.rotates + 1
         _c.copies = _c.copies + 1
         self.direction = copy
         local ok, r = pcall(old, self, ...)
         self.direction = orig   -- the shared object, unmutated: every snapshot holding it is intact
         _c.restored = _c.restored + 1
         if not ok then
            _c.errors = _c.errors + 1
            error(r, 0)
         end
         _receipt()
         return r
      end
   end
   FD.translate_to_and_rotate = _nondestructive(old_tr)
   FD.rotate = _nondestructive(old_ro)

   FD.dangerous_rotate = V521._destructive(old_dr)
end

-- destructive entry: the intended self-mutation lands on the copy (__init stores it), never on the shared object; the
-- body is the game's or a listed copy (LostEms)
function V521._destructive(old_dr)
   return function(self, ...)
      if _mpg ~= nil and _mpg.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old_dr(self, ...)
      end
      local copy = _copy(self.direction)
      if copy == nil then
         _c.stock_fallback = _c.stock_fallback + 1
         return old_dr(self, ...)
      end
      _c.rotates = _c.rotates + 1
      _c.copies = _c.copies + 1
      self.direction = copy
      local r = old_dr(self, ...)
      _receipt()
      return r
   end
end

local function _install()
   local FD = radiant.mods.require('stonehearth.lib.building.fixture_data')
   V521._wrap(FD)
   -- a listed copy mixed in after AOC (LostEms patching late) gets the wrapper again, once
   RS.over('v521_fix', FD, 'dangerous_rotate', V521._destructive, FD.dangerous_rotate, function(msg) log:always('%s', msg) end)
end

function V521.install(ctx)
   if _installed then
      return
   end
   if ctx ~= 'server' and ctx ~= 'client' then
      return
   end
   _installed = true
   if radiant.util.get_config('v521_fix', true) == false then
      log:always('PATCH v521_fix SKIPPED (%s; kill switch v521_fix=false)', ctx)
      return
   end
   if ctx == 'server' then _mpg = require 'lib.mp_gate' end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v521_fix SKIPPED (%s) err=%s', ctx, tostring(err))
      return
   end
   log:always('PATCH v521_fix INSTALLED (%s; fixture rotation copies the direction before the shared helper mutates it%s)', ctx,
      V521._over and ('; dangerous_rotate over ' .. tostring(V521._over.mod) .. '\'s own copy') or '')
   pcall(function()
      require('lib.perf_counters').register('v521', _c)
   end)
end

return V521
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 451f0eeb
