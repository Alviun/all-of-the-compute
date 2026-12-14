--[[
   V-552 cell (route aoc:drive_v552, CLIENT endpoint, via call_handlers/cell_dispatch_handler.lua; gated by
   mods.aoc.drive_rpc; harness only). Real FixtureWidget components on real fixture entities (default
   stonehearth:portals:wooden_door), built the way the DecorationTool builds its preview widget
   (decoration_tool.lua:207-227): FixtureData.Make with owner -1 and a fresh bid, a fixture blueprint entity
   registered with the client building service, a widget entity with destination + ui:widget + fixture_widget, and
   from_blueprint. Owner loss is the data's own move_to onto a fresh, never-registered bid, driven through the live
   update_data / preview_data (ACE prepend over stock); the owner returns through move_to(-1). Every arm runs inside
   one RPC, so no data_restored can run between its steps. A cell-owned data_restored counter is the positive control
   that the event fired between an arm and its read.
     probe    composition (fix installed / stock waiters pinned), module counters, data_restored count
     arm      { kind } one fresh widget per call; returns the arm id
                ready   owner-ready creation, then destroy (negative control: no waiter is armed)
                retire  owner loss through update_data, then through preview_data (both waiters pending), record-only
                        observers on the instance, then the widget destroyed
                live    owner loss through preview_data, then through update_data (stock retires the preview waiter,
                        :193-196), then a successful update_data (owner -1) before the next event; pass-through
                        observers on the live widget
     state    { id } data_restored since the arm, callback deliveries per waiter (retired: recorded, never run; live:
              run through the real method), the handles left in the fields, the module counters
     cleanup  observers removed, every handle a fixture widget still holds destroyed (counted), widgets and
              blueprints destroyed, the blueprint bids removed from the client building service, the counter
              listener destroyed
   A delivery to a retired widget is recorded only: running stock's preview body there would mark_changed the
   destroyed controller's datastore (:132), a native boundary this cell does not cross.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v552_cell'))
local EVENT = 'radiant:client:data_restored'
local DEFAULT_URI = 'stonehearth:portals:wooden_door'

local fx = { arms = {}, seq = 0, restored = 0, listener = nil }

local function V()
   local m = require 'patches.v552_fixtureretry'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

local function FWClass()
   local m = radiant.mods.require('stonehearth.services.client.widget.fixture_widget')
   return m
end

local function _counters(out)
   for k, v in pairs(V().counters) do out['v552_' .. k] = v end
end

local function _listen()
   if fx.listener then return end
   fx.listener = radiant.events.listen(radiant, EVENT, function()
      fx.restored = fx.restored + 1
   end)
end

local function _h(fw, field)
   return rawget(fw, field)
end

local function _origin(arg)
   local Point3 = _radiant.csg.Point3
   return Point3(tonumber(arg and arg.x) or 0, tonumber(arg and arg.y) or 0, tonumber(arg and arg.z) or 0)
end

-- The DecorationTool's construction (decoration_tool.lua:207-227) with owner -1.
local function _new_widget(kind, arg)
   local FixtureData = radiant.mods.require('stonehearth.lib.building.fixture_data')
   local bs = stonehearth.building
   local uri = tostring(arg and arg.uri or DEFAULT_URI)
   local bid = bs:get_next_bid()
   local bogus = bs:get_next_bid()
   assert(bs:get_widget(bogus) == nil, 'fresh bid ' .. tostring(bogus) .. ' already has a widget')
   local data = FixtureData.Make(bs:get_current_building_id(), bid, uri, 0, -1, _origin(arg), nil, nil, 0)
   local bp = radiant.entities.create_entity('stonehearth:build2:entities:fixture_blueprint', data)
   local bp_c = bp:get('stonehearth:build2:blueprint')
   bp_c:init(data)
   bs:add_blueprint(bp)
   local w = radiant.entities.create_entity(data:get_fixture_uri())
   w:add_component('destination')
   w:add_component('stonehearth:ui:widget')
   local fw = w:add_component('stonehearth:build2:fixture_widget')
   fx.seq = fx.seq + 1
   local a = { id = fx.seq, kind = kind, uri = uri, bid = bid, bogus = bogus, data = data, bp = bp, w = w, fw = fw,
               eid = w:get_id(), fires = { update_data = { n = 0 }, preview_data = { n = 0 } }, observed = false }
   fx.arms[a.id] = a
   local Vm = V()
   Vm._cell_widgets[fw] = true
   Vm._cell_ids[a.eid] = true
   fw:from_blueprint(bp_c)
   return a
end

