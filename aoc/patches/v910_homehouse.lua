--[[
   V-910 Builders keep to the house they are building (Alviun 2026-11-11: "bygg dem 2", then "gör det som är kvar samt
   ska dem inte va mer sysselsatta"). Two rules, each with its own kill switch (mods.aoc.v910_far_fix=false,
   mods.aoc.v910_home_fix=false); server, MPGate first, ACE only.

   Measured (build world, c334-c336, CR-339): builders walk 10 blocks for every block they lay and change house 25
   times a game day, although a house has on average 6 free places on chunks whose material is banked. ACE's build
   task group ranks errands by kind across the whole town (teardown ladder 0.6, material up to 0.4, fixtures 0.3,
   blocks and build ladder 0.2; ai/task_groups/build_task_group.lua) and every kind takes the nearest target in any
   house, so a builder laying blocks is pulled to another house by a ladder, a fixture or a material errand; and the
   block search itself sends a builder 75 blocks to another house for a chunk with one place left, which someone
   standing there finishes first (63 % of such runs laid nothing).

   A builder's house is the building of its last block run, for as long as it stands at that building (its bounds
   grown by INFLATE) and for GRACE_MIN game minutes after that run's end.

   Rule 2, the far run (v910_far_fix; lives in V-451's replica of FabricateChunk:_start_item_finder, the only owner
   of that seam, like V-921): a build chunk in a building the builder does not stand at is passed over when the
   builder's own house has block work for it, or when the builders at that building (seen there within PRESENT_MIN
   game minutes, or on their way there since HEADED_MIN: several idle builders set off for the same chunk in the same
   moment and the nearest takes the place from the rest) will have laid its free places before the builder gets
   there: free places on banked chunks no more
   than builders there times (1 + distance / PLACE_WALK). A nearer builder also evicts a farther one's place
   (chunk_permits.lua:54-66), so such a run ends without a block (63 % of the runs to another house, c336). A building
   with nobody there, or with places to spare, gets the builder as stock. A search that ran dry after such a pass
   starts again: at once and lenient for LENIENT_MIN game minutes (free places more than the builders there, whatever
   the distance), so a builder with nothing else goes where places are to spare instead of standing idle (c338, c341:
   11-13 idle stretches over half an hour a leg against 3-5 without the rule); a lenient search that ran dry starts
   again RETRY_MS later (ACE's own retry time). No restart once a chunk was accepted or a new search began.
   Teardown chunks and chunks of the builder's own house are stock.
   (First form, c337: only chunks with a single place were passed over; the far runs moved to two-place chunks.)

   Rule 1, the stay (v910_home_fix): while the builder's house has a chunk it can take now (a place it may hold, all
   needed material banked, a standing spot connected to the builder), the think output of these errands is held back
   and handed on when that stops being true: build_ladder and teardown_ladder of category 'building', ACE's
   build_item_type_on_structure (fixtures) and collect_building_material for another building. The errands think as
   stock; only the moment they become ready moves. Foundation digging, other ladder categories (V-906's rescue
   ladders), material for the builder's own house and every errand of a builder without such a house are stock.
   A house is struck out for a builder until its next run after STRIKES offers of its chunks without a run in between,
   or at once when a search passed far chunks for the house's work and then offered nothing there: its places are
   taken or cannot be walked to (c337 had 835 such path rejects).

   Tried and taken out (c343): holding the same errands from a block run's start to its stop. It held 435 errands a
   leg and the runs cut off before their chunk stayed (219 against 229): a nearer builder taking the place stops them
   (chunk_permits.lua and V-907, 275 a leg), the errand seen right after is what the builder does next.
]]

local MPGate = require 'lib.mp_gate'

local V910H = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v910h'))
local _installed = false
local _far_on, _home_on = false, false
local _c = { runs = 0,
             far_offers = 0, far_skipped = 0, far_home = 0, far_staffed = 0, far_nobody = 0, far_spare = 0, far_retries = 0,
             far_lenient = 0, far_soon = 0,
             gate_checks = 0, held = 0, released = 0, passed = 0, own_house_errands = 0, struck = 0,
             mp = 0, err = 0, delivered_far = 0, delivered_home = 0 }
