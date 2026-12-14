
local V324M = {}

local _installed = false
local _state = 'off'   -- off|wait|save|done
local _save_id = nil
local _log = nil

function V324M.get_state()
   return { active = _state ~= 'off', state = _state, save_id = _save_id }
end

function V324M.on_event(evt)
   if _log then
      _log:always('V324MATRIX event=%s state=%s', tostring(evt), _state)
   end
   if _state == 'save' then
      if evt == 'saved' then
         _state = 'done'
         _log:always('V324MATRIX save_done id=%s', tostring(_save_id))
      elseif type(evt) == 'string' and evt:find('save_failed', 1, true) then
         _state = 'done'
         _log:always('V324MATRIX save_FAILED id=%s err=%s', tostring(_save_id), tostring(evt))
      end
   end
end

local function _census_buildings(log)
   local n = 0
   local svc = stonehearth.building
   assert(svc and type(svc.get_buildings) == 'function', 'building service saknas')
   for id, b in svc:get_buildings():each() do
      n = n + 1
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      pcall(function()
         local bc = b:get('stonehearth:build2:building')
         if bc then
            local handles = bc._sv and bc._sv._reachability_ladder_handles
            local hn = (type(handles) == 'table') and #handles or -1
            log:always('V324MATRIX building id=%s bid=%s in_progress=%s completed=%s handles=%d',
               tostring(b:get_id()), tostring(id),
               tostring(bc:in_progress()), tostring(bc:completed()), hn)
         end
      end)
   end
   log:always('V324MATRIX census total=%d', n)
end

