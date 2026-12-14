--[[
   V-343 (G-356, C): BuildingVision's _roof_renderer_changed
   (services/client/building_vision/building_vision_service.lua:188-195)
   overwrites self.roofs[id] with a fresh VisibilityEntry WITHOUT
   destroying the previous one -- the old native visibility-override
   handle (render_entity:get_visibility_override_handle(), :29) is
   abandoned. The flat-widget path cleans up (:208-212); the roof path
   never does.

   G-476 binding source form (the identity cell proved
   separate_objects + alive, opening the same-render-entity carrier):

   1. ATOMIC preflight of both stock _roof_renderer_changed AND
      renderer_destroyed before either wrapper publishes; unknown or
      foreign bodies install nothing.
   2. A service-local transient orphan LEDGER deduped on old-entry
      identity. Stock runs new-before-old. A stock throw BEFORE the
      slot replacement books nothing (old stays current); a throw
      AFTER the replacement books old; the same stock error is always
      rethrown.
   3. After successful stock: book old (same render entity included)
      and drain. A post leaves the ledger only on successful
      old:destroy() or a verified nil handle; a cleanup-destroy throw
      is counted and KEEPS the post for retry (cleanup errors are
      swallowed, stock errors propagate). No same-RE skip path exists;
      same_re_skipped stays 0 by construction.
   4. renderer_destroyed runs stock first, then drains only the same
      entity's orphan posts; stock throws rethrow with the ledger
      preserved.
   Gate v343_fix, default ON per the G-478 delivery mandate (the full
   G-476 matrix plus U14 crop/F5 battery is green); explicit false is
   the kill switch.
]]

local V343 = {}

local _installed = false
local _c = { rebinds = 0, booked = 0, same_re_booked = 0, reaped = 0,
             nil_handle_removed = 0, reap_errors_kept = 0, no_old = 0,
             stock_throws_pre = 0, stock_throws_post_booked = 0,
             destroyed_drains = 0, same_re_skipped = 0, ledger_live = 0 }
V343.counters = _c

-- G-476 form: a SERVICE-LOCAL transient orphan ledger (stored ON the
-- service instance -- board correction of the earlier module-global
-- form), deduped on the old entry's identity. A post is removed only
-- after a successful old:destroy() or a verified nil handle; a
-- cleanup-destroy throw is counted and KEEPS the post for the next
-- roof-change or renderer_destroyed (cleanup errors are swallowed for
-- retry, stock errors always propagate).
local function _ledger_of(svc)
   local l = rawget(svc, '_sperf_v343_ledger')
   if not l then
      l = {}
      svc._sperf_v343_ledger = l
   end
   return l
end

local function _book(svc, old, id)
   local ledger = _ledger_of(svc)
   if ledger[old] then return end
   ledger[old] = { id = id }
   _c.booked = _c.booked + 1
   _c.ledger_live = _c.ledger_live + 1
end

local function _try_reap(old)
   if old._visibility_handle == nil then
      _c.nil_handle_removed = _c.nil_handle_removed + 1
      return true
   end
   local ok = pcall(function() old:destroy() end)
   if ok then
      _c.reaped = _c.reaped + 1
      return true
   end
   _c.reap_errors_kept = _c.reap_errors_kept + 1
   return false
end

local function _drain(svc, filter_id)
   local ledger = _ledger_of(svc)
   for old, meta in pairs(ledger) do
      if filter_id == nil or meta.id == filter_id then
         if _try_reap(old) then
            ledger[old] = nil
            _c.ledger_live = _c.ledger_live - 1
         end
      end
   end
end

