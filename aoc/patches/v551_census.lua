--[[
   V-551 read-only census (gate v551_census, default OFF; no product change, no receipt). Stock carrying_ai_pack.json
   lists BOTH 'stonehearth:actions:pickup_item_on_table_action' (:5) and 'stonehearth:actions:pickup_item_on_table'
   (:11); manifest.json:268-269 maps both aliases to ai/actions/pickup_item_on_table_action.lua, a compound action
   for the activity 'stonehearth:pickup_item_on_table'. AIComponent refcounts per URI (ai_component.lua:244-252), so
   the two aliases reach the native ActionIndex as two keys (:278-303). Whether that costs anything beyond the
   second key is the open question (Verified next gate: observe both keys' submission and the actual entries on a
   plain base human; measure construction before any saving is claimed).

   What is counted, all through pass-through wrappers that call the current owner first-class and unchanged:
     - native acknowledgements: AIComponent:_queue_action_index_changed_notification (:428-448) runs on the AI thread
       after ActionIndex:add_action/remove_action returned (:298-303, :341-346); per AI component and key the live
       add/remove balance and the entry (constructor) table, whether the two keys carry the SAME entry;
     - frames: AIComponent:create_execution_frame (:473-479), which registers every frame by activity (:481-488),
       for the target activity, 'stonehearth:top' and every other activity (the positive control that child frames
       pass through this method);
     - constructions: instantiate_action on each distinct entry seen for the two keys (one wrapper per factory table),
       counting how often the ActionIndex builds an action for those entries.
   Nothing writes into AI state, _sv, the entries' fields other than the instance-level instantiate_action slot,
   or the event bus. Install after V128Slots (its wrapper owns _queue_action_index_changed_notification first).
]]

local V551 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v551'))
local _installed = false

local ACTIVITY = 'stonehearth:pickup_item_on_table'
local KEY_A = 'stonehearth:actions:pickup_item_on_table'
local KEY_B = 'stonehearth:actions:pickup_item_on_table_action'
V551.ACTIVITY, V551.KEY_A, V551.KEY_B = ACTIVITY, KEY_A, KEY_B

local _c = { acks_add_a = 0, acks_add_b = 0, acks_remove_a = 0, acks_remove_b = 0, acks_other_key = 0,
             ai_both = 0, ai_both_same_entry = 0, ai_both_distinct_entry = 0, entries_a = 0, entries_b = 0,
             frames_target = 0, frames_top = 0, frames_other = 0, constructions = 0, factories_wrapped = 0, err = 0 }
V551.counters = _c

-- Per AI component (weak): { a = live adds, b = live adds, ea = entry, eb = entry, both = true once counted }
local _per_ai = setmetatable({}, { __mode = 'k' })
-- Entries seen (weak): entry -> { a = true, b = true }
local _entries = setmetatable({}, { __mode = 'k' })
V551._per_ai, V551._entries = _per_ai, _entries

local AIC_FILE = 'components/ai/ai_component.lua'
local PINS = {
   _queue_action_index_changed_notification = { AIC_FILE, 428, 448, '78c6d8bf:1101' },
   create_execution_frame = { AIC_FILE, 473, 479, '3d2953a1:468' },
}
V551.PINS = PINS

function V551.body_hash(fn)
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
   for k = 1, #body do
      h = (h * 33 + body:byte(k)) % 4294967296
   end
   return string.format('%08x:%d', h, #body)
end

local function _src(fn)
   local d = debug.getinfo(fn, 'S')
   return tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower(), d
end

-- The current owner of a slot: the pinned stock body or an AOC wrapper (V128Slots / V575 census); anything else
-- is foreign and refused.
local function _owner(fn, p)
   if type(fn) ~= 'function' then return nil, 'missing' end
   local src, d = _src(fn)
   if src:find('aoc/patches/', 1, true) then return 'aoc' end
   local n = #p[1]
   if src:sub(-n) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3] and V551.body_hash(fn) == p[4] then
      return 'stock'
   end
   return nil, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(V551.body_hash(fn))
end
V551._owner = _owner

local function _wrap_factory(entry)
   if type(entry) ~= 'table' or rawget(entry, '_aoc_v551') ~= nil then return end
   local inner = entry.instantiate_action
   if type(inner) ~= 'function' then return end
   rawset(entry, '_aoc_v551', true)
   rawset(entry, 'instantiate_action', function(f, ...)
      _c.constructions = _c.constructions + 1
      return inner(f, ...)
   end)
   _c.factories_wrapped = _c.factories_wrapped + 1
end

