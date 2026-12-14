
local MPGate = require 'lib.mp_gate'

local V059 = {}

local _installed = false
local _cell_probe = nil

-- V-738 (default on, kill switch v738_fix=false). The canonical craft filter registered per crafter key lives in
-- AiService.ALL_FILTERS, the V290 mirror and the native caches for the rest of the session; built with
-- _make_filter_fn it captures the crafter Entity, so every crafter that dies or leaves its job stays reachable from
-- it. The id variant captures only the crafter's id and resolves it with radiant.entities.get_entity at the point the
-- original passes the crafter to available_for_work, so the player/uri checks, the call order and the fuel
-- reservation are the stock ones for a live crafter. A crafter that no longer exists answers false without calling
-- available_for_work (stock would reserve fuel for it). MP: MPGate first, the stock maker.
local _v738 = { on = false, by_id = 0, by_entity = 0, gone = 0, delivered = 0, in_cell = false }
V059._v738 = _v738

local function _assert_pristine()
   local factory = radiant.mods.require('stonehearth.ai.actions.work_at_workshop_type')
   assert(type(factory) == 'table', 'CompoundActionFactory saknas')
   local Action = factory._base_action
   assert(type(Action) == 'table', '_base_action saknas')
   assert(factory.does == 'stonehearth:craft_item', 'factory.does avviker: ' .. tostring(factory.does))
   assert(Action.does == 'stonehearth:craft_item', 'action.does avviker: ' .. tostring(Action.does))
   assert(rawget(Action, '_sperf_v059') == nil, 'already patched')
   local d = debug.getinfo(Action.start_thinking, 'S')
   assert(d.short_src:find('work_at_workshop_type', 1, true)
      and d.linedefined == 65 and d.lastlinedefined == 88,
      'start_thinking moved/wrapped: ' .. tostring(d.short_src)
      .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local V290 = require 'patches.v290_wins'
   assert(type(V290.mirror_get) == 'function', 'V290.mirror_get saknas')
   assert(type(rawget(stonehearth.ai, '_sperf_z4_old_ffk')) == 'function',
      'V290-spegeln ej installerad')
   return factory, Action, V290
end

local function _make_filter_fn(crafter, player_id, working_area_type)
   local equivalents = {}
   local workshop_entity_data = radiant.entities.get_entity_data(working_area_type, 'stonehearth:workshop')
   if workshop_entity_data and workshop_entity_data.equivalents then
      equivalents = workshop_entity_data.equivalents
   end

   local get_player_id = radiant.entities.get_player_id

   return function(workshop)
         if get_player_id(workshop) ~= player_id then
            return false
         end

         local uri = workshop:get_uri()
         if uri ~= working_area_type then
            -- Check for a permitted equivalent when the exact form differs.
            local valid_equivalent = false
            for _, equivalent in ipairs(equivalents) do
               if equivalent == uri then
                  valid_equivalent = true
                  break
               end
            end
            if not valid_equivalent then
               return false
            end
         end

         local workshop_component = workshop:get_component('stonehearth:workshop')
         if workshop_component and workshop_component:available_for_work(crafter) then
            return true
         end

         return false
      end
end
V059._make_filter_fn = _make_filter_fn

local function _make_filter_fn_by_id(crafter_id, player_id, working_area_type)
   local equivalents = {}
   local workshop_entity_data = radiant.entities.get_entity_data(working_area_type, 'stonehearth:workshop')
   if workshop_entity_data and workshop_entity_data.equivalents then
      equivalents = workshop_entity_data.equivalents
   end

   local get_player_id = radiant.entities.get_player_id
   local get_entity = radiant.entities.get_entity

   return function(workshop)
         if get_player_id(workshop) ~= player_id then
            return false
         end

         local uri = workshop:get_uri()
         if uri ~= working_area_type then
            local valid_equivalent = false
            for _, equivalent in ipairs(equivalents) do
               if equivalent == uri then
                  valid_equivalent = true
                  break
               end
            end
            if not valid_equivalent then
               return false
            end
         end

         local workshop_component = workshop:get_component('stonehearth:workshop')
         if workshop_component then
            local crafter = get_entity(crafter_id)
            if not (crafter and crafter:is_valid()) then
               _v738.gone = _v738.gone + 1
               return false
            end
            if workshop_component:available_for_work(crafter) then
               return true
            end
         end

         return false
      end
end
V059._make_filter_fn_by_id = _make_filter_fn_by_id

local function _make(entity, player_id, workshop_type)
   if _v738.on and not MPGate.latched() then
      _v738.by_id = _v738.by_id + 1
      if not _v738.in_cell and _v738.delivered == 0 then
         _v738.delivered = 1
         require('lib.quiet_log').wrap(radiant.log.create_logger('v059')):always('V738 DELIVERED #1 a craft filter was built on the crafter id (stock captures the entity)')
      end
      return _make_filter_fn_by_id(entity:get_id(), player_id, workshop_type)
   end
   _v738.by_entity = _v738.by_entity + 1
   return _make_filter_fn(entity, player_id, workshop_type)
end

local function _install()
   local factory, Action, V290 = _assert_pristine()
   Action._sperf_v059 = true
   local _ = factory

   Action.start_thinking = function(self, ai, entity, args)
      -- Preserve the current workshop so work_at_workshop can continue using it.
      local crafter_component = entity:get_component('stonehearth:crafter')
      if crafter_component then
         local current_workshop = crafter_component:get_current_workshop()
         if radiant.entities.exists(current_workshop) then
            return
         end
      end

      if args.workshop_type then
         local player_id = radiant.entities.get_player_id(entity) or ''
         local key = args.workshop_type .. entity:get_id() .. player_id
         local filter_fn = V290.mirror_get('stonehearth:craft_item', key)
         if filter_fn == nil then
            if _cell_probe then
               _cell_probe.builds = _cell_probe.builds + 1
            end
            filter_fn = stonehearth.ai:filter_from_key('stonehearth:craft_item', key,
               _make(entity, player_id, args.workshop_type))
         end
         ai:set_think_output({
               filter_fn = filter_fn,
               description = 'Looking for ' .. args.workshop_type
            })
      else
         ai:set_debug_progress('dead: no workshop type specified')
      end
   end
   V059._action = Action
end

-- ==== Cell ================================================================
local function _run_cell(k)
   local Action = V059._action
   assert(Action and rawget(Action, '_sperf_v059') == true, 'v059_fix ej installerad')
   local V290 = require 'patches.v290_wins'
   local NS = 'stonehearth:craft_item'
   local WS_TYPE = 'stonehearth:carpenter:workbench'

   _cell_probe = { builds = 0 }
   _v738.in_cell = true

   local function mk_ai(st)
      return {
         set_think_output = function(_, out)
            if st.output_fault then
               error('v059 injected output fault')
            end
            st.outputs[#st.outputs + 1] = out
         end,
         set_debug_progress = function(_, msg)
            st.debug[#st.debug + 1] = msg
         end,
      }
   end

   local st1 = { outputs = {}, debug = {} }
   local ws = { is_valid = function() return true end }
   local ent1 = {
      get_component = function(_, name)
         if name == 'stonehearth:crafter' then
            return { get_current_workshop = function() return ws end }
         end
      end,
      get_id = function() return 90591 end,
   }
   Action.start_thinking(nil, mk_ai(st1), ent1, { workshop_type = WS_TYPE })
   k.current_ws_return = (#st1.outputs == 0 and #st1.debug == 0
      and _cell_probe.builds == 0) and 1 or 0

   local st2 = { outputs = {}, debug = {} }
   local ent2 = radiant.entities.create_entity('stonehearth:object:transient', { owner = '' })
   Action.start_thinking(nil, mk_ai(st2), ent2, {})
   k.nil_type_debug = (#st2.outputs == 0 and st2.debug[1] == 'dead: no workshop type specified'
      and _cell_probe.builds == 0) and 1 or 0

   local st3 = { outputs = {}, debug = {} }
   Action.start_thinking(nil, mk_ai(st3), ent2, { workshop_type = WS_TYPE })
   local key = WS_TYPE .. ent2:get_id() .. (radiant.entities.get_player_id(ent2) or '')
   local canonical = V290.mirror_get(NS, key)
   local f1 = st3.outputs[1] and st3.outputs[1].filter_fn
   k.first_miss = (_cell_probe.builds == 1 and type(f1) == 'function'
      and rawequal(canonical, f1)
      and st3.outputs[1].description == 'Looking for ' .. WS_TYPE) and 1 or 0

   Action.start_thinking(nil, mk_ai(st3), ent2, { workshop_type = WS_TYPE })
   local f2 = st3.outputs[2] and st3.outputs[2].filter_fn
   k.hit_identity = (_cell_probe.builds == 1 and rawequal(f1, f2)
      and st3.outputs[2].description == 'Looking for ' .. WS_TYPE) and 1 or 0

   local ent3 = radiant.entities.create_entity('stonehearth:object:transient', { owner = '' })
   local st5 = { outputs = {}, debug = {} }
   Action.start_thinking(nil, mk_ai(st5), ent3, { workshop_type = WS_TYPE })
   k.per_crafter_key = (_cell_probe.builds == 2
      and not rawequal(st5.outputs[1].filter_fn, f1)) and 1 or 0

   local okF, res = pcall(function()
      return f1({ get_player_id = function() return 'nagon_annan' end })
   end)
   k.filter_semantics = (okF and res == false) and 1 or 0

   local st7 = { outputs = {}, debug = {}, output_fault = true }
   local ok7 = pcall(function()
      Action.start_thinking(nil, mk_ai(st7), ent2, { workshop_type = WS_TYPE })
   end)
   k.output_fault = ((not ok7) and _cell_probe.builds == 2) and 1 or 0

   local bad_key = 'sperf_v059_forbidden_' .. ent3:get_id()
   local ok8 = pcall(function()
      return stonehearth.ai:filter_from_key(NS, bad_key, nil)
   end)
   k.nil_probe_red = ((not ok8) and V290.mirror_get(NS, bad_key) == nil) and 1 or 0

   radiant.entities.destroy_entity(ent2)
   radiant.entities.destroy_entity(ent3)
   _cell_probe = nil
   _v738.in_cell = false
end

function V059.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v059'))
   if radiant.util.get_config('v059_fix', true) ~= true then
      log:always('PATCH v059_fix SKIPPED (kill switch)')
      log:always('PATCH v738_fix SKIPPED (v059_fix kill switch; stock filter maker)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v059_fix %s%s',
      ok and 'INSTALLED (mirror-first workshop filter reuse)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      log:always('PATCH v738_fix SKIPPED (v059_fix not installed; stock filter maker)')
      return
   end
   if radiant.util.get_config('v738_fix', true) == false then
      log:always('PATCH v738_fix SKIPPED (kill switch)')
   else
      _v738.on = true
      log:always('PATCH v738_fix INSTALLED (craft filters hold the crafter id, not the entity; kill switch v738_fix=false)')
   end

   if radiant.util.get_config('v059_cell', false) == true then
      local nonce = tostring(radiant.util.get_config('v059_nonce', 'none'))
      radiant.set_realtime_timer('v059 cell start', 25000, function()
         local k = { current_ws_return = -1, nil_type_debug = -1, first_miss = -1,
                     hit_identity = -1, per_crafter_key = -1, filter_semantics = -1,
                     output_fault = -1, nil_probe_red = -1, err = 0 }
         local okc, errc = pcall(_run_cell, k)
         _v738.in_cell = false   -- a throwing cell must not keep the receipt suppressed
         if not okc then
            k.err = k.err + 1
            log:always('V059CELL korfel: %s', tostring(errc))
         end
         log:always('V059CELL RESULT nonce=%s schema=1 current_ws_return=%d nil_type_debug=%d first_miss=%d hit_identity=%d per_crafter_key=%d filter_semantics=%d output_fault=%d nil_probe_red=%d err=%d',
            nonce, k.current_ws_return, k.nil_type_debug, k.first_miss,
            k.hit_identity, k.per_crafter_key, k.filter_semantics,
            k.output_fault, k.nil_probe_red, k.err)
      end)
   end
end

return V059
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 4e29c2ba
