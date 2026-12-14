--[[
   V-1449 The building plan does not list and sort the horizontal neighbours of a piece that already has a path to a
   root (kill switch v1449_fix, default on; server; MPGate first; live switch). Codex G-1382, G-1397.
   Stock BuildingPieceDependenciesJob:compute_dependencies (building_piece_dependencies_job.lua:173-416) wires the
   plan's dependencies; in its horizontal pass (wire_dependencies with lowest_first) it lists every horizontal
   neighbour of each piece and sorts them by world bounds before asking consider_horizontal_dependency, which answers
   false for every neighbour, before any effect, when the piece already has a path to a root (an anchored 8 x 8 floor:
   64 sorts for nothing). The replica below is :173-416 line for line with two changes (Codex's): path_to_root is made
   before wire_dependencies instead of after the roots are copied (nothing touches it between), and the lowest_first
   branch is skipped for a piece already in path_to_root; the traversal, the vertical and negative passes, the
   edges, their order, the debug boxes and incstage are stock's. File locals: Color4 and Point3 as the file takes them,
   the class for ALL_OFFSETS, a logger for the detail rows. Composed with V-184 (patches/v18x_build2.lua): V-184's
   installer, after its own checks, takes V1449.core of the stock body as the body its bounds cache wraps; without
   V-184 this module wraps compute_dependencies itself.
]]
local MPGate = require 'lib.mp_gate'
local LiveSwitch = require 'lib.live_switch'

local V = {}
local qlog = require('lib.quiet_log').wrap(radiant.log.create_logger('v1449'))
local _installed = false
local _c = { calls = 0, skipped = 0, mp = 0, live_off = 0 }
V.counters = _c
V.PIN = { 'stonehearth/components/building2/plan/jobs/building_piece_dependencies_job.lua', 173, 416, 'a7c9f479:9981' }
V.composed = false
local JOB = 'stonehearth.components.building2.plan.jobs.building_piece_dependencies_job'

-- building_piece_dependencies_job.lua:173-416 with the two V-1449 changes
function V._make(BuildingPieceDependenciesJob, log, Color4, Point3)
   return function(self)
      log:info('compute_dependencies')

      -- Hitting an sv over and over and over again involves some small meta-table costs, so given
      -- how hot this function is, let's cache.
      local piece_inverse_dependencies = self._sv._piece_inverse_dependencies
      local piece_dependencies = self._sv._piece_dependencies
      local piece_adjacencies = self._sv._piece_adjacencies

      -- We now have every single spatial adjacency for every structure in the building,
      -- including terrain dependencies.  Start from the roots and grow the dep tree.
      -- V-1449: path_to_root is made here, before wire_dependencies, so the horizontal pass can see it (stock makes it
      -- below, after the roots are copied; nothing reads or writes it between)
      local path_to_root = {}
      local function wire_dependencies(traverse_mask, path_mask, starts, filter_fn, lowest_first)
         local explored_dependencies = {}

         local function wire_dependency(building_pieces)
            local next_building_pieces = {}
            for piece_id, piece in pairs(building_pieces) do
               local adjs = piece_adjacencies[piece_id]

               local new_deps = starts[piece_id] and true or false

               if lowest_first and path_to_root[piece_id] then
                  -- V-1449: a piece that already has a path to a root makes consider_horizontal_dependency (the only
                  -- lowest_first filter) answer false for every neighbour before any effect, so its neighbours are not
                  -- listed or sorted; the traversal below runs as before
                  _c.skipped = _c.skipped + 1
               elseif lowest_first then
                  -- This path is used exclusively for horizontal dependencies.  We sort
                  -- all horizontal adjacencies, and look from the bottom up for something
                  -- we can claim.  This avoids weird issues where a tall piece can depend
                  -- on something near its top, despite also being connected to things on the
                  -- bottom, which is far more logical given that hearthlings build from
                  -- the ground up.  This helps make building construction smoother and more
                  -- logical.
                  local all_adjs = {}
                  for _, offset in ipairs(path_mask) do
                     -- Is the direction we are considering valid for checking adjacencies?
                     for adj_id, adj in pairs(adjs:get(offset)) do
                        -- Nobody can depend on a fixture!  Fixtures that are to be placed
                        -- in locations that are cramped (and would therefore require a
                        -- dependency) will still be handled like regular pieces during
                        -- the actual plan processing.
                        if not adj:get('stonehearth:build2:building_piece'):is_fixture() then
                           table.insert(all_adjs, adj)
                        end
                     end
                  end

                  table.sort(all_adjs, function(a, b)
                        local a_min_y = radiant.entities.get_world_bounds(a).min.y
                        local b_min_y = radiant.entities.get_world_bounds(b).min.y
                        return a_min_y < b_min_y
                     end)

                  for _, adj in ipairs(all_adjs) do
                     local adj_id = adj:get_id()
                     if filter_fn(piece_id, piece, adj_id) then
                        local result = self:_add_dependency(
                           piece_dependencies,
                           piece_inverse_dependencies,
                           adj_id, adj,
                           piece_id, piece)

                        if result then
                           log:detail(' %s depends on %s', piece_id, adj_id)
                           new_deps = true
                           -- Only record 1 such dependency.
                           break
                        end
                     end
                  end
               else
                  for _, offset in ipairs(path_mask) do
                     -- Is the direction we are considering valid for checking adjacencies?
                     for adj_id, adj in pairs(adjs:get(offset)) do
                        -- Nobody can depend on a fixture!  Fixtures that are to be placed
                        -- in locations that are cramped (and would therefore require a
                        -- dependency) will still be handled like regular pieces during
                        -- the actual plan processing.
                        if not adj:get('stonehearth:build2:building_piece'):is_fixture() then
                           if filter_fn(piece_id, piece, adj_id) then
                              local result = self:_add_dependency(
                                 piece_dependencies,
                                 piece_inverse_dependencies,
                                 adj_id, adj,
                                 piece_id, piece)

                              if result then
                                 log:detail(' %s depends on %s', piece_id, adj_id)
                              end

                              -- Record if we found a new dep!
                              new_deps = new_deps or result
                           end
                        end
                     end
                  end
               end

               for _, offset in ipairs(traverse_mask) do
                  -- Is the direction valid for getting the next building_pieces?
                  for adj_id, adj in pairs(adjs:get(offset)) do
                     -- Conditions on exploring an adjacent: it is not a start (root); and either
                     -- we've seen our own dependencies change, or that adjacent hasn't been explored.
                     -- This is done because we want to make sure we only re-explore old nodes if
                     -- necessary (it can easily be the case that a previously-explored node needs
                     -- to be explored again, in case it can now vertically depend on a node that
                     -- was just found to have a path to a root.)
                     if not starts[adj_id] and (new_deps or not explored_dependencies[adj_id]) then
                        explored_dependencies[adj_id] = true
                        next_building_pieces[adj_id] = adj
                     end
                  end
               end
            end
            if next(next_building_pieces) then
               wire_dependency(next_building_pieces)
            end
         end

         for piece_id, piece in pairs(starts) do
            explored_dependencies[piece_id] = true
         end
         wire_dependency(starts)
      end

      local roots = radiant.shallow_copy(self._sv._roots)

      log:detail('roots:')
      for id,  piece in pairs(roots) do
         log:detail(' %s', piece)
         path_to_root[id] = true

         self._debug_pieces[id] = stonehearth.debug_shapes:show_box(piece, Color4(255, 0, 255, 255), nil, {
            flag = 'debug_viz.building_plan_job',
            material = 'materials/voxel.material.json',
         })
      end

      local positive_vertical_offsets = { Point3(0, 1, 0) }
      local negative_vertical_offsets = { Point3(0, -1, 0) }
      local outward_offsets_only = { Point3(1, 0, 0), Point3(-1, 0, 0), Point3(0, 1, 0), Point3(0, 0, 1), Point3(0, 0, -1)}
      local horizontal_offsets = { Point3(1, 0, 0), Point3(-1, 0, 0), Point3(0, 0, 1), Point3(0, 0, -1) }

      -- I think this might be correct!  Starting from the roots of the building, we traverse in every direction
      -- _except_ 'down', looking for structural dependencies.  We do this first with vertical dependencies,
      -- unconditionally adding deps because we want a structure to depend on everything it rests upon.  Then we
      -- do this for horizontal dependencies, ignoring anything that already has a path to the root (a horizontal
      -- dependency should _only_ be used if nothing vertical is there to support the structure.)  Then, we look
      -- for negative vertical dependencies, traversing in all directions.  If we find one, we mark it as a potential
      -- new root (note that we erase previously-found roots as we find new ones that depend on the old ones).
      -- At the end of the loop, it is easy to see that every single structure that can reach the root via +vertical
      -- and horizontal movement is now wired, and that all direct -vertical deps are wired as well (with some now
      -- in the 'new_roots' table).  We copy the new roots to the roots table, and iterate again (so that we can now
      -- explore the sub-structures that grow out of the negative vertical dependencies.)

      local new_roots = {}

      -- Vertical offsets are a little funny; we want ALL paths to any roots (so that, for example, floors depend
      -- on both the columns and walls they rest on.)
      local function consider_vertical_dependency(piece_id, piece, adj_id)
         path_to_root[piece_id] = true

         local piece = self._sv._building_pieces[piece_id]
         local color = math.abs(radiant.math.hash(piece_id)) % 200

         if not self._debug_pieces[piece_id] then
            self._debug_pieces[piece_id] = stonehearth.debug_shapes:show_box(piece, Color4(0, 55 + color, 0, 255), nil, {
               flag = 'debug_viz.building_plan_job',
               material = 'materials/voxel.material.json',
            })
         end
         return true
      end

      local function consider_horizontal_dependency(piece_id, piece, adj_id)
         if not path_to_root[adj_id] or path_to_root[piece_id] then
            return false
         end
         local piece = self._sv._building_pieces[piece_id]
         local color = math.abs(radiant.math.hash(piece_id)) % 200
         if not self._debug_pieces[piece_id] then
            self._debug_pieces[piece_id] = stonehearth.debug_shapes:show_box(piece, Color4(0, 0, 55 + color, 255), nil, {
               flag = 'debug_viz.building_plan_job',
               material = 'materials/voxel.material.json',
            })
         end
         path_to_root[piece_id] = true
         return true
      end

      local function consider_negative_vertical_dependency(piece_id, piece, adj_id)
         if not path_to_root[adj_id] or path_to_root[piece_id] then
            return false
         end
         local piece = self._sv._building_pieces[piece_id]
         local color = math.abs(radiant.math.hash(piece_id)) % 200
         if not self._debug_pieces[piece_id] then
            self._debug_pieces[piece_id] = stonehearth.debug_shapes:show_box(piece, Color4(55 + color, 0, 0, 255), nil, {
               flag = 'debug_viz.building_plan_job',
               material = 'materials/voxel.material.json',
            })
         end
         new_roots[adj_id] = nil
         new_roots[piece_id] = piece
         path_to_root[piece_id] = true
         return true
      end

      while next(roots) do
         log:detail('vertical offsets')
         wire_dependencies(outward_offsets_only, negative_vertical_offsets, roots, consider_vertical_dependency)

         log:detail('horizontal offsets')
         wire_dependencies(outward_offsets_only, horizontal_offsets, roots, consider_horizontal_dependency, true)

         log:detail('negative vertical offsets')
         wire_dependencies(BuildingPieceDependenciesJob.ALL_OFFSETS, positive_vertical_offsets, roots, consider_negative_vertical_dependency)
         roots = new_roots
         new_roots = {}
      end


      -- We used to signal failure here if we couldn't figure out any dependencies for a chunk.
      -- Instead, let's just continue on.  This will mean floating chunks, but also more
      -- buildable things.
      --[[
      local failed_pieces = {}
      for id, piece in pairs(self._sv._building_pieces) do
         if not piece:get('stonehearth:build2:building_piece'):is_fixture() then
            if radiant.empty(self._sv._piece_dependencies[id]) then
               if not self._sv._roots[id] and not self._sv._roof_like_pieces[id] then
                  table.insert(failed_pieces, radiant.entities.get_world_region(piece))
               end
            end
         end
      end

      if not radiant.empty(failed_pieces) then
         self:signal_failure()
         self:set_failure_payload(failed_pieces)
         return
      end]]

      log:info('done compute_dependencies')

      self:incstage()
   end
end

local function _enabled()
   -- not a tail call: get_config names the mod from this frame
   local v = radiant.util.get_config('v1449_fix', true)
   return v ~= false
end

-- the body to run: stock's when MP, the live switch off or not installed, else the replica
function V._wrap(orig, replica)
   return function(self, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, ...)
      end
      if not LiveSwitch.on('v1449_fix') then
         _c.live_off = _c.live_off + 1
         return orig(self, ...)
      end
      _c.calls = _c.calls + 1
      return replica(self, ...)
   end
end

-- V-184's installer asks for the core it wraps: the V-1449 wrapper over the certified stock body, or that body
function V.core(BPD, stock)
   if not _enabled() then return stock end
   local ok, why = require('patches.thought_icon_guard')._matches(stock, V.PIN)
   if not ok then
      qlog:always('PATCH v1449_fix SKIPPED (compute_dependencies is not the pinned stock body: %s)', tostring(why))
      V.composed = 'refused'
      return stock
   end
   local replica = V._make(BPD, qlog, _radiant.csg.Color4, _radiant.csg.Point3)
   V.composed = true
   return V._wrap(stock, replica)
end

-- exposed for the offline test: the wrapper straight on the class (V-184 off)
function V._install(C, pin)
   pin = pin or V.PIN
   assert(type(C) == 'table', 'BuildingPieceDependenciesJob missing')
   assert(rawget(C, '_aoc_v1449_installed') == nil, 'already patched')
   local orig = C.compute_dependencies
   local ok, why = require('patches.thought_icon_guard')._matches(orig, pin)
   assert(ok, 'compute_dependencies is not the pinned stock body: ' .. tostring(why))
   rawset(C, '_aoc_v1449_installed', true)
   C.compute_dependencies = V._wrap(orig, V._make(C, qlog, _radiant.csg.Color4, _radiant.csg.Point3))
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if not _enabled() then
      qlog:always('PATCH v1449_fix SKIPPED (kill switch mods.aoc.v1449_fix=false)')
      return
   end
   local ok, err = true, nil
   local how
   if V.composed == true then
      how = 'inside V-184\'s bounds cache'
   elseif V.composed == 'refused' then
      ok, err = false, 'refused by its pin inside V-184'
   else
      ok, err = pcall(function()
         local C = radiant.mods.require(JOB)
         assert(rawget(C, '_sperf_v184') == nil, 'V-184 wrapped it without asking V-1449')
         V._install(C)
      end)
      how = 'on its own'
   end
   if ok then
      pcall(function() require('lib.perf_counters').register('v1449', _c) end)
      LiveSwitch.register('v1449_fix', true)
   end
   qlog:always('PATCH v1449_fix %s', ok and ('INSTALLED (the building plan skips the horizontal neighbour sort of an anchored piece, ' .. how .. ')')
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5e17bcfd