V910H.counters = _c
V910H._cell_active = false
V910H.INFLATE = 3
V910H.PRESENT_MIN = 20
V910H.HEADED_MIN = 5
V910H.GRACE_MIN = 20
V910H.RETRY_MS = 2500
V910H.SOON_MS = 1
V910H.LENIENT_MIN = 10
V910H.RUN_MAX_MIN = 30
V910H.STRIKES = 3
-- straight-line blocks a builder covers while another lays one place (8 blocks): 0.92 blocks laid a game minute on
-- runs that lay (c336, c337), 4.2 blocks walked a minute, paths twice the straight line (75 against 38-43)
V910H.PLACE_WALK = 19
V910H.TICK_MS = 500

local TEARDOWN = 2   -- Chunk.TEARDOWN_MODE (chunk.lua:37)
local _home = {}      -- builder id -> { b = building entity, bid, t = calendar ms of its last block run's start or end,
                      --                strikes, running }
local _present = {}   -- building id -> { builder id -> calendar ms last seen there }
local _headed = {}    -- building id -> { builder id -> calendar ms its search took a chunk there from elsewhere }
local _bounds = {}    -- building id -> { x0, x1, z0, z1 }: its world bounds grown by INFLATE
local _waiting = {}   -- held think outputs: gate state -> true
local _ticker = nil
local _kicked = false

local function _now() return stonehearth.calendar:get_elapsed_time() * 1000 end

local function _box(building)
   local bid = building:get_id()
   local b = _bounds[bid]
   if not b then
      local bc = building:get_component('stonehearth:build2:building')
      local w = bc and bc:get_bounds()
      if not w then return nil end
      local n = V910H.INFLATE
      b = { w.min.x - n, w.max.x + n, w.min.z - n, w.max.z + n }
      _bounds[bid] = b
   end
   return b
end

-- whether the location lies at the building
local function _at(loc, building)
   if not (loc and building and building:is_valid()) then return false end
   local b = _box(building)
   return b ~= nil and loc.x >= b[1] and loc.x < b[2] and loc.z >= b[3] and loc.z < b[4]
end

local function _seen(bid, id, now)
   local p = _present[bid]
   if not p then
      p = {}
      _present[bid] = p
   end
   p[id] = now
end

-- how many other builders were seen at the building within PRESENT_MIN or are on their way there since HEADED_MIN
local function _others_present(bid, id, now)
   local p, hd = _present[bid], _headed[bid]
   local n = 0
   if p then
      local limit = V910H.PRESENT_MIN * 60000
      for other, t in pairs(p) do
         if other ~= id then
            if now - t <= limit then
               n = n + 1
            else
               p[other] = nil
            end
         end
      end
   end
   if hd then
      local limit = V910H.HEADED_MIN * 60000
      for other, t in pairs(hd) do
         if now - t > limit then
            hd[other] = nil
         elseif other ~= id and not (p and p[other]) then
            n = n + 1
         end
      end
   end
   return n
end

local function _head(bid, id, now)
   local hd = _headed[bid]
   if not hd then
      hd = {}
      _headed[bid] = hd
   end
   hd[id] = now
end

local function _chunk_parts(chunk)
   local cc = chunk and chunk:is_valid() and chunk:get_component('stonehearth:build2:chunk')
   if not cc then return nil end
   return cc, cc:get_owning_building()
end

-- a block run starts: the chunk's building is the builder's house from now on
function V910H.note_run(action, entity)
   local _, building = _chunk_parts(rawget(action, '_chunk'))
   if not (building and building:is_valid()) then return end
   local id, bid, now = entity:get_id(), building:get_id(), _now()
   _home[id] = { b = building, bid = bid, t = now, strikes = 0, running = true }
   _seen(bid, id, now)
   _c.runs = _c.runs + 1
   if rawget(action, '_aoc_v910_lenient') then action._aoc_v910_lenient = nil end
end

-- hand held errands on at the next game loop instead of at the ticker's next turn
local function _kick()
   if _kicked or next(_waiting) == nil then return end
   _kicked = true
   radiant.set_realtime_timer('aoc v910 held errands now', V910H.SOON_MS, function()
      _kicked = false
      local ok = pcall(V910H._tick)
      if not ok then _c.err = _c.err + 1 end
   end)
end

-- the block run stopped (done, cut off or failed): the grace counts from here
function V910H.note_stop(entity)
   local h = _home[entity:get_id()]
   if h and h.running then
      h.running, h.t = false, _now()
      _kick()
   end
end

