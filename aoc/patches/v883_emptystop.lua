--[[
   V-883 (gate v883_fix, default on; kill switch mods.aoc.v883_fix=false; SP only via lib.mp_gate; Codex G-1225 SP04-H2,
   Alviun 2026-10-30 "allt som går att göra ifrån codex"). EatCarrying (stonehearth/ai/actions/eat_carrying_action.lua)
   and ACE's DrinkCarrying (stonehearth_ace/ai/actions/drinking/drink_carrying_action.lua) define `stop` with an empty
   body (:18-19). The engine still calls it through the full engine-to-Lua bridge when such an action finishes or is
   interrupted (F5BFE0 -> LuaAction +B0 -> 10CB860('stop'), return unused), the same as for an action that has no stop
   at all, which most actions do not.

   Fix: only these two classes, only when their own `stop` slot holds exactly the pinned empty body (span and body hash)
   and nothing else provides a `stop` once that slot is cleared (the class chain is checked after the clear and the slot
   put back otherwise). The empty functions are kept and put back when the session latches multiplayer. No other empty
   method is touched: a missing start_thinking has its own engine meaning (G-1225), and run, the stop_thinking/start
   order and every eating or drinking rule are unchanged.
]]

local MPGate = require 'lib.mp_gate'

local V883 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v883'))
local _installed = false
local _c = { removed = 0, restored = 0, skipped = 0 }
V883.counters = _c

-- stonehearth release-949 / stonehearth_ace 0.9.6.22: span and string.dump body hash (V-630's body_hash form)
local TARGETS = {
   { name = 'EatCarrying', module = 'stonehearth.ai.actions.eat_carrying_action', src = 'ai/actions/eat_carrying_action.lua',
     pin = { 18, 19, '8529e9bb:128' } },
   { name = 'DrinkCarrying', module = 'stonehearth_ace.ai.actions.drinking.drink_carrying_action', src = 'ai/actions/drinking/drink_carrying_action.lua',
     pin = { 18, 19, '8529e9bb:128' } },
}
V883.TARGETS = TARGETS
local _removed = {}   -- class -> the empty stop it held

local function _pinned(fn, t)
   if type(fn) ~= 'function' then return false, 'no own stop' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('\\', '/')
   if src:sub(-#t.src) ~= t.src or d.linedefined ~= t.pin[1] or d.lastlinedefined ~= t.pin[2] then
      return false, 'stop drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
   end
   local h, why = require('patches.v630_legacylist').body_hash(fn)
   if h ~= t.pin[3] then return false, 'stop body differs: read ' .. tostring(h or why) end
   return true
end

-- true when the class's own empty stop was cleared and nothing is inherited in its place
function V883._clear(C, t)
   if type(C) ~= 'table' or rawget(C, '_aoc_v883') ~= nil then return false, 'missing or already patched' end
   local own = rawget(C, 'stop')
   local ok, why = _pinned(own, t)
   if not ok then return false, why end
   rawset(C, 'stop', nil)
   if C.stop ~= nil then
      rawset(C, 'stop', own)   -- a parent provides stop: keep the original
      return false, 'an inherited stop would show through'
   end
   rawset(C, '_aoc_v883', true)
   _removed[C] = own
   return true
end

function V883._restore_all(why)
   for C, own in pairs(_removed) do
      if rawget(C, 'stop') == nil then
         rawset(C, 'stop', own)
         _c.restored = _c.restored + 1
      end
   end
   _removed = {}
   log:always('V883 multiplayer latched (%s): the empty stop methods are back', tostring(why))
end

function V883.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v883_fix', true) == false then
      log:always('PATCH v883_fix SKIPPED (kill switch mods.aoc.v883_fix=false)')
      return
   end
   if MPGate.latched_for('v883_fix') then
      log:always('PATCH v883_fix SKIPPED (multiplayer session: stock)')
      return
   end
   local done, notes = {}, {}
   for _, t in ipairs(TARGETS) do
      local okR, C = pcall(function() return radiant.mods.require(t.module) end)
      local ok, why = false, 'class missing'
      if okR and type(C) == 'table' then ok, why = V883._clear(C, t) end
      if ok then
         _c.removed = _c.removed + 1
         done[#done + 1] = t.name
      else
         _c.skipped = _c.skipped + 1
         notes[#notes + 1] = t.name .. ': ' .. tostring(why)
      end
   end
   if #done == 0 then
      log:always('PATCH v883_fix SKIPPED (%s)', table.concat(notes, '; '))
      return
   end
   pcall(function() MPGate.subscribe('v883', function(why) if MPGate.latched_for('v883_fix') then V883._restore_all(why) end end) end)
   pcall(function() require('lib.perf_counters').register('v883', _c) end)
   log:always('PATCH v883_fix INSTALLED (empty stop removed from %s%s; MP puts them back)', table.concat(done, ', '),
      #notes > 0 and (' -- kept: ' .. table.concat(notes, '; ')) or '')
end

return V883
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ce68fb6c