local function _note(ai, add_remove, key, entry)
   local tag = (key == KEY_A and 'a') or (key == KEY_B and 'b') or nil
   if tag == nil then
      _c.acks_other_key = _c.acks_other_key + 1
      return
   end
   local per = _per_ai[ai]
   if per == nil then
      per = { a = 0, b = 0 }
      _per_ai[ai] = per
   end
   if add_remove == 'add' then
      per[tag] = per[tag] + 1
      _c['acks_add_' .. tag] = _c['acks_add_' .. tag] + 1
      if entry ~= nil then
         per['e' .. tag] = entry
         local seen = _entries[entry]
         if seen == nil then
            seen = {}
            _entries[entry] = seen
         end
         if not seen[tag] then
            seen[tag] = true
            _c['entries_' .. tag] = _c['entries_' .. tag] + 1
         end
         _wrap_factory(entry)
      end
      if not per.both and per.a > 0 and per.b > 0 then
         per.both = true
         _c.ai_both = _c.ai_both + 1
         if rawequal(per.ea, per.eb) then
            _c.ai_both_same_entry = _c.ai_both_same_entry + 1
         else
            _c.ai_both_distinct_entry = _c.ai_both_distinct_entry + 1
         end
      end
   elseif add_remove == 'remove' then
      per[tag] = per[tag] - 1
      _c['acks_remove_' .. tag] = _c['acks_remove_' .. tag] + 1
   end
end

-- Read-only view of one AI component for the cell.
function V551.snapshot_ai(ai)
   local per = _per_ai[ai]
   if per == nil then return nil end
   return { a = per.a, b = per.b, same_entry = (per.ea ~= nil and rawequal(per.ea, per.eb)) and 1 or 0,
            has_ea = per.ea ~= nil and 1 or 0, has_eb = per.eb ~= nil and 1 or 0 }
end

function V551.arm(AIC)
   assert(type(AIC) == 'table', 'AIComponent missing')
   assert(rawget(AIC, '_aoc_v551') == nil, 'already installed')
   local q = AIC._queue_action_index_changed_notification
   local f = AIC.create_execution_frame
   local oq, wq = _owner(q, PINS._queue_action_index_changed_notification)
   assert(oq, '_queue_action_index_changed_notification foreign: ' .. tostring(wq))
   local of, wf = _owner(f, PINS.create_execution_frame)
   assert(of, 'create_execution_frame foreign: ' .. tostring(wf))
   rawset(AIC, '_aoc_v551', true)
   AIC._queue_action_index_changed_notification = function(self, activity_name, add_remove, key, entry, ...)
      if activity_name == ACTIVITY then
         if not pcall(_note, self, add_remove, key, entry) then _c.err = _c.err + 1 end
      end
      return q(self, activity_name, add_remove, key, entry, ...)
   end
   AIC.create_execution_frame = function(self, activity_name, ...)
      if activity_name == ACTIVITY then
         _c.frames_target = _c.frames_target + 1
      elseif activity_name == 'stonehearth:top' then
         _c.frames_top = _c.frames_top + 1
      else
         _c.frames_other = _c.frames_other + 1
      end
      return f(self, activity_name, ...)
   end
   return oq, of
end

local function _summary(tag)
   log:always('V551CENSUS %s acks[add a=%d b=%d remove a=%d b=%d other=%d] ai_both=%d same_entry=%d distinct_entry=%d entries[a=%d b=%d] frames[target=%d top=%d other=%d] constructions=%d factories=%d err=%d',
      tag, _c.acks_add_a, _c.acks_add_b, _c.acks_remove_a, _c.acks_remove_b, _c.acks_other_key, _c.ai_both,
      _c.ai_both_same_entry, _c.ai_both_distinct_entry, _c.entries_a, _c.entries_b, _c.frames_target, _c.frames_top,
      _c.frames_other, _c.constructions, _c.factories_wrapped, _c.err)
end
V551._summary = _summary

function V551.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v551_census', false) ~= true then
      log:always('PATCH v551_census SKIPPED (default off; census only)')
      return
   end
   local owners = ''
   local ok, err = pcall(function()
      local AIC = radiant.mods.require('stonehearth.components.ai.ai_component')
      local oq, of = V551.arm(AIC)
      owners = string.format('queue=%s frame=%s', tostring(oq), tostring(of))
   end)
   log:always('PATCH v551_census %s', ok and ('INSTALLED (read-only: native acks of both carrying aliases, frames per activity, constructions; ' .. owners .. ')')
      or ('SKIPPED err=' .. tostring(err)))
   if not ok then return end
   pcall(function() require('lib.perf_counters').register('v551', _c) end)
   local done, interval = false, nil
   interval = radiant.set_realtime_interval('aoc v551 census summary', 60000, function()
      if done then return end
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      _summary(finished and 'FINAL' or 'SUMMARY')
      if finished then
         done = true
         if interval then interval:destroy(); interval = nil end
      end
   end)
end

return V551
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 601bc493