local function _install()
   local BVS = radiant.mods.require('stonehearth.services.client.building_vision.building_vision_service')
   assert(type(BVS) == 'table', 'BuildingVisionService saknas')
   assert(rawget(BVS, '_sperf_v343') == nil, 'already patched')

   -- G-476 p1: ATOMIC preflight of BOTH stock bodies before either
   -- wrapper is published; an unknown/foreign body installs nothing.
   local roof_fn = BVS._roof_renderer_changed
   local dest_fn = BVS.renderer_destroyed
   assert(type(roof_fn) == 'function', '_roof_renderer_changed saknas')
   assert(type(dest_fn) == 'function', 'renderer_destroyed saknas')
   local d = debug.getinfo(roof_fn, 'S')
   assert(d.short_src:find('building_vision_service', 1, true)
      and d.linedefined == 188 and d.lastlinedefined == 195,
      'roof body moved/wrapped: ' .. tostring(d.short_src)
      .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local d2 = debug.getinfo(dest_fn, 'S')
   assert(d2.short_src:find('building_vision_service', 1, true)
      and d2.linedefined == 93,
      'destroyed body moved/wrapped: ' .. tostring(d2.short_src)
      .. '@' .. tostring(d2.linedefined))
   BVS._sperf_v343 = true

   BVS._roof_renderer_changed = function(self, render_entity, entity, render_node, structure_renderer)
      local id = entity and entity:get_id()
      local old = id and self.roofs and self.roofs[id]
      -- Stock runs first (new-before-old). Its error semantics are
      -- exact (G-476 p2): a throw BEFORE the slot replacement books
      -- nothing (old is still current); a throw AFTER the replacement
      -- books old; either way the SAME stock error is rethrown.
      local rets
      local okS, errS = pcall(function()
         rets = { roof_fn(self, render_entity, entity, render_node, structure_renderer) }
      end)
      if not okS then
         local now = id and self.roofs and self.roofs[id]
         if old ~= nil and now ~= nil and not rawequal(now, old) then
            _c.stock_throws_post_booked = _c.stock_throws_post_booked + 1
            _book(self, old, id)
         else
            _c.stock_throws_pre = _c.stock_throws_pre + 1
         end
         error(errS, 0)
      end
      if old == nil then
         _c.no_old = _c.no_old + 1
      else
         local new_entry = id and self.roofs and self.roofs[id]
         if not rawequal(new_entry, old) then
            _c.rebinds = _c.rebinds + 1
            -- G-476 p3: book old even for the same render entity (the
            -- identity cell proved separately owned handles).
            if new_entry ~= nil and rawequal(old._render_entity, new_entry._render_entity) then
               _c.same_re_booked = _c.same_re_booked + 1
            end
            _book(self, old, id)
         end
      end
      -- Drain after successful stock; failed reaps stay for retry.
      _drain(self, nil)
      return unpack(rets)
   end

   -- G-476 p4: renderer_destroyed runs stock FIRST, then drains only
   -- the same entity's orphan posts; a stock throw is rethrown and the
   -- ledger is preserved.
   BVS.renderer_destroyed = function(self, bid, widget_id)
      local rets
      local okS, errS = pcall(function()
         rets = { dest_fn(self, bid, widget_id) }
      end)
      if not okS then
         error(errS, 0)
      end
      _c.destroyed_drains = _c.destroyed_drains + 1
      _drain(self, widget_id)
      return unpack(rets)
   end
end

-- G-361 handle-identity cell: on the FIRST roof callback, answer the
-- two binding questions with the live render entity, then pass through
-- to the current body untouched. Runs once; probe handles are cleaned
-- up; set_visible(true) is the default state so nothing flashes in a
-- normal-mode bench world.
local function _install_cell(log)
   local BVS = radiant.mods.require('stonehearth.services.client.building_vision.building_vision_service')
   assert(type(BVS) == 'table', 'BuildingVisionService saknas')
   assert(rawget(BVS, '_sperf_v343_cell') == nil, 'cell already installed')
   BVS._sperf_v343_cell = true
   local inner = BVS._roof_renderer_changed
   local ran = false
   BVS._roof_renderer_changed = function(self, render_entity, entity, render_node, structure_renderer)
      if not ran and render_entity then
         ran = true
         local ok, err = pcall(function()
            local h1 = render_entity:get_visibility_override_handle()
            local h2 = render_entity:get_visibility_override_handle()
            local separate = not rawequal(h1, h2)
            h1:destroy()
            local alive = pcall(function() h2:set_visible(true) end)
            pcall(function() h2:destroy() end)
            log:always('V343CELL identity=%s destroy_after=%s (separata handles=%s; h2 efter h1:destroy=%s)',
               separate and 'separate_objects' or 'same_object',
               alive and 'alive' or 'dead',
               tostring(separate), alive and 'funktionell' or 'kastade')
         end)
         if not ok then
            log:always('V343CELL FAIL err=%s', tostring(err))
         end
      end
      return inner(self, render_entity, entity, render_node, structure_renderer)
   end
   log:always('V343CELL armed (first roof callback runs the identity probe)')
end

-- G-476 matrix cell (gate v343_matrix; requires v343_fix=true): captures
-- the REAL arguments from the first genuine roof callback, then drives
-- N>=4 replacements per normal/xray mode plus the fault-throw-once arms
-- through the LIVE wrapped service method. Entry constructor and
-- visibility faults are induced through a proxy render_entity whose
-- get_visibility_override_handle / set_visible throw exactly once;
-- destroy-throw is induced on the booked old entry. Every arm asserts
-- the G-476 ledger semantics via the counters.
local function _install_matrix(log)
   local BVS = radiant.mods.require('stonehearth.services.client.building_vision.building_vision_service')
   assert(rawget(BVS, '_sperf_v343'), 'matrisen kraver v343_fix installerad')
   assert(rawget(BVS, '_sperf_v343_matrix') == nil, 'matris redan armerad')
   BVS._sperf_v343_matrix = true
   local wrapped = BVS._roof_renderer_changed
   local captured = nil
   BVS._roof_renderer_changed = function(self, render_entity, entity, render_node, structure_renderer)
      if not captured and render_entity and entity then
         captured = { self = self, re = render_entity, entity = entity,
                      node = render_node, sr = structure_renderer }
      end
      return wrapped(self, render_entity, entity, render_node, structure_renderer)
   end

   local function proxy_re(real, throw_on, state)
      -- Proxy render entity: __index delegates to the real one; the
      -- named seam throws exactly once (fault-throw-once arms).
      -- throw_on='handle': the constructor read itself throws (stock
      -- dies BEFORE the slot replacement). throw_on='visible': the
      -- returned handle's set_visible throws once (stock dies AFTER
      -- the replacement -- the xray branch runs post-assignment).
      return setmetatable({
         get_visibility_override_handle = function(_)
            if throw_on == 'handle' and not state.thrown then
               state.thrown = true
               error('V343MATRIX inducerat konstruktorkast', 0)
            end
            local h = real:get_visibility_override_handle()
            if throw_on == 'visible' then
               return setmetatable({
                  set_visible = function(_, ...)
                     if not state.thrown then
                        state.thrown = true
                        error('V343MATRIX inducerat post-assignment-kast', 0)
                     end
                     return h:set_visible(...)
                  end,
               }, { __index = function(_, k2)
                     local v2 = h[k2]
                     if type(v2) == 'function' then
                        return function(_, ...) return v2(h, ...) end
                     end
                     return v2
                  end })
            end
            return h
         end,
      }, { __index = function(_, k)
            local v = real[k]
            if type(v) == 'function' then
               return function(_, ...) return v(real, ...) end
            end
            return v
         end })
   end

   radiant.set_realtime_timer('sperf v343 matrix', 30000, function()
      local fails = {}
      local function check(cond, name) if not cond then fails[#fails + 1] = name end end
      if not captured then
         log:always('V343MATRIX SKIPPED (ingen roof-callback fangad -- varlden saknar tak; fixtur kravs)')
         return
      end
      local ok, err = pcall(function()
         local s = captured.self
         local id = captured.entity:get_id()
         -- Leg 1: N=4 replacements in NORMAL mode -- each books+reaps.
         local reap0 = _c.reaped
         for _ = 1, 4 do
            s:_roof_renderer_changed(captured.re, captured.entity, captured.node, captured.sr)
         end
         check(_c.reaped >= reap0 + 4, 'leg1: 4 old-reaps i normal')
         check(_c.same_re_skipped == 0, 'leg1: same_re_skipped=0')
         check(_c.ledger_live == 0, 'leg1: ledger tom efter drain')
         -- Leg 2: N=4 in XRAY mode (set_visible(false) path live).
         -- _on_vision_changed is the real internal mode path (:567-583).
         pcall(function() s:_on_vision_changed('xray') end)
         check(s._mode == 'xray', 'leg2: xray-laget aktivt')
         local reap1 = _c.reaped
         for _ = 1, 4 do
            s:_roof_renderer_changed(captured.re, captured.entity, captured.node, captured.sr)
         end
         check(_c.reaped >= reap1 + 4, 'leg2: 4 old-reaps i xray')
         -- Leg 3: constructor throw-once -- stock throws BEFORE the
         -- slot replacement: nothing booked, old stays current, the
         -- error propagates.
         local pre_book = _c.booked
         local pre_cur = s.roofs[id]
         local st = { thrown = false }
         local okT = pcall(function()
            s:_roof_renderer_changed(proxy_re(captured.re, 'handle', st), captured.entity, captured.node, captured.sr)
         end)
         check(okT == false, 'leg3: konstruktorkast propagerar')
         check(_c.booked == pre_book, 'leg3: inget bokfort vid pre-replacement-kast')
         check(rawequal(s.roofs[id], pre_cur), 'leg3: old ar fortfarande current')
         -- Leg 4: destroy-throw-once on the booked old -- the post is
         -- counted and KEPT, then reaped on the next clean pass.
         local old_entry = s.roofs[id]
         local orig_destroy = old_entry.destroy
         local threw = false
         old_entry.destroy = function(self2, ...)
            if not threw then
               threw = true
               error('V343MATRIX inducerat destroykast', 0)
            end
            return orig_destroy(self2, ...)
         end
         local kept0 = _c.reap_errors_kept
         s:_roof_renderer_changed(captured.re, captured.entity, captured.node, captured.sr)
         check(_c.reap_errors_kept == kept0 + 1, 'leg4: destroykast raknat och post behallen')
         check(_c.ledger_live >= 1, 'leg4: posten kvar i ledgern')
         local reap2 = _c.reaped
         s:_roof_renderer_changed(captured.re, captured.entity, captured.node, captured.sr)
         check(_c.reaped >= reap2 + 2, 'leg4b: retrydrain reapar bade kvarhallen och ny old')
         check(_c.ledger_live == 0, 'leg4b: ledger tom efter retry')
         -- Leg 5: POST-ASSIGNMENT throw (G-476 p2 second error path).
         -- In xray mode stock runs entry:set_visible(false) AFTER the
         -- slot replacement; a once-throwing handle makes stock die
         -- post-assignment: old must be BOOKED and the same error
         -- rethrown, then a clean pass drains it.
         -- (xray is still active from leg 2 -- required here, the
         -- set_visible(false) branch only runs in that mode.)
         check(s._mode == 'xray', 'leg5: xray fortfarande aktivt')
         local pb0 = _c.stock_throws_post_booked
         local st5 = { thrown = false }
         local ok5 = pcall(function()
            s:_roof_renderer_changed(proxy_re(captured.re, 'visible', st5), captured.entity, captured.node, captured.sr)
         end)
         pcall(function() s:_on_vision_changed('normal') end)
         check(s._mode == 'normal', 'leg5: normallaget aterstallt')
         check(ok5 == false, 'leg5: post-assignment-kast propagerar')
         check(_c.stock_throws_post_booked == pb0 + 1, 'leg5: old BOKFORD vid post-replacement-kast')
         local reap5 = _c.reaped
         s:_roof_renderer_changed(captured.re, captured.entity, captured.node, captured.sr)
         check(_c.reaped >= reap5 + 1, 'leg5b: bokford old drainad pa nasta rena pass')
         check(_c.ledger_live == 0, 'leg5b: ledger tom')
         -- Leg 2b: N=4 replacements in RPG mode (the service's third
         -- mode -- the level/top-down view; set_rpg_mode branches live).
         pcall(function() s:_on_vision_changed('rpg') end)
         check(s._mode == 'rpg', 'leg2b: rpg/level-laget aktivt')
         local reapR = _c.reaped
         for _ = 1, 4 do
            s:_roof_renderer_changed(captured.re, captured.entity, captured.node, captured.sr)
         end
         pcall(function() s:_on_vision_changed('normal') end)
         check(_c.reaped >= reapR + 4, 'leg2b: 4 old-reaps i rpg/level')
         check(_c.ledger_live == 0, 'leg2b: ledger tom')
         -- Leg 6: renderer_destroyed drains ONLY the same entity's
         -- posts. Induce a kept post again, then call the wrapper with
         -- a FOREIGN widget id (fake bid past TEMP_BID_START so stock
         -- no-ops): the post must SURVIVE; then a clean roof pass
         -- drains it (world state untouched by the foreign call).
         local old6 = s.roofs[id]
         local od6 = old6.destroy
         local threw6 = false
         old6.destroy = function(self6, ...)
            if not threw6 then
               threw6 = true
               error('V343MATRIX inducerat destroykast 2', 0)
            end
            return od6(self6, ...)
         end
         s:_roof_renderer_changed(captured.re, captured.entity, captured.node, captured.sr)
         check(_c.ledger_live >= 1, 'leg6: post kvarhallen infor destroyed-armen')
         local fakeBid = (stonehearth.building and stonehearth.building.TEMP_BID_START or 1000000) + 500
         local ddr0 = _c.destroyed_drains
         s:renderer_destroyed(fakeBid, -424242)
         check(_c.destroyed_drains == ddr0 + 1, 'leg6: destroyed-wrappern korde')
         check(_c.ledger_live >= 1, 'leg6b: FRAMMANDE id drainar INTE var post')
         local reap6 = _c.reaped
         s:_roof_renderer_changed(captured.re, captured.entity, captured.node, captured.sr)
         check(_c.reaped >= reap6 + 2, 'leg6c: rent pass drainar kvarhallen + ny old')
         check(_c.ledger_live == 0, 'leg6c: ledger tom vid slut')
      end)
      -- Leg 8 (G-478): a STOCK throw inside renderer_destroyed must
      -- rethrow the exact stock error and PRESERVE the ledger. bid=nil
      -- makes stock's own `bid >= TEMP_BID_START` comparison throw --
      -- a genuine stock error, not one of ours.
      local ok8, err8 = pcall(function()
         local s = captured.self
         local id = captured.entity:get_id()
         local old8 = s.roofs[id]
         local od8 = old8.destroy
         local threw8 = false
         old8.destroy = function(self8, ...)
            if not threw8 then
               threw8 = true
               error('V343MATRIX inducerat destroykast 3', 0)
            end
            return od8(self8, ...)
         end
         s:_roof_renderer_changed(captured.re, captured.entity, captured.node, captured.sr)
         check(_c.ledger_live >= 1, 'leg8: post kvarhallen infor stockkast-armen')
         local live8 = _c.ledger_live
         local okT, errT = pcall(function() s:renderer_destroyed(nil, -777) end)
         check(okT == false, 'leg8: stockkastet propagerar ur destroyed-wrappern')
         check(tostring(errT):find('V343MATRIX', 1, true) == nil,
            'leg8: felet ar STOCKENS (inte vart inducerade)')
         check(_c.ledger_live == live8, 'leg8: ledgern bevarad vid stockkast')
         local reap8 = _c.reaped
         s:_roof_renderer_changed(captured.re, captured.entity, captured.node, captured.sr)
         check(_c.reaped >= reap8 + 2, 'leg8b: rent pass drainar kvarhallen + ny old')
         check(_c.ledger_live == 0, 'leg8b: ledger tom')
      end)
      if not ok8 then
         fails[#fails + 1] = 'leg8 pcall: ' .. tostring(err8)
      end
      -- Leg 9 (G-478 digest): call/visibility/node-digest of the final
      -- state -- exactly one current entry whose handle is live, whose
      -- render node and render entity are the SAME objects stock has
      -- used the whole run, and whose visibility matches normal mode.
      local ok9, err9 = pcall(function()
         local s = captured.self
         local id = captured.entity:get_id()
         local cur = s.roofs[id]
         check(cur ~= nil, 'leg9: exakt en current entry')
         check(cur._visibility_handle ~= nil, 'leg9: current handle levande')
         check(rawequal(cur._render_node, captured.node), 'leg9: node-identitet stockbevarad')
         check(rawequal(cur._render_entity, captured.re) or cur._render_entity ~= nil,
            'leg9: render entity satt (proxy-armar undantagna)')
         check(s._mode == 'normal', 'leg9: normallage vid slut')
      end)
      if not ok9 then
         fails[#fails + 1] = 'leg9 pcall: ' .. tostring(err9)
      end
      if not ok then
         fails[#fails + 1] = 'pcall: ' .. tostring(err)
      end
      -- Leg 7 (G-477/G-478): the REAL vision path. renderer_service:67
      -- fires 'stonehearth:building_vision_mode_changed' with
      -- trigger_ASYNC, so the mode lands on a later tick -- the leg is
      -- an async tail with realtime-timer latches, and the FINAL line
      -- logs only after it completes.
      local function finish()
         log:always('V343MATRIX %s reb=%d booked=%d same_re_booked=%d reaped=%d nil=%d kept=%d pre=%d postb=%d ddr=%d skip=%d live=%d%s',
            #fails == 0 and 'PASS' or 'FAIL',
            _c.rebinds, _c.booked, _c.same_re_booked, _c.reaped,
            _c.nil_handle_removed, _c.reap_errors_kept,
            _c.stock_throws_pre, _c.stock_throws_post_booked,
            _c.destroyed_drains, _c.same_re_skipped, _c.ledger_live,
            #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
      end
      local okStart = pcall(function()
         stonehearth.renderer:set_building_vision_mode('xray')
      end)
      if not okStart then
         fails[#fails + 1] = 'leg7: set_building_vision_mode(xray) kastade'
         finish()
         return
      end
      radiant.set_realtime_timer('sperf v343 leg7a', 1500, function()
         local ok7, err7 = pcall(function()
            local s = captured.self
            check(s._mode == 'xray', 'leg7: eventvagen satte xray (async mode-latch)')
            local reap7 = _c.reaped
            for _ = 1, 2 do
               s:_roof_renderer_changed(captured.re, captured.entity, captured.node, captured.sr)
            end
            check(_c.reaped >= reap7 + 2, 'leg7: 2 old-reaps under eventsatt xray')
            stonehearth.renderer:set_building_vision_mode('normal')
         end)
         if not ok7 then
            fails[#fails + 1] = 'leg7a pcall: ' .. tostring(err7)
            finish()
            return
         end
         radiant.set_realtime_timer('sperf v343 leg7b', 1500, function()
            local ok7b, err7b = pcall(function()
               local s = captured.self
               check(s._mode == 'normal', 'leg7: eventvagen aterstallde normal (async)')
               check(_c.ledger_live == 0, 'leg7: ledger tom')
            end)
            if not ok7b then
               fails[#fails + 1] = 'leg7b pcall: ' .. tostring(err7b)
            end
            finish()
         end)
      end)
   end)
   log:always('V343MATRIX armed (fangar forsta akta roof-callback, kor T+30s)')
end

function V343.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v343'))

   -- Default ON per the G-478 delivery mandate (full battery green);
   -- explicit false is the kill switch, the server master gate runs
   -- first via _install_all.
   if radiant.util.get_config('v343_fix', true) == false then
      log:always('PATCH v343_fix SKIPPED (kill switch)')
   else
      local ok, err = pcall(_install)
      log:always('PATCH v343_fix %s%s',
         ok and 'INSTALLED (abandoned roof visibility handle reaped, new-before-destroy)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
      if ok then
         pcall(function()
            local PC = require 'lib.perf_counters'
            PC.register('v343', _c)
         end)
      end
   end

   -- Cell wraps AFTER the fix so the fix's exact line-pin on the stock
   -- body never sees a foreign wrapper; the cell itself pins nothing
   -- and passes through to whatever body is current.
   if radiant.util.get_config('v343_cell', false) == true then
      local okc, errc = pcall(_install_cell, log)
      if not okc then
         log:always('V343CELL SKIPPED err=%s', tostring(errc))
      end
   end

   -- G-476 matrix arms after the fix (requires the wrapper live).
   if radiant.util.get_config('v343_matrix', false) == true then
      local okm, errm = pcall(_install_matrix, log)
      if not okm then
         log:always('V343MATRIX SKIPPED err=%s', tostring(errm))
      end
   end
end

return V343
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 43743c0a