-- ---------------------------------------------------------------- rule 2: the far run
-- free worker places on the building's chunks whose needed material is banked (one answer per game tick)
local _free = {}   -- building id -> { tick, n }
local function _free_places(building)
   local bid, tick = building:get_id(), radiant.gamestate.now()
   local f = _free[bid]
   if f and f.tick == tick then return f.n end
   local n = 0
   local bc = building:get_component('stonehearth:build2:building')
   local plan = bc and not bc:completed() and bc:get_plan()
   local node = plan and plan:get_active_node()
   local chunks = node and rawget(node, '_chunks')
   if type(chunks) == 'table' then
      local NO_MATERIAL = stonehearth.constants.construction.NO_MATERIAL
      for _, entry in pairs(chunks) do
         local ce = type(entry) == 'table' and entry.chunk_entity or entry
         local cc = ce and ce.is_valid and ce:is_valid() and ce:get_component('stonehearth:build2:chunk')
         local pm = cc and rawget(cc, '_permits')
         if pm and type(pm._max_workers) == 'number' then
            local held = 0
            for _ in pairs(pm._workers or {}) do held = held + 1 end
            local free = pm._max_workers - held
            if free > 0 then
               local needs, banked = false, true
               for mat, count in pairs(rawget(cc, '_material_counts') or {}) do
                  if (tonumber(count) or 0) > 0 then
                     needs = true
                     if mat ~= NO_MATERIAL and not bc:has_banked_resource(mat) then
                        banked = false
                        break
                     end
                  end
               end
               if needs and banked then n = n + free end
            end
         end
      end
   end
   _free[bid] = { tick = tick, n = n }
   return n
end

-- straight-line distance in the plane from the location to the building
local function _dist(loc, building)
   local b = _box(building)
   if not (loc and b) then return 0 end
   local dx = loc.x < b[1] and b[1] - loc.x or (loc.x >= b[2] and loc.x - b[2] + 1 or 0)
   local dz = loc.z < b[3] and b[3] - loc.z or (loc.z >= b[4] and loc.z - b[4] + 1 or 0)
   return math.sqrt(dx * dx + dz * dz)
end

local function _strike(h, out)
   if h.strikes >= V910H.STRIKES then return end
   h.strikes = out and V910H.STRIKES or h.strikes + 1
   if h.strikes >= V910H.STRIKES then
      _c.struck = _c.struck + 1
      _kick()
   end
end

local function _lenient(action, now)
   local till = rawget(action, '_aoc_v910_lenient')
   return till ~= nil and now <= till
end

-- true: pass the chunk over; with the builder's house record when its house's work was the reason
local function _decide_far(action, entity, chunk)
   local cc, building = _chunk_parts(chunk)
   if not (cc and building and building:is_valid()) then return false end
   local now, id, bid = _now(), entity:get_id(), building:get_id()
   local loc = rawget(action, '_location')
   if _at(loc, building) then
      _seen(bid, id, now)
      -- the builder's own house: an offer is a strike until a run starts (the run's start makes a new record)
      local h = _home[id]
      if h and h.bid == bid then _strike(h) end
      return false
   end
   if not _far_on then return false end
   local sv = rawget(cc, '_sv')
   if sv and sv._mode == TEARDOWN then return false end
   _c.far_offers = _c.far_offers + 1
   if V910H.home_work(entity) then
      _c.far_home = _c.far_home + 1
      return true, _home[id]
   end
   local present = _others_present(bid, id, now)
   if present == 0 then
      _c.far_nobody = _c.far_nobody + 1
      _head(bid, id, now)
      return false
   end
   local need = present
   if not _lenient(action, now) then need = present * (1 + _dist(loc, building) / V910H.PLACE_WALK) end
   if _free_places(building) > need then
      _c.far_spare = _c.far_spare + 1
      _head(bid, id, now)
      return false
   end
   _c.far_staffed = _c.far_staffed + 1
   return true
end

-- V-451's replica calls these. true: let the search go on past this chunk.
function V910H.skip_far(action, entity, chunk)
   if not (_far_on or _home_on) then return false end
   if MPGate.latched() then
      _c.mp = _c.mp + 1
      return false
   end
   local ok, skip, house = pcall(_decide_far, action, entity, chunk)
   if not ok then
      _c.err = _c.err + 1
      skip = false
   end
   if not skip then
      -- the replica accepts this chunk and sets the think output: a pending retry must not start a second search
      action._aoc_v910_gen = nil
      return false
   end
   _c.far_skipped = _c.far_skipped + 1
   if type(rawget(action, '_aoc_v910_skipped')) ~= 'table' then action._aoc_v910_skipped = house or true end
   if _c.delivered_far == 0 and not V910H._cell_active then
      _c.delivered_far = 1
      pcall(function() log:always('V910 DELIVERED #1 a builder did not cross to another building for block work the builders there, or its own building, had for it') end)
   end
   return true
