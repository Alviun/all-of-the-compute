--[[
   V-1094 harness fixture (route aoc:drive_v1094 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only, nothing at load). Two calls; nothing in the world is written but one disposable
   transient entity, destroyed by 'read'.
     run    The LIVE UseConsumableOnCondition._consider_using (the replica, or ACE's body with the switch off) is called on
            a stand-in instance whose condition answers from a value the drive sets: three negative calls, then two
            positive ones. The stand-in names a disposable entity as its wearer, and a listener on it collects the
            event 'stonehearth_ace:equipped_consumable:usable' (sent async, so it arrives on a later loop).
     read   The events that arrived, how many distinct payloads, and whether each payload reads the CURRENT answer when
            called (the answer is turned false first); then the listener and the entity are destroyed.
]]

local CELL = {}
local PATH = 'stonehearth_ace.data.buffs.scripts.use_consumable_on_condition'
local S = nil

local function V()
   local m = require 'patches.v1094_consumablecheck'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

local function teardown()
   if not S then return end
   pcall(function() S.listener:destroy() end)
   pcall(function() if S.entity:is_valid() then radiant.entities.destroy_entity(S.entity) end end)
   S = nil
end

function CELL.drive(cmd, arg)
   if cmd == 'run' then
      teardown()
      local V1094 = V()
      local UC = radiant.mods.require(PATH)
      local st = { answer = false, payloads = {} }
      st.entity = radiant.entities.create_entity('stonehearth:object:transient', { owner = '' })
      st.listener = radiant.events.listen(st.entity, 'stonehearth_ace:equipped_consumable:usable', function(fn)
         st.payloads[#st.payloads + 1] = fn
      end)
      S = st
      local stand_in = setmetatable({ _entity = st.entity, _use_condition = { type = 'aoc_cell' } }, { __index = UC })
      stand_in._consider_using_condition = function() return st.answer end
      local c0 = V1094.counters.negative
      V1094._cell_active = true
      local ok, err = pcall(function()
         for _ = 1, 3 do UC._consider_using(stand_in) end
         st.answer = true
         for _ = 1, 2 do UC._consider_using(stand_in) end
      end)
      V1094._cell_active = false
      return { installed = rawget(UC, '_consider_using') == V1094._replica, ran = ok, err = ok and '' or tostring(err):sub(1, 200),
               negative_counted = V1094.counters.negative - c0 }
   elseif cmd == 'read' then
      if not S then return { present = false } end
      local r = { present = true, events = #S.payloads }
      local distinct, reads = 0, 0
      S.answer = false
      for k, fn in ipairs(S.payloads) do
         local new = true
         for j = 1, k - 1 do if S.payloads[j] == fn then new = false end end
         if new then distinct = distinct + 1 end
         local okc, v = pcall(fn)
         if okc and v == false then reads = reads + 1 end
      end
      r.distinct, r.reads_current = distinct, reads
      teardown()
      r.torn_down = S == nil
      return r
   end
   error('unknown cmd ' .. tostring(cmd))
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5dc6048a
