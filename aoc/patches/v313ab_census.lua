--[[
   V313AB (gate v313ab, default OFF -- G-700 patrol A/B census+fixture).
   Read-only observation of patrol target selection plus a staged target
   fixture, used to compare current bytes against a v313_fix=false arm.

   Census (both arms identical, service-level seams that neither v313_fix
   nor the stock action class patches):
     - shadow-wrap town_patrol:get_patrollable_objects: log caller id,
       returned target count and the ordered id/uri list (first 8).
     - shadow-wrap town_patrol:mark_patrol_completed: log patroller id,
       chosen object id/uri and the interrupted flag (this is the actual
       selection outcome).
     - listen to 'stonehearth:patrol_route_available' wakeups.
     - sample combat-party citizen positions every 20 s (movement proof).

   Fixture (staged additions, G-700 order): T+60 s stockpile, T+120 s
   farm zone, T+180 s a placed storage crate. World must boot with
   benchmark_world_setup=false so these are the ONLY patrol targets
   beyond whatever the world itself provides (stage 0 is logged as-is).
]]

local V313AB = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v313ab'))
local _installed = false

local function _describe_po(po)
   local id, uri = -1, '?'
   pcall(function()
      id = po:get_id() or -1
      local obj = po:get_object()
      if obj and obj:is_valid() then
         uri = obj:get_uri()
      end
   end)
   return string.format('%d:%s', id, uri)
end

local function _install_census()
   local tp = stonehearth.town_patrol
   assert(tp, 'town_patrol service saknas')
   assert(rawget(tp, '_sperf_v313ab') == nil, 'redan wrappad')
   tp._sperf_v313ab = true

   local old_get = tp.get_patrollable_objects
   assert(type(old_get) == 'function', 'get_patrollable_objects saknas')
   tp.get_patrollable_objects = function(self, entity, player_id, ...)
      local result = old_get(self, entity, player_id, ...)
      pcall(function()
         local n = type(result) == 'table' and #result or -1
         local parts = {}
         if type(result) == 'table' then
            for i = 1, math.min(n, 8) do
               parts[#parts + 1] = _describe_po(result[i])
            end
         end
         log:always('V313AB targets caller=%d player=%s n=%d list=[%s]',
            entity and entity:get_id() or -1, tostring(player_id), n,
            table.concat(parts, ' '))
      end)
      return result
   end

   local old_done = tp.mark_patrol_completed
   assert(type(old_done) == 'function', 'mark_patrol_completed saknas')
   tp.mark_patrol_completed = function(self, entity, po, interrupted, ...)
      pcall(function()
         log:always('V313AB completed patroller=%d valt=%s interrupted=%s',
            entity and entity:get_id() or -1, _describe_po(po),
            tostring(interrupted))
      end)
      return old_done(self, entity, po, interrupted, ...)
   end

   radiant.events.listen(stonehearth.town_patrol,
      'stonehearth:patrol_route_available', V313AB, function()
         log:always('V313AB wakeup patrol_route_available')
      end)
   log:always('V313AB census armerad (service-seams)')
end

-- Shared-A* seam census (R258b-2 follow-up). astar_search.lua:144-155
-- fans one native "search exhausted" out to EVERY destination's
-- exhausted_cb in the shared per-(entity,start) search, and the patrol
-- action's destinations are reachable by construction (patrol_helpers
-- :44-52 prunes non-standable / non-connected waypoints). This counts,
-- per searcher, exhausted fan-outs and solves and whether a patrol proxy
-- ('get patrol point' transient) was among the destinations. Read-only;
-- bounded rows; live class wrapped (instances resolve via metatable).
local _astar = { exhausted = 0, exhausted_patrol = 0, solved = 0, solved_patrol = 0 }
V313AB.astar = _astar