end

function V910H.begin_search(action)
   if rawget(action, '_aoc_v910_skipped') then action._aoc_v910_skipped = nil end
   if rawget(action, '_aoc_v910_gen') then action._aoc_v910_gen = nil end
end

-- the search ran dry: when it passed a far chunk, look again later (the builders there may have left)
function V910H.exhausted(action, restart)
   local mark = rawget(action, '_aoc_v910_skipped')
   if not mark then return end
   action._aoc_v910_skipped = nil
   local soon, now = false, _now()
   -- passed over for work at the builder's house, and then the search offered nothing there: the house is out
   if type(mark) == 'table' and mark.strikes < V910H.STRIKES then
      _strike(mark, true)
      soon = true
   end
   -- nothing else for this builder: look again at once, by the places to spare alone
   if not _lenient(action, now) then
      action._aoc_v910_lenient = now + V910H.LENIENT_MIN * 60000
      _c.far_lenient = _c.far_lenient + 1
      soon = true
   end
   local gen = {}
   action._aoc_v910_gen = gen
   if soon then _c.far_soon = _c.far_soon + 1 else _c.far_retries = _c.far_retries + 1 end
   radiant.set_realtime_timer('v910 chunk search again', soon and V910H.SOON_MS or V910H.RETRY_MS, function()
      if rawget(action, '_aoc_v910_gen') ~= gen or rawget(action, '_chunk_if') == nil then return end
      action._aoc_v910_gen = nil
      restart()
   end)
end

-- ---------------------------------------------------------------- rule 1: the stay
-- whether the building's active plan node has a chunk this builder can take now
local function _ready_place(building, entity, loc)
   local bc = building:get_component('stonehearth:build2:building')
   if not bc or bc:completed() then return false end
   local plan = bc:get_plan()
   local node = plan and plan:get_active_node()
   local chunks = node and rawget(node, '_chunks')
   if type(chunks) ~= 'table' then return false end
   local NO_MATERIAL = stonehearth.constants.construction.NO_MATERIAL
   for _, entry in pairs(chunks) do
      local ce = type(entry) == 'table' and entry.chunk_entity or entry
      local cc = ce and ce.is_valid and ce:is_valid() and ce:get_component('stonehearth:build2:chunk')
      if cc and cc:can_acquire_work_permit(entity, 1) then
         local needs, banked = false, true
         for mat, count in pairs(rawget(cc, '_material_counts') or {}) do
            if (tonumber(count) or 0) > 0 then
               needs = true
               if mat ~= NO_MATERIAL and not bc:has_banked_resource(mat) then
                  banked = false
                  break
               end
            end
         end
         if needs and banked then
            local adj = radiant.entities.get_world_adjacency_region(ce)
            if adj and not adj:empty() and _radiant.sim.topology.are_connected(loc, adj, 0) then
               return true
            end
         end
      end
   end
   return false
end

-- whether the builder stands at its house and the house has block work for it now (one answer per game tick)
function V910H.home_work(entity)
   local id = entity:get_id()
   local h = _home[id]
   if not h then return false end
   local now = _now()
   -- a run whose stop never came is over after RUN_MAX_MIN
   if h.running and now - h.t > V910H.RUN_MAX_MIN * 60000 then h.running = false end
   if not h.b:is_valid() or (not h.running and now - h.t > V910H.GRACE_MIN * 60000) then
      _home[id] = nil
      return false
   end
   if h.strikes >= V910H.STRIKES then return false end
   local tick = radiant.gamestate.now()
   if h.memo_tick == tick then return h.memo end
   local loc = radiant.entities.get_world_grid_location(entity)
   local res = false
   if _at(loc, h.b) then
      local ok, ready = pcall(_ready_place, h.b, entity, loc)
      if not ok then _c.err = _c.err + 1 end
      res = ok and ready == true
      if res then _seen(h.bid, id, now) end
   end
   h.memo_tick, h.memo = tick, res
   return res
end

-- whether the errand's think output is to be held now
local function _closed(st)
   local e = st.entity
   if not (e and e:is_valid()) then return false end
   local h = _home[e:get_id()]
   if not h then return false end
   if st.target and st.target:is_valid() and st.target:get_id() == h.bid then
      _c.own_house_errands = _c.own_house_errands + 1
      return false   -- an errand for the builder's own house
   end
   return V910H.home_work(e)
end

