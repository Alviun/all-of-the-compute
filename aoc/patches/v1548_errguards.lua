--[[
   Nine game and ACE errors from the voluntary diagnostics (error review 2026-12-11), each ended by a narrow guard
   outside a pinned body with its own kill switch (default on). Each guard passes every other call to the body
   unchanged; a pin that does not match leaves that body alone (SKIPPED with the reason). Server guards take
   MPGate.latched() first; the client guards are client-local.

   V-1548 v1548_fix  building2/building.lua:255-265 _on_fixture_changed: fixture progress arrives asynchronously and
          can come after the costs were recomputed without that fixture (:390, :646); the cost key is then missing,
          :258 fails on nil and the costs_changed signal is lost (f1df7bea). A missing key is not counted down; the
          signal and the mark run as in the body.
   V-1549 v1549_fix  job/job_info_controller.lua:362-378 _evaluate_highest_level (through ACE :358): a member whose job
          controller is missing or has no get_job_level stops the job's activate at :368 (bf1e8680, b07c7a46). Only
          then the body's copy runs with that member at level 0; it is still counted as a member.
   V-1550 v1550_fix  pet/pet_component.lua:18-27 destroy (ACE's _ace_old_destroy): a creature with no town (a trapped
          critter destroyed by its trapping grounds) stops at :19 and its destroy is cut short (d9dfe863, cb93c9e9).
          Without a town the body's remaining steps run without remove_pet.
   V-1551 v1551_fix  jobs/shepherd/shepherd.lua:62-80 remove_trailing_animal: an animal that is no longer trailed (the
          pasture took it during the fiddle animation, or ACE's town suspended it) is counted down again and the
          assert at :75 stops the leave-in-pasture action (b796f4cd). An animal not in the list changes nothing.
          The count itself is saved: a save made after such an assert keeps -1 with nobody trailed, so the next animal
          asserts as well (3a9e683d, fe831c8f in 1.0.0.3), which cuts its release and its pasture's own destroy short
          (091aa157, e1451e9d). An animal added twice counts 2 and leaves 1 behind, and the shepherding buff
          (shepherding_buff.lua:21-34) then holds the shepherd at the speed of a follower that is not there. Before an
          animal is let go and after one is added (add_trailing_animal, :35-55) the count is the length of the list.
   V-1552 v1552_fix  lib/conversation/conversation_lib.lua:10-82 get_talk_effects_for_stage: a talker whose
          conversation effects have no conclusion animation for the result stops at :63/:65 (a1c77a15), and an empty
          one later at conversation_manager.lua:320. Then the conclusion gets the game's empty animation ('' : the talk
          is skipped and the conversation goes on, conversation_manager.lua:283-290).
   V-1553 v1553_fix  client building/blocks_tool.lua:79-85 _set_cursor_color: the blocks tool opened before a voxel
          brush was chosen calls string.upper(nil) at :80, after its structure tool started (5292503d); the new tool is
          never stored and the old one stays. A missing brush gets the body's own colour for a brush that is not a
          colour (:83).
   V-1554 v1554_fix  teleportation/teleportation_component.lua:74-85 set_teleporting: a second teleport order while
          one is waiting injects a second teleport action and loses the handle of the first. The first to run clears
          the destination and removes the second; the lost one then runs with no destination and fails in
          place_entity (teleport_action.lua:35, d2a802b9), and keeps its compelled action. While a teleport waits, a
          new order only moves its destination, as the body does, without a second action.
   V-1558 v1558_fix  building2/building.lua:495-499 remove_blueprint: deleting a structure whose blueprint the building
          no longer holds (removed with its parent; delete_structure_op.lua:32 expects this) throws in the map's get
          and fails the whole edit (8b048f27). An id the building does not hold changes nothing.
   V-1561 v1561_fix  lib/building/fixture_utils.lua bounds_origin_from_entity (stock :166-176): a fixture whose JSON has
          no mob component (a mod's fixture) fails at :174 when the decoration tool or the fixture widget opens it
          (7f6390eb). Such a fixture gets the body's own fallback for a mob without region_origin: the centroid of its
          bounds. Server and client, the game without ACE only: ACE 0.9.6.23b fixed its own copy (the ACE half was
          removed in 1.1.0, CR-984).
]]

local MPGate = require 'lib.mp_gate'

local G = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1548'))

local _installed = {}
local _c = { cost_skips = 0, level_tolerant = 0, pet_no_town = 0, shepherd_skips = 0, talk_empty = 0, brush_nil = 0,
             teleport_moved = 0, blueprint_absent = 0, fixture_no_mob = 0, mp = 0, faults = 0,
             delivered_1548 = 0, delivered_1549 = 0, delivered_1550 = 0, delivered_1551 = 0, delivered_1551_2 = 0, shepherd_recounts = 0, delivered_1552 = 0,
             delivered_1553 = 0, delivered_1554 = 0, delivered_1558 = 0, delivered_1561 = 0 }
G.counters = _c
G._cell_active = false

G.PIN = {
   v1548 = { 'stonehearth/components/building2/building.lua', 255, 265, 'd8b196fa:611' },
   v1549 = { 'stonehearth/services/server/job/job_info_controller.lua', 362, 378, '9a55c940:973' },
   v1550 = { 'stonehearth/components/pet/pet_component.lua', 18, 27, '16b3c880:493' },
   v1551 = { 'stonehearth/jobs/shepherd/shepherd.lua', 62, 80, 'fad94813:879' },
   v1551_add = { 'stonehearth/jobs/shepherd/shepherd.lua', 35, 55, 'bdc47077:1020' },
   v1552 = { 'stonehearth/lib/conversation/conversation_lib.lua', 10, 82, 'd9c55d2b:3044' },
   v1553 = { 'stonehearth/services/client/building/blocks_tool.lua', 79, 85, '57597fe2:459' },
   v1554 = { 'stonehearth/components/teleportation/teleportation_component.lua', 74, 85, 'e23e1e95:570' },
   v1558 = { 'stonehearth/components/building2/building.lua', 495, 499, '7370781e:319' },
   v1561_stock = { 'stonehearth/lib/building/fixture_utils.lua', 166, 176, '6b3c2983:533' },
}

G._deps = {
   body_hash = function(fn) return require('patches.thought_icon_guard').body_hash(fn) end,
   load_json = function(uri) return radiant.resources.load_json(uri) end,
   point3 = function(x, y, z) return _radiant.csg.Point3(x, y, z) end,
   green = function() return _radiant.csg.Color4(0, 255, 0, 255) end,
   elapsed_days = function() return stonehearth.calendar:get_elapsed_days() end,
}

local function _pinned(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = G._deps.body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end
G._pinned = _pinned

-- one bounded row per fix and session; none while a cell drives the guard
local function _delivered(n, text, ...)
   if G._cell_active or _c['delivered_' .. n] ~= 0 then return end
   _c['delivered_' .. n] = 1
   local args = { ... }
   pcall(function() log:always('V' .. n .. ' DELIVERED #1 ' .. text, unpack(args)) end)
end

local function _mp()
   if MPGate.latched() then
      _c.mp = _c.mp + 1
      return true
   end
   return false
end

-- the class slot that holds the pinned body: a mixin may have moved it (ACE's _ace_old_*); first match wins
local function _slot(C, names, pin)
   local why
   for _, n in ipairs(names) do
      local fn = rawget(C, n)
      if fn ~= nil then
         local ok, w = _pinned(fn, pin)
         if ok then return n, fn end
         why = why or (n .. ': ' .. tostring(w))
      end
   end
   error('no slot holds the pinned body (' .. tostring(why or 'missing') .. ')', 0)
end

local function _mark(C, key)
   assert(type(C) == 'table', 'class missing')
   assert(rawget(C, key) == nil, 'already patched')
   rawset(C, key, true)
end

------------------------------------------------------------------------------------------------------------ V-1548
function G.wrap_fixture_changed(orig)
   return function(self, uri, quality, ...)
      if not _mp() then
         local sv = self._sv
         local items = type(sv) == 'table' and sv.item_cost
         local sep = stonehearth.constants and stonehearth.constants.item_quality and stonehearth.constants.item_quality.KEY_SEPARATOR
         if type(items) == 'table' and type(uri) == 'string' and (type(quality) == 'number' or type(quality) == 'string')
               and type(sep) == 'string' and items[uri .. sep .. quality] == nil then
            _c.cost_skips = _c.cost_skips + 1
            _delivered(1548, 'fixture progress for %s, no longer in the building\'s cost table, was not counted down (the cost signal still ran)', uri)
            -- the body's own last two steps (:262, :264)
            radiant.events.trigger_async(self._entity, 'stonehearth:build2:costs_changed')
            self.__saved_variables:mark_changed()
            return
         end
      end
      return orig(self, uri, quality, ...)
   end
end

function G.install_building(C)
   _mark(C, '_aoc_v1548')
   local _, fc = _slot(C, { '_on_fixture_changed' }, G.PIN.v1548)
   C._on_fixture_changed = G.wrap_fixture_changed(fc)
end

------------------------------------------------------------------------------------------------------------ V-1549
-- true when a member's level cannot be read the body's way: a job component whose controller is missing or has no
-- get_job_level. Any other shape (no job component, an unreadable entity) is left to the body.
function G._unreadable_member(self)
   local members = type(self._sv) == 'table' and self._sv.members
   if type(members) ~= 'table' then return false end
   for _, entity in pairs(members) do
      local job = entity:get_component('stonehearth:job')
      if job then
         local ctl = job:get_curr_job_controller()
         if ctl == nil or type(ctl.get_job_level) ~= 'function' then return true end
      end
   end
   return false
end

-- job_info_controller.lua:362-378 with one change: a member without a readable level counts as level 0
local function evaluate_highest_level(self)
   local highest_level = 0
   local num_members = 0
   for id, entity in pairs(self._sv.members) do
      local job_component = entity:get_component('stonehearth:job')
      assert(job_component:get_job_uri() == self._sv.alias, 'entity job does not match job controller')
      local controller = job_component:get_curr_job_controller()
      local level = 0
      if controller ~= nil and type(controller.get_job_level) == 'function' then
         level = controller:get_job_level()
      end
      if level > highest_level then
         highest_level = level
      end
      num_members = num_members + 1
   end
   self._sv.highest_level = highest_level
   self._sv.num_members = num_members

   self.__saved_variables:mark_changed()
end
G._evaluate_highest_level = evaluate_highest_level

function G.wrap_highest_level(orig)
   return function(self, ...)
      if not _mp() then
         local ok, bad = pcall(G._unreadable_member, self)
         if not ok then
            _c.faults = _c.faults + 1
         elseif bad then
            _c.level_tolerant = _c.level_tolerant + 1
            _delivered(1549, 'a %s member without a readable job level counted as level 0 instead of an error in the job\'s activate', tostring(self._sv.alias))
            return evaluate_highest_level(self)
         end
      end
      return orig(self, ...)
   end
end

function G.install_job_info(C)
   _mark(C, '_aoc_v1549')
   local slot, fn = _slot(C, { '_ace_old__evaluate_highest_level', '_evaluate_highest_level' }, G.PIN.v1549)
   C[slot] = G.wrap_highest_level(fn)
   return slot
end

------------------------------------------------------------------------------------------------------------ V-1550
function G.wrap_pet_destroy(orig)
   return function(self, ...)
      if not _mp() and stonehearth.town and stonehearth.town:get_town(self._entity) == nil then
         _c.pet_no_town = _c.pet_no_town + 1
         _delivered(1550, 'a pet without a town was destroyed without the town\'s remove_pet, instead of an error in its destroy')
         -- the body's remaining steps (pet_component.lua:21-26)
         if self._sv.owner and self._sv.owner:is_valid() then
            self:release_pet()
         end
         self:_destroy_alert_task_and_listener()
         self:_destroy_unit_info_listener()
         return
      end
      return orig(self, ...)
   end
end

function G.install_pet(C)
   _mark(C, '_aoc_v1550')
   local slot, fn = _slot(C, { '_ace_old_destroy', '__user_destroy', 'destroy' }, G.PIN.v1550)
   C[slot] = G.wrap_pet_destroy(fn)
   return slot
end

------------------------------------------------------------------------------------------------------------ V-1551
local function _recount(self)
   local sv = self._sv
   local trailed = type(sv) == 'table' and sv.trailed_animals
   if type(trailed) ~= 'table' then return false end
   local n = 0
   for _ in pairs(trailed) do n = n + 1 end
   if sv.num_trailed_animals == n then return false end
   _c.shepherd_recounts = _c.shepherd_recounts + 1
   if not G._cell_active and _c.delivered_1551_2 == 0 then
      _c.delivered_1551_2 = 1
      local was = tostring(sv.num_trailed_animals)
      pcall(function() log:always('V1551 DELIVERED #2 the number of animals following a shepherd was %s with %d in the list; it is right again', was, n) end)
   end
   sv.num_trailed_animals = n
   return true
end

function G.wrap_add_trailing(orig)
   return function(self, ...)
      if _mp() then return orig(self, ...) end
      _recount(self)   -- first, so that the buff the body updates reads the right number
      local r = orig(self, ...)
      if _recount(self) and self._shepherding_buff then
         self._shepherding_buff:get_script_controller():on_trailing_animals_updated()
      end
      return r
   end
end

function G.wrap_remove_trailing(orig)
   return function(self, animal_id, ...)
      if not _mp() then
         local trailed = type(self._sv) == 'table' and self._sv.trailed_animals
         if type(trailed) == 'table' and trailed[animal_id] == nil then
            _c.shepherd_skips = _c.shepherd_skips + 1
            _delivered(1551, 'a shepherd was asked to let go of an animal he no longer trailed; his count was left as it was instead of the assert at shepherd.lua:75')
            if _recount(self) and self._shepherding_buff then
               self._shepherding_buff:get_script_controller():on_trailing_animals_updated()
            end
            return
         end
         _recount(self)
      end
      return orig(self, animal_id, ...)
   end
end

function G.install_shepherd(C)
   _mark(C, '_aoc_v1551')
   local _, fn = _slot(C, { 'remove_trailing_animal' }, G.PIN.v1551)
   local _, add = _slot(C, { 'add_trailing_animal' }, G.PIN.v1551_add)
   C.remove_trailing_animal = G.wrap_remove_trailing(fn)
   C.add_trailing_animal = G.wrap_add_trailing(add)
end

------------------------------------------------------------------------------------------------------------ V-1552
local function _conclusion_stage()
   local k = stonehearth.constants and stonehearth.constants.conversation and stonehearth.constants.conversation.stages
   return k and k.CONCLUSION
end

-- true when the body's conclusion lookup (conversation_lib.lua:14, :60-66) would not end in a list of animations
function G._conclusion_missing(entity, stage, res)
   local effects = radiant.effects.get_conversation_effects(entity)
   if effects == nil then return false end   -- the body's own assert at :12 stays
   local a = effects[stage]
   if type(a) ~= 'table' then return true end
   a = a[res.result]
   if res.sentiment then
      if type(a) ~= 'table' then return true end
      a = a[res.sentiment]
   end
   return type(a) ~= 'table' or #a == 0
end

function G.wrap_talk_effects(orig)
   return function(entity, stage_name, args, ...)
      local stage = _conclusion_stage()
      if stage ~= nil and stage_name == stage and type(args) == 'table' and type(args.conversation_result) == 'table'
            and not _mp() then
         local ok, missing = pcall(G._conclusion_missing, entity, stage, args.conversation_result)
         if not ok then
            _c.faults = _c.faults + 1
         elseif missing then
            _c.talk_empty = _c.talk_empty + 1
            _delivered(1552, 'a conversation conclusion without an animation for "%s" got the game\'s empty animation instead of an error', tostring(args.conversation_result.result))
            return { animations = { '' } }
         end
      end
      return orig(entity, stage_name, args, ...)
   end
end

function G.install_conversation(M)
   _mark(M, '_aoc_v1552')
   local _, fn = _slot(M, { 'get_talk_effects_for_stage' }, G.PIN.v1552)
   M.get_talk_effects_for_stage = G.wrap_talk_effects(fn)
end

------------------------------------------------------------------------------------------------------------ V-1553
function G.wrap_cursor_color(orig)
   return function(self, brush, ...)
      if brush == nil then
         _c.brush_nil = _c.brush_nil + 1
         _delivered(1553, 'the blocks tool opened without a voxel brush got the default cursor colour instead of an error')
         self._structure_tool:set_cursor_color(G._deps.green())   -- the body's colour for a brush that is not a colour (:83)
         return
      end
      return orig(self, brush, ...)
   end
end

function G.install_blocks_tool(C)
   _mark(C, '_aoc_v1553')
   local _, fn = _slot(C, { '_set_cursor_color' }, G.PIN.v1553)
   C._set_cursor_color = G.wrap_cursor_color(fn)
end

------------------------------------------------------------------------------------------------------------ V-1554
function G.wrap_set_teleporting(orig)
   return function(self, location, ...)
      if not _mp() and self._injected_ai ~= nil then
         _c.teleport_moved = _c.teleport_moved + 1
         _delivered(1554, 'a second teleport order moved the waiting teleport instead of adding a second teleport action')
         -- the body's steps without the second injection (teleportation_component.lua:75, :83-84)
         self._location = location
         self._sv._last_day_used = G._deps.elapsed_days()
         self:update_enabled()
         return
      end
      return orig(self, location, ...)
   end
end

function G.install_teleportation(C)
   _mark(C, '_aoc_v1554')
   local _, fn = _slot(C, { 'set_teleporting' }, G.PIN.v1554)
   C.set_teleporting = G.wrap_set_teleporting(fn)
end

------------------------------------------------------------------------------------------------------------ V-1558
function G.wrap_remove_blueprint(orig)
   return function(self, bid, ...)
      if not _mp() and type(bid) == 'number' then
         local bps = type(self._sv) == 'table' and self._sv.blueprints
         if bps ~= nil and not bps:contains(bid) then
            _c.blueprint_absent = _c.blueprint_absent + 1
            _delivered(1558, 'removing blueprint %d, which the building no longer held, changed nothing instead of an error that failed the edit', bid)
            return
         end
      end
      return orig(self, bid, ...)
   end
end

function G.install_remove_blueprint(C)
   _mark(C, '_aoc_v1558')
   local _, fn = _slot(C, { 'remove_blueprint' }, G.PIN.v1558)
   C.remove_blueprint = G.wrap_remove_blueprint(fn)
end

------------------------------------------------------------------------------------------------------------ V-1561
function G.wrap_bounds_origin(orig, M, server)
   return function(entity, ...)
      if not (server and _mp()) then
         local ok, json = pcall(G._deps.load_json, entity:get_uri())
         if ok and type(json) == 'table' and (type(json.components) ~= 'table' or json.components.mob == nil) then
            _c.fixture_no_mob = _c.fixture_no_mob + 1
            _delivered(1561, 'the fixture %s, whose JSON has no mob component, was placed at the centre of its bounds instead of an error', tostring(entity:get_uri()))
            -- the body's own fallback for a mob without region_origin (stock :170-172)
            local o = M.bounds_from_entity(entity):get_bounds():get_centroid()
            return G._deps.point3(o.x, o.y, o.z)
         end
      end
      return orig(entity, ...)
   end
end

-- the stock path holding the stock body (the game without ACE)
function G.install_fixture_utils(M, server)
   _mark(M, '_aoc_v1561')
   local fn = rawget(M, 'bounds_origin_from_entity')
   local which = 'stock'
   local ok, why = _pinned(fn, G.PIN.v1561_stock)
   assert(ok, 'bounds_origin_from_entity is not the pinned stock body: ' .. tostring(why))
   assert(type(rawget(M, 'bounds_from_entity')) == 'function', 'bounds_from_entity missing')
   M.bounds_origin_from_entity = G.wrap_bounds_origin(fn, M, server)
   return which
end

---------------------------------------------------------------------------------------------------------- install
local SERVER_KEYS = { 'v1548_fix', 'v1549_fix', 'v1550_fix', 'v1551_fix', 'v1552_fix', 'v1554_fix', 'v1558_fix', 'v1561_fix' }
local CLIENT_KEYS = { 'v1553_fix', 'v1561_fix' }

local function _one(key, what, fn)
   if radiant.util.get_config(key, true) == false then
      log:always('PATCH %s SKIPPED (kill switch mods.aoc.%s=false)', key, key)
      return
   end
   local ok, err = pcall(fn)
   if ok then
      log:always('PATCH %s INSTALLED (%s%s)', key, what, err and ('; ' .. tostring(err)) or '')
   else
      log:always('PATCH %s SKIPPED err=%s', key, tostring(err))
   end
end

local function _req(path) return radiant.mods.require(path) end

local function _fixture_tables()
   return { _req('stonehearth.lib.building.fixture_utils') }
end

local function _install_fixture(server)
   local done = {}
   for _, M in ipairs(_fixture_tables()) do done[#done + 1] = G.install_fixture_utils(M, server) end
   return 'body: ' .. table.concat(done, '+')
end

-- V-1561 on the game without ACE; with ACE, ACE 0.9.6.23b's own copy handles such a fixture
local function _fixture(side, server)
   if radiant.util.get_config('v1561_fix', true) ~= false and rawget(_G, 'stonehearth_ace') ~= nil then
      log:always('PATCH v1561_fix SKIPPED (not needed with ACE: ACE 0.9.6.23b places a fixture without a mob component itself)')
      return
   end
   _one('v1561_fix', 'a fixture without a mob component is placed at the centre of its bounds instead of an error (' .. side .. ')',
      function() return _install_fixture(server) end)
end

function G.state()
   local s = {}
   for k, v in pairs(_c) do s[k] = v end
   return s
end

function G._reset()
   _installed = {}
   for k in pairs(_c) do _c[k] = 0 end
end

function G.install(ctx)
   if _installed[ctx] or (ctx ~= 'server' and ctx ~= 'client') then return end
   _installed[ctx] = true
   if radiant.util.get_config('patches_enabled', true) == false then
      for _, key in ipairs(ctx == 'server' and SERVER_KEYS or CLIENT_KEYS) do
         log:always('PATCH %s SKIPPED (patches disabled -- baseline mode)', key)
      end
      return
   end
   if ctx == 'client' then
      _one('v1553_fix', 'the blocks tool opened without a voxel brush gets the default cursor colour instead of an error', function()
         G.install_blocks_tool(_req('stonehearth.services.client.building.blocks_tool'))
      end)
      _fixture('client', false)
      return
   end
   _one('v1548_fix', 'fixture progress for a fixture no longer in the cost table is not counted down', function()
      G.install_building(_req('stonehearth.components.building2.building'))
   end)
   _one('v1549_fix', 'a job member without a readable level counts as level 0 instead of an error in activate', function()
      return 'slot: ' .. G.install_job_info(_req('stonehearth.services.server.job.job_info_controller'))
   end)
   _one('v1550_fix', 'a pet without a town is destroyed without remove_pet instead of an error', function()
      return 'slot: ' .. G.install_pet(_req('stonehearth.components.pet.pet_component'))
   end)
   _one('v1551_fix', 'a shepherd letting go of an animal he no longer trails keeps his count instead of an assert', function()
      G.install_shepherd(_req('stonehearth.jobs.shepherd.shepherd'))
   end)
   _one('v1552_fix', 'a conversation conclusion without an animation gets the empty animation instead of an error', function()
      G.install_conversation(_req('stonehearth.lib.conversation.conversation_lib'))
   end)
   _one('v1554_fix', 'a second teleport order moves the waiting teleport instead of adding a second action', function()
      G.install_teleportation(_req('stonehearth.components.teleportation.teleportation_component'))
   end)
   _one('v1558_fix', 'removing a blueprint the building no longer holds changes nothing instead of an error', function()
      G.install_remove_blueprint(_req('stonehearth.components.building2.building'))
   end)
   _fixture('server', true)
   pcall(function() require('lib.perf_counters').register('v1548', _c) end)
end

return G
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2027a5b1
