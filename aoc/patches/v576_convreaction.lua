--[[
   V-576 the last talk before a conversation's conclusion plays its whole animation (v576_fix, default on; kill switch
   mods.aoc.v576_fix=false; server; lib.mp_gate first). Alviun 2026-12-12, after the video of every cut reaction:
   «vi borde göra 576 löst».

   DefaultConversationScript:should_play_entire_animation (stonehearth/data/conversation/default/
   default_conversation_script.lua:56-70) means to let the speaker of the last step before CONCLUSION finish its
   animation instead of handing over at the animation's response frame. Its only caller,
   ConversationManager:_get_talk_animation_data (services/server/conversation/conversation_manager.lua:297-317, :304),
   passes its stage + 1 ("since step for this stage is not incremented until after the animation plays") and the
   steps already finished. The script then reads the stage after next (:64) and waits for a step that never talks
   (current_step == max_steps, :63; a talk only starts while step < max_steps, :200), so it never says yes there.
   The last reaction (DEFAULT_STAGES, ACE's MEDIUM_STAGES) or greeting (ACE's SHORT_STAGES) hands over at its response
   frame and is cut when the conclusion starts: the initiator's talk task is replaced at once
   (ConversationComponent:_on_talk), the other's after the conclusion offset. 0.03-3.37 s of each reaction animation.

   Fix: a wrapper on the pinned script function, with the manager's pinned call as its premise. When the body says no,
   the step about to talk is this stage's last (current_step + 1 == max_steps) and the stage after this one
   (stage_number, which is already this stage + 1) is CONCLUSION, the answer is yes: the talk has no response frame,
   ends with its animation, and the conclusion follows it. Every other step, the body's own yes, and the other
   conversation scripts (humanoid_to_animal and ACE's spooky ones define their own function) are untouched.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v576'))

local _installed = false
local _c = { calls = 0, full = 0, mp = 0, faults = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

V.PIN = { 'stonehearth/data/conversation/default/default_conversation_script.lua', 56, 70, 'c011315f:599' }
V.CALLER_PIN = { 'stonehearth/services/server/conversation/conversation_manager.lua', 297, 317, 'efd1b11a:908' }
V.CLASS = 'stonehearth.data.conversation.default.default_conversation_script'
V.CALLER = 'stonehearth.services.server.conversation.conversation_manager'

V._deps = {
   body_hash = function(fn) return require('patches.thought_icon_guard').body_hash(fn) end,
   stages = function() return stonehearth.constants.conversation.stages end,
}

local function _pinned(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = V._deps.body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end
V._pinned = _pinned

-- true when the step about to talk is the last one of the stage before CONCLUSION (the manager's arguments, :304)
function V.last_before_conclusion(cm, stage_name, stage_number, current_step, max_steps)
   local st = V._deps.stages()
   if stage_name == st.CONCLUSION then return false end
   if type(current_step) ~= 'number' or type(max_steps) ~= 'number' or current_step + 1 ~= max_steps then return false end
   return cm:get_stage_name(stage_number) == st.CONCLUSION
end

function V.wrap(orig)
   return function(self, cm, stage_name, stage_number, current_step, max_steps, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, cm, stage_name, stage_number, current_step, max_steps, ...)
      end
      _c.calls = _c.calls + 1
      local r = orig(self, cm, stage_name, stage_number, current_step, max_steps, ...)
      if r then return r end
      local ok, full = pcall(V.last_before_conclusion, cm, stage_name, stage_number, current_step, max_steps)
      if not ok then
         _c.faults = _c.faults + 1
         return r
      end
      if not full then return r end
      _c.full = _c.full + 1
      if _c.delivered == 0 and not V._cell_active then
         _c.delivered = 1
         pcall(function() log:always('V576 DELIVERED #1 the last talk before a conversation\'s conclusion played its whole animation (stage %s)', tostring(stage_name)) end)
      end
      return true
   end
end

function V._install(S, M)
   assert(type(S) == 'table' and rawget(S, '_aoc_v576') == nil, 'DefaultConversationScript missing or already patched')
   local ok, why = _pinned(rawget(S, 'should_play_entire_animation'), V.PIN)
   assert(ok, 'should_play_entire_animation is not the pinned body: ' .. tostring(why))
   -- the premise: the caller still passes stage + 1 and the finished steps; a corrected caller would make this wrong
   assert(type(M) == 'table', 'ConversationManager missing')
   ok, why = _pinned(rawget(M, '_get_talk_animation_data'), V.CALLER_PIN)
   assert(ok, '_get_talk_animation_data is not the pinned caller: ' .. tostring(why))
   rawset(S, '_aoc_v576', true)
   S.should_play_entire_animation = V.wrap(rawget(S, 'should_play_entire_animation'))
end

function V.state()
   local s = {}
   for k, v in pairs(_c) do s[k] = v end
   return s
end

function V._reset()
   _installed = false
   for k in pairs(_c) do _c[k] = 0 end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v576_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v576_fix', true) == false then
      log:always('PATCH v576_fix SKIPPED (kill switch mods.aoc.v576_fix=false)')
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.require(V.CLASS), radiant.mods.require(V.CALLER)) end)
   if not ok then
      log:always('PATCH v576_fix SKIPPED err=%s', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v576', _c) end)
   log:always('PATCH v576_fix INSTALLED (the last talk before a conversation\'s conclusion plays its whole animation instead of being cut by the conclusion)')
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file eed2611c