local function _forward(st)
   local a = st.args
   st.args, st.open = nil, true
   _waiting[st] = nil
   if st.dead or not a then return end
   local ok = pcall(function() return st.ai:set_think_output(unpack(a, 1, a.n)) end)
   if ok then
      _c.released = _c.released + 1
   else
      _c.err = _c.err + 1
   end
end

function V910H._tick()
   for st in pairs(_waiting) do
      if st.dead then
         _waiting[st] = nil
      elseif MPGate.latched() or not _closed(st) then
         _forward(st)
      end
   end
   if next(_waiting) == nil and _ticker then
      _ticker:destroy()
      _ticker = nil
   end
end

local function _hold(st, ...)
   st.args = { n = select('#', ...), ... }
   if not _waiting[st] then
      _waiting[st] = true
      _c.held = _c.held + 1
      if _c.delivered_home == 0 and not V910H._cell_active then
         _c.delivered_home = 1
         pcall(function() log:always('V910 DELIVERED #2 a builder with block work at its building did not leave for a %s errand elsewhere', tostring(st.kind)) end)
      end
   end
   if not _ticker then
      _ticker = radiant.set_realtime_interval('aoc v910 held errands', V910H.TICK_MS, function()
         local ok = pcall(V910H._tick)
         if not ok then _c.err = _c.err + 1 end
      end)
   end
end

-- the ai handed to the errand's own start_thinking: everything goes to the real one, a think output only when the
-- stay rule lets it
local function _proxy(st)
   local real = st.ai
   local p = setmetatable({ _aoc_v910_real = real }, { __index = function(t, k)
      local v = real[k]
      if type(v) == 'function' then
         local f = function(_, ...) return v(real, ...) end
         rawset(t, k, f)
         return f
      end
      return v
   end })
   p.set_think_output = function(_, ...)
      _c.gate_checks = _c.gate_checks + 1
      if st.dead or st.open or MPGate.latched() or not _closed(st) then
         st.open = true
         _c.passed = _c.passed + 1
         return real:set_think_output(...)
      end
      _hold(st, ...)
   end
   p.clear_think_output = function(_, ...)
      if st.args then
         st.args = nil
         _waiting[st] = nil
         return
      end
      return real:clear_think_output(...)
   end
   p.reject = function(_, ...)
      st.args = nil
      _waiting[st] = nil
      return real:reject(...)
   end
   return p
end

-- kind: a label; applies(args): whether this instance is one the rule covers; target(args): the errand's building
local function _wrap_action(A, kind, applies, target)
   assert(type(A) == 'table' and type(A.start_thinking) == 'function', kind .. ' start_thinking missing')
   assert(rawget(A, '_aoc_v910_home') == nil, kind .. ' already wrapped')
   local o_start, o_stop = A.start_thinking, A.stop_thinking
   rawset(A, '_aoc_v910_home', true)
   A.start_thinking = function(self, ai, entity, args)
      if not _home_on or MPGate.latched() or (applies and not applies(args)) then
         return o_start(self, ai, entity, args)
      end
      local st = { ai = ai, entity = entity, kind = kind, target = target and target(args) or nil }
      rawset(self, '_aoc_v910_gate', st)
      return o_start(self, _proxy(st), entity, args)
   end
   A.stop_thinking = function(self, ai, entity, args)
      local st = rawget(self, '_aoc_v910_gate')
      if st then
         st.dead, st.args = true, nil
         _waiting[st] = nil
         rawset(self, '_aoc_v910_gate', nil)
      end
      if o_stop then return o_stop(self, ai, entity, args) end
   end
end

local function _base(path, does)
   local factory = radiant.mods.require(path)
   assert(type(factory) == 'table', path .. ' missing')
   local A = factory._base_action or factory
   assert(type(A) == 'table' and A.does == does, path .. ' is not ' .. does)
   return A
end

local function _is_building_ladder(args) return args == nil or args.category == nil or args.category == 'building' end

local function _install_home()
   local ladder_b = _base('stonehearth.ai.actions.build_ladder_action', 'stonehearth:build_ladder')
   local ladder_t = _base('stonehearth.ai.actions.teardown_ladder_action', 'stonehearth:teardown_ladder')
   local fixture = _base('stonehearth_ace.ai.actions.build_item_type_on_structure', 'stonehearth_ace:build_item_type_on_structure')
   local material = _base('stonehearth_ace.ai.actions.fabrication.collect_building_material', 'stonehearth_ace:collect_building_material')
   _wrap_action(ladder_b, 'build_ladder', _is_building_ladder)
   _wrap_action(ladder_t, 'teardown_ladder', _is_building_ladder)
   _wrap_action(fixture, 'fixture')
   _wrap_action(material, 'material', nil, function(args) return args and args.building end)