local function _is_patrol_dst(id)
   local e = radiant.entities.get_entity(id)
   if not e or not e:is_valid() then
      return false
   end
   -- Only the exact patrol proxy counts; generic transient proxies (other
   -- go-to actions) must not (R267: they inflated 'patrol_dst').
   local ok, txt = pcall(function() return e:get_debug_text() end)
   return ok and type(txt) == 'string' and txt == 'get patrol point'
end

local function _install_astar_census()
   local AStar = radiant.mods.require('stonehearth.components.pathfinder.astar_search')
   assert(type(AStar) == 'table' and type(AStar._on_exhausted) == 'function'
      and type(AStar._on_solved) == 'function', 'AStarSearch-form saknas')
   assert(rawget(AStar, '_sperf_v313ab') == nil, 'AStar redan wrappad')
   AStar._sperf_v313ab = true
   local ex_rows, so_rows = 0, 0

   local old_ex = AStar._on_exhausted
   AStar._on_exhausted = function(self, ...)
      pcall(function()
         _astar.exhausted = _astar.exhausted + 1
         local n, patrol, parts = 0, 0, {}
         for id, _ in pairs(self._destinations or {}) do
            n = n + 1
            local p = _is_patrol_dst(id)
            if p then patrol = patrol + 1 end
            if #parts < 6 then
               parts[#parts + 1] = tostring(id) .. (p and ':patrol' or '')
            end
         end
         if patrol > 0 then
            _astar.exhausted_patrol = _astar.exhausted_patrol + 1
         end
         if ex_rows < 80 then
            ex_rows = ex_rows + 1
            log:always('V313AB astar_exhausted searcher=%d start=%s ndest=%d patrol_dst=%d dests=[%s]',
               self._entity and self._entity:get_id() or -1, tostring(self._start_location),
               n, patrol, table.concat(parts, ' '))
         end
      end)
      return old_ex(self, ...)
   end

   local old_so = AStar._on_solved
   AStar._on_solved = function(self, path, ...)
      pcall(function()
         _astar.solved = _astar.solved + 1
         local dst = path and path:get_destination()
         local id = dst and dst:get_id() or -1
         if id > 0 and _is_patrol_dst(id) then
            _astar.solved_patrol = _astar.solved_patrol + 1
            if so_rows < 80 then
               so_rows = so_rows + 1
               log:always('V313AB astar_solved searcher=%d start=%s dest=%d patrol=true',
                  self._entity and self._entity:get_id() or -1, tostring(self._start_location), id)
            end
         end
      end)
      return old_so(self, path, ...)
   end

   local last = ''
   radiant.set_realtime_interval('v313ab astar summary', 60000, function()
      local s = string.format('exhausted=%d exhausted_with_patrol_dst=%d solved=%d solved_patrol=%d',
         _astar.exhausted, _astar.exhausted_patrol, _astar.solved, _astar.solved_patrol)
      if s ~= last then
         last = s
         log:always('V313AB astar_summary %s', s)
      end
   end)
   log:always('V313AB astar census armerad (AStarSearch._on_exhausted/_on_solved)')
end

local function _sample_positions()
   local ok = pcall(function()
      local pop = stonehearth.population:get_population('player_1')
      for id, citizen in pop:get_citizens():each() do
         if citizen and citizen:is_valid() then
            local job = citizen:get_component('stonehearth:job')
            local uri = job and job:get_job_uri() or '?'
            if uri:find('footman') or uri:find('knight') or uri:find('archer') then
               local p = radiant.entities.get_world_grid_location(citizen)
               log:always('V313AB pos id=%d job=%s p=%s', id, uri, tostring(p))
            end
         end
      end
   end)
   if not ok then
      log:always('V313AB pos-svep misslyckades')
   end
end

local function _stage(name, fn)
   local ok, err = pcall(fn)
   log:always('V313AB stage=%s ok=%s%s', name, tostring(ok),
      ok and '' or (' err=' .. tostring(err)))
end

local function _run_fixture()
   log:always('V313AB stage=0 (varldens egna mal loggas passivt)')
   radiant.set_realtime_timer('v313ab stockpile', 60000, function()
      _stage('stockpile', function()
         local inv = stonehearth.inventory:get_inventory('player_1')
         inv:create_stockpile({ x = 10, y = 1, z = 14 }, { x = 6, y = 6 })
      end)
   end)
   radiant.set_realtime_timer('v313ab farm', 120000, function()
      _stage('farm', function()
         local session = { player_id = 'player_1' }
         local entity
         if rawget(_G, 'stonehearth_ace') ~= nil then
            entity = stonehearth.farming:create_new_field(session,
               { x = 20, y = 1, z = 14 }, { x = 7, y = 7 }, 'farm', 0)
         else
            entity = stonehearth.farming:create_new_field(session,
               { x = 20, y = 1, z = 14 }, { x = 7, y = 7 })
         end
         entity:get_component('stonehearth:farmer_field')
            :set_crop(nil, nil, 'stonehearth:crops:turnip_crop')
      end)
   end)
   radiant.set_realtime_timer('v313ab storage', 180000, function()
      _stage('storage', function()
         local crate = radiant.entities.create_entity(
            'stonehearth:containers:small_crate', { owner = 'player_1' })
         radiant.terrain.place_entity(crate, { x = 30, y = 1, z = 14 })
      end)
   end)
   -- Hint fixture (gate v313ab_hint, default OFF): every 5 s trigger the
   -- event ACE's ace_get_patrol_route_action listens to
   -- ('stonehearth:party:party_changed' on the entity), so
   -- _check_for_patrol_route re-enters while searches are live and the
   -- patrollable list is re-ordered by distance -- the G-708 "reordered
   -- objects during an in-flight hint" leg. Synthetic event only; no
   -- party state is changed. Bounded to 60 triggers.
   if radiant.util.get_config('v313ab_hint', false) == true then
      local hint_n = 0
      local hint_handle
      hint_handle = radiant.set_realtime_interval('v313ab hint', 5000, function()
         hint_n = hint_n + 1
         pcall(function()
            local pop = stonehearth.population:get_population('player_1')
            for _, citizen in pop:get_citizens():each() do
               if citizen and citizen:is_valid() then
                  local job = citizen:get_component('stonehearth:job')
                  local uri = job and job:get_job_uri() or ''
                  if uri:find('footman') or uri:find('knight') or uri:find('archer') then
                     radiant.events.trigger_async(citizen, 'stonehearth:party:party_changed', {})
                  end
               end
            end
         end)
         if hint_n >= 60 and hint_handle then
            hint_handle:destroy()
            hint_handle = nil
            log:always('V313AB hint-fixtur klar (60 triggers)')
         end
      end)
      log:always('V313AB hint-fixtur armerad (party_changed var 5 s, 60 ggr)')
   end
   radiant.set_realtime_timer('v313ab pos0', 30000, function()
      _sample_positions()
   end)
   local n = 0
   local handle
   handle = radiant.set_realtime_interval('v313ab pos', 20000, function()
      n = n + 1
      _sample_positions()
      if n >= 20 and handle then
         handle:destroy()
         handle = nil
      end
   end)
end

function V313AB.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v313ab', false) ~= true then
      log:always('PATCH v313ab_census SKIPPED (gate off)')
      return
   end
   -- Cells scheduled before the world die at the boundary; arm inside
   -- the world-ready event and defer one game loop (proven pattern).
   radiant.events.listen_once(radiant, 'aoc:benchmark:world_ready', function()
      radiant.on_game_loop_once('v313ab arm', function()
         local ok, err = pcall(function()
            _install_census()
            _install_astar_census()
            _run_fixture()
         end)
         if ok then
            log:always('PATCH v313ab_census INSTALLED (patrol A/B census+fixture)')
         else
            log:always('PATCH v313ab_census SKIPPED err=%s', tostring(err))
         end
      end)
   end)
end

return V313AB
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file de17072e
