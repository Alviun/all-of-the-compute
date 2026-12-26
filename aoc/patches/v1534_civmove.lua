--[[
   V-1534 Move any hearthling, not only soldiers (player toggle civilian_move_orders, default ON by Alviun's word 2026-12-06,
   «så vi kan ha på allt detta på default»; off = the game; kill switch mods.aoc.v1534_fix=false; server, ACE).

   Soldiers already have Move: the unit frame's button opens a location selector (combat_commands_service.lua:271-320)
   and the server issues the order (combat_server_commands_service.lua:258 move_to_target_location -> :301-331
   _issue_individual_event -> :171-210 _issue_command_to_unit): a task in the hearthling's own
   stonehearth:task_groups:solo:combat_unit_control group, which every human carries; a banner marks the spot, the
   order ends within 1.5 blocks (check_command_complete :564-) and is issued again after a load (:91-97). With the
   toggle on, the unit frame shows Move and Cancel for the player's hearthlings without a combat job too, and:
     - such a hearthling's move order walks with stonehearth:goto_location (the walk of the game's attack-move, 0.10 in
       that group) instead of goto_location_ignoring_threats (0.60), so it flees from enemies on the way as usual; its
       status text reads "following your order", not the combat dispatcher's "engaged in combat" (V._wrap_status);
     - the Move cursor on one of the player's safety points (the town banner and safety standards, entity data
       stonehearth:safety_point) holds the hearthling there, the town alert for one: it walks to the banner and waits
       facing it until Cancel or another order, at the banner the player picks (a town can have several). The hold is
       a custom action in the game's combat activity (V.HOLD_DOES below), where the town alert R runs: above work,
       conversations, eating, sleeping and celebrations, so it goes at once even from bed and stays until Cancel, and
       with the alert's courage and aggressive stance it fights an enemy that comes near (Alviun 2026-12-08). The combat
       dispatcher gives it the combat posture while it runs and takes it back when it stops. While the order stands
       the hearthling shows a thought bubble with the game's own "!" icon (stonehearth:icons:thought_bubble:alert in the
       ordinary thought effect, the way hunger shows its bubble; the town alert's own effect plays for 1.5 s only), also
       while combat takes it away for a moment. Priority 250: above hunger (50), appeal and darkness, below conversations
       (300) and the town alert (900). The game clears thought bubbles on load (thought_bubble_component.lua:11-16) and
       the restore adds it again, so nothing of it is saved.
   Off is the game: no button for those hearthlings, the soldiers' path unchanged. On (the default) changes nothing
   until the player gives such an order.

   The game's own individual-order calls check no caller (combat_server_commands_service.lua:258-293, :790-801); for a
   hearthling without a combat job they now refuse a caller who is not its owner (Codex G-1421), soldiers stay the
   game's. With AOC's strict multiplayer latch the toggle counts as off: no new order or hold, and holds already given
   are still released by Cancel, another order, the sweep and a load.

   Storage: the holds in the combat server commands service's _sv.aoc_v1534_holds { [id] = { entity, banner } }, a
   field the game and ACE never read. A check every 5 s while a hold exists releases holds whose hearthling, banner or
   toggle went away (the wait itself never ends on its own).
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1534'))
local _installed = false
local _c = { moves = 0, holds = 0, released = 0, refused = 0, restored = 0, faults = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
-- The hold runs where the town alert R runs: inside the game's combat activity. The combat dispatcher (0.5 in
-- stonehearth:top, combat_action.lua) is above everything a hearthling otherwise does: ACE's eating and sleeping
-- (0.21-0.30), celebrations (0.275-0.301), conversations (0.205) and work (<= 0.20), so it goes at once even from bed
-- (Alviun 2026-12-08: «som att man klickat på R för hela staden fast för just den personen, alltså högsta prio över
-- ALLT», at the banner the player picks: «flera städer har flera banners»). Inside combat the hold sits at the bottom
-- (0.01; the alert's own stand_ground is 0 of its group's {0, 0.85}), so the game's attacks and panic come first when
-- an enemy is near («hearthlings oavsett yrke slåss mot fiender vid bannern») and it walks back afterwards. A first
-- form at 0.49 in stonehearth:top, beside the combat dispatcher, went and stayed but never fought or fled: under the
-- town alert 21 civilians landed 396 hits on an enemy at the banner, the held one none (cells_fix_20261208_105252).
-- Control bit mods.aoc.v1534_hold_alert=false: the original form, 0.208 in stonehearth:top, below sleeping and eating (a
-- hearthling asleep or at breakfast did not go: the defect).
V.HOLD_DOES = 'stonehearth:combat'
V.HOLD_PRIORITY = 0.01
V.COMBAT_TOP = 0.5
V.HOLD_PRIORITY_LOW = 0.208
local function _alert_form()
   local v = radiant.util.get_config('v1534_hold_alert', true)
   return v ~= false