end

-- the block run's start names the builder's house and its stop ends the run (both rules read them)
local function _install_runs()
   local A = _base('stonehearth.ai.actions.fabrication.fabricate_chunk_action', 'stonehearth:fabricate_chunk')
   assert(rawget(A, '_aoc_v910_runs') == nil, 'fabricate_chunk already wrapped')
   local o_start, o_stop = A.start, A.stop
   assert(type(o_start) == 'function', 'fabricate_chunk start missing')
   rawset(A, '_aoc_v910_runs', true)
   A.start = function(self, ai, entity, args)
      if not MPGate.latched() then
         local ok = pcall(V910H.note_run, self, entity)
         if not ok then _c.err = _c.err + 1 end
      end
      return o_start(self, ai, entity, args)
   end
   A.stop = function(self, ai, entity, args)
      local ok = pcall(V910H.note_stop, entity)
      if not ok then _c.err = _c.err + 1 end
      if o_stop then return o_stop(self, ai, entity, args) end
   end
end

function V910H.state()
   local waiting, homes = 0, 0
   for _ in pairs(_waiting) do waiting = waiting + 1 end
   for _ in pairs(_home) do homes = homes + 1 end
   return { far_on = _far_on, home_on = _home_on, waiting = waiting, homes = homes }
end

function V910H.row(tag)
   local s = V910H.state()
   return string.format('V910HOME %s far=%s home=%s runs=%d far_offers=%d far_skipped=%d far_home=%d far_staffed=%d far_nobody=%d far_spare=%d far_lenient=%d far_soon=%d far_retries=%d gate_checks=%d held=%d released=%d passed=%d struck=%d waiting=%d homes=%d mp=%d err=%d',
      tag, tostring(_far_on), tostring(_home_on), _c.runs, _c.far_offers, _c.far_skipped, _c.far_home, _c.far_staffed, _c.far_nobody, _c.far_spare,
      _c.far_lenient, _c.far_soon, _c.far_retries, _c.gate_checks, _c.held, _c.released, _c.passed, _c.struck, s.waiting, s.homes, _c.mp, _c.err)
end

function V910H.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   local far = radiant.util.get_config('v910_far_fix', true)
   local home = radiant.util.get_config('v910_home_fix', true)
   local want_far, want_home = far ~= false, home ~= false
   if not want_far then log:always('PATCH v910_far_fix SKIPPED (kill switch mods.aoc.v910_far_fix=false)') end
   if not want_home then log:always('PATCH v910_home_fix SKIPPED (kill switch mods.aoc.v910_home_fix=false)') end
   if not (want_far or want_home) then return end
   local okr, errr = pcall(_install_runs)
   if not okr then
      if want_far then log:always('PATCH v910_far_fix SKIPPED err=%s', tostring(errr)) end
      if want_home then log:always('PATCH v910_home_fix SKIPPED err=%s', tostring(errr)) end
      return
   end
   if want_far then
      -- the rule's two calls sit in V-451's replica of the chunk search
      local okf, ready = pcall(function()
         local F = require 'patches.v451_fix'   -- not a tail call: env.lua resolves the requiring module from this frame
         return F.v921_hook_ready == true
      end)
      _far_on = okf and ready == true
      log:always('PATCH v910_far_fix %s', _far_on and 'INSTALLED (no block run to another building while the builder\'s own building has work for it or the builders there finish its free places first; MP keeps stock)'
         or 'SKIPPED err=v451_fix replica not installed (the rule lives in its chunk search)')
   end
   if want_home then
      local okh, errh = pcall(_install_home)
      _home_on = okh
      log:always('PATCH v910_home_fix %s', okh and 'INSTALLED (a builder with block work at its building does not leave for a ladder, fixture or material errand elsewhere; MP keeps stock)'
         or ('SKIPPED err=' .. tostring(errh)))
   end
   pcall(function() require('lib.perf_counters').register('v910h', _c) end)
   local bench = radiant.util.get_config('benchmark', false)
   if bench == true then
      radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
         pcall(function() log:always('%s', V910H.row('FINAL')) end)
      end)
   end
end

V910H._set = function(far, home) _far_on, _home_on = far == true, home == true end
V910H._home, V910H._present, V910H._waiting, V910H._proxy, V910H._wrap_action = _home, _present, _waiting, _proxy, _wrap_action

return V910H
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 45b7f811
