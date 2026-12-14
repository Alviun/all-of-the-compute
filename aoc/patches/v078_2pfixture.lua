--[[
   V-078 real two-player server fixture (gate v078_2pfixture, default
   OFF; G-424 p3 + readback). The whole transform chain is server-
   local: TransformComponent picks the transform player's Town and its
   TaskGroup (transform_component.lua:141-164), so an automatic
   fixture with two REAL server player ids, Towns and citizens covers
   the contracted authority/player-separation surface without a
   network client. Disposable bench worlds only.

   Staged arms (realtime-chained):
     A. cross-town isolation: a no-job-requirement transformable owned
        by player A registers ONLY town A's worker in the V-078
        registry (town B's worker is never seen by A's TaskGroup).
     B. owner transition: _set_transformable(B, true) tears the task
        down and recreates it in town B -- the live pairs flip to
        town B's worker.
     C. real job flip: a mason-required boulder owned by A leaves
        worker A registered unfed (gated); a REAL promote_to mason
        fires stonehearth:job_changed and late-feeds the pair.
     D. teardown: revoking transformability destroys the task/feeder;
        the registry drains with zero orphaned listeners.
]]

local V2P = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v078_2p'))
local _installed = false

local KINGDOM = 'stonehearth:kingdoms:ascendancy'
local PID_A = 'v078_fa'
local PID_B = 'v078_fb'
-- Carrier lesson chain: marble boulders (resource_node durability 1 +
-- ACE's boulder machinery) are destroyed by the engine seconds after
-- runtime placement, everywhere. The simple water well has no
-- resource_node, a worker/carpenter job requirement and a MISSING
-- transform ingredient kit -- fed pairs are stable forever (the task
-- can never complete), and real promote farmer/worker flips give both
-- live directions.
local WELL_URI = 'stonehearth_ace:construction:simple:water_well'
local WELL_OPTION = 'wooden_well'
local FARMER_JOB = 'stonehearth:jobs:farmer'
local CARPENTER_JOB = 'stonehearth:jobs:carpenter'

local fails = {}
local function check(cond, name)
   if not cond then fails[#fails + 1] = name end
   log:always('V078_2P arm %s: %s', name, cond and 'PASS' or 'FAIL')
end

-- Fixture items destroyed by outside actors (boot 4d: a boulder died
-- within 24 s by an unknown hand) -- tracked here, killer logged with
-- a traceback by the pre_destroy listener in _mk_item.
local _dead = {}

-- Census over the V-078 registry for one item id: worker-id -> fed.
local function _pairs_for(item_id)
   local V078 = require 'patches.v078_registry'
   local out, n = {}, 0
   local set = V078._feeders_for_id(item_id)
   if set then
      for feeder in pairs(set) do
         local p = feeder._sperf_v078p
         if p then
            for id, rec in pairs(p) do
               out[id] = rec.fed and 'F' or 'U'
               n = n + 1
            end
         end
      end
   end
   return out, n
end

local function _mk_player(pid)
   local ok, err = pcall(function()
      stonehearth.player:add_player(pid, KINGDOM, { is_npc = true })
   end)
   if not ok then
      log:always('V078_2P add_player(%s) FEL: %s', pid, tostring(err))
   end
   return ok
end

local function _mk_worker(pid, x, z)
   local pop = stonehearth.population:get_population(pid)
   assert(pop, 'ingen population for ' .. pid)
   local citizen = pop:create_new_citizen()
   -- Boot diag lesson: create_new_citizen leaves the job slot EMPTY
   -- (wA_job=nil, tg_workers=0) -- task-group membership comes from
   -- the job component, so promote explicitly (test-framework form).
   citizen:add_component('stonehearth:job'):promote_to('stonehearth:jobs:worker')
   radiant.terrain.place_entity(citizen, _radiant.csg.Point3(x, 1, z))
   return citizen
end

local function _mk_item(uri, owner, x, z)
   -- Boot 4g lesson: the well's storage component asserts in
   -- set_filter during create_entity unless the owner is a REAL
   -- player with an inventory (storage_component.lua:617 via
   -- ace_storage_component.lua:78).
   local item = radiant.entities.create_entity(uri, { owner = owner })
   radiant.terrain.place_entity(item, _radiant.csg.Point3(x, 1, z))
   local tc = item:get_component('stonehearth_ace:transform')
   assert(tc, 'ingen transformkomponent pa ' .. uri)
   tc:set_transform_option(WELL_OPTION)
   local iid = item:get_id()
   radiant.events.listen_once(item, 'radiant:entity:pre_destroy', function()
      _dead[iid] = true
      log:always('V078_2P FIXTURITEM %d FORSTORD, anropskedja: %s',
         iid, debug.traceback('', 2))
   end)
   return item, tc, iid
end

local function _stage(delay_ms, name, fn)
   radiant.set_realtime_timer('sperf v078 2p ' .. name, delay_ms, function()
      local ok, err = pcall(fn)
      if not ok then
         fails[#fails + 1] = name .. ': KAST ' .. tostring(err)
         log:always('V078_2P steg %s KAST: %s', name, tostring(err))
      end
   end)
end

local function _run()
   local TF_OK = pcall(function()
      local TFmod = radiant.mods.require('stonehearth.services.server.tasks.task_feeder')
      assert(rawget(TFmod, '_sperf_v078') == true, 'v078_fix inte installerad')
   end)
   if not TF_OK then
      log:always('V078_2PFIXTURE SKIPPAD (kraver v078_fix=true)')
      return
   end

   local okA = _mk_player(PID_A)
   local okB = _mk_player(PID_B)
   check(okA and okB, 'setup-players')
   if not (okA and okB) then
      log:always('V078_2PFIXTURE FAIL arms=abort')
      return
   end
   -- Coordinates in the empty NE quadrant of the frozen village spec
   -- (boot 4e lesson: (8,8) is the village heart -- a durability-1
   -- resource node there is harvested by an idle villager in seconds).
   local wA = _mk_worker(PID_A, 52, 10)
   local wB = _mk_worker(PID_B, 60, 30)
   -- wC: town A FARMER -- ACE's farmer mixinto includes the transform
   -- task group, but the wooden well requires worker/carpenter, so wC
   -- receives feed attempts and is GATED (the live ineligible pair).
   local wC = _mk_worker(PID_A, 50, 10)
   wC:add_component('stonehearth:job'):promote_to(FARMER_JOB)
   local idA, idB, idC = wA:get_id(), wB:get_id(), wC:get_id()
   log:always('V078_2P setup: wA=%d wC=%d (town %s), wB=%d (town %s)',
      idA, idC, PID_A, idB, PID_B)

   -- Timing lesson (boot 4c): an effect-less transformable (the clay
   -- door) transforms INSTANTLY once a worker reaches it, so fed pairs
   -- vanish before any census. Gated pairs on mason-required boulders
   -- are stable, so every arm is boulder-based; the late-feed arm
   -- accepts a COMPLETED transform as equal feed evidence.
   local well1, tc1, bid1 = _mk_item(WELL_URI, PID_A, 54, 12)
   local well2, tc2, bid2 = _mk_item(WELL_URI, PID_A, 58, 12)
   tc1:_set_transformable(PID_A, true)

   -- Diagnostic stage: is the whole chain even armed in an npc town?
   _stage(4000, 'diag', function()
      local townA = stonehearth.town:get_town(PID_A)
      local tg = townA and townA:get_task_group('stonehearth_ace:task_groups:transform')
      local tasks = tc1._added_transform_tasks
      local jc = wA:get_component('stonehearth:job')
      local nW = 0
      if tg then
         pcall(function()
            for _ in pairs(tg._workers or {}) do nW = nW + 1 end
         end)
      end
      log:always('V078_2P diag: townA=%s tg=%s tg_workers=%d tasks=%d wA_job=%s',
         tostring(townA ~= nil), tostring(tg ~= nil), nW,
         tasks and #tasks or -1, tostring(jc and jc:get_job_uri()))
   end)

   -- Arm A: the fed pair is STABLE (the ingredient kit does not exist,
   -- so the task can never complete).
   _stage(8000, 'armA', function()
      local m, n = _pairs_for(bid1)
      log:always('V078_2P armA census: n=%d wA=%s wC=%s wB=%s', n,
         tostring(m[idA]), tostring(m[idC]), tostring(m[idB]))
      check(m[idA] == 'F' and m[idB] == nil,
         'armA: endast town A registrerad/fedd (cross-town isolering)')
      check(m[idC] == 'U',
         'armA2: farmern i gruppen ar GATED (live ineligible-par)')

      -- Owner transition A -> B.
      if _dead[bid1] then
         log:always('V078_2P VARNING: well1 forstord fore armB')
      end
      tc1:_set_transformable(PID_B, true)
      _stage(8000, 'armB', function()
         local m2 = _pairs_for(bid1)
         log:always('V078_2P armB census: wA=%s wB=%s',
            tostring(m2[idA]), tostring(m2[idB]))
         check(m2[idB] == 'F' and m2[idA] == nil,
            'armB: agarbyte flyttar paren till town B (task riven+aterskapad)')

         -- Real job flips on the second well in town A: eligible ->
         -- ineligible (promote to farmer) and back (promote to worker).
         tc2:_set_transformable(PID_A, true)
         _stage(8000, 'armC1', function()
            local m3 = _pairs_for(bid2)
            log:always('V078_2P armC1 census (fore flip): wA=%s wC=%s',
               tostring(m3[idA]), tostring(m3[idC]))
            check(m3[idA] == 'F' and m3[idC] == 'U',
               'armC1: eligible fedd + farmer gated pa brunn 2')

            -- Boot 4h lesson (STOCK-FAITHFUL): promote worker->farmer
            -- leaves+rejoins the transform group (ACE farmer has it),
            -- and stock's pending-cancel KEEPS the live action -- the
            -- registry must mirror fed=true, exactly the G-424
            -- blocker-3 semantics.
            wA:add_component('stonehearth:job'):promote_to(FARMER_JOB)
            _stage(8000, 'armC1b', function()
               local m3b = _pairs_for(bid2)
               log:always('V078_2P armC1b census (wA farmer): wA=%s', tostring(m3b[idA]))
               check(m3b[idA] == 'F',
                  'armC1b: promote m. gruppaterinträde -> pending-cancel speglas (fed kvar)')

               -- Live late-feed: the gated farmer wC promotes to
               -- CARPENTER (in worker_required_job) -> feed arrives.
               wC:add_component('stonehearth:job'):promote_to(CARPENTER_JOB)
               _stage(8000, 'armC2', function()
                  local m4 = _pairs_for(bid2)
                  log:always('V078_2P armC2 census (wC carpenter): wC=%s', tostring(m4[idC]))
                  check(m4[idC] == 'F',
                     'armC2: gated farmer -> carpenter late-feedas (live eligible-flip)')

               -- Teardown: revoke both; registries drain, no orphans.
               -- pcall: ACE _update_component_info can throw on these
               -- fixture entities (comp_info nil, :778); the revoke
               -- itself (task teardown) happens before that line.
               if not _dead[bid1] then
                  pcall(function() tc1:_set_transformable(PID_B, false) end)
               end
               if not _dead[bid2] then
                  pcall(function() tc2:_set_transformable(PID_A, false) end)
               end
               _stage(5000, 'armD', function()
                  local _, n1 = _pairs_for(bid1)
                  local _, n2 = _pairs_for(bid2)
                  local V078 = require 'patches.v078_registry'
                  check(n1 == 0 and n2 == 0 and #V078._orphans == 0,
                     'armD: revoke drainar registryn utan foraldralosa lyssnare'
                     .. ' (b1=' .. n1 .. ' b2=' .. n2
                     .. ' orphans=' .. #V078._orphans .. ')')
                  log:always('V078_2PFIXTURE %s arms=7%s',
                     #fails == 0 and 'PASS' or 'FAIL',
                     #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
               end)
            end)
         end)
      end)
   end)
   end)
end

function V2P.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v078_2pfixture', false) ~= true then
      return
   end
   radiant.set_realtime_timer('sperf v078 2p fixture', 40000, function()
      local ok, err = pcall(_run)
      if not ok then
         log:always('V078_2PFIXTURE FAIL err=%s', tostring(err))
      end
   end)
end

return V2P
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 4f60e8ec
