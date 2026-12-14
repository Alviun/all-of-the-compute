--[[
   V-762 (default ON since G-1170 after its fix/control cells, C-1069/C-1070; kill switch mods.aoc.v762_fix=false;
   SP-only via lib.mp_gate): stock
   WaitEncounter (stonehearth .../encounters/wait_encounter.lua, not overridden by ACE) creates a new persistent timer in
   continue() (:47-55) even when it was never suspended. `_remaining_time` is then 0, so the new timer fires at once and
   the live `_sv.timer` is overwritten without destroy: an orphan that still fires later. When the first fire destroyed
   the encounter node (destroy_on_trigger: trader tier_1/2/3_shops), the orphan reaches Arc._trigger_edge:352
   parent_node:get_ctx() and ACE node.lua:363 asserts; before that, stock has already stopped the encounter and advanced
   the arc's edge conversion.

   Two narrow hooks on the live class, after pinning both stock bodies (span + string.dump hash):
     continue        a WaitEncounter that still holds `_sv.timer` (not suspended) keeps that timer; otherwise stock.
     _timer_callback before stock or Arc mutate anything: when the fire belongs to an encounter node that is already
                     destroyed (its `_sv.ctx` is nil -- Node.destroy and game_master_lib.destroy_node clear it), the fire
                     is ignored and the script's own `_sv.timer` handle, if any, is retired: destroyed, then cleared,
                     then marked changed. A live node, and any form this reader cannot classify (nil ctx, no encounter,
                     unreadable), runs stock unchanged; unknown forms are counted and reported once. A dead node never
                     falls back to the stock Arc callback.
   start(), suspend(), the arc graph and other same-name encounters are untouched. MP: MPGate.latched() first -> stock.

   Cleanup the fix cannot confirm stays owned (G-1169): a handle whose destroy throws stays in `_sv.timer`; a cleared
   handle whose mark_changed throws stays recorded as unmarked. Either is reported (bounded rows), retried once per
   game loop up to RETRY_MAX times, and then reported as unconfirmed -- never recorded as done.

   Receipt: one bounded `V762 DELIVERED #1` the first time a real (non-cell) stale fire was ignored AND its own cleanup
   was confirmed in that call.
]]

local MPGate = require 'lib.mp_gate'

local V762 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v762'))
local _installed = false
local _c = { kept = 0, stale = 0, unknown = 0, live = 0, delegated_mp = 0, destroy_faults = 0, mark_faults = 0,
             retried_ok = 0, unconfirmed = 0, delivered = 0, cell_kept = 0, cell_stale = 0 }
V762.counters = _c
V762._cell_active = false
local _unknown_reported = false

-- Unconfirmed cleanup per script: { stage = 'destroy' | 'mark', name, tries, reported }. Weak keys: a collected script
-- has nothing left to persist.
local _pending = setmetatable({}, { __mode = 'k' })
local RETRY_MAX = 5
local FAULT_ROWS = 3
local _fault_rows = 0
local _retry_armed = false
V762.RETRY_MAX = RETRY_MAX
function V762.pending(script) return _pending[script] end

local FILE = 'services/server/game_master/controllers/encounters/wait_encounter.lua'
local PINS = {
   continue = { FILE, 47, 55, '3df758d8:470' },
   _timer_callback = { FILE, 57, 70, 'd719b3d0:730' },
}
V762.PINS = PINS

