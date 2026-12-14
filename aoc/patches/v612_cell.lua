--[[
   V-612 harness fixture (route aoc:drive_v612 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only). REAL ACE whiteout and meteor shower controllers (radiant.create_controller on their weather_scripts
   aliases) run their own producers: whiteout start + _start_whiteout, meteor start. The client then dismisses the
   notifications (the driver's CEF step). A restore-shaped whiteout bulletin (the stock set_data with the key, then a
   first exposure of the board datastore again) is read by the client through the real call handler; a second one
   takes a failing dirty mark first. Steps: post -> (client) -> restore_shape -> (client) -> fault -> cleanup.

   Save/load leg (G1012): sl_setup in the SAVE boot, sl_check in the LOAD boot (sidecar ids).
     sl_setup  the same real producers as `post`; both bulletins stay in the save carrying the pre-fix key (ACE
               0.9.6.22's producers no longer write it: the producer's data is re-written through the stock
               set_data), the persistent cell marker _aoc_v612_cell and shown=false (so the client's own load path
               shows them from its first trace data); the meteorite interval timer is stopped. A repeat call in the
               same session re-binds marker/shown and returns the same ids.
     sl_check  {phase='probe'}: entry facts read without BulletinBoardService:get_datastore (raw _sv maps), so the
               fix's counters and the bulletin data show what happened before this cell touched the board;
               {phase='close', client_*}: the driver's CEF dismissal facts, then owned teardown (marker-checked).
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v612_cell'))
local S = { controllers = {}, bulletins = {} }
local PLAYER = 'player_1'
local WT = 'i18n(stonehearth_ace:data.weather.whiteout.bulletin_name)'

local function V()
   local m = require 'patches.v612_weatherbulletin'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end
local function key_of(b) return (b and b._sv and b._sv.data and b._sv.data.notification_closed_callback) or 'none' end

function CELL.post()
   local out = {}
   local V612 = V()
   V612._cell_active = true
   local ok, err = pcall(function()
      local w = radiant.create_controller('stonehearth_ace:weather_scripts:whiteout')
      local m = radiant.create_controller('stonehearth_ace:weather_scripts:event_meteor_shower')
      S.controllers[#S.controllers + 1] = w
      S.controllers[#S.controllers + 1] = m
      w:start()
      w:_start_whiteout()
      m:start()
      local bw, bm = w._sv.alert_bulletin, m._sv.notification_bulletin
      S.bulletins[#S.bulletins + 1] = bw
      S.bulletins[#S.bulletins + 1] = bm
      out.whiteout_id, out.meteor_id = bw:get_id(), bm:get_id()
      out.whiteout_key, out.meteor_key = key_of(bw), key_of(bm)
      out.whiteout_type, out.meteor_sticky_n = tostring(bw._sv.type), bm._sv.sticky and 1 or 0
      local W = radiant.mods.require('stonehearth_ace.data.weather.whiteout.whiteout')
      local M = radiant.mods.require('stonehearth_ace.data.weather.event_meteor_shower.event_meteor_shower')
      out.class_match_n = (rawequal(w.__class, W) and rawequal(m.__class, M)) and 1 or 0
      out.method_absent_n = (w._on_closed == nil and m._on_closed == nil) and 1 or 0
   end)
   V612._cell_active = false
   if not ok then out.err = tostring(err) end
   out.fix_live_n = rawget(radiant.mods.require('stonehearth.services.server.bulletin_board.bulletin'), '_aoc_v612') == true and 1 or 0
   out.cell_set_data = V612.counters.cell_set_data
   out.delivered = V612.counters.delivered
   return out
end

-- a whiteout bulletin saved before the fix: the stock set_data with the key, then the board's next exposure is a first one
local function restored_whiteout()
   local V612 = V()
   local B = radiant.mods.require('stonehearth.services.server.bulletin_board.bulletin')
   local set = V612.orig_set_data or B.set_data
   local w = radiant.create_controller('stonehearth_ace:weather_scripts:whiteout')
   S.controllers[#S.controllers + 1] = w
   local b = stonehearth.bulletin_board:post_bulletin(PLAYER):set_callback_instance(w):set_type('alert'):set_sticky(true)
   set(b, { title = WT, notification_closed_callback = '_on_closed' })
   S.bulletins[#S.bulletins + 1] = b
   if V612.cell_ids then V612.cell_ids[b:get_id()] = true end
   if V612.forget then V612.forget(stonehearth.bulletin_board._sv.datastores[PLAYER]) end
   return b
end

function CELL.restore_shape()
   local V612 = V()
   V612._cell_active = true
   local out = {}
   local ok, err = pcall(function()
      local b = restored_whiteout()
      out.restored_id = b:get_id()
      out.key_before = key_of(b)
      out.sweeps = V612.counters.sweeps
   end)
   V612._cell_active = false
   if not ok then out.err = tostring(err) end
   return out
end

-- the restored bulletin as the board now holds it (after the client's datastore request)
function CELL.read(arg)
   local id = tonumber(arg)
   local b = id and stonehearth.bulletin_board:get_bulletin(id)
   local c = V().counters
   return { found_n = b and 1 or 0, key = key_of(b), cell_restored = c.cell_restored, restored_fixed = c.restored_fixed, sweeps = c.sweeps }
end

function CELL.fault()
   local V612 = V()
   local out = { fix_live_n = V612.forget and rawget(radiant.mods.require('stonehearth.services.server.bulletin_board.bulletin'), '_aoc_v612') == true and 1 or 0 }
   V612._cell_active = true
   local ok, err = pcall(function()
      local b = restored_whiteout()
      out.fault_id = b:get_id()
      local real = V612.mark_dirty
      local thrown = false
      if out.fix_live_n == 1 then
         V612.mark_dirty = function() error('v612 cell dirty fault', 0) end
         local okA, errA = pcall(stonehearth.bulletin_board.get_datastore, stonehearth.bulletin_board, PLAYER)
         V612.mark_dirty = real
         thrown = (not okA) and tostring(errA) == 'v612 cell dirty fault'
      end
      out.fault_thrown_n = thrown and 1 or 0
      out.key_after_fault = key_of(b)
      stonehearth.bulletin_board:get_datastore(PLAYER)
      out.key_after_retry = key_of(b)
   end)
   V612._cell_active = false
   if not ok then out.err = tostring(err) end
   out.sweep_errors = V612.counters.sweep_errors
   return out
end

function CELL.cleanup()
   local out = { removed = 0, destroyed = 0 }
   for _, b in ipairs(S.bulletins) do
      pcall(function()
         local id = b:get_id()
         stonehearth.bulletin_board:remove_bulletin(id)
         if V().cell_ids then V().cell_ids[id] = nil end
         if stonehearth.bulletin_board:get_bulletin(id) == nil then out.removed = out.removed + 1 end
      end)
   end
   for _, c in ipairs(S.controllers) do
      if pcall(function() c:destroy() end) then out.destroyed = out.destroyed + 1 end
   end
   S.bulletins, S.controllers = {}, {}
   local V612 = V()
   out.delivered = V612.counters.delivered
   out.set_data_fixed, out.restored_fixed = V612.counters.set_data_fixed, V612.counters.restored_fixed
   log:always('V612CELL cleanup removed=%d destroyed=%d', out.removed, out.destroyed)
   return out
end

-- ---------------------------------------------------------------- save/load leg
local KEY = 'notification_closed_callback'
local MT = 'i18n(stonehearth_ace:data.weather.event.meteor_shower.bulletin_name)'
local SL_KINDS = {
   { name = 'whiteout', cls = 'stonehearth_ace.data.weather.whiteout.whiteout', title = WT, kind = 'whiteout', field = 'alert_bulletin' },
   { name = 'meteor', cls = 'stonehearth_ace.data.weather.event_meteor_shower.event_meteor_shower', title = MT, kind = 'meteor_shower', field = 'notification_bulletin' },
}
local SL_COUNTERS = { 'sweeps', 'sweep_errors', 'cell_restored', 'restored_fixed', 'cell_set_data', 'set_data_fixed', 'delivered', 'delegated_mp' }

-- A destroyed-at-save controller restores as a stub with _sv == false and raw lifetime bookkeeping.
local function live(obj)
   if type(obj) ~= 'table' then return false end
   local lt = rawget(obj, '__lifetime_tracking')
   if type(lt) == 'table' and lt.is_destroyed == true then return false end
   return type(obj._sv) == 'table'
end

local function fix_live()
   local B = radiant.mods.require('stonehearth.services.server.bulletin_board.bulletin')
   return type(B) == 'table' and rawget(B, '_aoc_v612') == true
end

-- The player's bulletin, read from the service's saved maps: never BulletinBoardService:get_datastore, whose first
-- call in a session is the fix's repair point.
local function raw_find(id)
   local svc = stonehearth.bulletin_board
   local dss = type(svc) == 'table' and type(svc._sv) == 'table' and svc._sv.datastores or nil
   local ds = type(dss) == 'table' and dss[PLAYER] or nil
   local data = ds and ds:get_data() or nil
   if type(data) ~= 'table' or id == nil then return nil, 'none' end
   for _, mk in ipairs({ 'alerts', 'bulletins' }) do
      local map = data[mk]
      if type(map) == 'table' then
         local b = map[id] or map[tostring(id)]
         if b == nil then
            for _, cand in pairs(map) do
               if type(cand) == 'table' and type(cand._sv) == 'table' and cand._sv.id == id then b = cand; break end
            end
         end
         if b ~= nil then return b, mk end
      end
   end
   return nil, 'none'
end

local function mark_cell(b)
   if b._sv._aoc_v612_cell ~= true then
      b._sv._aoc_v612_cell = true
      b.__saved_variables:mark_changed()
   end
end

local function sl_valid(sl)
   if type(sl) ~= 'table' then return false end
   for _, k in ipairs(SL_KINDS) do
      local inst = sl[k.name]
      if not (live(inst) and inst._sv[k.field] ~= nil) then return false end
   end
   return true
end

-- owned teardown of a fixture this session created (a failed setup leaves nothing behind)
local function sl_drop(sl)
   for _, k in ipairs(SL_KINDS) do
      local inst = type(sl) == 'table' and sl[k.name] or nil
      if live(inst) then
         local b = inst._sv[k.field]
         if b ~= nil then pcall(function() stonehearth.bulletin_board:remove_bulletin(b:get_id()) end) end
         pcall(function() inst:destroy() end)
      end
   end
end

local function sl_counters(out, prefix)
   local c = V().counters
   for _, k in ipairs(SL_COUNTERS) do out[prefix .. k] = c[k] end
end

function CELL.sl_setup(arg)
   local out = { ok_n = 0, created_n = 0 }
   local ok, err = pcall(function()
      local V612 = V()
      out.fix_live_n = fix_live() and 1 or 0
      local sl = S.sl
      if not sl_valid(sl) then
         sl = {}
         S.sl = sl
         local okC, errC = pcall(function()
            V612._cell_active = true
            local okP, errP = pcall(function()
               sl.whiteout = radiant.create_controller('stonehearth_ace:weather_scripts:whiteout')
               sl.meteor = radiant.create_controller('stonehearth_ace:weather_scripts:event_meteor_shower')
               sl.whiteout:start()
               sl.whiteout:_start_whiteout()
               sl.meteor:start()
            end)
            V612._cell_active = false
            if not okP then error(errP, 0) end
            -- no meteorite may spawn into the save or after the load
            local m = sl.meteor
            if m._sv._meteorite_timer then
               m._sv._meteorite_timer:destroy()
               m._sv._meteorite_timer = nil
               m.__saved_variables:mark_changed()
            end
            sl.shape = 'producer'
            for _, k in ipairs(SL_KINDS) do
               local b = sl[k.name]._sv[k.field]
               assert(b ~= nil, k.name .. ' posted no bulletin')
               mark_cell(b)   -- before any write below: a sweep of this bulletin books cell counters
               out[k.name .. '_producer_key'] = key_of(b)
            end
         end)
         if not okC then
            V612._cell_active = false
            sl_drop(sl)
            S.sl = nil
            error(errC, 0)
         end
         out.created_n = 1
      end
      -- (re)bind what the save carries on every call: the marker, the pre-fix key, and shown=false unless asked to
      -- keep the client's flag
      local keep_shown = type(arg) == 'table' and (arg.keep_shown == true or tonumber(arg.keep_shown) == 1)
      out.rewritten_n = 0
      for _, k in ipairs(SL_KINDS) do
         local inst = sl[k.name]
         local b = inst._sv[k.field]
         local n = k.name
         mark_cell(b)
         -- the producer wrote no key (or a later sweep repaired it): persist the producer's own data in the pre-fix
         -- shape through the stock set_data (the fix's captured one; without the fix the class slot is stock); a
         -- second pass covers a write that was itself this board's first exposure in the session
         local stock_set = V612.orig_set_data
         if stock_set == nil and not fix_live() then
            stock_set = radiant.mods.require('stonehearth.services.server.bulletin_board.bulletin').set_data
         end
         for _ = 1, 2 do
            if type(b._sv.data) ~= 'table' or b._sv.data[KEY] ~= nil then break end
            assert(type(stock_set) == 'function', 'no key in the save shape and no stock set_data to write it')
            local d = {}
            for dk, dv in pairs(b._sv.data) do d[dk] = dv end
            d[KEY] = '_on_closed'
            V612._cell_active = true
            local okS, errS = pcall(stock_set, b, d)
            V612._cell_active = false
            if not okS then error(errS, 0) end
            sl.shape = 'stock_set_data'
            out.rewritten_n = out.rewritten_n + 1
         end
         out[n .. '_shown_before_n'] = b._sv.shown and 1 or 0
         if b._sv.shown and not keep_shown then b:set_shown(false) end
         local cls = radiant.mods.require(k.cls)
         local found, map = raw_find(b:get_id())
         out[n .. '_id'] = b:get_id()
         out[n .. '_key'] = key_of(b)
         out[n .. '_title_n'] = (type(b._sv.data) == 'table' and b._sv.data.title == k.title) and 1 or 0
         out[n .. '_type'] = tostring(b._sv.type)
         out[n .. '_sticky_n'] = b._sv.sticky and 1 or 0
         out[n .. '_shown_n'] = b._sv.shown and 1 or 0
         out[n .. '_marker_n'] = b._sv._aoc_v612_cell == true and 1 or 0
         out[n .. '_class_n'] = rawequal(inst.__class, cls) and 1 or 0
         out[n .. '_method_absent_n'] = inst._on_closed == nil and 1 or 0
         out[n .. '_owner_n'] = rawequal(b._sv.callback_instance, inst) and 1 or 0
         out[n .. '_on_board_n'] = rawequal(found, b) and 1 or 0
         out[n .. '_map'] = map
      end
      out.shape = sl.shape
      out.whiteout_timer_n = sl.whiteout._sv._start_timer ~= nil and 1 or 0
      out.meteor_timer_n = sl.meteor._sv._meteorite_timer ~= nil and 1 or 0
      out.player = PLAYER
      sl_counters(out, '')
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V612CELL sl_setup ok=%d created=%d shape=%s whiteout=%s/%s meteor=%s/%s fix_live=%s err=%s', out.ok_n, out.created_n,
      tostring(out.shape), tostring(out.whiteout_id), tostring(out.whiteout_key), tostring(out.meteor_id), tostring(out.meteor_key),
      tostring(out.fix_live_n), tostring(out.err))
   return out
end

local function sl_ids(arg)
   assert(type(arg) == 'table', 'sl_check needs the sidecar table')
   local ids = {}
   for _, k in ipairs(SL_KINDS) do
      local id = tonumber(arg[k.name .. '_id'])
      assert(id and id > 0, 'sidecar has no ' .. k.name .. '_id')
      ids[k.name] = id
   end
   return ids, ids.whiteout .. ':' .. ids.meteor
end

-- Entry facts. The counters are copied FIRST and nothing here calls get_datastore, so a repaired key and the fix's
-- sweep/cell_restored counts at entry were produced before this cell touched the board.
local function sl_probe(arg, ids)
   local V612 = V()
   local p = { phase = 'probe' }
   sl_counters(p, 'entry_')
   p.fix_live_n = fix_live() and 1 or 0
   local found, class_ok, exact, known, marker, keyed, repaired = 0, 0, 0, 0, 0, 0, 0
   for _, k in ipairs(SL_KINDS) do
      local n = k.name
      local b, map = raw_find(ids[n])
      local sv = type(b) == 'table' and b._sv or nil
      p[n .. '_map'] = map
      p[n .. '_found_n'] = type(sv) == 'table' and 1 or 0
      p[n .. '_key'] = 'none'
      if type(sv) == 'table' then
         found = found + 1
         local inst = sv.callback_instance
         local il = live(inst)
         local cls = radiant.mods.require(k.cls)
         local e = il and rawequal(inst.__class, cls) or false
         local absent = il and inst._on_closed == nil or false
         -- the fix's own classifier on the restored owner (its captured class; nil when the fix is not installed)
         local kd = il and V612.known and V612.known(inst, { title = k.title, [KEY] = '_on_closed' }) or nil
         local cok
         if p.fix_live_n == 1 then cok = (kd == k.kind) else cok = (e and absent) end
         p[n .. '_inst_live_n'] = il and 1 or 0
         p[n .. '_class_exact_n'] = e and 1 or 0
         p[n .. '_known'] = tostring(kd or 'none')
         p[n .. '_method_absent_n'] = absent and 1 or 0
         p[n .. '_owner_n'] = (il and rawequal(inst._sv[k.field], b)) and 1 or 0
         p[n .. '_classname'] = il and tostring(inst.__classname) or 'none'
         p[n .. '_key'] = key_of(b)
         p[n .. '_title_n'] = (type(sv.data) == 'table' and sv.data.title == k.title) and 1 or 0
         p[n .. '_type'] = tostring(sv.type)
         p[n .. '_sticky_n'] = sv.sticky and 1 or 0
         p[n .. '_shown_n'] = sv.shown and 1 or 0
         p[n .. '_marker_n'] = sv._aoc_v612_cell == true and 1 or 0
         if cok then class_ok = class_ok + 1 end
         if e then exact = exact + 1 end
         if kd == k.kind then known = known + 1 end
         if sv._aoc_v612_cell == true then marker = marker + 1 end
         if p[n .. '_key'] ~= 'none' then keyed = keyed + 1 end
         -- server half: saved with the key, no key at entry, marked, owner class the fix recognises
         local saved = tostring(arg[n .. '_key_saved'])
         local r = saved == '_on_closed' and p[n .. '_key'] == 'none' and sv._aoc_v612_cell == true and cok
         p[n .. '_repaired_server_n'] = r and 1 or 0
         if r then repaired = repaired + 1 end
      end
   end
   -- the repairs are the fix's own sweep (cell-booked through the marker), finished without a sweep error
   local swept = p.entry_sweeps >= 1 and p.entry_sweep_errors == 0 and p.entry_cell_restored >= repaired
   p.found_n, p.class_ok_n, p.class_exact_n, p.known_n, p.marker_n, p.keyed_n = found, class_ok, exact, known, marker, keyed
   p.repaired_server_n = swept and repaired or 0
   p.swept_n = swept and 1 or 0
   return p
end

local function sl_close(arg, ids, p, out)
   -- client facts the driver read in CEF before and during its contextmenu dismissal
   local has_client = arg.client_dismissed ~= nil
   local dismissed = tonumber(arg.client_dismissed) or -1
   local calls = tonumber(arg.client_close_calls) or -1
   local natural, before_exposure = 0, 0
   for _, k in ipairs(SL_KINDS) do
      local n = k.name
      local first = tostring(arg['client_' .. n .. '_first'] or 'unknown')
      local how = tostring(arg['client_' .. n .. '_shown_by'] or 'unknown')
      out[n .. '_client_first'], out[n .. '_client_shown_by'] = first, how
      if how == 'client' then
         natural = natural + 1
         -- the object the client's own board path showed from its trace data carries no key, and the server
         -- repaired it before this cell's first board access
         if first == 'undefined' and p[n .. '_repaired_server_n'] == 1 and p.swept_n == 1 then before_exposure = before_exposure + 1 end
      end
      local b = raw_find(ids[n])
      out[n .. '_key_after'] = key_of(b)
   end
   out.client_n = has_client and 1 or 0
   out.client_natural_n = natural
   out.client_dismissed = dismissed
   out.client_close_calls = calls
   out.repaired_before_exposure_n = before_exposure
   -- dismissed through the client's contextmenu route with no '_on_closed' call (the callback is gone)
   out.closed_n = (has_client and calls == 0 and dismissed > 0) and dismissed or 0
   -- owned teardown: only bulletins carrying the cell marker, their own callback controllers
   S.sl_done = S.sl_done or {}
   local removed, destroyed, gone, foreign = 0, 0, 0, 0
   for _, k in ipairs(SL_KINDS) do
      local id = ids[k.name]
      local b = raw_find(id)
      if b == nil then
         gone = gone + 1
      elseif type(b._sv) == 'table' and b._sv._aoc_v612_cell == true then
         local inst = b._sv.callback_instance
         local okR, errR = pcall(function() stonehearth.bulletin_board:remove_bulletin(id) end)
         if not okR then out.teardown_err = tostring(errR) end
         if raw_find(id) == nil then removed = removed + 1 end
         if live(inst) and not S.sl_done[inst] then
            local okD, errD = pcall(function() inst:destroy() end)
            if okD then destroyed = destroyed + 1 else out.teardown_err = tostring(errD) end
            S.sl_done[inst] = true
         end
      else
         foreign = foreign + 1
      end
   end
   if S.sl and not sl_valid(S.sl) then S.sl = nil end
   out.removed, out.destroyed, out.already_gone, out.foreign = removed, destroyed, gone, foreign
   sl_counters(out, 'exit_')
end

function CELL.sl_check(arg)
   local out = { ok_n = 0, found_n = 0, class_ok_n = 0, repaired_before_exposure_n = 0, closed_n = 0 }
   local ok, err = pcall(function()
      local ids, key = sl_ids(arg)
      local phase = tostring(arg.phase or 'close')
      S.sl_probe = S.sl_probe or {}
      local p = S.sl_probe[key]
      if phase == 'probe' or p == nil then
         p = sl_probe(arg, ids)
         S.sl_probe[key] = p
      end
      for k, v in pairs(p) do out[k] = v end
      out.phase = phase
      if phase ~= 'probe' then sl_close(arg, ids, p, out) end
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V612CELL sl_check phase=%s ok=%d found=%d class_ok=%d repaired_server=%s repaired_before_exposure=%d closed=%d removed=%s destroyed=%s err=%s',
      tostring(out.phase), out.ok_n, out.found_n or 0, out.class_ok_n or 0, tostring(out.repaired_server_n), out.repaired_before_exposure_n or 0,
      out.closed_n or 0, tostring(out.removed), tostring(out.destroyed), tostring(out.err))
   return out
end

-- ---------------------------------------------------------------- delivery (G-963/G-994 shape; fixture GO G-1023)
--[[
   ACE 0.9.6.22: the meteor producer posts the title alone, so this leg has no carrier any more (nothing for the
   wrapped set_data to drop, no receipt); it is kept as written for ACE 0.9.6.21b until the cell is re-based.
   Default composition, the cell flag DOWN, no cell marker and no cell id. deliver_setup reads every precondition
   before it changes the world, records the weather override and pins ACE's meteor shower through the public
   WeatherService:set_weather_override (the entry stonehearth's override_weather_script uses). The service's own switch
   (ace_weather_service.lua:71-80 -> :28-47 -> :49-65) creates the weather state, whose create/start make and start the
   real EventMeteorShowerWeather controller (weather_state.lua:58-60, ace_weather_state.lua:64-66); its start
   (event_meteor_shower.lua:22-36) posts the sticky bulletin through the wrapped Bulletin:set_data, which drops the
   missing close callback and books `V612 DELIVERED #1`. Nothing here calls set_data or a fix helper, or writes the
   bulletin. deliver_state only reads (raw board maps, never get_datastore); the client's own board trace shows the
   notification and marks it shown. deliver_cleanup removes that bulletin (owner-checked) and restores the recorded
   override through the same call, whose switch stops the meteor state and its controller.
   RNG provenance: a non-nil override fills the queue without a seasonal draw (ace_weather_service.lua:43, :77). Draws
   in the window: the state's thoughts (ace_weather_state.lua:42, one per citizen), the '120m+350m' meteorite timer
   (calendar_service.lua:303-308) and each meteorite it spawns (event_meteor_shower.lua:56-84; the ore stays in the
   world). Restoring a nil override re-draws the planned queue (ace_weather_service.lua:77, :43); a non-nil one does not.
]]
local DV_URI = 'stonehearth_ace:weather:event:meteor_shower'
local DV_CTRL = 'stonehearth_ace:weather_scripts:event_meteor_shower'
local DV_LIVE = { [DV_URI] = true, ['stonehearth_ace:weather:whiteout'] = true }
local dv = nil

local function MPG()
   local m = require 'lib.mp_gate'   -- not a tail call (see V)
   return m
end

local function dv_uri(state)
   local ok, u = pcall(function() return state:get_uri() end)
   if ok and u ~= nil then return tostring(u) end
   return 'none'
end

local function dv_weather(out, prefix)
   local sv = stonehearth.weather._sv
   local q = {}
   if type(sv.next_weather_types) == 'table' then
      for i, u in ipairs(sv.next_weather_types) do q[i] = tostring(u) end
   end
   out[prefix .. 'weather'] = dv_uri(sv.current_weather_state)
   out[prefix .. 'override'] = tostring(sv.weather_override)
   out[prefix .. 'queue'] = table.concat(q, ',')
   out[prefix .. 'stamp'] = tonumber(sv.current_weather_stamp) or -1
end

-- the fixture's bulletin as the board holds it (raw maps: the cell never calls get_datastore)
local function dv_bulletin(out, prefix)
   local b, map = nil, 'none'
   if dv ~= nil and dv.id ~= nil then b, map = raw_find(dv.id) end
   local sv = type(b) == 'table' and type(b._sv) == 'table' and b._sv or nil
   out[prefix .. 'on_board_n'] = sv and 1 or 0
   out[prefix .. 'map'] = map
   out[prefix .. 'key'] = sv and key_of(b) or 'none'
   out[prefix .. 'title_n'] = (sv and type(sv.data) == 'table' and sv.data.title == MT) and 1 or 0
   out[prefix .. 'type'] = sv and tostring(sv.type) or 'none'
   out[prefix .. 'sticky_n'] = (sv and sv.sticky) and 1 or 0
   out[prefix .. 'shown_n'] = (sv and sv.shown) and 1 or 0
   out[prefix .. 'owner_n'] = (sv and dv.ctrl ~= nil and rawequal(sv.callback_instance, dv.ctrl)) and 1 or 0
   out[prefix .. 'marker_n'] = (sv and sv._aoc_v612_cell == true) and 1 or 0
end

local function dv_due(t)
   local ok, d = pcall(function() return t:get_expire_time() - stonehearth.calendar:get_elapsed_time() end)
   return (ok and type(d) == 'number') and math.floor(d) or -1
end

-- binds the state, controller and bulletin when the live weather is the one this cell switched to
local function dv_bind()
   local state = stonehearth.weather._sv.current_weather_state
   if not live(state) or dv_uri(state) ~= DV_URI then return end
   dv.state = state
   local ctrl = state._sv.script_controller
   if not live(ctrl) then return end
   dv.ctrl = ctrl
   local b = ctrl._sv.notification_bulletin
   if b ~= nil and dv.id == nil then
      dv.id = b:get_id()
      dv.timer = ctrl._sv._meteorite_timer
   end
end

local function dv_timer_rearmed()
   return (live(dv.ctrl) and dv.timer ~= nil and not rawequal(dv.ctrl._sv._meteorite_timer, dv.timer)) and 1 or 0
end

function CELL.deliver_setup(arg)
   local out = { ok_n = 0, changed_n = 0 }
   local ok, err = pcall(function()
      assert(dv == nil, 'delivery already armed in this session')
      local V612 = V()
      local ws = stonehearth.weather
      out.fix_live_n = (fix_live() and type(V612.orig_set_data) == 'function') and 1 or 0
      out.cell_flag_n = V612._cell_active and 1 or 0
      out.mp_latched_n = MPG().latched() and 1 or 0
      sl_counters(out, 'c0_')
      local players = stonehearth.player:get_non_npc_players()
      local pn = 0
      for _ in pairs(players) do pn = pn + 1 end
      out.players = pn
      out.player_n = (pn == 1 and players[PLAYER] ~= nil) and 1 or 0
      local json = radiant.resources.load_json(DV_URI, true, false)
      out.alias_n = (type(json) == 'table' and json.controller == DV_CTRL) and 1 or 0
      dv_weather(out, 'before_')
      local ds = stonehearth.bulletin_board._sv.datastores[PLAYER]
      local data = ds and ds:get_data() or nil
      local unshown = 0
      if type(data) == 'table' and type(data.bulletins) == 'table' then
         for _, b in pairs(data.bulletins) do
            if type(b) == 'table' and type(b._sv) == 'table' and not b._sv.shown then unshown = unshown + 1 end
         end
      end
      out.board_n = type(data) == 'table' and 1 or 0
      out.unshown_before = unshown
      out.rng = ws._sv.weather_override ~= nil and 'restore_without_seasonal_draw' or 'nil_restore_redraws_queue'
      -- refusals: nothing has been changed yet
      assert(out.fix_live_n == 1, 'v612_fix is not installed')
      assert(out.cell_flag_n == 0, 'the cell flag is up')
      assert(out.mp_latched_n == 0, 'the MP gate is latched')
      assert(out.c0_delivered == 0, 'the product receipt was already booked in this session')
      assert(out.player_n == 1, 'expected exactly one non-npc player ' .. PLAYER)
      assert(out.alias_n == 1, DV_URI .. ' does not name ' .. DV_CTRL)
      assert(not DV_LIVE[out.before_weather] and not DV_LIVE[out.before_override], 'a whiteout or meteor shower weather is live already')
      assert(out.board_n == 1, 'no bulletin board for ' .. PLAYER)
      assert(unshown == 0, 'an unshown bulletin would hold the notification back')
      dv = { prev = ws._sv.weather_override, prev_weather = out.before_weather, prev_queue = out.before_queue }
      out.changed_n = 1
      local okS, errS = pcall(ws.set_weather_override, ws, DV_URI)
      dv_bind()   -- also after a fault, so deliver_cleanup can remove what was posted
      if not okS then error(errS, 0) end
      dv_weather(out, 'now_')
      local M = radiant.mods.require(SL_KINDS[2].cls)
      out.ctrl_class_n = (live(dv.ctrl) and rawequal(dv.ctrl.__class, M)) and 1 or 0
      out.method_absent_n = (live(dv.ctrl) and dv.ctrl._on_closed == nil) and 1 or 0
      assert(dv.id ~= nil, 'the meteor shower controller posted no bulletin')
      out.bulletin_id = dv.id
      dv_bulletin(out, 'b_')
      out.cell_ids_n = V612.cell_ids[dv.id] and 1 or 0
      out.cell_flag_after_n = V612._cell_active and 1 or 0
      out.meteor_due_s = dv_due(dv.timer)
      sl_counters(out, 'c1_')
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V612CELL deliver_setup ok=%d changed=%d override %s -> %s weather=%s bulletin=%s key=%s err=%s', out.ok_n, out.changed_n,
      tostring(out.before_override), tostring(out.now_override), tostring(out.now_weather), tostring(out.bulletin_id), tostring(out.b_key), tostring(out.err))
   return out
end

function CELL.deliver_state(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(dv ~= nil and dv.id ~= nil, 'delivery not armed')
      local V612 = V()
      sl_counters(out, '')
      out.cell_flag_n = V612._cell_active and 1 or 0
      out.cell_ids_n = V612.cell_ids[dv.id] and 1 or 0
      dv_bulletin(out, 'b_')
      dv_weather(out, '')
      out.state_live_n = rawequal(stonehearth.weather._sv.current_weather_state, dv.state) and 1 or 0
      out.timer_rearmed_n = dv_timer_rearmed()
      out.done_n = dv.done and 1 or 0
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.deliver_cleanup(arg)
   local out = { ok_n = 0, removed_n = 0, already_gone_n = 0, foreign_n = 0 }
   local ok, err = pcall(function()
      assert(dv ~= nil, 'delivery not armed')
      assert(not dv.done, 'delivery already cleaned up')
      local ws = stonehearth.weather
      if dv.state == nil then dv_bind() end
      out.override_before = tostring(dv.prev)
      out.weather_before = dv.prev_weather
      out.queue_before = dv.prev_queue
      out.bulletin_id = dv.id
      out.timer_rearmed_n = dv_timer_rearmed()
      -- 1. the bulletin leaves the board: only the id the fixture's controller posted, still owned by that controller
      if dv.id ~= nil then
         local b = raw_find(dv.id)
         if b == nil then
            out.already_gone_n = 1
         elseif type(b._sv) == 'table' and dv.ctrl ~= nil and rawequal(b._sv.callback_instance, dv.ctrl) then
            stonehearth.bulletin_board:remove_bulletin(dv.id)
            if raw_find(dv.id) == nil then out.removed_n = 1 end
         else
            out.foreign_n = 1
         end
      end
      -- 2. the recorded override through the same public call; its switch stops the meteor state and its controller
      ws:set_weather_override(dv.prev)
      dv_weather(out, 'after_')
      out.override_restored_n = (ws._sv.weather_override == dv.prev) and 1 or 0
      out.weather_restored_n = (dv.prev ~= nil and out.after_weather == tostring(dv.prev)) and 1 or 0
      out.queue_same_n = (out.after_queue == dv.prev_queue) and 1 or 0
      out.state_stopped_n = (live(dv.state) and dv.state._sv.is_active == false) and 1 or 0
      out.ctrl_stopped_n = (live(dv.ctrl) and dv.ctrl._sv._meteorite_timer == nil and dv.ctrl._sv.notification_bulletin == nil) and 1 or 0
      out.gone_n = (dv.id ~= nil and raw_find(dv.id) == nil and stonehearth.bulletin_board._sv.bulletin_to_player_map[dv.id] == nil) and 1 or 0
      sl_counters(out, '')
      dv.done = true
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V612CELL deliver_cleanup ok=%d removed=%d gone=%s override %s -> %s weather=%s err=%s', out.ok_n, out.removed_n, tostring(out.gone_n),
      tostring(out.override_before), tostring(out.after_override), tostring(out.after_weather), tostring(out.err))
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v612_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 27a50084
