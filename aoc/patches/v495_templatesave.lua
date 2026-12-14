--[[
   V-495 (gate v495_fix, default ON; client VM only, kill switch
   mods.aoc.v495_fix=false).

   Stock client BuildingService:save_building_command
   (services/client/building/building_client_service.lua:858-882) sends the
   CURRENT building id to the server and, in the async `done`, reads
   `self._current_building_id` AGAIN to pick the building whose screenshot
   becomes the template preview. Selecting building B while A's save is in
   flight writes B's preview under A's template name (the server saved A's
   data; ACE template_utils.save_building_template_screenshot reads B's
   bounds/blueprints for the PNG). Both the system menu and ACE's
   building_status reach this method; nothing locks the selection.

   Form: exact replica of :858-882 whose ONLY change is capturing the
   request's building id once and using it in the completion. If that
   building is gone by then, the completion resolves without a screenshot
   (template data is already written) instead of borrowing the newly
   selected building. Client VM only; no MPGate (client-local).

   Cells: the in-VM source cell below (gate v495_cell, stubbed RPC/write/
   screenshot) and the real pair tools/cells/v495.ps1 (two real buildings,
   the live method, the real save and screenshot). Both set V495._in_cell
   around the request, which the request captures.
]]

local V495 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v495'))
local _installed = false
local _c = { saves = 0, completions = 0, identity_kept = 0, building_gone = 0, delivered = 0, cell_saves = 0, cell_moved = 0, err = 0 }
V495.counters = _c
-- G-849: the cell drives the replica with stubbed RPC/write/screenshot, so its
-- traffic must never feed the product counters or consume the one receipt.
V495._in_cell = false

-- { file tail, first line, last line, compiled-body hash (thought_icon_guard.body_hash) } of the replicated body
V495.PIN = { 'services/client/building/building_client_service.lua', 858, 882, 'b203d22c:1509' }
V495._deps = {
   body_hash = function(fn) return require('patches.thought_icon_guard').body_hash(fn) end,
}