end
function V.hold_does()
   if _alert_form() then return V.HOLD_DOES end
   return 'stonehearth:top'
end
-- the level the hold has among a hearthling's top-level actions: the combat dispatcher's, or the original form's own
function V.hold_priority()
   if _alert_form() then return V.COMBAT_TOP end
   return V.HOLD_PRIORITY_LOW
end
V.MOVE = 'stonehearth:move_unit_to_location'
V.BUBBLE_ICON = 'stonehearth:icons:thought_bubble:alert'
V.BUBBLE_PRIORITY = 250
V.WALK_TEXT = 'aoc:ai.actions.status_text.v1534_move'

function V.enabled()
   if V.off or MPGate.latched() then return false end
   return radiant.util.get_global_config('mods.aoc.civilian_move_orders', true) ~= false
end

-- a hearthling with a job but no combat role and no party
function V.civilian(entity)
   if not (entity and entity.is_valid and entity:is_valid()) then return false end
   local job = entity:get_component('stonehearth:job')
   if not job then return false end
   if job.has_role and job:has_role('combat') then return false end
   local pm = entity:get_component('stonehearth:party_member')
   if pm and pm.get_party and pm:get_party() then return false end
   return true
end

-- placed in the world (on the ground or on a building): a packed-up safety standard keeps its placed form valid but out
-- of the world while a worker carries its iconic form (pickup_placed_item_adjacent_action.lua:55-68; Codex G-1423), and
-- a hold at it must end (the hold, the sweep and the restore all ask here)
function V.safety_point(banner, player_id)
   if not (banner and banner.is_valid and banner:is_valid()) then return false end
   if radiant.entities.get_player_id(banner) ~= player_id then return false end
   if radiant.entities.get_entity_data(banner, 'stonehearth:safety_point') == nil then return false end
   return radiant.entities.get_world_grid_location(banner) ~= nil
end

local function _delivered(what)
   if _c.delivered == 0 and not V._cell_active then
      _c.delivered = 1
      pcall(function() log:always('V1534 DELIVERED #1 %s', what) end)
   end
end

-- ---------------------------------------------------------------- move: the soldiers' order, the ordinary walk

local _civ_move = false

function V._wrap_issue(old)
   return function(self, data, ...)
      if MPGate.latched() then return old(self, data, ...) end
      if not (type(data) == 'table' and data.command_type == V.MOVE and V.enabled() and V.civilian(data.entity)) then
         return old(self, data, ...)
      end
      _civ_move = true
      local ok, r = pcall(old, self, data, ...)
      _civ_move = false
      if not ok then error(r, 0) end
      return r
   end
end