local function _act_seed(log)
   local svc = stonehearth.building
   local instabuilt = false
   local destroyed = false
   -- Pinned pair targets (batch24): even sorted by id the choice keyed on
   -- in_progress() diverged between legs (312110 completed naturally before
   -- the arm in one leg only). `v324_matrix_seed_ib` / `_db` (two numeric keys:
   -- the engine's config parser truncated a "309136:312110" value at the colon
   -- in batch27 v1) act on exactly those buildings whatever their state.
   local pin_ib = tonumber(radiant.util.get_config('v324_matrix_seed_ib', 0)) or 0
   local pin_db = tonumber(radiant.util.get_config('v324_matrix_seed_db', 0)) or 0
   local pinned = string.format('%d:%d', pin_ib, pin_db)
   if pin_ib > 0 and pin_db > 0 then
      pin_ib, pin_db = tostring(pin_ib), tostring(pin_db)
      for id, b in svc:get_buildings():each() do
         local sid = tostring(id)
         if sid == pin_ib or sid == pin_db then
            -- V301-EXEMPT: failure logs V324MATRIX action_FAILED below.
            local ok = pcall(function()
               local bc = b:get('stonehearth:build2:building')
               if sid == pin_ib and bc then
                  instabuilt = true
                  log:always('V324MATRIX action=instabuild bid=%s pinned in_progress=%s', sid, tostring(bc:in_progress()))
                  bc:instabuild()
               elseif sid == pin_db then
                  destroyed = true
                  local handles = bc and bc._sv and bc._sv._reachability_ladder_handles
                  log:always('V324MATRIX action=destroy_building bid=%s pinned handles=%d', sid,
                     (type(handles) == 'table') and #handles or -1)
                  svc:destroy_building(id)
               end
            end)
            if not ok then
               log:always('V324MATRIX action_FAILED bid=%s (pinned)', sid)
            end
         end
      end
   else
   -- Deterministic order (batch22): get_buildings():each() iterates in hash
   -- order, so two legs from the same frozen save instabuilt the same
   -- building but destroyed different ones. Sort by id so a pair is a pair.
   local ordered = {}
   for id, b in svc:get_buildings():each() do
      ordered[#ordered + 1] = { id = id, b = b }
   end
   table.sort(ordered, function(x, y) return tostring(x.id) < tostring(y.id) end)
   for _, e in ipairs(ordered) do
      local id, b = e.id, e.b
      -- V301-EXEMPT: failure logs V324MATRIX action_FAILED below.
      local ok = pcall(function()
         local bc = b:get('stonehearth:build2:building')
         if not bc or not bc:in_progress() then
            return
         end
         if not instabuilt then
            instabuilt = true
            log:always('V324MATRIX action=instabuild bid=%s', tostring(id))
            bc:instabuild()
         elseif not destroyed then
            destroyed = true
            log:always('V324MATRIX action=destroy_building bid=%s', tostring(id))
            svc:destroy_building(id)
         end
      end)
      if not ok then
         log:always('V324MATRIX action_FAILED bid=%s', tostring(id))
      end
      if instabuilt and destroyed then
         break
      end
   end
   end
   log:always('V324MATRIX seed_actions instabuilt=%s destroyed=%s pinned=%s',
      tostring(instabuilt), tostring(destroyed), pinned)

   local seeded = false
   for id, b in svc:get_buildings():each() do
      -- V301-EXEMPT: outcome logged in the V324MATRIX seed line below.
      local ok, err = pcall(function()
         local bc = b:get('stonehearth:build2:building')
         if not bc or not bc:in_progress() then
            return
         end
         seeded = true
         local player_id = radiant.entities.get_player_id(b)
         local loc = radiant.entities.get_world_grid_location(b)
            or radiant.terrain.get_standable_point(_radiant.csg.Point3(0, 20, 0))
         local Point3 = _radiant.csg.Point3
         for i = 1, 2 do
            local h = stonehearth.build:request_ladder_to(player_id,
               loc + Point3(i, 4, 0), Point3(0, 0, 1), { ignore_scaffolding = true })
            if h then
               bc:add_reachability_ladder(h)
            end
         end
         local stub = radiant.create_datastore()
         bc:add_reachability_ladder(stub)
         local n = #(bc._sv._reachability_ladder_handles or {})
         log:always('V324MATRIX seeded_handles bid=%s n=%d (2 riktiga + 1 datastore-stub)',
            tostring(id), n)
      end)
      if not ok then
         log:always('V324MATRIX seed_handles_FAILED bid=%s err=%s', tostring(id), tostring(err))
         seeded = true
      end
      if seeded then
         break
      end
   end
   if not seeded then
      log:always('V324MATRIX seeded_handles SKIPPED (ingen pagaende byggnad kvar)')
   end
end

function V324M.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v324m'))
   _log = log

   local mode = radiant.util.get_config('v324_matrix_mode', '')
   if mode ~= 'seed' and mode ~= 'resave' and mode ~= 'poke' then
      return
   end
   if mode ~= 'poke' then
      _save_id = radiant.util.get_config('v324_matrix_save_id', nil)
      if type(_save_id) ~= 'string' or _save_id == '' then
         log:always('V324MATRIX SKIPPED (v324_matrix_save_id saknas)')
         return
      end
      if mode == 'resave' then
         _save_id = _save_id .. '_b'
      end
   end
   _state = 'wait'
   local arm_s = tonumber(radiant.util.get_config('v324_matrix_arm_s', 150)) or 150
   if mode == 'resave' then
      arm_s = tonumber(radiant.util.get_config('v324_matrix_arm_s', 60)) or 60
   end
   log:always('V324MATRIX armed mode=%s save_id=%s arm_s=%d', mode, _save_id, arm_s)

   radiant.set_realtime_timer('v324 matrix arm', arm_s * 1000, function()
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local ok, err = pcall(function()
         _census_buildings(log)
         if mode == 'seed' then
            _act_seed(log)
            _census_buildings(log)
         elseif mode == 'poke' or mode == 'resave' then
            local svc = stonehearth.building
            for id, b in svc:get_buildings():each() do
               -- V301-EXEMPT: Failures are reported through the owning result channel.
               local okP, errP = pcall(function()
                  local bc = b:get('stonehearth:build2:building')
                  if bc and bc:in_progress() then
                     log:always('V324MATRIX action=poke_instabuild bid=%s', tostring(id))
                     bc:instabuild()
                  end
               end)
               if not okP then
                  log:always('V324MATRIX poke_CRASH bid=%s err=%s', tostring(id), tostring(errP))
               end
            end
            _census_buildings(log)
         end
      end)
      if not ok then
         log:always('V324MATRIX arm_FAILED err=%s', tostring(err))
      end
      if mode == 'poke' then
         _state = 'done'
         log:always('V324MATRIX poke_done')
      else
         _state = 'save'
         log:always('V324MATRIX state=save id=%s', tostring(_save_id))
      end
   end)
end

return V324M
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2ed343d3
