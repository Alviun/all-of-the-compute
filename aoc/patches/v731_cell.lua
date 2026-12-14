--[[
   V-731 harness fixture (route aoc:drive_v731 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only). Real bulletins through stonehearth.bulletin_board:post_bulletin and the real Bulletin:set_data (with
   ACE's mixin and V-612's wrapper in front), disposable oak logs as zoom targets (never placed). A target dies through
   radiant.entities.destroy_entity, whose radiant:entity:pre_destroy reaches every listener still registered on it; the
   oracle is whether the bulletin is still on the board after each death. One RPC:
     run   retarget A -> B -> C (A dies, B dies, then C), nil target (A2, then data without a target; A2 dies) and ACE's
           tracking flow (create_tracking_bulletin's post/set_type/set_data/set_sticky/set_close_on_handle on T, then the
           caller's second seam call; T dies). Then every fixture bulletin still on the board is removed and every log
           still valid destroyed. V731._cell_active books the fix's releases as cell provenance.
]]

local CELL = {}
local PLAYER = 'player_1'
local URI = 'stonehearth:resources:wood:oak_log'
local TITLE = 'aoc v731 cell'

local function V()
   local m = require 'patches.v731_bulletintarget'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end
local function present(id) return stonehearth.bulletin_board:get_bulletin(id) ~= nil and 1 or 0 end

function CELL.run()
   local out = {}
   local made, ids = {}, {}
   local function ent()
      local e = radiant.entities.create_entity(URI, { owner = PLAYER })
      made[#made + 1] = e
      return e
   end
   local function kill(e) if e and e:is_valid() then radiant.entities.destroy_entity(e) end end
   local function post(target)
      local b = stonehearth.bulletin_board:post_bulletin(PLAYER):set_type('info'):set_data({ title = TITLE, zoom_to_entity = target })
      ids[#ids + 1] = b:get_id()
      return b, b:get_id()
   end
   local V731 = V()
   out.fix_live_n = rawget(radiant.mods.require('stonehearth.services.server.bulletin_board.bulletin'), '_aoc_v731') == true and 1 or 0
   local c = V731.counters
   local c0 = { rr = c.retired_rebind, st = c.same_target, nt = c.nil_targets, stale = c.stale_callbacks, cr = c.cell_released,
                fail = c.release_failures, binds = c.binds }
   V731._cell_active = true
   local ok, err = pcall(function()
      local A, B, C = ent(), ent(), ent()
      local b, id = post(A)
      b:set_data({ title = TITLE, zoom_to_entity = B })
      b:set_data({ title = TITLE, zoom_to_entity = C })
      kill(A); out.after_A = present(id)
      kill(B); out.after_B = present(id)
      kill(C); out.after_C = present(id)

      local A2 = ent()
      local b2, id2 = post(A2)
      b2:set_data({ title = TITLE .. ' (no target)' })
      kill(A2); out.nil_after = present(id2)

      local T = ent()
      local b3 = stonehearth.bulletin_board:post_bulletin(PLAYER):set_type('quest_target')
         :set_data({ title = TITLE .. ' (tracking)', zoom_to_entity = T }):set_sticky(true):set_close_on_handle(false)
      local id3 = b3:get_id()
      ids[#ids + 1] = id3
      b3:_listen_for_target_entity_destruction()
      out.tracking_before = present(id3)
      kill(T); out.tracking_after = present(id3)
   end)
   V731._cell_active = false
   if not ok then out.err = tostring(err) end
   local removed, destroyed = 0, 0
   for _, id in ipairs(ids) do
      if present(id) == 1 then
         stonehearth.bulletin_board:remove_bulletin(id)
         removed = removed + 1
      end
   end
   for _, e in ipairs(made) do
      if e:is_valid() then
         radiant.entities.destroy_entity(e)
         destroyed = destroyed + 1
      end
   end
   out.cleanup_removed, out.cleanup_destroyed, out.bulletins = removed, destroyed, #ids
   out.d_retired_rebind = c.retired_rebind - c0.rr
   out.d_same_target = c.same_target - c0.st
   out.d_nil_targets = c.nil_targets - c0.nt
   out.d_stale = c.stale_callbacks - c0.stale
   out.d_cell_released = c.cell_released - c0.cr
   out.d_release_failures = c.release_failures - c0.fail
   out.d_binds = c.binds - c0.binds
   out.debt = #V731.debt
   out.delivered = c.delivered
   return out
end

function CELL.drive(cmd, arg)
   if cmd == 'run' then return CELL.run() end
   error('unknown v731 cell command ' .. tostring(cmd))
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 858196b2