-- The order runs inside the game's combat dispatcher, whose text is "engaged in combat" (combat_action.lua:3; Alviun
-- 2026-12-06). The engine sets an action's static text through the AI component's own Lua set_status_text_key
-- (FUN_180f6deb0 calls it by name on the entity's stonehearth:ai), so for a hearthling without a combat job that has a
-- move or rescue order open (the service's _sv.individual_commands; a rescue is what the Move cursor gives on a downed
-- friend) that one key reads as the order instead, for the whole order: dropping what it carries, finding the path and
-- walking (a rescue then shows the game's own "rescuing ..."). Any other key, any soldier, no order: untouched.
-- Cells-only control bit mods.aoc.v1534_text=false: the game's text.
V.COMBAT_TEXT = 'stonehearth:ai.actions.status_text.combat'
V.RESCUE = 'stonehearth:rescue_target'
local function _text_on()
   local v = radiant.util.get_config('v1534_text', true)
   return v ~= false
end
function V.ordered(entity)
   local svc = stonehearth.combat_server_commands
   local sv = svc and rawget(svc, '_sv')
   local c = sv and sv.individual_commands and sv.individual_commands[entity:get_id()]
   return type(c) == 'table' and (c.command_type == V.MOVE or c.command_type == V.RESCUE)
end
function V._wrap_status(old)
   return function(self, key, ...)
      if key == V.COMBAT_TEXT and not MPGate.latched() then
         local ok, swap = pcall(function()
            local e = rawget(self, '_entity')
            return e and e:is_valid() and V.enabled() and V.civilian(e) and V.ordered(e) and _text_on()
         end)
         if ok and swap then
            _c.texts = (_c.texts or 0) + 1
            return old(self, V.WALK_TEXT)
         end
      end
      return old(self, key, ...)
   end
end

function V._wrap_action(old)
   return function(self, command, target, ...)
      if _civ_move and command == V.MOVE then
         _c.moves = _c.moves + 1
         _delivered('a hearthling without a combat job walked to a move order the ordinary way')
         return 'stonehearth:goto_location', { location = target, reason = 'combat command' }
      end
      return old(self, command, target, ...)
   end
end

-- ---------------------------------------------------------------- the cursor's own orders, answered
-- The game's move and rescue calls give their order without answering the call (combat_server_commands_service.lua:
-- 258-269; the game's own cursor does not wait for them), so AOC's cursor could not tell an order from a refusal: it took
-- the missing answer for a refusal and did not open again (Codex G-1423). Its civilians' orders come here: the owner is
-- checked, the game gives the order once through its own call, and the call is answered.
function V.order(session, kind, entity, a, b)
   if not V.enabled() then _c.refused = _c.refused + 1; return false, 'move orders for every hearthling are off' end
   local okp, pid = pcall(function() return session.player_id end)
   if not (okp and pid ~= nil and entity and entity.is_valid and entity:is_valid() and V.civilian(entity)
           and radiant.entities.get_player_id(entity) == pid) then
      _c.refused = _c.refused + 1
      return false, 'not a hearthling of yours without a combat job'
   end
   if kind == 'rescue' and not (a and a.is_valid and a:is_valid() and radiant.entities.get_player_id(a) == pid) then
      _c.refused = _c.refused + 1
      return false, 'not one of yours to rescue'
   end
   local svc = stonehearth.combat_server_commands
   local ok, err = pcall(function()
      if kind == 'move' then
         svc:move_to_target_location(session, nil, entity, a, b)
      elseif kind == 'rescue' then
         svc:rescue_target(session, nil, entity, a)
      else
         error('unknown order ' .. tostring(kind))
      end
   end)
   if not ok then return false, tostring(err) end
   return true
end

-- ---------------------------------------------------------------- hold at a banner

local _attached = {}   -- id -> entity whose AI carries the hold action
local _bubbles = {}    -- id -> the alert bubble's destructor
local _timer = nil

local function _holds()
   local svc = stonehearth.combat_server_commands
   return svc and svc._sv and svc._sv.aoc_v1534_holds, svc
end

local function _write_holds()
   local svc = stonehearth.combat_server_commands
   if not (svc and svc._sv) then return nil end
   if not svc._sv.aoc_v1534_holds then svc._sv.aoc_v1534_holds = {} end
   return svc._sv.aoc_v1534_holds, svc
end

-- A held hearthling fights at the banner as everyone does under the town alert (Alviun 2026-12-08: «hearthlings oavsett
-- yrke slåss mot fiender vid bannern»): the alert's own courage buff and aggressive stance (town.lua:941-948), given
-- with the hold and taken back as the alert takes them back (:979-988). While the town alert itself is on, the alert
-- owns both and the release leaves them. Control bit mods.aoc.v1534_hold_fight=false: an ordinary civilian (it flees).
V.COURAGE = 'stonehearth:buffs:minor_courage_buff'
local function _fight_on()
   local v = radiant.util.get_config('v1534_hold_fight', true)
   return v ~= false
end
local function _alert_on(e)
   local ok, on = pcall(function()
      local town = stonehearth.town:get_town(radiant.entities.get_player_id(e))
      return town and town:town_alert_enabled()
   end)
   return ok and on == true
end
local function _fight(e)
   if not _fight_on() then return end
   local ok, err = pcall(function()
      stonehearth.combat:set_panicking_from(e, nil)
      if not radiant.entities.has_buff(e, V.COURAGE) then radiant.entities.add_buff(e, V.COURAGE) end
      if stonehearth.combat:get_stance(e) ~= 'aggressive' then stonehearth.combat:set_stance(e, 'aggressive') end
   end)
   if not ok then _c.faults = _c.faults + 1; log:always('V1534 fight fault: %s', tostring(err)) end
end
local function _unfight(e)
   if not _fight_on() or _alert_on(e) then return end
   pcall(function()
      radiant.entities.remove_buff(e, V.COURAGE, true)
      local jc = e:get_component('stonehearth:job')
      if jc and not jc:has_role('combat') then jc:reset_to_default_combat_stance() end
   end)
end

local function _detach(id)
   local e = _attached[id]
   _attached[id] = nil
   local bubble = _bubbles[id]
   _bubbles[id] = nil
   if bubble and e and e:is_valid() then pcall(function() bubble:destroy() end) end
   if e and e:is_valid() then
      local ai = e:get_component('stonehearth:ai')
      if ai then pcall(ai.remove_custom_action, ai, V.HoldAction) end
      _unfight(e)
   end
end

local function _attach(entity)
   local id = entity:get_id()
   if _attached[id] then return true end
   local ai = entity:get_component('stonehearth:ai')
   if not ai then return false end
   ai:add_custom_action(V.HoldAction)
   _attached[id] = entity
   _fight(entity)
   local ok, bubble = pcall(function()
      return entity:add_component('stonehearth:thought_bubble'):add_bubble(
         stonehearth.constants.thought_bubble.effects.THOUGHT, V.BUBBLE_PRIORITY, V.BUBBLE_ICON)
   end)
   if ok then _bubbles[id] = bubble else _c.faults = _c.faults + 1 end
   return true
end
V.bubble_count = function()
   local n = 0
   for _ in pairs(_bubbles) do n = n + 1 end
   return n
end

local function _count(t)
   local n = 0
   for _ in pairs(t or {}) do n = n + 1 end
   return n
end
V.hold_count = function() return _count((_holds())) end
V.attached_count = function() return _count(_attached) end

function V.release(entity_or_id)
   local id = type(entity_or_id) == 'number' and entity_or_id
      or (entity_or_id and entity_or_id.get_id and entity_or_id:get_id())
   if not id then return false end
   local holds, svc = _holds()
   local had = holds and holds[id] ~= nil
   if had then
      holds[id] = nil
      svc.__saved_variables:mark_changed()
      _c.released = _c.released + 1
   end
   _detach(id)
   if _timer and _count(holds) == 0 then _timer:destroy(); _timer = nil end
   return had
end

-- the banner a hearthling holds at, or nil (then the hold action never becomes ready)
function V.banner_of(entity)
   local holds = _holds()
   local h = holds and holds[entity:get_id()]
   if not h then return nil end
   if not (V.enabled() and h.banner and h.banner:is_valid()) then return nil end
   return h.banner
end

function V._sweep()
   local holds = _holds()
   if not holds then return end
   local gone = {}
   for id, h in pairs(holds) do
      local e = h.entity
      if not (V.enabled() and e and e:is_valid() and V.civilian(e)
              and V.safety_point(h.banner, radiant.entities.get_player_id(e))) then
         gone[#gone + 1] = id
      end
   end
   for _, id in ipairs(gone) do V.release(id) end
   -- the end of a town alert takes the courage and the stance from every citizen: a hearthling still held gets them back
   for id, e in pairs(_attached) do
      if holds[id] and e:is_valid() then _fight(e) end
   end
end

local function _ensure_timer()
   if _timer then return end
   _timer = radiant.set_realtime_interval('aoc v1534 holds', 5000, function()
      local ok, err = pcall(V._sweep)
      if not ok then _c.faults = _c.faults + 1; log:always('V1534 sweep fault: %s', tostring(err)) end
   end)
end

-- player_id holds entity at banner; replaces the hearthling's order (the game's own cancel removes its marker)
function V.hold(player_id, entity, banner)
   if not V.enabled() then _c.refused = _c.refused + 1; return false, 'move orders for every hearthling are off' end
   if not (V.civilian(entity) and radiant.entities.get_player_id(entity) == player_id) then
      _c.refused = _c.refused + 1
      return false, 'not a hearthling of yours without a combat job'
   end
   if not V.safety_point(banner, player_id) then _c.refused = _c.refused + 1; return false, 'not one of your banners' end
   local svc = stonehearth.combat_server_commands
   svc:_cancel_order_on_entity(entity)
   local holds = _write_holds()
   holds[entity:get_id()] = { entity = entity, banner = banner }
   svc.__saved_variables:mark_changed()
   if not _attach(entity) then
      holds[entity:get_id()] = nil
      _c.refused = _c.refused + 1
      return false, 'no AI'
   end
   _ensure_timer()
   _c.holds = _c.holds + 1
   _delivered('a hearthling without a combat job was sent to hold at a banner')
   return true
end

function V._restore()
   local holds = _holds()
   if not holds then return end
   V._sweep()
   for _, h in pairs(holds) do
      if _attach(h.entity) then _c.restored = _c.restored + 1 end
   end
   if _count(holds) > 0 then _ensure_timer() end
end

-- the hold action (one constructor shared by every held hearthling)
local function _make_hold_action()
   local ai = stonehearth.ai
   local rng = _radiant.math.get_default_rng()
   local Hold = class()
   Hold.name = 'aoc hold at banner'
   Hold.status_text_key = 'stonehearth:ai.actions.status_text.wait_at_safety_point'
   Hold.does = V.hold_does()
   Hold.args = {}
   Hold.priority = _alert_form() and V.HOLD_PRIORITY or V.HOLD_PRIORITY_LOW

   function Hold:start_thinking(ai_, entity, args)
      local banner = V.banner_of(entity)
      if banner then ai_:set_think_output({ banner = banner }) end
   end

   return ai:create_compound_action(Hold)
            :execute('stonehearth:drop_carrying_now')
            :execute('stonehearth:goto_entity', {
               entity = ai.BACK(2).banner,
               stop_distance = ai.CALL(rng.get_int, rng, 2, 4),
            })
            -- One looping effect for the whole wait (the game's timed effect action; the hold ends by Cancel long before
            -- its year is over). The first form ran idle_breathe once per breath: the effect started again every 3.3 s
            -- (measured: 52 starts in 160 game seconds, nothing else changed) and the "!" bubble, anchored to a body
            -- bone, twitched at each start (Alviun 2026-12-08).
            :execute('stonehearth:run_effect_timed', {
               effect = 'idle_breathe',
               duration = '336d',
               facing_entity = ai.BACK(3).banner,
            })
end

-- ---------------------------------------------------------------- install

function V._install(S, AI)
   assert(type(S) == 'table', 'CombatServerCommandsService missing')
   assert(type(AI) == 'table' and type(AI.set_status_text_key) == 'function', 'AIComponent:set_status_text_key missing')
   assert(rawget(AI, '_aoc_v1534_old_status') == nil, 'status already patched')
   for _, k in ipairs({ '_issue_command_to_unit', '_get_action_and_data_for_command', '_issue_individual_event',
                        '_cancel_order_on_entity', 'cancel_marker_order', unpack(V.GUARDED) }) do
      assert(type(S[k]) == 'function', k .. ' missing')
   end
   assert(rawget(S, '_aoc_v1534_old_issue') == nil, 'already patched')
   S._aoc_v1534_old_issue = S._issue_command_to_unit
   S._issue_command_to_unit = V._wrap_issue(S._issue_command_to_unit)
   local old_action = S._get_action_and_data_for_command
   S._get_action_and_data_for_command = V._wrap_action(old_action)
   -- the order's status text (the live class: ACE's own set_status_text_key, mixed in before AOC installs)
   AI._aoc_v1534_old_status = AI.set_status_text_key
   AI.set_status_text_key = V._wrap_status(AI.set_status_text_key)
   -- another order or Cancel ends a hold first, also after the multiplayer latch (our own handles are always cleaned)
   local old_event = S._issue_individual_event
   S._issue_individual_event = function(self, entity, ...)
      if entity and entity.is_valid and entity:is_valid() then V.release(entity) end
      return old_event(self, entity, ...)
   end
   local old_cancel = S._cancel_order_on_entity
   S._cancel_order_on_entity = function(self, entity, ...)
      if entity and entity.is_valid and entity:is_valid() then V.release(entity) end
      return old_cancel(self, entity, ...)
   end
   -- the game's public individual-order calls: a hearthling without a combat job takes orders from its owner only
   for _, k in ipairs(V.GUARDED) do
      local old = S[k]
      S[k] = function(self, session, response, entity, ...)
         if V._foreign(session, entity) then return V._refuse(response) end
         return old(self, session, response, entity, ...)
      end
   end
   local old_marker = S.cancel_marker_order
   S.cancel_marker_order = function(self, session, response, banner, ...)
      local ok, owner = pcall(function() return banner:get_component('stonehearth:banner'):get_owner() end)
      if ok and V._foreign(session, owner) then return V._refuse(response) end
      return old_marker(self, session, response, banner, ...)
   end
end

V.GUARDED = { 'move_to_target_location', 'rescue_target', 'attack_target_location', 'hold_target_location',
              'attack_target_entity', 'cancel_order_on_entity' }

-- a caller who is not the owner of a hearthling without a combat job
-- The engine's session is userdata, not a table (a two-player cell on Ottoman, cells_fix_20261207_082712: «pid=userdata»;
-- the first form read only a table's player_id, so no order was ever refused): its player_id is read whatever its type.
function V._foreign(session, entity)
   if session == nil or not V.civilian(entity) then return false end
   local ok, pid = pcall(function() return session.player_id end)
   if not ok or pid == nil then return false end
   return radiant.entities.get_player_id(entity) ~= pid
end

function V._refuse(response)
   _c.refused = _c.refused + 1
   if response ~= nil then pcall(function() response:reject('not your hearthling') end) end
   return nil
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1534_fix', true) == false then
      V.off = true
      log:always('PATCH v1534_fix SKIPPED (kill switch mods.aoc.v1534_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V.HoldAction = _make_hold_action()
      V._install(radiant.mods.require('stonehearth.services.server.combat_server_commands.combat_server_commands_service'),
         radiant.mods.require('stonehearth.components.ai.ai_component'))
   end)
   if not ok then
      V.off = true
      log:always('PATCH v1534_fix SKIPPED (%s)', tostring(err))
      return
   end
   radiant.events.listen_once(radiant, 'radiant:game_loaded', function()
      local ok2, err2 = pcall(V._restore)
      if not ok2 then _c.faults = _c.faults + 1; log:always('V1534 restore fault: %s', tostring(err2)) end
   end)
   pcall(function() require('lib.perf_counters').register('v1534', _c) end)
   log:always('PATCH v1534_fix INSTALLED (move orders for every hearthling: toggle civilian_move_orders %s; '
      .. 'ordinary walk, hold at a banner %.3f)', V.enabled() and 'on' or 'off (the game)', V.hold_priority())
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 82a10868