function V762.body_hash(fn)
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
   for k = 1, #body do h = (h * 33 + body:byte(k)) % 4294967296 end
   return string.format('%08x:%d', h, #body)
end

local function _pin(fn, name)
   local p = PINS[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower()
   assert(src:sub(-#p[1]) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3],
      name .. ' drifted: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = V762.body_hash(fn)
   assert(h == p[4], name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. p[4])
end

-- 'live' | 'destroyed' | 'unknown', plus the encounter name when readable. Never calls the asserting get_ctx.
local function _encounter_state(self)
   local ok, state, name = pcall(function()
      local ctx = self._sv.ctx
      if ctx == nil then return 'unknown', nil end
      local enc = ctx.encounter
      local ename = ctx.encounter_name
      if enc == nil then return 'unknown', ename end
      local esv = enc._sv
      if type(esv) ~= 'table' then return 'unknown', ename end
      if esv.ctx == nil then return 'destroyed', ename end
      return 'live', ename
   end)
   if not ok then return 'unknown', nil end
   return state, name
end
V762._encounter_state = _encounter_state

local _retire_own_timer

local function _retry_pending()
   for script, p in pairs(_pending) do
      if p.tries < RETRY_MAX then
         p.tries = p.tries + 1
         if _retire_own_timer(script, p.name) then _c.retried_ok = _c.retried_ok + 1 end
      end
   end
end

local function _arm_retry()
   if _retry_armed then return end
   _retry_armed = true
   local ok = pcall(function()
      radiant.on_game_loop_once('aoc v762 cleanup retry', function()
         _retry_armed = false
         _retry_pending()
      end)
   end)
   if not ok then _retry_armed = false end
end

local function _fail(self, stage, name, err)
   local p = _pending[self]
   if p == nil then
      p = { tries = 0 }
      _pending[self] = p
   end
   p.stage, p.name = stage, name
   if _fault_rows < FAULT_ROWS then
      _fault_rows = _fault_rows + 1
      log:always('V762 CLEANUP FAULT stage=%s encounter=%s try=%d err=%s (kept for retry; the stale fire stays ignored)',
         stage, tostring(name), p.tries, tostring(err))
   end
   if p.tries < RETRY_MAX then
      _arm_retry()
   elseif not p.reported then
      p.reported = true
      _c.unconfirmed = _c.unconfirmed + 1
      log:always('V762 CLEANUP UNCONFIRMED stage=%s encounter=%s after %d retries (state kept as is)', stage, tostring(name), p.tries)
   end
   return false
end

-- Destroy, then clear, then mark the script's own handle; true only when every step it needed is confirmed. A failed
-- destroy keeps the handle in `_sv.timer`; a failed mark_changed keeps the record that the cleared state is unmarked.
_retire_own_timer = function(self, name)
   local t = self._sv.timer
   if t ~= nil then
      local ok, err = pcall(function() t:destroy() end)
      if not ok then
         _c.destroy_faults = _c.destroy_faults + 1
         return _fail(self, 'destroy', name, err)
      end
      self._sv.timer = nil
   elseif _pending[self] == nil then
      return true
   end
   local ok, err = pcall(function() self.__saved_variables:mark_changed() end)
   if not ok then
      _c.mark_faults = _c.mark_faults + 1
      return _fail(self, 'mark', name, err)
   end
   _pending[self] = nil
   return true
end

function V762._wrap(cls)
   local orig_continue, orig_cb = rawget(cls, 'continue'), rawget(cls, '_timer_callback')
   V762.orig_continue, V762.orig_cb = orig_continue, orig_cb
   cls._aoc_v762 = true

   cls.continue = function(self)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return orig_continue(self)
      end
      if self._sv.timer ~= nil then
         -- not suspended: stock would replace the live timer with a 0-remaining one and orphan it
         if V762._cell_active then _c.cell_kept = _c.cell_kept + 1 else _c.kept = _c.kept + 1 end
         return
      end
      return orig_continue(self)
   end

   cls._timer_callback = function(self)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return orig_cb(self)
      end
      local state, name = _encounter_state(self)
      if state == 'destroyed' then
         local clean = _retire_own_timer(self, name)
         if V762._cell_active then
            _c.cell_stale = _c.cell_stale + 1
         else
            _c.stale = _c.stale + 1
            if clean and _c.delivered == 0 then
               _c.delivered = 1
               log:always('V762 DELIVERED #1 a stale wait timer for encounter %s was ignored with its own timer state confirmed clean: its encounter node was already destroyed (stock re-runs the arc edge for it)', tostring(name))
            end
         end
         return
      end
      if state == 'unknown' then
         _c.unknown = _c.unknown + 1
         if not _unknown_reported then
            _unknown_reported = true
            log:always('V762 unknown wait-encounter form at fire (encounter %s); stock callback runs unchanged', tostring(name))
         end
      else
         _c.live = _c.live + 1
      end
      return orig_cb(self)
   end
end

local function _install()
   local cls = radiant.mods.require('stonehearth.services.server.game_master.controllers.encounters.wait_encounter')
   assert(type(cls) == 'table', 'WaitEncounter class missing')
   assert(rawget(cls, '_aoc_v762') == nil, 'already patched')
   _pin(rawget(cls, 'continue'), 'continue')
   _pin(rawget(cls, '_timer_callback'), '_timer_callback')
   V762._wrap(cls)
end

function V762.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v762_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v762_fix', true) == false then
      log:always('PATCH v762_fix SKIPPED (kill switch mods.aoc.v762_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v762_fix %s', ok and 'INSTALLED (WaitEncounter: continue keeps a live timer; a fire for an already destroyed encounter node is ignored; MP delegates to stock)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v762', _c) end)
   end
end

return V762
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c47109c7