-- Record-only observers on a widget that is about to be retired.
local function _observe_retired(a)
   for _, m in ipairs({ 'update_data', 'preview_data' }) do
      local rec = a.fires[m]
      rawset(a.fw, m, function(self, data)
         rec.n = rec.n + 1
         rec.retired = (rawget(self, '_aoc_v552_retired') == true or rawget(self, '__destroyed') == true) and 1 or 0
         rec.restored_at = fx.restored
         -- what stock would do next, read without running it: re-arm while the owner is still missing (:138-141 / :198-201)
         local okP, missing = pcall(function()
            return data:get_owner_bid() ~= -1 and stonehearth.building:get_widget(data:get_owner_bid(), data:get_owner_sub_bid()) == nil
         end)
         rec.would_rearm = (okP and missing) and 1 or 0
      end)
   end
   a.observed = true
end

-- Pass-through observers on a live widget: the real method runs. Every handle/data identity in this cell is rawequal:
-- two distinct native handles compared with ==/~= call luabind's __eq and throw (R28/R29, lua-pitfalls 15).
local function _observe_live(a)
   local FW = FWClass()
   for _, m in ipairs({ 'update_data', 'preview_data' }) do
      local rec = a.fires[m]
      local real = FW[m]
      rawset(a.fw, m, function(self, data, ...)
         rec.n = rec.n + 1
         rec.data_is_back = rawequal(data, a.back) and 1 or 0
         rec.restored_at = fx.restored
         return real(self, data, ...)
      end)
   end
   a.observed = true
end

local function _destroy_widget(a)
   local Vm = V()
   Vm._in_cell = true
   local ok, err = pcall(radiant.entities.destroy_entity, a.w)
   Vm._in_cell = false
   a.destroy_ok = ok and 1 or 0
   a.destroy_err = ok and '' or tostring(err)
   a.destroy_ran = (rawget(a.fw, '__destroyed') == true or rawget(a.fw, '_aoc_v552_retired') == true) and 1 or 0
end

