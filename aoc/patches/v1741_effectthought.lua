--[[
   V-1741 A thought lasts as long as the effect it comes from (gate v1741_fix, default on; kill switch
   mods.aoc.v1741_fix=false; server; MPGate first; ACE only).

   With ACE an effect can name a thought (beer: Merry Time, 5 h and 12 mood). Two things part them:
     - AceBuff:_create_buff (ace_buff.lua:85-87) gives the thought when the effect begins. When it is given again
       (on_repeat_add, :266-311) the effect starts its time over and the thought does not: a second beer prolongs the
       effect, and the joy ends with the first one.
     - of the effects in one group only the strongest stays (AceBuffsComponent:add_buff, ace_buffs_component.lua:285-313):
       brandy's Jolly Time takes the place of Merry Time, which took the place of Relaxing Time. The effect goes, its
       thought stays, and three drinks in rising order gave 8 + 12 + 18.
   Fix: when an effect starts its time over and its thought would end before it, the thought is given again; it does not
   stack, so the new one takes the place of the old. When an effect takes a weaker one's place, the weaker one's thought
   goes with it, unless both name the same thought.

   The whiteout is left as ACE has it: -12 for the first half hour of a storm. With this rule everybody who works outside
   would carry -12 all day, which is another storm, not a corrected one.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1741'))
local _installed = false
local _c = { renewed = 0, replaced = 0, faults = 0, delivered = 0, delivered_replaced = 0 }
V.counters = _c
V._cell_active = false
V.LEFT_ALONE = { ['stonehearth:thoughts:weather:whiteout_debuff'] = true }

-- the time at which the entity's newest live thought of this key ends; false when there is none, math.huge without an end
function V._thought_end(entity, key)
   local thoughts, happiness = entity:get_component('stonehearth:thoughts'), entity:get_component('stonehearth:happiness')
   if not thoughts or not happiness then return nil end
   for _, responses in pairs(thoughts:_get_categories(key)) do      -- a trait may answer with a thought of its own
      if responses[1] then key = responses[1].thought_key end
      break
   end
   if not key then return nil end
   local now, ends = stonehearth.calendar:get_elapsed_time(), false
   happiness:_each_thought(key, function(event)
      if happiness:_is_active_thought(event, now) then ends = event.end_time or math.huge; return true end
   end)
   return ends
end

function V._keep(buff)
   local key, expires = buff._json.thought, buff._sv.expire_time
   local entity = buff._sv._entity
   if not key or not expires or V.LEFT_ALONE[key] or not entity or not entity:is_valid() then return end
   local buffs = entity:get_component('stonehearth:buffs')
   if not buffs or buffs._sv.buffs[buff._sv.uri] ~= buff then return end      -- it has just grown into a stronger effect
   local ends = V._thought_end(entity, key)
   if ends == nil or (ends and ends >= expires) then return end
   radiant.entities.add_thought(entity, key)
   _c.renewed = _c.renewed + 1
   if _c.delivered == 0 and not V._cell_active then
      _c.delivered = 1
      pcall(function() log:always('V1741 DELIVERED #1 %s: %s starts over with its effect', tostring(entity), key) end)
   end
end

function V._install_buff(Buff)
   assert(type(Buff) == 'table' and rawget(Buff, '_aoc_v1741') == nil, 'Buff missing or already patched')
   local orig = Buff.on_repeat_add
   assert(type(orig) == 'function', 'on_repeat_add missing')
   rawset(Buff, '_aoc_v1741', true)
   Buff.on_repeat_add = function(self, options, ...)
      local started_over = orig(self, options, ...)
      if started_over and self._json and self._json.thought and not MPGate.latched() then
         local ok, err = pcall(V._keep, self)
         if not ok then _c.faults = _c.faults + 1; radiant.report_error(tostring(err)) end
      end
      return started_over
   end
end

-- what the effect's file says of its group and thought, read once
local _info = {}
local function info(uri)
   local i = _info[uri]
   if i == nil then
      local json = radiant.resources.load_json(uri, true, false)
      i = json and json.category and json.unique_in_category and { category = json.category, thought = json.thought or false } or false
      _info[uri] = i
   end
   return i
end

-- the thoughts of the effects this one may take the place of; nil when there are none
local function weaker(self, uri)
   local sv = self._sv
   if type(uri) ~= 'string' or not sv or not sv.buffs or sv.buffs[uri] then return nil end
   local mine = info(uri)
   local group = mine and sv.buffs_by_category and sv.buffs_by_category[mine.category]
   if not group then return nil end
   local list
   for other in pairs(group) do
      local theirs = sv.buffs[other] and info(other)
      if theirs and theirs.thought and theirs.thought ~= mine.thought then
         list = list or {}
         list[other] = theirs.thought
      end
   end
   return list
end

function V._install_component(C)
   assert(type(C) == 'table' and rawget(C, '_aoc_v1741') == nil, 'BuffsComponent missing or already patched')
   local add = C.add_buff
   assert(type(add) == 'function', 'add_buff missing')
   rawset(C, '_aoc_v1741', true)
   C.add_buff = function(self, uri, ...)
      if MPGate.latched() then return add(self, uri, ...) end
      local list = weaker(self, uri)
      if not list then return add(self, uri, ...) end
      local buff = add(self, uri, ...)
      local sv = self._sv
      if sv and sv.buffs and sv.buffs[uri] then      -- it was let in, and its creature is still here
         for other, thought in pairs(list) do
            if not sv.buffs[other] and radiant.entities.has_thought(self._entity, thought) then
               radiant.entities.remove_thought(self._entity, thought)
               _c.replaced = _c.replaced + 1
               if _c.delivered_replaced == 0 and not V._cell_active then
                  _c.delivered_replaced = 1
                  pcall(function() log:always('V1741 DELIVERED #2 %s: %s went with its effect when %s took its place', tostring(self._entity), thought, uri) end)
               end
            end
         end
      end
      return buff
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1741_fix', true) == false then
      log:always('PATCH v1741_fix SKIPPED (kill switch mods.aoc.v1741_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V._install_buff(radiant.mods.require('stonehearth.components.buffs.buff'))
      V._install_component(radiant.mods.require('stonehearth.components.buffs.buffs_component'))
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1741', _c) end) end
   log:always('PATCH v1741_fix %s', ok and 'INSTALLED (a thought lasts as long as the effect it comes from)' or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b53e69fb
