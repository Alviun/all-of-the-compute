--[[
   V-489 host fixture (throwaway worlds only; RPC aoc:drive_v489, gated by
   mods.aoc.drive_rpc). A real Northern Alliance archer (ACE job with the
   hunting AI pack) and a real hunt-marked rabbit, driven through the ACE
   hunting call handler over disable -> enable, an extra disabled event,
   disable mid-hunt, enable again and a second hunter.

   Observers (installed once, owner-exact, restored at teardown):
     HuntAnimalAction.start_thinking / stop_thinking (the live slot: the V-489
       replica when the fix is on, ACE's stock body when it is off). The `ai`
       handed to the body is a proxy that counts set_think_output per hunter,
       so "exactly one output" is measured at the real seam.
     HuntAnimalRanged/Melee.start_thinking: records (hunter, args.target) --
       the exact target the hunt chain bound.
   Per hunter: starts, waits (start_thinking while avoid_hunting), immediate,
   outputs, stops, hunt_starts = { {target, t} }.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v489cell'))

-- The Northern Alliance archer job (northern_alliance.smod); ACE mixes its
-- hunting description into it and overrides the abilities file with the
-- hunting AI pack. ACE's own alias is the fallback shape.
local NA_ARCHERS = { 'northern_alliance:jobs:archer', 'stonehearth_ace:northern_alliance:jobs:archer' }
local RABBIT = 'stonehearth:rabbit'
local HUNT = 'stonehearth_ace:hunt'

local _fx = { hunters = {}, rabbit = nil, obs = nil }
local _rec = {}

local function _P3(x, y, z) return _radiant.csg.Point3(x, y, z) end
local function _now() return math.floor(_host:get_realtime_us() / 1000) end

local function rec(entity)
   local id = entity:get_id()
   local r = _rec[id]
   if not r then
      r = { id = id, starts = 0, waits = 0, immediate = 0, outputs = 0, stops = 0, hunt_starts = {}, last_output_at = 0 }
      _rec[id] = r
   end
   return r
end

local function _ai_proxy(ai, r)
   return setmetatable({
      set_think_output = function(_, o)
         r.outputs = r.outputs + 1
         r.last_output_at = _now()
         return ai:set_think_output(o)
      end,
   }, { __index = function(_, k)
      local v = ai[k]
      if type(v) == 'function' then return function(_, ...) return v(ai, ...) end end
      return v
   end })
end

local function _install_observers()
   if _fx.obs then return _fx.obs end
   local factory = radiant.mods.require('stonehearth_ace.ai.actions.hunt_action')
   assert(type(factory) == 'table' and type(rawget(factory, '_base_action')) == 'table', 'hunt_action factory missing')
   local A = factory._base_action
   local ranged = radiant.mods.require('stonehearth_ace.ai.actions.hunt_animal_ranged_action')
   local melee = radiant.mods.require('stonehearth_ace.ai.actions.hunt_animal_melee_action')
   assert(ranged and ranged._base_action and melee and melee._base_action, 'hunt_animal factories missing')
   local obs = { A = A, old_start = A.start_thinking, old_stop = A.stop_thinking, fixed = rawget(A, '_sperf_v489') == true, children = {} }
   A.start_thinking = function(self, ai, entity, args)
      local r = rec(entity)
      r.starts = r.starts + 1
      local pc = entity:get_component('stonehearth:properties')
      local waiting = pc and pc:has_property('avoid_hunting')
      if waiting then r.waits = r.waits + 1 else r.immediate = r.immediate + 1 end
      local ret = obs.old_start(self, _ai_proxy(ai, r), entity, args)
      -- Wake probe (batch20): the task feeder re-feeds the permanent hunt
      -- task many times a second, so a wait rarely survives until the
      -- handler's async event lands and the hunter resumes on the immediate
      -- path instead. To exercise the listener deterministically the probe
      -- enables hunting through the real handler INSIDE a live wait and
      -- delivers the event synchronously as well: exactly one wake, one
      -- output, and the handler's async duplicate must find the listener
      -- already disarmed (no second output = the fixed replica's guard).
      if waiting and r.probe_armed and not r.probe_fired then
         r.probe_fired = true
         r.probe_armed = false
         local out_before = r.outputs
         pcall(function()
            local H = radiant.mods.require('stonehearth_ace.call_handlers.hunting_call_handler')
            -- mode 'de' = queued ordering: a redundant disable call (property
            -- unchanged, event queued) right before the enable in the same turn
            if r.probe_mode == 'de' then H:allow_hunting_for_entity({ player_id = 'player_1' }, nil, entity, false) end
            H:allow_hunting_for_entity({ player_id = 'player_1' }, nil, entity, true)
            radiant.events.trigger(entity, 'stonehearth_ace:avoid_hunting_changed')
         end)
         r.probe_outputs = r.outputs - out_before
         r.probe_listener_after = (self._allow_hunting_listener ~= nil)
      end
      return ret
   end
   A.stop_thinking = function(self, ai, entity, args)
      rec(entity).stops = rec(entity).stops + 1
      return obs.old_stop(self, ai, entity, args)
   end
   for _, F in ipairs({ ranged, melee }) do
      local C = F._base_action
      local old = C.start_thinking
      C.start_thinking = function(self, ai, entity, args)
         local r = rec(entity)
         local t = args and args.target
         r.hunt_starts[#r.hunt_starts + 1] = { target = (t and t.is_valid and t:is_valid()) and t:get_id() or -1, t = _now() }
         return old(self, ai, entity, args)
      end
      obs.children[#obs.children + 1] = { C = C, old = old, ours = C.start_thinking }
   end
   obs.ours_start, obs.ours_stop = A.start_thinking, A.stop_thinking
   _fx.obs = obs
   log:always('V489CELL observers installed fixed=%s', tostring(obs.fixed))
   return obs
end

local function _citizens(player_id)
   local Cube3 = _radiant.csg.Cube3
   local cube = Cube3(_P3(-256, -64, -256), _P3(256, 128, 256))
   local out = {}
   for _, e in pairs(radiant.terrain.get_entities_in_cube(cube)) do
      if e and e:is_valid() and radiant.entities.get_player_id(e) == player_id and e:get_component('stonehearth:job') then
         out[#out + 1] = e
      end
   end
   return out
end

local function _job(e)
   local j = e:get_component('stonehearth:job')
   return j and j:get_job_uri() or ''
end

local function _promote(e)
   local j = e:add_component('stonehearth:job')
   local promoted, last_err = nil, ''
   for _, uri in ipairs(NA_ARCHERS) do
      local ok, err = pcall(function() j:promote_to(uri, { skip_visual_effects = true }) end)
      if ok and _job(e) == uri then promoted = uri; break end
      last_err = tostring(err or ('job after promotion is ' .. _job(e)))
   end
   assert(promoted, 'NA archer promotion failed: ' .. last_err)
   _fx.job_uri = promoted
   local weapon = stonehearth.combat:get_main_weapon(e)
   if not weapon or not weapon:is_valid() then
      pcall(function() radiant.entities.equip_item(e, 'stonehearth_ace:weapons:na_bow') end)
      weapon = stonehearth.combat:get_main_weapon(e)
   end
   assert(weapon and weapon:is_valid(), 'no mainhand weapon after promotion')
   assert(j:has_role('hunter'), 'no hunter role')
   _fx.hunters[#_fx.hunters + 1] = e
   rec(e)
   return e
end

local function _spawn_rabbit(anchor, dx)
   local r = radiant.entities.create_entity(RABBIT, { owner = 'animals' })
   local p = radiant.terrain.get_point_on_terrain(_P3(anchor.x + dx, anchor.y, anchor.z + 2))
   radiant.terrain.place_entity(r, p)
   -- The first leg (batch19) killed the rabbit within 4 s of A0, which ends
   -- the hunt and voids the target oracle: give it a huge health pool so the
   -- same marked rabbit survives every arm (the fixture judges wake-ups and
   -- target binding, not kills).
   pcall(function()
      local a = r:get_component('stonehearth:attributes')
      if a then a:set_attribute('max_health', 1000000); a:set_attribute('health', 1000000) end
   end)
   local tt = r:add_component('stonehearth:task_tracker')
   local ok = tt:request_task('player_1', 'hunt', HUNT, 'stonehearth:effects:attack_indicator_effect')
   assert(ok and tt:is_task_requested('player_1', 'hunt', HUNT), 'hunt request refused')
   _fx.rabbit_spawns = (_fx.rabbit_spawns or 0) + 1
   return r
end

-- A marked, valid rabbit before any enable (respawn if the last one died).
local function _ensure_rabbit()
   if _fx.rabbit and _fx.rabbit:is_valid() then
      local tt = _fx.rabbit:get_component('stonehearth:task_tracker')
      if tt and tt:is_task_requested('player_1', 'hunt', HUNT) then return _fx.rabbit end
      pcall(function() _fx.rabbit:add_component('stonehearth:task_tracker'):request_task('player_1', 'hunt', HUNT, 'stonehearth:effects:attack_indicator_effect') end)
      return _fx.rabbit
   end
   local h = _fx.hunters[1]
   assert(h and h:is_valid(), 'no hunter for the rabbit anchor')
   _fx.rabbit = _spawn_rabbit(radiant.entities.get_world_grid_location(h), 8)
   return _fx.rabbit
end

-- spec: { hunters = 1 }
function CELL.setup(spec)
   spec = spec or {}
   local n = tonumber(spec.hunters) or 1
   _install_observers()
   local workers = {}
   for _, c in ipairs(_citizens('player_1')) do
      if _job(c) == 'stonehearth:jobs:worker' then workers[#workers + 1] = c end
   end
   assert(#workers >= n, 'not enough workers: ' .. #workers)
   local anchor = radiant.entities.get_world_grid_location(workers[1])
   for i = 1, n do _promote(workers[i]) end
   if not (_fx.rabbit and _fx.rabbit:is_valid()) then _fx.rabbit = _spawn_rabbit(anchor, 8) end
   for _, h in ipairs(_fx.hunters) do
      radiant.terrain.place_entity(h, radiant.terrain.get_point_on_terrain(_P3(anchor.x, anchor.y, anchor.z)))
      stonehearth.ai:reconsider_entity(h, 'v489 setup')
   end
   local ids = {}
   for i, h in ipairs(_fx.hunters) do ids[i] = h:get_id() end
   log:always('V489CELL SETUP hunters=%d rabbit=%d fixed=%s', #_fx.hunters, _fx.rabbit:get_id(), tostring(_fx.obs.fixed))
   return { hunters = ids, rabbit = _fx.rabbit:get_id(), fixed = _fx.obs.fixed }
end

-- After a save/load: re-adopts the existing NA archers and the marked rabbit
-- (observers and records are not persisted) without promoting anyone.
function CELL.attach()
   _install_observers()
   _fx.hunters = {}
   local rabbit = nil
   local Cube3 = _radiant.csg.Cube3
   for _, e in pairs(radiant.terrain.get_entities_in_cube(Cube3(_P3(-256, -64, -256), _P3(256, 128, 256)))) do
      if e and e:is_valid() then
         local uri = _job(e)
         for _, na in ipairs(NA_ARCHERS) do if uri == na and radiant.entities.get_player_id(e) == 'player_1' then _fx.hunters[#_fx.hunters + 1] = e; rec(e) end end
         local tt = e:get_component('stonehearth:task_tracker')
         if tt and tt:is_task_requested('player_1', 'hunt', HUNT) then rabbit = e end
      end
   end
   _fx.rabbit = rabbit
   local ids = {}
   for i, h in ipairs(_fx.hunters) do ids[i] = h:get_id() end
   log:always('V489CELL ATTACH hunters=%d rabbit=%s fixed=%s', #_fx.hunters, tostring(rabbit and rabbit:get_id() or -1), tostring(_fx.obs.fixed))
   return { hunters = ids, rabbit = rabbit and rabbit:get_id() or -1, fixed = _fx.obs.fixed }
end

-- Adds a second hunter after setup (promotes the next worker).
function CELL.add_hunter()
   assert(#_fx.hunters >= 1, 'setup first')
   local anchor = radiant.entities.get_world_grid_location(_fx.hunters[1])
   for _, c in ipairs(_citizens('player_1')) do
      if _job(c) == 'stonehearth:jobs:worker' then
         _promote(c)
         radiant.terrain.place_entity(c, radiant.terrain.get_point_on_terrain(_P3(anchor.x + 1, anchor.y, anchor.z + 1)))
         stonehearth.ai:reconsider_entity(c, 'v489 add hunter')
         return { id = c:get_id(), hunters = #_fx.hunters }
      end
   end
   error('no worker left to promote')
end

local function _hunter(id)
   for _, h in ipairs(_fx.hunters) do if h:get_id() == tonumber(id) then return h end end
   error('unknown hunter ' .. tostring(id))
end

-- The real ACE handler (buff add/remove, commands, avoid_hunting_changed).
function CELL.set_hunting(id, enable)
   local H = radiant.mods.require('stonehearth_ace.call_handlers.hunting_call_handler')
   assert(type(H) == 'table' and type(H.allow_hunting_for_entity) == 'function', 'hunting call handler missing')
   local ids = {}
   if id == 'all' then for _, h in ipairs(_fx.hunters) do ids[#ids + 1] = h end else ids[1] = _hunter(id) end
   if enable == true then _ensure_rabbit() end
   local out = {}
   for _, h in ipairs(ids) do
      H:allow_hunting_for_entity({ player_id = 'player_1' }, nil, h, enable == true)
      local pc = h:get_component('stonehearth:properties')
      out[#out + 1] = { id = h:get_id(), avoid = pc and pc:has_property('avoid_hunting') or false }
   end
   return { set = out }
end

-- Queued ordering: two handler calls in ONE server turn so both
-- avoid_hunting_changed events are delivered after the property settled.
-- order 'ed' = enable then disable (final: disabled), 'de' = the reverse.
function CELL.toggle(id, order)
   order = tostring(order or 'ed')
   local first = order:sub(1, 1) == 'e'
   local a = CELL.set_hunting(id, first)
   local b = CELL.set_hunting(id, not first)
   return { first = a.set, second = b.set, order = order }
end

-- Stop-before-delivery: demote the hunter back to worker while it waits, so
-- its TaskAction stops thinking (listener destroyed) before any enable event.
function CELL.demote(id)
   local h = _hunter(id)
   local j = h:add_component('stonehearth:job')
   local ok, err = pcall(function() j:promote_to('stonehearth:jobs:worker', { skip_visual_effects = true }) end)
   assert(ok, 'demotion failed: ' .. tostring(err))
   return { id = h:get_id(), job = _job(h) }
end

-- Arms the wake probe on a hunter (fires inside its next live wait).
function CELL.arm_probe(id, mode)
   local h = _hunter(id)
   local r = rec(h)
   r.probe_armed, r.probe_fired, r.probe_outputs, r.probe_listener_after = true, false, -1, nil
   r.probe_mode = mode or 'e'
   return { id = h:get_id(), armed = true, mode = r.probe_mode }
end

-- Only the event, property untouched (the "extra disabled event" arm).
function CELL.event(id)
   local ids = {}
   if id == 'all' then for _, h in ipairs(_fx.hunters) do ids[#ids + 1] = h end else ids[1] = _hunter(id) end
   for _, h in ipairs(ids) do radiant.events.trigger_async(h, 'stonehearth_ace:avoid_hunting_changed') end
   return { fired = #ids }
end

function CELL.read()
   local hunters = {}
   for _, h in ipairs(_fx.hunters) do
      local r = rec(h)
      local pc = h:get_component('stonehearth:properties')
      local last = r.hunt_starts[#r.hunt_starts]
      hunters[#hunters + 1] = {
         id = r.id, starts = r.starts, waits = r.waits, immediate = r.immediate, outputs = r.outputs, stops = r.stops,
         hunt_starts = #r.hunt_starts, last_target = last and last.target or -1,
         avoid = pc and pc:has_property('avoid_hunting') or false, valid = h:is_valid(),
         probe_armed = r.probe_armed == true, probe_fired = r.probe_fired == true,
         probe_outputs = r.probe_outputs or -1, probe_listener_after = r.probe_listener_after == true,
      }
   end
   local rabbit = _fx.rabbit
   local rv = rabbit and rabbit:is_valid()
   local tt = rv and rabbit:get_component('stonehearth:task_tracker')
   local V = require 'patches.v489_hunt'
   return {
      hunters = hunters, rabbit = rv and rabbit:get_id() or -1, rabbit_valid = rv == true,
      rabbit_marked = (tt and tt:is_task_requested('player_1', 'hunt', HUNT)) == true,
      rabbit_spawns = _fx.rabbit_spawns or 0,
      fixed = _fx.obs and _fx.obs.fixed or false, counters = V.counters, t = _now(),
   }
end

-- Owner-exact restore of the three observed slots; the rabbit is destroyed.
function CELL.teardown()
   local out = { restored = 0, kept = 0 }
   local obs = _fx.obs
   if obs then
      if rawget(obs.A, 'start_thinking') == obs.ours_start then obs.A.start_thinking = obs.old_start; out.restored = out.restored + 1 else out.kept = out.kept + 1 end
      if rawget(obs.A, 'stop_thinking') == obs.ours_stop then obs.A.stop_thinking = obs.old_stop; out.restored = out.restored + 1 else out.kept = out.kept + 1 end
      for _, c in ipairs(obs.children) do
         if rawget(c.C, 'start_thinking') == c.ours then c.C.start_thinking = c.old; out.restored = out.restored + 1 else out.kept = out.kept + 1 end
      end
      _fx.obs = nil
   end
   if _fx.rabbit and _fx.rabbit:is_valid() then pcall(radiant.entities.destroy_entity, _fx.rabbit) end
   _fx.rabbit = nil
   log:always('V489CELL TEARDOWN restored=%d kept=%d', out.restored, out.kept)
   return out
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7168e023
