--[[
   V-493 / V-494 (gates v493_fix and v494_fix, both default ON, SP-only via
   lib.mp_gate; kill switches mods.aoc.v493_fix=false / v494_fix=false).

   ACE's pasture-type change re-captures every URI-matching animal inside the
   pasture region (monkey_patches/ace_shepherd_pasture_component.lua:194-222)
   through convert_and_add_animals (:253-282), which ALWAYS creates a new
   pasture tag, sets owner/output, tracks the id and bumps the counter:
     V-493: an animal that already carries a tag (this or another pasture)
            gets a second tag and two pasture owners; another player's
            animal has its owner overwritten. Stock's own claim action
            (ai/actions/claim_animal_for_pasture.lua:26-39) checks the
            player and reuses an existing tag.
     V-494: a released animal keeps its persistent 24 h
            'stonehearth:buffs:despawn:after_day' through the re-capture;
            stock's claim action removes it on first catch (:46).

   Form (G-914 repair contract, 2026-09-11): exact replica of :253-282 with,
   per animal, an admission step BEFORE the external create/equip -- a valid
   animal without a pasture tag, without an entry in this pasture's tracker,
   owned by 'animals' or by this pasture's player, and not currently inside its
   own admission (a weak-key transient animal -> token lease is taken before
   the first mutation and released on every exit, only while the token is still
   this call's own; a recursive admission of the same animal is denied). With
   v493_fix off the capture itself stays ACE's (an ineligible animal is
   re-tagged as shipped) but the admission verdict is still computed. A throw
   inside one animal's sequence propagates as the original error; nothing is
   rolled back and the shipped body is never run again over partial
   mutations. V-494 removes exactly 'stonehearth:buffs:despawn:after_day'
   (remove_all_stacks = true, as stock's claim action) only AFTER the animal's
   output/tracker/player/count/listener part completed, and only for an animal
   the admission allowed; has_buff/remove errors are visible, and the removal
   is receipted only after the buff is confirmed absent. Everything else --
   collar creation, owner/output, tracker, counter, listeners, timer, score,
   event, AI reconsider -- is byte-for-byte ACE, in ACE's order. External
   services are reached through a seam so the in-VM cell can run with
   synthetic animals; the composition installs before the outer V076 wrapper.
]]

local V493 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v493'))
local _installed = false
local _c = { converts = 0, animals = 0, captured = 0, skipped_tagged = 0, skipped_tracked = 0,
             skipped_foreign = 0, skipped_invalid = 0, skipped_leased = 0, ineligible_captured = 0,
             despawn_removed = 0, despawn_uncertain = 0, capture_errors = 0, cell_skipped = 0, cell_despawn_removed = 0,
             delivered_493 = 0, delivered_494 = 0, err = 0 }
V493.counters = _c
V493._cell_active = false

local DESPAWN_BUFF = 'stonehearth:buffs:despawn:after_day'
local TAG_URI = 'stonehearth:pasture_equipment:tag'

-- Transient admission leases: animal -> token of the call currently admitting it.
local _lease = setmetatable({}, { __mode = 'k' })
V493._lease = _lease

-- Seam (real by default; the cell injects fakes).
V493._deps = {
   create_tag = function() return radiant.entities.create_entity(TAG_URI) end,
   is_owned_by_player = function(animal, player_id) return radiant.entities.is_owned_by_player(animal, player_id) end,
   get_player_id = function(e) return radiant.entities.get_player_id(e) end,
   set_player_id = function(animal, owner) return radiant.entities.set_player_id(animal, owner) end,
   has_buff = function(animal, uri) return radiant.entities.has_buff(animal, uri) end,
   remove_buff = function(animal, uri, all) return radiant.entities.remove_buff(animal, uri, all) end,
   reconsider = function(e, reason) return stonehearth.ai:reconsider_entity(e, reason) end,
   mpg = nil,
}
V493._gates = { v493 = true, v494 = true }

-- Stock's eligibility (claim_animal_for_pasture.lua:26-39) plus the admission lease.
local function _admission(self, animal, pasture_player, deps)
   if not (animal and animal.is_valid and animal:is_valid()) then
      return false, 'invalid'
   end
   if _lease[animal] ~= nil then
      return false, 'leased'
   end
   local eq = animal:get_component('stonehearth:equipment')
   if eq and eq:has_item_type(TAG_URI) then
      return false, 'tagged'
   end
   if self._sv.tracked_critters[animal:get_id()] ~= nil then
      return false, 'tracked'
   end
   if not deps.is_owned_by_player(animal, 'animals') and not deps.is_owned_by_player(animal, pasture_player) then
      return false, 'foreign'
   end
   return true, nil
end

-- One animal's capture: ACE :255-270 in ACE's order, then (V-494) the buff removal.
local function _capture_one(self, animal, deps, gates, allowed)
   local equipment_component = animal:add_component('stonehearth:equipment')
   local pasture_collar = deps.create_tag()
   equipment_component:equip_item(pasture_collar)
   local shepherded_animal_component = pasture_collar:get_component('stonehearth:shepherded_animal')
   shepherded_animal_component:set_animal(animal)
   shepherded_animal_component:set_pasture(self._entity)
   animal:add_component('stonehearth_ace:output'):set_parent_output(self._entity)
   animal:add_component('stonehearth:unit_info'):set_allow_customization(true)

   self._sv.tracked_critters[animal:get_id()] = {entity = animal}
   deps.set_player_id(animal, self._entity)
   self._sv.num_critters = self._sv.num_critters + 1
   self:_listen_for_renewables(animal)
   self:_listen_for_hungry_critter(animal)

   --self:_create_harvest_task(animal)

   if gates.v494 and allowed then
      -- Stock claim action :46, after the admission completed: a caught animal loses its
      -- pending despawn. has_buff/remove errors propagate; the removal is confirmed before
      -- it is counted.
      if deps.has_buff(animal, DESPAWN_BUFF) then
         deps.remove_buff(animal, DESPAWN_BUFF, true)
         if deps.has_buff(animal, DESPAWN_BUFF) then
            _c.despawn_uncertain = _c.despawn_uncertain + 1
            log:always('V494 despawn buff still present on %s after remove_buff (uncertain, not counted)', tostring(animal))
         else
            if V493._cell_active then
               _c.cell_despawn_removed = _c.cell_despawn_removed + 1
            else
               _c.despawn_removed = _c.despawn_removed + 1
               if _c.delivered_494 == 0 then
                  _c.delivered_494 = 1
                  log:always('V494 DELIVERED #1 re-captured pasture animal lost its pending despawn deadline (ACE kept it)')
               end
            end
         end
      end
   end
end

local function _install()
   local SP = radiant.mods.require('stonehearth.components.shepherd_pasture.shepherd_pasture_component')
   assert(type(SP) == 'table', 'ShepherdPastureComponent missing')
   assert(rawget(SP, '_aoc_v493') == nil, 'already patched')
   local old = SP.convert_and_add_animals
   assert(type(old) == 'function', 'convert_and_add_animals missing')
   local d = debug.getinfo(old, 'S')
   assert(d.short_src:find('ace_shepherd_pasture_component', 1, true)
      and d.linedefined == 253 and d.lastlinedefined == 282,
      'convert_and_add_animals is not the ACE body (install before V076Pasture): ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined))
   for _, name in ipairs({ '_listen_for_renewables', '_listen_for_hungry_critter', '_calculate_reproduction_timer', '_consider_maintain_animals', '_update_score' }) do
      assert(type(SP[name]) == 'function', name .. ' missing')
   end
   assert(type(radiant.entities.is_owned_by_player) == 'function', 'is_owned_by_player missing')
   local mpg = V493._deps.mpg
   SP._aoc_v493 = true
   SP._aoc_v493_old = old

   -- Exact replica of ace_shepherd_pasture_component.lua:253-282 with the admission step
   -- (V-493) and the post-admission buff removal (V-494).
   SP.convert_and_add_animals = function(self, animals)
      if mpg ~= nil and mpg.latched() then return old(self, animals) end   -- SP-only
      _c.converts = _c.converts + 1
      local deps = V493._deps
      local gates = V493._gates
      local pasture_player = deps.get_player_id(self._entity)
      for _, animal in pairs(animals) do
         _c.animals = _c.animals + 1
         local allowed, why = _admission(self, animal, pasture_player, deps)
         if not allowed then
            local key = 'skipped_' .. why
            _c[key] = (_c[key] or 0) + 1
            if V493._cell_active then
               _c.cell_skipped = _c.cell_skipped + 1
            elseif gates.v493 and why ~= 'invalid' and why ~= 'leased' and _c.delivered_493 == 0 then
               _c.delivered_493 = 1
               log:always('V493 DELIVERED #1 pasture re-capture left an already owned or foreign animal alone (ACE re-tagged it)')
            end
         end
         -- v493 off keeps ACE's capture of an ineligible animal; an invalid or currently admitted
         -- animal is never captured by either body shape.
         local capture = allowed or (not gates.v493 and why ~= 'invalid' and why ~= 'leased')
         if capture then
            if not allowed then
               _c.ineligible_captured = _c.ineligible_captured + 1
            end
            _c.captured = _c.captured + 1
            local token = {}
            _lease[animal] = token
            local ok, err = pcall(_capture_one, self, animal, deps, gates, allowed)
            if _lease[animal] == token then
               _lease[animal] = nil   -- release on every exit, only this call's own token
            end
            if not ok then
               _c.capture_errors = _c.capture_errors + 1
               error(err, 0)   -- the original error; nothing rolled back, the shipped body never re-run
            end
         end
      end

      self:_calculate_reproduction_timer()
      self:_consider_maintain_animals()
      self:_update_score()

      self.__saved_variables:mark_changed()
      radiant.events.trigger(self._entity, 'stonehearth:on_pasture_animals_changed', {})
      deps.reconsider(self._entity, 'pasture animal count changed')
   end
end

-- V493CELL (gate v493_cell): synthetic pasture and animals through the
-- installed replica with a fake seam; ACE body as control.
local function _run_cell()
   local SP = radiant.mods.require('stonehearth.components.shepherd_pasture.shepherd_pasture_component')
   assert(rawget(SP, '_aoc_v493') == true, 'cell requires the fix installed')
   local fails = {}
   local function check(cond, name) if not cond then fails[#fails + 1] = name end end
   local saved = V493._deps
   local tags_created, buffs_removed = 0, 0
   local function mk_animal(id, owner, tagged, buffed)
      local a = { id = id, owner = owner, tag = tagged and { pasture = 'other' } or nil, buffs = buffed and { [DESPAWN_BUFF] = true } or {} , comps = {}, valid = true }
      function a:get_id() return self.id end
      function a:get_uri() return 'stonehearth:sheep' end
      function a:is_valid() return self.valid end
      local eq = { has_item_type = function(_, uri) return a.tag ~= nil and uri == TAG_URI end,
                   equip_item = function(_, collar) a.tag = collar end }
      function a:get_component(name) if name == 'stonehearth:equipment' then return eq end; return nil end
      function a:add_component(name)
         if name == 'stonehearth:equipment' then return eq end
         return { set_parent_output = function() end, set_allow_customization = function() end }
      end
      return a
   end
   local function mk_collar()
      tags_created = tags_created + 1
      local sac = { animal = nil, pasture = nil }
      sac.set_animal = function(_, an) sac.animal = an end
      sac.set_pasture = function(_, p) sac.pasture = p end
      return { get_component = function() return sac end, sac = sac }
   end
   local pasture_entity = { id = 9001 }
   V493._deps = {
      create_tag = mk_collar,
      is_owned_by_player = function(animal, pid) return animal.owner == pid end,
      get_player_id = function(e) return e == pasture_entity and 'player_1' or e.owner end,
      set_player_id = function(animal, owner) animal.owner = 'player_1' end,
      has_buff = function(animal, uri) return animal.buffs[uri] == true end,
      remove_buff = function(animal, uri, all) animal.buffs[uri] = nil; buffs_removed = buffs_removed + 1 end,
      reconsider = function() end,
      mpg = nil,
   }
   local function mk_self()
      local s = setmetatable({ _entity = pasture_entity, _sv = { tracked_critters = {}, num_critters = 0 },
                               __saved_variables = { mark_changed = function() end } }, { __index = SP })
      s._listen_for_renewables = function() end
      s._listen_for_hungry_critter = function() end
      s._calculate_reproduction_timer = function() end
      s._consider_maintain_animals = function() end
      s._update_score = function() end
      return s
   end
   V493._cell_active = true
   local ok, err = pcall(function()
      -- Arm 1: untagged wild ('animals') sheep -> captured once, one tag, owner set, despawn buff removed after admission.
      local s = mk_self()
      local wild = mk_animal(1, 'animals', false, true)
      s:convert_and_add_animals({ wild })
      check(tags_created == 1 and s._sv.num_critters == 1 and s._sv.tracked_critters[1] ~= nil and wild.owner == 'player_1'
         and wild.buffs[DESPAWN_BUFF] == nil and buffs_removed == 1 and V493._lease[wild] == nil, 'arm1: otaggat vilt djur fangas en gang, en tagg, despawn-buff borttagen, lease slappt')
      -- Arm 2: already tagged animal (another pasture) -> skipped, no second tag, counter unchanged.
      local tagged = mk_animal(2, 'player_1', true, false)
      s:convert_and_add_animals({ tagged })
      check(tags_created == 1 and s._sv.num_critters == 1 and s._sv.tracked_critters[2] == nil, 'arm2: redan taggat djur far ingen andra tagg')
      -- Arm 3: foreign player's animal -> skipped, owner untouched.
      local foreign = mk_animal(3, 'player_2', false, false)
      s:convert_and_add_animals({ foreign })
      check(s._sv.num_critters == 1 and foreign.owner == 'player_2' and s._sv.tracked_critters[3] == nil, 'arm3: frammande spelares djur lamnas')
      -- Arm 4: already tracked id -> not counted twice.
      s._sv.tracked_critters[4] = { entity = true }
      local dup = mk_animal(4, 'animals', false, false)
      s:convert_and_add_animals({ dup })
      check(s._sv.num_critters == 1, 'arm4: redan trackat id raknas inte igen')
      -- Arm 5: own untagged animal without buff -> captured, no remove_buff call.
      local own = mk_animal(5, 'player_1', false, false)
      local br = buffs_removed
      s:convert_and_add_animals({ own })
      check(s._sv.num_critters == 2 and buffs_removed == br, 'arm5: eget otaggat djur fangas utan buffanrop')
      -- Arm 6 (control): the ACE body tags a tagged animal again and keeps the despawn buff.
      -- It reaches the real entity helpers directly, so those are stubbed for this arm only.
      local RE, AI = radiant.entities, stonehearth.ai
      local sv_set, sv_create, sv_recon = RE.set_player_id, RE.create_entity, AI.reconsider_entity
      RE.set_player_id = function(animal) animal.owner = 'player_1' end
      RE.create_entity = function(uri, ...) if uri == TAG_URI then return mk_collar() end; return sv_create(uri, ...) end
      AI.reconsider_entity = function() end
      local s2 = mk_self()
      local t2 = mk_animal(6, 'player_1', true, true)
      local ok6, err6 = pcall(SP._aoc_v493_old, s2, { t2 })
      RE.set_player_id, RE.create_entity, AI.reconsider_entity = sv_set, sv_create, sv_recon
      check(ok6 and tags_created == 3 and s2._sv.num_critters == 1 and t2.buffs[DESPAWN_BUFF] == true,
         'arm6: ACE-kroppen taggar om och behaller despawn-buffen -- defekterna' .. (ok6 and '' or (' err=' .. tostring(err6))))
      -- Arm 7: gates independent -- v494 off keeps the buff; v493 off re-tags an ineligible animal (ACE) but never removes a foreign deadline.
      V493._gates = { v493 = true, v494 = false }
      local s3 = mk_self()
      local w3 = mk_animal(7, 'animals', false, true)
      s3:convert_and_add_animals({ w3 })
      check(w3.buffs[DESPAWN_BUFF] == true and s3._sv.num_critters == 1, 'arm7a: v494 av -> buffen kvar, fangst som ACE')
      V493._gates = { v493 = false, v494 = true }
      local t3 = mk_animal(8, 'player_2', true, true)
      s3:convert_and_add_animals({ t3 })
      check(s3._sv.num_critters == 2 and t3.buffs[DESPAWN_BUFF] == true, 'arm7b: v493 av -> ACE:s ofiltrerade fangst, frammande deadline orord')
      V493._gates = { v493 = true, v494 = true }
      -- Arm 8: recursive admission of the same animal (re-entry from inside its own capture) is denied once.
      local s4 = mk_self()
      local re = mk_animal(9, 'animals', false, false)
      local inner_before = s4._sv.num_critters
      local reentered = nil
      local real_create = V493._deps.create_tag
      V493._deps.create_tag = function()
         if reentered == nil then
            reentered = true
            s4:convert_and_add_animals({ re })   -- recursive: the lease denies it
         end
         return real_create()
      end
      local sk0 = _c.skipped_leased
      s4:convert_and_add_animals({ re })
      V493._deps.create_tag = real_create
      check(s4._sv.num_critters == inner_before + 1 and _c.skipped_leased == sk0 + 1 and V493._lease[re] == nil, 'arm8: rekursiv admission nekas, en agare, lease slappt')
      -- Arm 9: a throw inside one capture propagates as the original error and releases the lease.
      local s5 = mk_self()
      local bad = mk_animal(10, 'animals', false, true)
      V493._deps.create_tag = function() error('collar fault', 0) end
      local ok9, err9 = pcall(s5.convert_and_add_animals, s5, { bad })
      V493._deps.create_tag = real_create
      check(not ok9 and tostring(err9) == 'collar fault' and V493._lease[bad] == nil and s5._sv.num_critters == 0 and bad.buffs[DESPAWN_BUFF] == true, 'arm9: kast propagerar oforandrat, lease slappt, ingen rollback, buffen orord')
      -- Arm 10: an uncertain removal (buff still present) is not counted.
      local s6 = mk_self()
      local sticky = mk_animal(11, 'animals', false, true)
      local real_remove = V493._deps.remove_buff
      V493._deps.remove_buff = function() end
      local un0 = _c.despawn_uncertain
      s6:convert_and_add_animals({ sticky })
      V493._deps.remove_buff = real_remove
      check(_c.despawn_uncertain == un0 + 1 and s6._sv.num_critters == 1, 'arm10: osaker borttagning raknas inte')
   end)
   V493._cell_active = false
   V493._deps = saved
   V493._gates = { v493 = radiant.util.get_config('v493_fix', true) == true, v494 = radiant.util.get_config('v494_fix', true) == true }
   if not ok then fails[#fails + 1] = 'kast: ' .. tostring(err) end
   log:always('V493CELL %s arms=13%s', #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V493.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local g493 = radiant.util.get_config('v493_fix', true) == true
   local g494 = radiant.util.get_config('v494_fix', true) == true
   if not g493 then log:always('PATCH v493_fix SKIPPED (kill switch mods.aoc.v493_fix=false)') end
   if not g494 then log:always('PATCH v494_fix SKIPPED (kill switch mods.aoc.v494_fix=false)') end
   if not g493 and not g494 then
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v493_fix SKIPPED (ACE not present; stock has no automatic re-capture)')
      return
   end
   V493._gates = { v493 = g493, v494 = g494 }
   V493._deps.mpg = require 'lib.mp_gate'
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v493_fix SKIPPED err=%s', tostring(err))
      return
   end
   if g493 then log:always('PATCH v493_fix INSTALLED (pasture re-capture applies stock eligibility with an admission lease: no second tag, no foreign owner, no double count, no recursive admission)') end
   if g494 then log:always('PATCH v494_fix INSTALLED (re-captured pasture animal loses its pending despawn buff after its admission completed, confirmed before receipt)') end
   pcall(function() require('lib.perf_counters').register('v493', _c) end)
   local want_cell = radiant.util.get_config('v493_cell', false)
   if want_cell == true or want_cell == 'true' then
      local fired = false
      local function arm() if fired then return end; fired = true; local okc, errc = pcall(_run_cell); if not okc then log:always('V493CELL FAIL err=%s', tostring(errc)) end end
      radiant.events.listen_once(radiant, 'aoc:benchmark:world_ready', arm)
      radiant.events.listen_once(radiant, 'radiant:new_game', arm)
      radiant.events.listen_once(radiant, 'radiant:game_loaded', arm)
   end
end

return V493
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file d6528848
