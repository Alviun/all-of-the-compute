--[[
   V451SAVELEG (client, gate v451_save_leg, default OFF -- G-664 p7 M3
   leg A). Polls the server activation cell's phase and, exactly once,
   saves the game the moment starvation holds (retained post-exhaust
   finder waiting). Save id is fixed so the load leg can find it.
   Save route verified against ACE pre_save_call_handler.lua:53 and
   stock save_view.js:180: _radiant.call('radiant:client:save_game',
   save_id, args).
]]

local V451SL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v451sl'))
local _installed = false

local SAVE_ID = 'v451_m3'

function V451SL.install(ctx)
   if ctx ~= 'client' or _installed then
      return
   end
   _installed = true
   if radiant.util.get_config('v451_save_leg', false) ~= true then
      return
   end
   local saved = false
   local t
   -- Same client-VM interval form as v461_client (proven live).
   t = radiant.set_realtime_interval('v451 save poll', 5000, function()
      if saved then
         if t then t:destroy(); t = nil end
         return
      end
      _radiant.call('aoc:get_v451_act_phase')
         :done(function(r)
            if saved then
               return
            end
            if r and r.phase == 'starved_hold' then
               saved = true
               if t then t:destroy(); t = nil end
               _radiant.call('radiant:client:save_game', SAVE_ID, { name = SAVE_ID })
                  :done(function()
                     log:always('V451SAVE sparad (id=%s)', SAVE_ID)
                  end)
                  :fail(function(e)
                     log:always('V451SAVE FAIL save_game avvisades (%s)', tostring(e and e.reason or e))
                  end)
            end
         end)
         :fail(function()
            -- Server VM not ready yet or cell off: keep polling; the
            -- poll itself is the retry.
         end)
   end)
   log:always('PATCH v451_save_leg INSTALLED (saves at starved_hold, id=%s)', SAVE_ID)
end

return V451SL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 0be1f135
