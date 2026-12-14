--[[
   V-489: ACE HuntAnimalAction (stonehearth_ace/ai/actions/hunt_action.lua)
   waits in start_thinking while the entity carries the `avoid_hunting`
   property and wakes from its `stonehearth_ace:avoid_hunting_changed`
   callback (:46-50). Up to 0.9.6.21b that callback called
   set_think_output only while the property was STILL present, so enabling
   hunting never woke the hunter; ACE 0.9.6.22 negated the predicate itself
   (:47, `not has_property('avoid_hunting')`), and that half of the fix is
   ACE's now.

   What remains: the callback leaves its listener armed after the wake, so
   a second avoid_hunting_changed that finds hunting enabled before
   stop_thinking (off and on again, or a repeated event) calls
   set_think_output() twice and the compound action CHECK-fails (seen in
   the batch19 host fixture).

   Minimal safe form (finding V-489): an exact-body replica of
   start_thinking (:27-54), plus the file-local _hunt_filter_fn (:10-25) it
   closes over, with ONE added step: the listener disarms itself before the
   wake. Nothing else in the finder/hunt chain changes; stop_thinking keeps
   owning the listener.

   Gate (fail-open, stock kept on any mismatch): ACE present and version
   locked, factory/action identity, start_thinking and stop_thinking at the
   pinned source suffix and spans, and a checksum of start_thinking's
   compiled body (string.dump minus the chunkname, so the same bytes are
   judged in the game and offline against references/stonehearth_ace).
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v489'))
local TXN = require 'lib.txn_install'

local V489 = {}

local ACE_VERSION_LOCK = '0.9.6.22/0.9.6.22b'   -- lib/ace_version.lua decides
local FILE = 'stonehearth_ace/ai/actions/hunt_action.lua'
local START_SPAN = { 27, 54 }
local STOP_SPAN = { 56, 61 }
-- djb2 over the compiled body of start_thinking without the chunkname
-- (see body_hash); pinned against references/stonehearth_ace @ 0.9.6.22.
V489.EXPECTED_HASH = 'b2e485ed:1727'

local _installed = false
local _c = { wakes = 0, waits = 0, immediate = 0, err = 0 }
V489.counters = _c

-- Lua 5.1 dump layout: 12-byte header, then the top-level prototype whose
-- first field is the source string (size_t length + bytes). Nested protos
-- carry an empty source. Skipping that string makes the checksum
-- independent of the load path while still covering code, constants,
-- line info and every nested closure.
function V489.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil, 'no dump' end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil, 'dump failed' end
   local sizet = d:byte(9)   -- header byte 9: sizeof(size_t)
   if sizet ~= 4 and sizet ~= 8 then return nil, 'unexpected size_t ' .. tostring(sizet) end
   local len = 0
   for i = sizet, 1, -1 do len = len * 256 + d:byte(12 + i) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil, 'empty body' end
   local h = 5381
   for i = 1, #body do
      h = (h * 33 + body:byte(i)) % 4294967296
   end
   return string.format('%08x:%d', h, #body)
end

local function _ends_with_path(src, suffix)
   if src == suffix then return true end
   local n = #suffix
   return #src > n and src:sub(-n) == suffix and src:sub(-n - 1, -n - 1) == '/'
end

local function _pin(fn, span, what)
   assert(type(fn) == 'function', what .. ' missing')
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   assert(_ends_with_path(src, FILE) and d.linedefined == span[1] and d.lastlinedefined == span[2],
      what .. ' moved/wrapped: ' .. src .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
end

-- Replica of hunt_action.lua:10-25 (file-local, unreachable from outside).
local function _hunt_filter_fn(does, player_id, category, entity)
   if not entity or not entity:is_valid() then
      return false
   end

   if radiant.entities.get_player_id(entity) ~= 'animals' or radiant.entities.get_entity_data(entity, 'stonehearth:pasture_animal') then
      return false
   end

   local task_tracker_component = entity:get_component('stonehearth:task_tracker')
   if not task_tracker_component then
      return false
   end

   return task_tracker_component:is_task_requested(player_id, category, does)
end

-- Replica of hunt_action.lua:27-54 (the callback predicate at :47 is ACE's
-- own since 0.9.6.22) with the listener disarmed before the wake.
local function _make_start_thinking(does)
   return function(self, ai, entity, args)
      local work_player_id = radiant.entities.get_work_player_id(entity)
      local category = args.category

      local filter_fn = stonehearth.ai:filter_from_key('stonehearth_ace:hunt', work_player_id .. ':' .. category, function(item)
            return _hunt_filter_fn(does, work_player_id, category, item)
         end)

      local set_think_output = function()
         ai:set_think_output({
            hunt_filter_fn = filter_fn,
            owner_player_id = work_player_id,
         })
      end

      -- if the entity has hunting disabled, don't set the output; wait for hunting to be enabled to do so
      local properties_comp = entity:get_component('stonehearth:properties')
      local avoid_hunting = properties_comp and properties_comp:has_property('avoid_hunting')
      if avoid_hunting then
         _c.waits = _c.waits + 1
         self._allow_hunting_listener = radiant.events.listen(entity, 'stonehearth_ace:avoid_hunting_changed', function()
               if not properties_comp:has_property('avoid_hunting') then
                  -- One wake per wait. ACE keeps its listener armed after
                  -- firing; a second avoid_hunting_changed before
                  -- stop_thinking then calls set_think_output() again and the
                  -- compound action CHECK-fails ("called set_think_output()
                  -- multiple times", batch19 fixture A7b). Disarm first.
                  if self._allow_hunting_listener then
                     self._allow_hunting_listener:destroy()
                     self._allow_hunting_listener = nil
                  end
                  _c.wakes = _c.wakes + 1
                  set_think_output()
               end
            end)
      else
         _c.immediate = _c.immediate + 1
         set_think_output()
      end
   end
end
V489._make_start_thinking = _make_start_thinking

-- deps = { factory = <CompoundActionFactory>, version = <string>, fault_arm = <str> }
function V489.arm(deps)
   local factory = deps.factory
   return TXN.run('v489_hunt', function(t)
      local A
      t:preflight(function()
         assert(require('lib.ace_version').known(deps.version, 'v489_hunt'), 'ACE ' .. tostring(deps.version) .. ' != locked ' .. ACE_VERSION_LOCK)
         assert(type(factory) == 'table', 'CompoundActionFactory missing')
         A = rawget(factory, '_base_action')
         assert(type(A) == 'table', '_base_action missing (compound form drifted)')
         assert(factory.does == 'stonehearth_ace:hunt' and A.does == 'stonehearth_ace:hunt', 'does drifted: ' .. tostring(A.does))
         assert(A.name == 'hunt animal', 'name drifted: ' .. tostring(A.name))
         assert(rawget(A, '_sperf_v489') == nil, 'already patched')
         _pin(rawget(A, 'start_thinking'), START_SPAN, 'start_thinking')
         _pin(rawget(A, 'stop_thinking'), STOP_SPAN, 'stop_thinking')
         local h, why = V489.body_hash(A.start_thinking)
         assert(h == V489.EXPECTED_HASH, 'start_thinking body drifted: ' .. tostring(h or why) .. ' != ' .. V489.EXPECTED_HASH)
      end)
      t:mut(A, 'start_thinking', _make_start_thinking(A.does))
      t:fault('after_start_thinking')
      t:sentinel(A, '_sperf_v489', true)
      t:commit()
   end, deps.fault_arm)
end

function V489.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   -- Default ON since G-787 (fixture 14/14 + control 6/6 + load 6/6 judged);
   -- kill switch --mods.aoc.v489_fix=false.
   local enabled = radiant.util.get_config('v489_fix', true)
   if enabled ~= true then
      log:always('PATCH v489_fix SKIPPED (kill switch v489_fix=false)')
      return
   end
   local ok, err = pcall(function()
      assert(rawget(_G, 'stonehearth_ace'), 'ACE not present (vanilla mode)')
      local info = radiant.resources.load_json('/stonehearth_ace/version.json')
      local factory = radiant.mods.require('stonehearth_ace.ai.actions.hunt_action')
      local okA, errA = V489.arm({ factory = factory, version = info and tostring(info.version) })
      assert(okA, errA)
   end)
   log:always('PATCH v489_fix %s%s',
      ok and 'INSTALLED (HuntAnimalAction avoid_hunting wake predicate negated, exact-body replica)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if ok then
      pcall(function()
         local PC = require 'lib.perf_counters'
         PC.register('v489', _c)
      end)
   end
end

return V489
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file cdd0e77d
