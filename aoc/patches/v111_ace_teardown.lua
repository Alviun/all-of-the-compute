--[[
   V111TEARDOWN (gate v111_teardown_fix, default ON since V-807/CR-44: the same nil also fires on every in-game load,
   batch 76 3/3; it was off with V-111's unrelated collect gate since G-649 p8) --
   source fix for the ACE presence teardown race (G-643 p8/V-111),
   G-645 p2/p4 form: `_installed` commits only AFTER a successful TXN
   (a failed install may retry on a later call), and the vulnerable
   body is exact-bodyguarded (source + linedefined + lastlinedefined
   against the frozen ACE shape), fail-open for anything else.

   Mechanism (R95 boundary error, attributed): during quit-to-menu the
   presence entity is destroyed while storage components still tear
   down; ace_storage_component:_consider_marking_changed calls
   stonehearth.presence:is_multiplayer(), whose ACE body
   (ace_presence_service.lua:3-6) indexes a nil component. The wrapper
   answers false for a torn-down presence entity/component and
   delegates exactly otherwise. R103/R107: two full cycle runs, zero
   presence signatures. Multiplayer (lib.mp_gate latched) delegates to
   the ACE body first.
]]

local TXN = require 'lib.txn_install'
local MPGate = require 'lib.mp_gate'

local V111T = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v111'))
local _installed = false

-- Frozen ACE body shape (ace_presence_service.lua:3-6).
local ACE_SHAPE = { src = 'ace_presence_service', from = 3, to = 6 }

local function _body(t)
   local svc = stonehearth.presence
   assert(type(svc) == 'table', 'presence-servicen saknas')
   local orig = svc.is_multiplayer
   assert(type(orig) == 'function', 'is_multiplayer saknas')
   assert(rawget(svc, 'is_multiplayer') == nil, 'instansslotten redan ockuperad')
   local d = debug.getinfo(orig, 'S')
   assert(d and type(d.source) == 'string'
      and d.source:find(ACE_SHAPE.src, 1, true)
      and d.linedefined == ACE_SHAPE.from
      and d.lastlinedefined == ACE_SHAPE.to,
      ('is_multiplayer matchar inte fryst ACE-shape (fail-open): %s:%s-%s')
         :format(tostring(d and d.source), tostring(d and d.linedefined),
                 tostring(d and d.lastlinedefined)))

   t:fault('before_mut')   -- injection point for the cell's retry arm
   t:mut(svc, 'is_multiplayer', function(self)
      if MPGate.latched() then
         return orig(self)
      end
      local sv = rawget(self, '_sv')
      local e = sv and sv._presence_entity
      if not e or not e.is_valid or not e:is_valid() then
         return false
      end
      if not e:get_component('stonehearth:presence') then
         return false
      end
      return orig(self)
   end)
end

function V111T.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   if radiant.util.get_config('v111_teardown_fix', true) ~= true then
      _installed = true   -- kill switch off is terminal for this boot
      log:always('PATCH v111_teardown_fix SKIPPED (kill switch v111_teardown_fix=false)')
      return
   end
   local ok, err = TXN.run('v111_teardown_fix', _body)
   if ok then
      _installed = true   -- commit AFTER successful write (G-645 p2)
      log:always('PATCH v111_teardown_fix INSTALLED (nil guard on presence:is_multiplayer; TXN; exact body shape)')
   else
      -- _installed stays false: a later install call may retry.
      log:always('PATCH v111_teardown_fix SKIPPED err=' .. tostring(err))
   end
end

-- Fixture surface (V111 cell): drive the install transactionally with
-- an optional fault arm, against the real slot. Cell gate only.
function V111T._test_txn(fault_arm)
   return TXN.run('v111_teardown_fix', _body, fault_arm)
end

return V111T
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 233d0e4f
