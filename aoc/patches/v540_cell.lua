--[[
   V-540 host cell on demand (route aoc:drive_v540 via call_handlers/cell_dispatch_handler.lua,
   gated by mods.aoc.drive_rpc; harness only). The REAL ACE mechanical service singleton
   (stonehearth_ace.mechanical) with the v130 S10 debounce installed, the REAL game-loop
   scheduler, a fake network mapping for a disposable entity id (the flush is observed through an
   instance-level _update_network recorder so no real network is touched) and one injected
   registration fault: radiant.on_game_loop_once is replaced for exactly ONE _on_entity_changed
   call with a body that throws before registering, then restored.
     probe    (1) normal: one event -> scheduled; (2) fault: the injected throw -- fix (v540 on):
              the gate is open again and the dirty debt kept; control (v540 off): the gate stays
              set; (3) next real event: fix registers again; control is swallowed
     result   (a game loop later) the recorder: fix flushed the kept debt exactly once (the
              normal event's flush plus one); control flushed only the normal event
     cleanup  restores the instance seams and removes the fake mapping
   Provenance: V130._v540_cell_active is raised only around the cell's own faulted call.
]]

local CELL = {}
local FAKE_ID = 9540
local FAKE_NET = 'aoc_v540_cell_net'

local fx = {}

local function _service()
   local ms = rawget(_G, 'stonehearth_ace') and stonehearth_ace.mechanical or nil
   assert(ms, 'stonehearth_ace.mechanical missing')
   return ms
end

function CELL.probe()
   local V130 = require 'patches.v130_wins'
   local ok, r = pcall(function()
      local out = {}
      local ms = _service()
      fx.ms = ms
      local MS = radiant.mods.require('stonehearth_ace.services.server.mechanical.mechanical_service')
      out.debounce_installed = (rawget(MS, '_sperf_old__on_entity_changed') ~= nil) and 1 or 0
      out.v540_on = (radiant.util.get_config('v540_fix', true) == true) and 1 or 0
      -- a disposable mapping: the fake entity id belongs to a fake network id; the flush is
      -- recorded on the instance instead of reaching a real network
      ms._networks_by_entity[FAKE_ID] = { [FAKE_NET] = true }
      fx.mapped = true
      fx.updates = {}
      fx.old_update = rawget(ms, '_update_network')
      ms._update_network = function(self, id)
         if id == FAKE_NET then
            fx.updates[#fx.updates + 1] = radiant.gamestate.now()
            return
         end
         return MS._update_network(self, id)
      end
      local fake = { get_id = function() return FAKE_ID end }
      out.scheduled_before = ms._sperf_flush_scheduled and 1 or 0
      out.dirty_before = ms._sperf_dirty_networks and 1 or 0
      -- (1) normal event: scheduled once (a real game-loop registration)
      ms:_on_entity_changed(fake)
      out.scheduled_after_normal = ms._sperf_flush_scheduled and 1 or 0
      out.dirty_after_normal = (ms._sperf_dirty_networks and ms._sperf_dirty_networks[FAKE_NET]) and 1 or 0
      fx.first_scheduled = out.scheduled_after_normal == 1
      return out
   end)
   if not ok then return { ok = false, ok_n = 0, err = tostring(r) } end
   r.ok = true; r.ok_n = 1
   return r
end

-- Runs after the normal flush landed: the injected registration fault, then the next real event.
function CELL.fault()
   local V130 = require 'patches.v130_wins'
   local ok, r = pcall(function()
      local out = {}
      local ms = assert(fx.ms, 'no service from probe')
      out.flushes_before = #fx.updates
      out.scheduled_before = ms._sperf_flush_scheduled and 1 or 0
      out.dirty_before = ms._sperf_dirty_networks and 1 or 0
      local fake = { get_id = function() return FAKE_ID end }
      -- exactly one call with a throwing registration
      local real = radiant.on_game_loop_once
      radiant.on_game_loop_once = function() error('aoc v540 cell: injected registration fault', 0) end
      V130._v540_cell_active = true
      local okf, errf = pcall(ms._on_entity_changed, ms, fake)
      V130._v540_cell_active = false
      radiant.on_game_loop_once = real
      out.fault_threw = (not okf) and 1 or 0
      out.fault_err = okf and '' or tostring(errf)
      out.scheduled_after_fault = ms._sperf_flush_scheduled and 1 or 0
      out.dirty_kept_after_fault = (ms._sperf_dirty_networks and ms._sperf_dirty_networks[FAKE_NET]) and 1 or 0
      out.token_after_fault = ms._sperf_flush_token and 1 or 0
      -- the next real event: fix registers a new token, control is swallowed by the stuck gate
      ms:_on_entity_changed(fake)
      out.scheduled_after_next = ms._sperf_flush_scheduled and 1 or 0
      out.token_after_next = ms._sperf_flush_token and 1 or 0
      local c = V130._v540 or {}
      out.registrations = c.registrations or -1; out.flushes = c.flushes or -1; out.registration_throws = c.registration_throws or -1
      out.stale = c.stale_callbacks or -1; out.uncertain = c.uncertain or -1; out.recovered = c.recovered or -1; out.cell_recovered = c.cell_recovered or -1; out.delivered = c.delivered or -1
      return out
   end)
   if not ok then return { ok = false, ok_n = 0, err = tostring(r) } end
   r.ok = true; r.ok_n = 1
   return r
end

function CELL.result()
   local ok, r = pcall(function()
      local out = {}
      local ms = assert(fx.ms, 'no service from probe')
      out.flushes_total = #fx.updates
      out.scheduled_now = ms._sperf_flush_scheduled and 1 or 0
      out.dirty_now = (ms._sperf_dirty_networks and ms._sperf_dirty_networks[FAKE_NET]) and 1 or 0
      return out
   end)
   if not ok then return { ok = false, ok_n = 0, err = tostring(r) } end
   r.ok = true; r.ok_n = 1
   return r
end

function CELL.cleanup()
   local out = {}
   pcall(function()
      local ms = fx.ms
      if ms then
         if fx.mapped then ms._networks_by_entity[FAKE_ID] = nil end
         if ms._sperf_dirty_networks then ms._sperf_dirty_networks[FAKE_NET] = nil end
         -- the control leg's stuck gate is released here so the disposable world keeps flushing
         if ms._sperf_flush_scheduled and radiant.util.get_config('v540_fix', true) ~= true then
            ms._sperf_flush_scheduled = nil
            out.control_gate_released = 1
         end
         rawset(ms, '_update_network', fx.old_update)
         out.restored = 1
      end
   end)
   fx = {}
   out.ok = true; out.ok_n = 1
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v540_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 465b256a