function CELL.probe(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local Vm = V()
      local FW = FWClass()
      local fns = Vm.fns
      out.fix_live_n = (type(FW) == 'table' and rawget(FW, '_aoc_v552') == true and rawget(FW, '_wait_for_owner') == fns.wait_update
                        and rawget(FW, '_wait_for_owner_preview') == fns.wait_preview and rawget(FW, '__user_destroy') == fns.destroy) and 1 or 0
      out.stock_pinned_n = (type(FW) == 'table' and Vm._matches(rawget(FW, '_wait_for_owner'), Vm.PINS.wait_update)
                            and Vm._matches(rawget(FW, '_wait_for_owner_preview'), Vm.PINS.wait_preview)
                            and Vm._matches(rawget(FW, '__user_destroy'), Vm.PINS.destroy)) and 1 or 0
      local okR, comp = pcall(Vm.composition, FW)
      out.composition = okR and tostring(comp) or ('refused: ' .. tostring(comp))
      out.nonce = tostring(radiant.util.get_config('v552_nonce', 'none'))
      _listen()
      out.restored = fx.restored
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.arm(arg)
   local out = { ok_n = 0, err = '' }
   local a
   local ok, err = pcall(function()
      _listen()
      local kind = tostring(arg and arg.kind or '')
      assert(kind == 'ready' or kind == 'retire' or kind == 'live', 'kind must be ready|retire|live')
      local c0 = {}
      for k, v in pairs(V().counters) do c0[k] = v end
      a = _new_widget(kind, arg)
      local fw = a.fw
      out.id = a.id
      out.bid = a.bid
      out.bogus = a.bogus
      out.ready_waiters = (_h(fw, '_waiting_listener') and 1 or 0) + (_h(fw, '_waiting_preview_listener') and 1 or 0)
      if kind == 'ready' then
         _destroy_widget(a)
      elseif kind == 'retire' then
         local lost = a.data:move_to(a.bogus, a.data:get_origin(), a.data:get_direction(), nil)
         fw:update_data(lost)
         local hu = _h(fw, '_waiting_listener')
         fw:preview_data(lost)
         local hp = _h(fw, '_waiting_preview_listener')
         out.pending_before = (hu and 1 or 0) + (hp and 1 or 0)
         out.distinct_n = (hu ~= nil and hp ~= nil and not rawequal(hu, hp)) and 1 or 0
         _observe_retired(a)
         _destroy_widget(a)
         out.fields_after_destroy = (_h(fw, '_waiting_listener') and 1 or 0) + (_h(fw, '_waiting_preview_listener') and 1 or 0)
         out.same_handles_after_n = (hu ~= nil and rawequal(_h(fw, '_waiting_listener'), hu) and hp ~= nil and rawequal(_h(fw, '_waiting_preview_listener'), hp)) and 1 or 0
      else
         local lost = a.data:move_to(a.bogus, a.data:get_origin(), a.data:get_direction(), nil)
         fw:preview_data(lost)
         local hp = _h(fw, '_waiting_preview_listener')
         fw:update_data(lost)
         local hu = _h(fw, '_waiting_listener')
         out.preview_retired_by_stock_n = (hp ~= nil and _h(fw, '_waiting_preview_listener') == nil) and 1 or 0
         a.back = lost:move_to(-1, lost:get_origin(), lost:get_direction(), nil)
         fw:update_data(a.back)
         out.update_pending_after_success_n = (hu ~= nil and rawequal(_h(fw, '_waiting_listener'), hu)) and 1 or 0
         out.bound_to_root_n = rawequal(fw:get_data(), a.back) and 1 or 0
         _observe_live(a)
      end
      out.destroy_ok = a.destroy_ok
      out.destroy_ran = a.destroy_ran
      out.destroy_err = a.destroy_err
      a.restored0 = fx.restored
      out.restored = fx.restored
      local c1 = V().counters
      for _, k in ipairs({ 'cell_destroys', 'cell_retired_update', 'cell_retired_preview', 'destroys', 'retired_update',
                           'retired_preview', 'retire_failed', 'waits_update', 'waits_preview' }) do
         out['d_' .. k] = (c1[k] or 0) - (c0[k] or 0)
      end
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V552CELL arm kind=%s id=%s ok=%d pending_before=%s fields_after_destroy=%s err=%s', tostring(arg and arg.kind),
      tostring(out.id), out.ok_n, tostring(out.pending_before), tostring(out.fields_after_destroy), out.err)
   return out
end

function CELL.state(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local a = fx.arms[tonumber(arg and arg.id) or -1]
      assert(a, 'unknown arm ' .. tostring(arg and arg.id))
      out.kind = a.kind
      out.restored_since = fx.restored - (a.restored0 or fx.restored)
      local fu, fp = a.fires.update_data, a.fires.preview_data
      out.update_fires = fu.n
      out.preview_fires = fp.n
      out.update_retired_at_fire = fu.retired or -1
      out.preview_retired_at_fire = fp.retired or -1
      out.update_would_rearm = fu.would_rearm or -1
      out.preview_would_rearm = fp.would_rearm or -1
      out.update_data_is_back = fu.data_is_back or -1
      out.update_fire_restored_offset = fu.restored_at and (fu.restored_at - (a.restored0 or 0)) or -1
      out.update_field_now = _h(a.fw, '_waiting_listener') and 1 or 0
      out.preview_field_now = _h(a.fw, '_waiting_preview_listener') and 1 or 0
      out.fields_now = out.update_field_now + out.preview_field_now
      out.widget_valid_n = (a.w and a.w:is_valid()) and 1 or 0
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V552CELL state id=%s kind=%s restored_since=%s update_fires=%s preview_fires=%s fields_now=%s err=%s', tostring(arg and arg.id),
      tostring(out.kind), tostring(out.restored_since), tostring(out.update_fires), tostring(out.preview_fires), tostring(out.fields_now), out.err)
   return out
end

function CELL.cleanup(arg)
   local out = { ok_n = 0, err = '', arms = 0, handles_left = 0, handles_destroyed = 0, widgets_destroyed = 0, blueprints_destroyed = 0, left = 0 }
   local ok, err = pcall(function()
      local Vm = V()
      for id, a in pairs(fx.arms) do
         out.arms = out.arms + 1
         if a.observed then
            rawset(a.fw, 'update_data', nil)
            rawset(a.fw, 'preview_data', nil)
         end
         for _, field in ipairs({ '_waiting_listener', '_waiting_preview_listener' }) do
            local h = rawget(a.fw, field)
            if h ~= nil then
               out.handles_left = out.handles_left + 1
               if pcall(function() h:destroy() end) then
                  out.handles_destroyed = out.handles_destroyed + 1
                  if rawequal(rawget(a.fw, field), h) then a.fw[field] = nil end
               end
            end
         end
         if a.w and a.w:is_valid() then
            _destroy_widget(a)
            out.widgets_destroyed = out.widgets_destroyed + 1
            if a.w:is_valid() then out.left = out.left + 1 end
         end
         if a.bp and a.bp:is_valid() then
            pcall(radiant.entities.destroy_entity, a.bp)
            out.blueprints_destroyed = out.blueprints_destroyed + 1
            if a.bp:is_valid() then out.left = out.left + 1 end
         end
         pcall(function() stonehearth.building:remove_blueprint(a.bid) end)
         Vm._cell_ids[a.eid] = nil
         Vm._cell_widgets[a.fw] = nil
         fx.arms[id] = nil
      end
      Vm._in_cell = false
      if fx.listener then
         fx.listener:destroy()
         fx.listener = nil
      end
      _counters(out)
   end)
   if not ok then out.err = tostring(err) end
   out.ok_n = ok and 1 or 0
   log:always('V552CELL cleanup ok=%d arms=%d handles_left=%d destroyed=%d widgets=%d left=%d err=%s', out.ok_n, out.arms,
      out.handles_left, out.handles_destroyed, out.widgets_destroyed, out.left, out.err)
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v552_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 0658118b
