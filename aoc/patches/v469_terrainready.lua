--[[
   V-469 (gate v469_fix, default ON; client VM only, kill switch
   mods.aoc.v469_fix=false).

   Stock ClientBuilding (components/building2/client_building.lua): when the
   root entity does not exist yet, client_activate (:43-44) arms a global
   one-shot `radiant:client:terrain_ready` listener in _wait_for_terrain
   (:99-104) whose callback clears the field and places
   `_building_active_entity`. destroy (:67-97) destroys and nils the active
   entity and every other trace/listener but NOT `_terrain_listener`; a
   building destroyed before terrain_ready therefore leaves one live handle
   per owner, and its late callback reaches native placement with nil
   (Codex's stock-red cell: tools/tests/v469_stock_terrain_ready.test.lua).

   Form (Codex candidate seam, all-or-none): exact replica of :99-104 whose
   callback clears the field only if it still owns this handle and snapshots
   the active entity right before placement (no-op when teardown already
   won), and a destroy wrapper that destroys and identity-clears exactly the
   owned one-shot before delegating stock destroy exactly once. A handle
   whose destroy raised is still registered: it is kept as a debt, retried at
   the next building destroy and forgotten only when a retry succeeds or the
   engine delivers it (delivery retires a one-shot). Client VM only; no
   MPGate (no session-server surface on the client, purely local lifecycle).
]]

local V469 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v469'))
local _installed = false
local _c = { waits = 0, placed = 0, late_noop = 0, destroy_retired = 0, destroy_failed = 0, destroys = 0, err = 0,
             debt_retired = 0 }
V469.counters = _c
V469._cell_active = false   -- set by the harness cell: its traffic does not spend the receipts
local _receipt = {}         -- receipt kind -> true once printed
local _debt = {}            -- [handle] = true: one-shots whose destroy raised (still registered)

function V469.debt()
   local n = 0
   for _ in pairs(_debt) do n = n + 1 end
   return n
end

local function _retry_debt()
   for h in pairs(_debt) do
      if pcall(function() h:destroy() end) then
         _debt[h] = nil
         _c.debt_retired = _c.debt_retired + 1
      end
   end
end

local function _deliver(kind, text)
   if V469._cell_active or _receipt[kind] then
      return
   end
   _receipt[kind] = true
   log:always(text)
end

local function _pin(C, name, lo, hi)
   local fn = C[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(d.short_src:find('client_building', 1, true) and d.linedefined == lo and d.lastlinedefined == hi,
      name .. ' drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   return fn
end

local function _install()
   local CB = radiant.mods.require('stonehearth.components.building2.client_building')
   assert(type(CB) == 'table', 'ClientBuilding missing')
   assert(rawget(CB, '_aoc_v469') == nil, 'already patched')
   local Point3 = _radiant.csg.Point3
   -- unclasslib composition: wrap the slot the class actually exposes.
   local dname = (type(rawget(CB, '__user_destroy')) == 'function') and '__user_destroy' or 'destroy'
   local old_wait = _pin(CB, '_wait_for_terrain', 99, 104)
   local old_destroy = _pin(CB, dname, 67, 97)
   CB._aoc_v469 = true
   CB._aoc_v469_old = { wait = old_wait, destroy = old_destroy, slot = dname }

   -- Exact replica of :99-104 with the owned-handle and live-entity guards.
   CB._wait_for_terrain = function(self)
      _c.waits = _c.waits + 1
      local handle
      handle = radiant.events.listen_once(radiant, 'radiant:client:terrain_ready', function()
            if handle ~= nil then
               _debt[handle] = nil   -- delivered: the engine has retired this one-shot
            end
            if self._terrain_listener == handle then
               self._terrain_listener = nil
            end
            local entity = self._building_active_entity
            if entity then
               _c.placed = _c.placed + 1
               radiant.terrain.place_entity_at_exact_location(entity, Point3.zero)
            else
               -- Teardown already won: stock would have placed nil here.
               _c.late_noop = _c.late_noop + 1
               _deliver('late', 'V469 DELIVERED #1 late terrain_ready after building destroy retired without placing nil (stock raised here)')
            end
         end)
      self._terrain_listener = handle
   end

   -- Destroy the owned one-shot first, then stock destroy exactly once.
   CB[dname] = function(self, ...)
      _c.destroys = _c.destroys + 1
      if next(_debt) ~= nil then
         _retry_debt()
      end
      local h = self._terrain_listener
      if h then
         local ok = pcall(function() h:destroy() end)
         if ok then
            _c.destroy_retired = _c.destroy_retired + 1
            _deliver('retire', 'V469 DELIVERED #1 pending terrain_ready one-shot retired before the building destroy (stock left it live)')
         else
            -- Not released: the callback finds no entity and does nothing; the handle is owed a retry.
            _c.destroy_failed = _c.destroy_failed + 1
            _debt[h] = true
         end
         if self._terrain_listener == h then
            self._terrain_listener = nil
         end
      end
      return old_destroy(self, ...)
   end
end

-- V469CELL (gate v469_cell): synthetic buildings through the installed
-- replica with fake one-shots and a fake placement. The real-path cell is
-- tools/cells/v469real.ps1 (a server-made building, its client component).
local function _run_cell()
   local CB = radiant.mods.require('stonehearth.components.building2.client_building')
   assert(rawget(CB, '_aoc_v469') == true, 'cell requires the fix installed')
   local fails = {}
   local function check(cond, name) if not cond then fails[#fails + 1] = name end end
   local saved_listen, saved_place, saved_destroy_entity = radiant.events.listen_once, radiant.terrain.place_entity_at_exact_location, radiant.entities.destroy_entity
   local handles, placements = {}, 0
   radiant.events.listen_once = function(source, event, cb)
      local h = { event = event, cb = cb, destroyed = false, fired = false }
      function h:destroy() if self.fail then error('injected', 0) end; self.destroyed = true end
      function h:fire() if self.destroyed or self.fired then return false end; self.fired = true; return pcall(self.cb) end
      handles[#handles + 1] = h
      return h
   end
   radiant.terrain.place_entity_at_exact_location = function(entity) assert(entity ~= nil, 'nil placement'); placements = placements + 1 end
   radiant.entities.destroy_entity = function(e) e.destroyed = true end
   local slot = CB._aoc_v469_old.slot
   local function mk()
      return setmetatable({ _building_active_entity = { destroyed = false }, _widgets = {} }, { __index = CB })
   end
   local was_active = V469._cell_active
   V469._cell_active = true
   local ok, err = pcall(function()
      -- Arm 1: healthy order -- terrain_ready places once, clears its field, destroy finds nothing.
      local a = mk(); a:_wait_for_terrain(); local ha = a._terrain_listener
      check(select(1, ha:fire()) and placements == 1 and a._terrain_listener == nil, 'arm1: normal placering en gang, faltet rensat')
      local retired0 = _c.destroy_retired
      a[slot](a)
      check(a._building_active_entity == nil and _c.destroy_retired == retired0, 'arm1b: stock destroy nadd, inget handle att riva')
      -- Arm 2: destroy before ready -> handle destroyed and cleared, late delivery inert, no placement.
      local b = mk(); b:_wait_for_terrain(); local hb = b._terrain_listener
      b[slot](b)
      check(hb.destroyed and b._terrain_listener == nil and b._building_active_entity == nil, 'arm2a: destroy-first river och rensar det agda handlet')
      local fired = hb:fire()
      check(fired == false and placements == 1, 'arm2b: sen leverans inert, ingen placering')
      -- Arm 3: already queued callback runs after destroy -> no-op, no nil placement.
      local okq = pcall(hb.cb)
      check(okq and placements == 1, 'arm3: koad callback efter destroy ar sakert no-op')
      -- Arm 4: injected handle-destroy fault -> stock destroy still delegated, field cleared, late delivery safe.
      local c = mk(); c:_wait_for_terrain(); local hc = c._terrain_listener; hc.fail = true
      local okd = pcall(function() c[slot](c) end)
      check(okd and c._terrain_listener == nil and c._building_active_entity == nil, 'arm4a: destroy-fel blockerar inte stock destroy')
      local okf = select(1, hc:fire())
      check(okf and placements == 1, 'arm4b: overlevande handle levererar sakert utan placering')
      -- Arm 5: double destroy inert.
      local okdd = pcall(function() c[slot](c) end)
      check(okdd and c._terrain_listener == nil, 'arm5: dubbel destroy inert')
      -- Arm 6: N=50 destroy-first -> zero live handles, zero callback entries.
      local live, entered = 0, 0
      for i = 1, 50 do
         local d = mk(); d:_wait_for_terrain(); local hd = d._terrain_listener; d[slot](d)
         if not hd.destroyed then live = live + 1 end
         if hd:fire() then entered = entered + 1 end
      end
      check(live == 0 and entered == 0 and placements == 1, 'arm6: N=50 destroy-first -> noll levande handles, noll placeringar')
      -- Arm 7 (control): the stock wait+destroy pair leaves the handle live and places nil.
      local e = mk()
      CB._aoc_v469_old.wait(e)
      local he = e._terrain_listener
      CB._aoc_v469_old.destroy(e)
      local okc, errc = he:fire()
      check(not he.destroyed and not okc and tostring(errc):find('nil placement', 1, true) ~= nil, 'arm7: stockparet lamnar handlet levande och placerar nil -- defekten')
   end)
   V469._cell_active = was_active
   radiant.events.listen_once = saved_listen
   radiant.terrain.place_entity_at_exact_location = saved_place
   radiant.entities.destroy_entity = saved_destroy_entity
   if not ok then fails[#fails + 1] = 'kast: ' .. tostring(err) end
   log:always('V469CELL %s arms=7%s', #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V469.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true
   if radiant.util.get_config('v469_fix', true) ~= true then
      log:always('PATCH v469_fix SKIPPED (kill switch mods.aoc.v469_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v469_fix SKIPPED err=%s', tostring(err))
      return
   end
   log:always('PATCH v469_fix INSTALLED (ClientBuilding retires its terrain_ready one-shot on destroy; late delivery no-ops without an entity)')
   pcall(function() require('lib.perf_counters').register('v469', _c) end)
   local want_cell = radiant.util.get_config('v469_cell', false)
   if want_cell == true or want_cell == 'true' then
      radiant.set_realtime_timer('aoc v469 cell', 20000, function()
         local okc, errc = pcall(_run_cell)
         if not okc then log:always('V469CELL FAIL err=%s', tostring(errc)) end
      end)
   end
end

return V469
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ada5d768
