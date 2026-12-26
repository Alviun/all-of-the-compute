--[[
   V-1673 Someone who already holds a drink, drinks it (gate v1673_fix, default on; kill switch mods.aoc.v1673_fix=false;
   server; MPGate first; ACE only).

   A thirsty hearthling with a cup in hand can drink that cup or fetch another drink, and takes the one with the better
   mark. ACE marks a drink from its container (drinking_lib.lua:37-104, make_drink_rater :113-125); a cup is not a
   container, so the cup in hand always gets the lowest mark and an error row "nil drink quality". A hearthling who was
   interrupted between fetching and drinking therefore drops the cup, which is gone (destroy_on_uncarry), and walks off for
   another one, and the same again at the next interruption (StonehearthACE issue 74: 51 rows in forty minutes, the same
   hearthlings at every load). ACE's own comment in the action says what was meant: "If you are already carrying drink, then
   you're good to go!", and one who does not tell drinks apart already gets the full mark (the "or 1" below).

   Fix: the action for the cup in hand is not given the marking function, so it answers with ACE's own full mark. Someone
   without a drink in hand is untouched; how the drinks in containers are marked too.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1673'))
local _installed = false
local _c = { in_hand = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

-- ACE reads args.drink_rating_fn only when a drink is in hand; it finds none here
local NO_MARKS = setmetatable({}, { __index = function(_, key)
   if key == 'drink_rating_fn' then
      _c.in_hand = _c.in_hand + 1
      if _c.delivered == 0 and not V._cell_active then
         _c.delivered = 1
         pcall(function() log:always('V1673 DELIVERED #1 a hearthling with a drink in hand drinks it instead of fetching another') end)
      end
   end
   return nil
end })

function V._install(C)
   assert(type(C) == 'table' and C.does == 'stonehearth_ace:get_drink' and rawget(C, '_aoc_v1673') == nil, 'the action has another shape or is already patched')
   local orig = rawget(C, 'start_thinking')
   assert(type(orig) == 'function', 'start_thinking missing')
   C._aoc_v1673 = true
   C.start_thinking = function(self, ai, entity, args)
      if MPGate.latched() then return orig(self, ai, entity, args) end
      return orig(self, ai, entity, NO_MARKS)
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1673_fix', true) == false then
      log:always('PATCH v1673_fix SKIPPED (kill switch mods.aoc.v1673_fix=false)')
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.require('stonehearth_ace.ai.actions.drinking.get_drink_trivial_action')) end)
   if ok then pcall(function() require('lib.perf_counters').register('v1673', _c) end) end
   log:always('PATCH v1673_fix %s', ok and 'INSTALLED (a drink already in hand is drunk)' or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 595d93de
