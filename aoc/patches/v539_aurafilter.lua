--[[
   V-539 + V-710 aura target filter (mods.aoc.v539_fix, default on; server; on in multiplayer too, Alviun G-1256: every player-id read the friendly/hostile and enemy tests use is still made, at the same point; v539_mp=false -> stock in MP).

   ACE's AuraBuff:_on_pulse (stonehearth_ace/monkey_patches/ace_aura_buff.lua:10-87) reads every sensor target's
   player id even when target_any_player makes it unused (V-539), and computes the eligibility distance even after
   target_type already rejected the target (V-710). One replica of that body on the live aura class skips exactly
   those two reads and nothing else:
   - the target's player id is read on first use: by the friendly/hostile test (target_any_player unset) or by the
     enemy-emission test (emit_if_enemies_nearby while no enemy is in range yet), in the stock order;
   - the eligibility distance is skipped only for a target already rejected by target_type, and only while
     _is_within_range and radiant.entities.distance_between_entities are the pinned stock bodies (no side effects,
     a boolean that cannot turn a rejection back), the radius is a number and both entities have a mob, so the
     skipped call could not have raised either (without a radius stock's test reads nothing and is not skipped). The enemy emission keeps its own range test for every target, as stock.
   Live tuning is read through self._tuning at the same points as stock; targets, buff order, options tables and
   the pulse effect are unchanged. A class whose bodies are not the pinned ones keeps the original; V-094 admits
   this replica through V539F.fns/V539F.orig (its own pin on ace_aura_buff.lua:10-87 stays the gate).

   V-986 (mods.aoc.v986_fix, default on; kill switch false -> the per-target range test above, exactly as before).
   The stock range test reads the sender's world location again for every target (aura_buff.lua:74-82 over
   radiant.entities.distance_between_entities, entities.lua:477-486). The replica reads it at the first range test of
   a pulse and keeps it (a nil location too) for the rest of that pulse; each target's location is still read and
   the distance rule is the stock one. Nothing between two range tests may move the sender, so the kept location is
   used only while radiant.entities.get_target_type and the player service's friendly/hostile checks are the pinned
   stock bodies; a radius that is not a number, a sender or a target without a mob and a latched multiplayer
   session take the stock test (which raises where it raised before).
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v539f'))
local MPGate = require 'lib.mp_gate'

local V539F = {}
local _installed = false
local _c = { pulses = 0, pid_skipped = 0, range_skipped = 0, fallback = 0, delegated_mp = 0 }
V539F.counters = _c
local _k986 = { origin_reused = 0 }   -- V-986: range tests answered with the sender location kept from earlier in the pulse
V539F.v986 = _k986
V539F.fns = {}    -- the wrapper V-094 admits
V539F.orig = {}   -- the captured ACE body behind it
V539F.cls = nil

local AURA_SCRIPT = 'stonehearth:buff_scripts:aura'
local PINS = {
   on_pulse = { 'monkey_patches/ace_aura_buff.lua', 10, 87, '04d09909:3481' },
   is_within_range = { 'data/buffs/scripts/aura_buff.lua', 74, 82, 'be0a4739:393' },
   get_player_id = { 'modules/entities.lua', 313, 315, 'ea03536c:114' },
   distance = { 'modules/entities.lua', 477, 486, 'b1b16b71:452' },
   -- V-986 only: what runs between two range tests of one pulse. A mismatch switches V-986 off, never V-539.
   get_target_type = { 'modules/entities.lua', 339, 342, '0e6993a5:263' },
   friendly = { 'services/server/player/player_service.lua', 398, 400, '11e05902:221' },
   hostile = { 'services/server/player/player_service.lua', 389, 391, 'd70a64eb:220' },
}
V539F.PINS = PINS

function V539F.body_hash(fn)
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

local function _ends_with_path(src, suffix)
   if src == suffix then return true end
   local n = #suffix
   return #src > n and src:sub(-n) == suffix and src:sub(-n - 1, -n - 1) == '/'
end

local function _matches(fn, p)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   if not (_ends_with_path(src, p[1]) and d.linedefined == p[2] and d.lastlinedefined == p[3]) then
      return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
   end
   local h, why = V539F.body_hash(fn)
   if h ~= p[4] then return false, 'body ' .. tostring(h or why) .. ' pinned ' .. p[4] end
   return true
end
V539F._matches = _matches

-- captured at install; a later foreign replacement of either module function sends pulses to the original
local STOCK_IWR, STOCK_PID, STOCK_DIST = nil, nil, nil
local STOCK_HAS_BUFF = nil   -- V-1095: set at install when radiant.entities.has_buff is the pinned stock body
-- V-986: armed at install; the three pinned bodies that run between two range tests
local _v986 = false
local STOCK_TT, STOCK_FRIENDLY, STOCK_HOSTILE = nil, nil, nil

local function _has_mob(e)
   return e:get_component('mob') ~= nil
end

-- V-986: the stock range test (aura_buff.lua:74-82 over entities.lua:477-486) with the sender's location read once
-- per pulse and handed back to the caller (no table or closure per pulse). Whatever the stock test would raise on
-- (a radius that is not a number, a sender or a target without a mob) goes to the stock test itself.
local function _in_range(self, target, origin, has_origin)
   local radius = self._tuning.radius
   if type(radius) ~= 'number' then
      return self:_is_within_range(target), origin, has_origin
   end
   local reused = has_origin
   if not has_origin then
      local mob = self._entity:get_component('mob')
      if mob == nil then
         return self:_is_within_range(target), origin, has_origin
      end
      origin, has_origin = mob:get_world_location(), true
   end
   local target_mob = target:get_component('mob')
   if target_mob == nil then
      return self:_is_within_range(target), origin, has_origin
   end
   if reused then
      _k986.origin_reused = _k986.origin_reused + 1
   end
   local point_b = target_mob:get_world_location()
   local distance
   if not origin or not point_b then
      distance = radiant.math.INFINITY
   else
      distance = origin:distance_to(point_b)
   end
   if not distance or distance > radius then
      return false, origin, has_origin
   end
   return true, origin, has_origin
end

function V539F._install_on(C)
   assert(rawget(C, '_aoc_v539f') == nil, 'already patched')
   local old_pulse = rawget(C, '_on_pulse')
   assert(type(old_pulse) == 'function', '_on_pulse missing')
   V539F.orig = { _on_pulse = old_pulse }
   V539F.cls = C
   C._aoc_v539f = true

   -- ace_aura_buff.lua:10-87; changes marked V-539 / V-710
   V539F.fns._on_pulse = function(self, ...)
      if MPGate.latched_for('v539_fix') then _c.delegated_mp = _c.delegated_mp + 1; return old_pulse(self, ...) end
      if self._is_within_range ~= STOCK_IWR or radiant.entities.get_player_id ~= STOCK_PID
            or radiant.entities.distance_between_entities ~= STOCK_DIST then
         _c.fallback = _c.fallback + 1
         return old_pulse(self, ...)
      end
      _c.pulses = _c.pulses + 1
      local player_id = radiant.entities.get_player_id(self._entity)
      local num_affected = 0
      -- get everyone around us

      if not self._tuning.ignore_sleep then
         if radiant.entities.has_buff(self._entity, 'stonehearth:buffs:sleeping') or radiant.entities.has_buff(self._entity, 'stonehearth:buffs:recuperating') then
            return
         end
      end

      if not self._tuning.ignore_incapacitation then
         if radiant.entities.has_buff(self._entity, 'stonehearth:buffs:incapacitated') then
            return
         end
      end

      local aura_buffs = self._tuning.aura_buff
      if type(aura_buffs) == 'string' then
         aura_buffs = { aura_buffs }
      end

      local sensor_name = self._tuning.sensor_name or 'sight'
      local sensor = self._entity:add_component('sensor_list'):get_sensor(sensor_name)
      local enemies_within_range = false
      local target_entities = {}
      local self_mob = nil   -- V-710: read once, only when a skip needs it
      -- V-986: the sender's location is kept only while every read between two range tests is its pinned body
      local reuse = _v986 and not MPGate.latched() and radiant.entities.get_target_type == STOCK_TT
         and stonehearth.player.are_player_ids_friendly == STOCK_FRIENDLY and stonehearth.player.are_player_ids_hostile == STOCK_HOSTILE
      local origin, has_origin, in_range = nil, false, true
      if sensor then
         for id, target in sensor:each_contents() do
            if id ~= self._entity:get_id() or self._tuning.affect_self then
               -- V-539: read on first use only
               local target_player_id, pid_read = nil, false
               if not self._tuning.target_any_player then
                  target_player_id, pid_read = radiant.entities.get_player_id(target), true
               end
               if self._tuning.target_any_player or
                     (not self._tuning.target_enemies and stonehearth.player:are_player_ids_friendly(player_id, target_player_id)) or
                     (self._tuning.target_enemies and stonehearth.player:are_player_ids_hostile(player_id, target_player_id)) then
                  local can_target = true
                  -- If we can only target specific type of entity, make sure the entity's target_type matches
                  if self._tuning.target_type then
                     if radiant.entities.get_target_type(target) ~= self._tuning.target_type then
                        can_target = false
                     end
                  end
                  -- V-710: a rejected target skips the stock range test when that test cannot raise
                  local skip = false
                  if not can_target and type(self._tuning.radius) == 'number' then
                     if self_mob == nil then self_mob = _has_mob(self._entity) end
                     skip = self_mob and _has_mob(target)
                  end
                  if skip then
                     _c.range_skipped = _c.range_skipped + 1
                  elseif reuse then
                     in_range, origin, has_origin = _in_range(self, target, origin, has_origin)
                     if not in_range then
                        can_target = false
                     end
                  elseif not self:_is_within_range(target) then
                     can_target = false
                  end

                  if can_target then
                     table.insert(target_entities, target)
                  end
               end

               if self._tuning.emit_if_enemies_nearby and not enemies_within_range then
                  if not pid_read then
                     target_player_id, pid_read = radiant.entities.get_player_id(target), true
                  end
                  if stonehearth.player:are_player_ids_hostile(player_id, target_player_id) then
                     if reuse then
                        in_range, origin, has_origin = _in_range(self, target, origin, has_origin)
                     else
                        in_range = self:_is_within_range(target)
                     end
                     if in_range then
                        enemies_within_range = true
                     end
                  end
               end
               if not pid_read then
                  _c.pid_skipped = _c.pid_skipped + 1
               end
            end
         end
      end

      if self._tuning.emit_if_enemies_nearby and not enemies_within_range then
         return -- buff needs enemies to be nearby in order to emit the aura buff
      end

      for _, target in ipairs(target_entities) do
         for _, aura_buff in ipairs(aura_buffs) do
            radiant.entities.add_buff(target, aura_buff, {
               source = self._buff:get_source(),
               source_player = self._buff:get_source_player(),
            })
            if num_affected > 0 and STOCK_HAS_BUFF ~= nil and radiant.entities.has_buff == STOCK_HAS_BUFF and target:is_valid() then
               -- V-1095: the answer is no longer used, and a valid target's stock has_buff cannot raise
               _c.has_buff_skipped = (_c.has_buff_skipped or 0) + 1
            elseif radiant.entities.has_buff(target, aura_buff) then
               num_affected = num_affected + 1
            end
         end
      end

      if num_affected > 0 and self._tuning and self._tuning.pulse_effect then
         radiant.effects.run_effect(self._entity, self._tuning.pulse_effect)
      end
   end

   C._on_pulse = V539F.fns._on_pulse
end

local function _install()
   local C = radiant.mods.load_script(AURA_SCRIPT)
   assert(type(C) == 'table', 'aura script class missing')
   assert(rawget(C, '_aoc_v539f') == nil, 'already patched')
   for _, ch in ipairs({
      { rawget(C, '_on_pulse'), PINS.on_pulse, 'AuraBuff._on_pulse (ACE)' },
      { C._is_within_range, PINS.is_within_range, 'AuraBuff._is_within_range' },
      { radiant.entities.get_player_id, PINS.get_player_id, 'radiant.entities.get_player_id' },
      { radiant.entities.distance_between_entities, PINS.distance, 'radiant.entities.distance_between_entities' },
   }) do
      local ok, why = _matches(ch[1], ch[2])
      assert(ok, ch[3] .. ' is not the pinned body: ' .. tostring(why))
   end
   STOCK_IWR = C._is_within_range
   STOCK_PID = radiant.entities.get_player_id
   STOCK_DIST = radiant.entities.distance_between_entities
   if _matches(radiant.entities.has_buff, { 'modules/entities.lua', 824, 831, 'cbab2f0d:280' }) then
      STOCK_HAS_BUFF = radiant.entities.has_buff
   end
   V539F._install_on(C)
end

local function _origin_pins()
   local player = stonehearth.player
   for _, ch in ipairs({
      { radiant.entities.get_target_type, PINS.get_target_type, 'radiant.entities.get_target_type' },
      { player.are_player_ids_friendly, PINS.friendly, 'stonehearth.player.are_player_ids_friendly' },
      { player.are_player_ids_hostile, PINS.hostile, 'stonehearth.player.are_player_ids_hostile' },
   }) do
      local ok, why = _matches(ch[1], ch[2])
      assert(ok, ch[3] .. ' is not the pinned body: ' .. tostring(why))
   end
   STOCK_TT = radiant.entities.get_target_type
   STOCK_FRIENDLY, STOCK_HOSTILE = player.are_player_ids_friendly, player.are_player_ids_hostile
end

-- V-986 is part of the replica: it is armed only when the replica is installed.
function V539F._arm_origin(replica_installed)
   if radiant.util.get_config('v986_fix', true) == false then
      log:always('PATCH v986_fix SKIPPED (kill switch mods.aoc.v986_fix=false)')
      return
   end
   if not replica_installed then
      log:always('PATCH v986_fix SKIPPED (it sits in the v539_fix replica, which is not installed)')
      return
   end
   local ok, err = pcall(_origin_pins)
   _v986 = ok
   log:always('PATCH v986_fix %s', ok and 'INSTALLED (an aura pulse reads its sender\'s position once instead of once per target; in the v539_fix replica; a latched multiplayer session keeps the per-target read)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v986', _k986) end)
   end
end

-- ==== Cell (mods.aoc.v539f_cell, harness only; runs in the fix and the control leg) ============================
-- On a citizen's real sight sensor, five tunings run through the captured ACE body and through the class's live
-- _on_pulse (the replica in the fix leg, the same ACE body in the control leg) on one script instance, with add_buff,
-- has_buff and run_effect recorded instead of applied for the cell's duration. The two recordings must be equal; the
-- fix leg must also show skipped player ids and skipped range tests. One RESULT row.
local function _run_cell(nonce)
   local k = { scen = 0, same = 0, contents = 0, err = 0, first_err = '' }
   local C = radiant.mods.load_script(AURA_SCRIPT)
   local orig = V539F.orig._on_pulse or rawget(C, '_on_pulse')
   local live = C._on_pulse
   local pid0, range0 = _c.pid_skipped, _c.range_skipped
   local E = radiant.entities
   local saved = { add = E.add_buff, has = E.has_buff, fx = radiant.effects.run_effect }
   local rec = {}
   local ok, e = pcall(function()
      local host = nil
      for _, pop in pairs(stonehearth.population:get_all_populations()) do
         if not pop:is_npc() then
            for _, cit in pop:get_citizens():each() do
               local sl = cit:get_component('sensor_list')
               local sensor = sl and sl:get_sensor('sight')
               if sensor then
                  local n = 0
                  for _ in sensor:each_contents() do n = n + 1 end
                  if n > k.contents then host, k.contents = cit, n end
               end
            end
         end
      end
      assert(host, 'no citizen with a sight sensor')
      E.add_buff = function(t, uri, o) rec[#rec + 1] = 'add:' .. t:get_id() .. ':' .. uri .. ':' .. tostring(o and o.source) end
      E.has_buff = function(t, uri) rec[#rec + 1] = 'has:' .. t:get_id() .. ':' .. uri; return false end
      radiant.effects.run_effect = function(t, fx) rec[#rec + 1] = 'fx:' .. t:get_id() .. ':' .. tostring(fx) end
      local TUN = {
         { aura_buff = 'aoc:cell', radius = 8, target_any_player = true },
         { aura_buff = 'aoc:cell', radius = 8, target_any_player = true, target_type = 'aoc_cell_none' },
         { aura_buff = 'aoc:cell', radius = 8, target_type = 'aoc_cell_none' },
         { aura_buff = 'aoc:cell', radius = 30 },
         { aura_buff = 'aoc:cell', radius = 8, target_any_player = true, emit_if_enemies_nearby = true, ignore_sleep = true },
      }
      for _, t in ipairs(TUN) do
         local sc = setmetatable({}, C)
         sc._entity = host
         sc._tuning = t
         sc._buff = { get_source = function() return 'aoc_cell' end, get_source_player = function() return 'aoc_cell' end }
         rec = {}
         orig(sc)
         local a = table.concat(rec, '|')
         rec = {}
         live(sc)
         local b = table.concat(rec, '|')
         k.scen = k.scen + 1
         if a == b then k.same = k.same + 1 end
      end
   end)
   E.add_buff, E.has_buff, radiant.effects.run_effect = saved.add, saved.has, saved.fx
   if not ok then k.err = k.err + 1; k.first_err = tostring(e) end
   log:always('V539FCELL RESULT nonce=%s installed=%s scenarios=%d same=%d contents=%d pid_skipped=%d range_skipped=%d err=%d first_err=%s',
      nonce, tostring(rawget(C, '_aoc_v539f') == true), k.scen, k.same, k.contents, _c.pid_skipped - pid0,
      _c.range_skipped - range0, k.err, k.first_err)
end
V539F._run_cell = _run_cell

local function _schedule_cell()
   -- cells_boot binds v<nnn>_nonce for a cell named v539f
   local nonce = tostring(radiant.util.get_config('v539_nonce', 'none'))
   local tries = 0
   local function try()
      tries = tries + 1
      local ready = false
      pcall(function()
         for _, pop in pairs(stonehearth.population:get_all_populations()) do
            if not pop:is_npc() and pop:get_citizens():get_size() > 0 then ready = true end
         end
      end)
      if ready or tries >= 60 then
         _run_cell(nonce)
      else
         radiant.set_realtime_timer('v539f cell wait', 5000, try)
      end
   end
   radiant.set_realtime_timer('v539f cell wait', 30000, try)
end

function V539F.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v539f_cell', false) == true then
      _schedule_cell()
   end
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v539_fix SKIPPED (patches disabled -- baseline mode)')
      V539F._arm_origin(false)
      return
   end
   if radiant.util.get_config('v539_fix', true) == false then
      log:always('PATCH v539_fix SKIPPED (kill switch mods.aoc.v539_fix=false)')
      V539F._arm_origin(false)
      return
   end
   if radiant.util.get_config('v539_census', false) == true then
      log:always('PATCH v539_fix SKIPPED (v539_census on -- mutually exclusive)')
      V539F._arm_origin(false)
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v539_fix %s', ok and 'INSTALLED (aura pulse skips the unused target player id and the range test of a type-rejected target; before V-094; on in MP too)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v539f', _c) end)
   end
   V539F._arm_origin(ok)
end

return V539F
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file bdc34405