local function _install()
   local BS = radiant.mods.require('stonehearth.services.client.building.building_client_service')
   assert(type(BS) == 'table', 'client BuildingService missing')
   assert(rawget(BS, '_aoc_v495') == nil, 'already patched')
   local old = rawget(BS, 'save_building_command')
   assert(type(old) == 'function', 'save_building_command missing')
   local d = debug.getinfo(old, 'S')
   local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local hash = V495._deps.body_hash(old)
   local pin = V495.PIN
   assert(src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and hash == pin[4],
      'save_building_command is not the pinned stock body: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(hash))
   local template_utils = radiant.mods.require('stonehearth.lib.building.template_utils')
   assert(type(template_utils) == 'table' and type(template_utils.save_building_template_screenshot) == 'function',
      'template_utils.save_building_template_screenshot missing')
   assert(type(BS._collect_custom_templates) == 'function', '_collect_custom_templates missing')
   BS._aoc_v495 = true
   BS._aoc_v495_old = old

   -- Exact replica of :858-882; the ONLY change is the captured request id.
   BS.save_building_command = function(self, session, response, no_screenshot)
      local in_cell = V495._in_cell
      if in_cell then _c.cell_saves = _c.cell_saves + 1 else _c.saves = _c.saves + 1 end
      local request_building_id = self._current_building_id
      _radiant.call_obj(self._build_service, 'save_building_command', request_building_id)
         :done(function(res)
               if not in_cell then _c.completions = _c.completions + 1 end
               local b = self._buildings:get(request_building_id)
               local moved = request_building_id ~= self._current_building_id
               if moved then
                  if in_cell then _c.cell_moved = _c.cell_moved + 1 else _c.identity_kept = _c.identity_kept + 1 end
               end

               local template = res.template
               if template then
                  _radiant.res.write_custom_building_template(res.template_id, template)
               end

               if no_screenshot or b == nil then
                  if b == nil and not in_cell then _c.building_gone = _c.building_gone + 1 end
                  self:_collect_custom_templates()
                  response:resolve({})
               else
                  template_utils.save_building_template_screenshot(b, res.template_id, function()
                        -- One bounded receipt per VM at the first REAL delivered
                        -- outcome (G-849): the selection moved while the save was in
                        -- flight and the preview of the requested building has now
                        -- been written under its own template. Cell traffic and the
                        -- no_screenshot / vanished-building branches never qualify.
                        if moved and not in_cell and _c.delivered == 0 then
                           _c.delivered = 1
                           log:always('V495 DELIVERED #1 template preview bound to the building that was saved, not the one selected at completion')
                        end
                        -- Do this explicitly so that we can get the template w/ the new image.
                        self:_collect_custom_templates()
                        response:resolve({})
                     end)
               end
            end)
         :fail(function(res)
               response:reject({})
            end)
   end
end

-- V495CELL (gate v495_cell): synthetic service and RPC through the installed replica.
local function _run_cell()
   local BS = radiant.mods.require('stonehearth.services.client.building.building_client_service')
   assert(rawget(BS, '_aoc_v495') == true, 'cell requires the fix installed')
   local fails = {}
   local function check(cond, name) if not cond then fails[#fails + 1] = name end end
   local template_utils = radiant.mods.require('stonehearth.lib.building.template_utils')
   local saved_call_obj, saved_write, saved_shot = _radiant.call_obj, _radiant.res.write_custom_building_template, template_utils.save_building_template_screenshot
   local pending = {}
   local shots, writes = {}, 0
   _radiant.call_obj = function(_, method, id)
      local p = { done_cb = nil, fail_cb = nil, id = id }
      function p:done(cb) self.done_cb = cb; return self end
      function p:fail(cb) self.fail_cb = cb; return self end
      pending[#pending + 1] = p
      return p
   end
   _radiant.res.write_custom_building_template = function() writes = writes + 1 end
   template_utils.save_building_template_screenshot = function(b, template_id, cb) shots[#shots + 1] = { building = b, template_id = template_id }; cb() end
   local s0, k0, d0 = _c.saves, _c.identity_kept, _c.delivered
   V495._in_cell = true
   local ok, err = pcall(function()
      local A, B = { name = 'A' }, { name = 'B' }
      local svc = setmetatable({ _build_service = {}, _current_building_id = 'A', _buildings = { get = function(_, id) if id == 'A' then return A elseif id == 'B' then return B end end },
                                 collected = 0 }, { __index = BS })
      svc._collect_custom_templates = function(self) self.collected = self.collected + 1 end
      local function response() local r = { resolved = 0, rejected = 0 }; r.resolve = function() r.resolved = r.resolved + 1 end; r.reject = function() r.rejected = r.rejected + 1 end; return r end
      -- Arm 1: A saved, selection moves to B before completion -> preview taken of A under A's template.
      local r1 = response()
      svc:save_building_command({}, r1, false)
      svc._current_building_id = 'B'
      pending[1].done_cb({ template = {}, template_id = 'tA' })
      check(#shots == 1 and shots[1].building == A and shots[1].template_id == 'tA' and writes == 1 and r1.resolved == 1, 'arm1: A->B under vantan -> forhandsbild av A under tA')
      -- Arm 2 (control): the stock body screenshots B under A's template.
      pending = {}; shots = {}
      svc._current_building_id = 'A'
      local r2 = response()
      BS._aoc_v495_old(svc, {}, r2, false)
      svc._current_building_id = 'B'
      pending[1].done_cb({ template = {}, template_id = 'tA' })
      check(#shots == 1 and shots[1].building == B and shots[1].template_id == 'tA', 'arm2: stockkroppen tar B:s bild under A:s mall -- defekten')
      -- Arm 3: unchanged selection -> identical to stock, resolve once.
      pending = {}; shots = {}
      svc._current_building_id = 'A'
      local r3 = response()
      svc:save_building_command({}, r3, false)
      pending[1].done_cb({ template = {}, template_id = 'tA2' })
      check(#shots == 1 and shots[1].building == A and r3.resolved == 1, 'arm3: oforandrat urval som stock')
      -- Arm 4: no_screenshot resolves without a shot.
      pending = {}; shots = {}
      local r4 = response()
      svc:save_building_command({}, r4, true)
      pending[1].done_cb({ template = {}, template_id = 'tA3' })
      check(#shots == 0 and r4.resolved == 1, 'arm4: no_screenshot -> ingen bild, resolve')
      -- Arm 5: the saved building vanished before completion -> resolve without a shot, never the new selection.
      pending = {}; shots = {}
      svc._current_building_id = 'A'
      local r5 = response()
      svc:save_building_command({}, r5, false)
      svc._buildings = { get = function(_, id) if id == 'B' then return B end end }
      svc._current_building_id = 'B'
      pending[1].done_cb({ template = {}, template_id = 'tA4' })
      check(#shots == 0 and r5.resolved == 1, 'arm5: borttagen A -> resolve utan bild, aldrig B')
      -- Arm 6: reject path unchanged.
      pending = {}
      local r6 = response()
      svc:save_building_command({}, r6, false)
      pending[1].fail_cb({})
      check(r6.rejected == 1 and r6.resolved == 0, 'arm6: reject som stock')
      -- Arm 7: two concurrent saves complete in reverse order, each with its own building.
      pending = {}; shots = {}
      svc._buildings = { get = function(_, id) if id == 'A' then return A elseif id == 'B' then return B end end }
      svc._current_building_id = 'A'; svc:save_building_command({}, response(), false)
      svc._current_building_id = 'B'; svc:save_building_command({}, response(), false)
      pending[2].done_cb({ template = {}, template_id = 'tB' })
      pending[1].done_cb({ template = {}, template_id = 'tA5' })
      check(#shots == 2 and shots[1].building == B and shots[1].template_id == 'tB' and shots[2].building == A and shots[2].template_id == 'tA5',
         'arm7: tva samtidiga saves i omvand ordning -> ratt byggnad per mall')
   end)
   V495._in_cell = false
   _radiant.call_obj = saved_call_obj
   _radiant.res.write_custom_building_template = saved_write
   template_utils.save_building_template_screenshot = saved_shot
   -- The cell's own traffic is bookkept apart from the product counters.
   check(_c.cell_saves >= 7 and _c.cell_moved >= 1 and _c.saves == s0 and _c.identity_kept == k0 and _c.delivered == d0,
      'arm0: cellens trafik bokfors i cell_saves/cell_moved; saves/identity_kept/delivered ororda')
   if not ok then fails[#fails + 1] = 'kast: ' .. tostring(err) end
   log:always('V495CELL %s arms=8%s', #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V495.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true
   if radiant.util.get_config('v495_fix', true) ~= true then
      log:always('PATCH v495_fix SKIPPED (kill switch mods.aoc.v495_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v495_fix SKIPPED err=%s', tostring(err))
      return
   end
   log:always('PATCH v495_fix INSTALLED (template save completion keeps the requested building identity)')
   pcall(function() require('lib.perf_counters').register('v495', _c) end)
   local want_cell = radiant.util.get_config('v495_cell', false)
   if want_cell == true or want_cell == 'true' then
      radiant.set_realtime_timer('aoc v495 cell', 20000, function()
         local okc, errc = pcall(_run_cell)
         if not okc then log:always('V495CELL FAIL err=%s', tostring(errc)) end
      end)
   end
end

return V495
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 8e5c204d
