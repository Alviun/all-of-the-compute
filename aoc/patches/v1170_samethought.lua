--[[
   V-1170 (gate v1170_fix, default on; kill switch mods.aoc.v1170_fix=false; server; MP runs stock via lib.mp_gate).
   The open-space observer and the darkness observer add their time-averaged thought for every citizen at every
   sampling period (open_space_observer.lua:98, ace_darkness_observer.lua:31). In a two-player town with 81 citizens
   `stonehearth:thoughts:space` alone was 6 002 of the 10 479 thoughts added in 306 s (2026-11-16).

   Stock HappinessComponent:add_thought (happiness_component.lua:226-248) for such a category (time_average and
   mutually_exclusive; the key is the category itself): marks the category changed (:235), closes the category's open
   event at now (:301-313 and :689-730: end_time, expired, stack -1, async thought_expired), appends a new open event
   from now with the value (:275-285, stack +1), marks the datastore (:298) and sends async thought_added (:247). It
   does not update the mood (:294-296) and queues no next thought (a category key has no thought data, :744-750).

   When the new value is the one the open event already carries, the events [t0, now) and [now, open) weigh in every
   window what the single event [t0, open) weighs (_compile_time_average_thoughts :1026-1078 and get_thought_value
   :1328-1346 sum value * clipped duration), so the average, the thought shown and the mood are the same. The guard
   then does :235 alone and returns: the open event stays open, nothing is appended, the datastore is not marked and
   the two events are not sent. The only listener of either event in stock and ACE is the animal companion trait's,
   which acts on one named thought (animal_companion_script.lua:181-193).

   Everything else goes to the body: another value, options that carry anything but `value` (the observers' seeding
   thought carries start_time), an open event with a context, tooltip arguments, a timer or an end, a stack count
   other than a positive number, every other category, and every read that raises. The five stock bodies the
   argument rests on are pinned; AOC's own add_thought wrapper (V-140) is accepted above the pinned stock body.
   One bounded `V1170 DELIVERED #1` outside a cell.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1170'))
local _installed = false
local _wrapped = false
local _c = { same = 0, other = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

local FILE = 'components/happiness/happiness_component.lua'
V.PINS = {
   add_thought = { FILE, 226, 248, 'db43bc1f:1153' },
   _add_thought_event = { FILE, 275, 299, 'c6f9a359:897' },
   _expire_mutually_exclusive_thoughts = { FILE, 301, 313, '98ea63c7:531' },
   _expire_thought_event = { FILE, 689, 730, '6ee6745e:1277' },
   _compile_time_average_thoughts = { FILE, 1026, 1078, 'a2d92f4b:2176' },
}

V._deps = {
   body_hash = function(fn) return require('patches.v760_timerreason').body_hash(fn) end,
}

local function _src(fn)
   local d = debug.getinfo(fn, 'S')
   return tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower(), d
end

local function _pinned(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local src, d = _src(fn)
   local h = V._deps.body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

local function _aoc_owned(fn)
   return type(fn) == 'function' and _src(fn):find('aoc/patches/', 1, true) ~= nil
end

-- the category name when the add would leave the average as it is; nil otherwise
local function _same_as_open(self, thought_key, options)
   if options.value == nil then return nil end
   for k in pairs(options) do
      if k ~= 'value' then return nil end
   end
   local category_name, thought_name = self:_parse_thought_key(thought_key)
   if thought_name ~= nil then return nil end
   local category = self:get_category_data(category_name)
   if not (category and category.time_average and category.mutually_exclusive) then return nil end
   local events = self._sv._thought_map[category_name]
   local last = events and events[#events]
   if type(last) ~= 'table' then return nil end
   if last.expired or last.end_time ~= nil or last.timer ~= nil or last.context ~= nil or last.tooltip_args ~= nil then return nil end
   if last.thought_key ~= thought_key or last.value ~= options.value then return nil end
   if not (last.start_time <= stonehearth.calendar:get_elapsed_time()) then return nil end
   -- stock takes one stack off and puts one on: only a positive count comes out as it went in
   local stacks = self._sv._thought_stacks[thought_key]
   if type(stacks) ~= 'number' or stacks < 1 then return nil end
   return category_name
end

function V.wrap_add(inner)
   return function(self, thought_key, options)
      if type(options) == 'table' and not MPGate.latched() then
         local ok, category_name = pcall(_same_as_open, self, thought_key, options)
         if ok and category_name ~= nil then
            self:_set_category_changed(category_name, true)
            _c.same = _c.same + 1
            if not V._cell_active and _c.delivered == 0 then
               _c.delivered = 1
               pcall(function()
                  log:always('V1170 DELIVERED #1 a time-averaged thought (%s) added again with the value it already has was left as the one open thought it is', tostring(thought_key))
               end)
            end
            return
         end
         if options.value ~= nil then _c.other = _c.other + 1 end
      end
      return inner(self, thought_key, options)
   end
end

function V.install_add(H)
   assert(type(H) == 'table' and rawget(H, '_aoc_v1170') == nil, 'class missing or already patched')
   for _, n in ipairs({ '_parse_thought_key', 'get_category_data', '_set_category_changed' }) do
      assert(type(H[n]) == 'function', n .. ' missing')
   end
   local live = rawget(H, 'add_thought')
   local stock = live
   local under = 'stock'
   if _aoc_owned(live) then
      -- V-140's gate (v140_wins.lua) keeps the body it wrapped in this slot
      stock = rawget(H, '_sperf_old_add_thought')
      under = 'aoc'
   end
   local ok, read = _pinned(stock, V.PINS.add_thought)
   assert(ok, 'add_thought drifted: ' .. tostring(read))
   for _, n in ipairs({ '_add_thought_event', '_expire_mutually_exclusive_thoughts', '_expire_thought_event', '_compile_time_average_thoughts' }) do
      local okn, readn = _pinned(rawget(H, n), V.PINS[n])
      -- a census or another AOC module may own a slot; its own install checked what it wrapped
      assert(okn or _aoc_owned(rawget(H, n)), n .. ' drifted: ' .. tostring(readn))
   end
   rawset(H, '_aoc_v1170', true)
   H.add_thought = V.wrap_add(live)
   return under
end

function V.state()
   return { installed = _wrapped and 1 or 0, same = _c.same, other = _c.other, delivered = _c.delivered }
end

function V._reset()
   _installed, _wrapped = false, false
   for k in pairs(_c) do _c[k] = 0 end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1170_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1170_fix', true) == false then
      log:always('PATCH v1170_fix SKIPPED (kill switch mods.aoc.v1170_fix=false)')
      return
   end
   local ok, under = pcall(function() return V.install_add(radiant.mods.require('stonehearth.components.happiness.happiness_component')) end)
   if not ok then
      log:always('PATCH v1170_fix SKIPPED err=%s', tostring(under))
      return
   end
   _wrapped = true
   pcall(function() require('lib.perf_counters').register('v1170', _c) end)
   log:always('PATCH v1170_fix INSTALLED (a time-averaged thought added again with the value it already has stays the one open thought: no new thought event, no mark, no thought events sent; outside %s; MP runs stock)',
      under == 'stock' and 'the pinned stock add_thought' or 'AOC\'s own add_thought wrapper above the pinned stock body')
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 4f1a3712
