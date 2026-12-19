--[[
   V-1247 (v1247_fix, default on): the readable message names mods with hyphens and tells an installed mod that
   lacks the item from a missing mod. See _ns_class/_installed_text.
   V-348 v4 (per Codex testplansoverride 2026-08-21): reentrance-safe
   context STACK around the ORIGINAL load_template_as_temp; the
   TempBuilding component is captured via body-locked set_template_id
   (temp_building.lua:47-49, called at template_utils.lua:423) and the
   current fixture URI via module-level
   fixture_utils.get_cutter_from_uri (:157-170) -- the exact
   FixtureData path. Recovery triggers ONLY for:
     (a) the direct native missing-alias error shape, or
     (b) the line-pinned fixture_utils.lua:159 follow-error
         ("attempt to index local 'json'") WHEN the captured URI also
         fails a silent resource probe (load_json returns nil/throws).
   Legacy loads (module-level load_legacy_template_as_temp marks the
   frame) and every foreign error go STOCK: rethrow unchanged, zero
   cleanup. Recovery cleanup: unregister every registered data
   (continue past individual faults), clear the component's _data,
   destroy the root entity (children cascade); next_bid is NOT rolled
   back. Then throw the readable localized mod+alias error.
   V-1628 (v1628_fix, default on; install_game): the same guard on the game's own template_utils and fixture_utils
   for a game without ACE (ACE overrides both files, so ACE's lines are not there): cutter 151-164, the follow-error at
   fixture_utils.lua:153, the header at template_utils.lua:405 (field error cb3d1344, five reports from one install).
   Gate template_dep_guard, default ON since 2026-09-12 (G-931 GO after the batch179/179b real Workshop
   template legs); kill switch mods.aoc.template_dep_guard=false.
]]

local V348 = {}

local _installed = false
local _c = { loads = 0, friendly_alias = 0, friendly_probe = 0,
             foreign_rethrow = 0, legacy_stock = 0,
             datas_unregistered = 0, entity_destroyed = 0,
             cleanup_errors = 0, no_component = 0, delivered = 0,
             -- G-932: a recovery whose own cleanup faulted or had nothing to clean never books the receipt;
             -- the synthetic _run_cell books cell_recoveries instead.
             unconfirmed_recovery = 0, cell_recoveries = 0 }
V348.counters = _c
V348._cell_active = false

-- The files a guard is installed on. ace: ACE's own building library (template_dep_guard); game: the game's files in
-- a game without ACE (V-1628), whose lines differ.
V348.TARGETS = {
   ace = { tu = 'stonehearth_ace.lib.building.template_utils', fu = 'stonehearth_ace.lib.building.fixture_utils',
           cutter = { 157, 170 }, follow = 'fixture_utils.lua:159', header = 'template_utils.lua:408', receipt = 'V348' },
   game = { tu = 'stonehearth.lib.building.template_utils', fu = 'stonehearth.lib.building.fixture_utils',
            cutter = { 151, 164 }, follow = 'fixture_utils.lua:153', header = 'template_utils.lua:405', receipt = 'V1628',
            precheck = true },
}
-- V-1628: the game's fixture_utils loads a fixture's JSON with the engine's error report (fixture_utils.lua:16), which
-- shows the player a native "has no alias named" window before the :153 error; ACE's loads silently. So on the game's
-- files a guarded load asks first, silently, and a fixture whose JSON does not load ends the load with this mark.
V348.MISSING_MARK = 'AOC V-1628 missing fixture: '
V348._target = V348.TARGETS.ace

-- Reentrance-safe context stack; one frame per in-flight modern load.
local _stack = {}
local function _top() return _stack[#_stack] end

-- V-1247 (switch v1247_fix, set at install): Workshop mod names may contain hyphens (yangz-yings), which the old
-- class [%w_] did not match, so the message said 'unknown mod'; and a mod that IS installed but lacks the item (another
-- version of it) was called "not installed".
V348._v1247 = false

local function _ns_class()
   return V348._v1247 and '[%w_%-]+' or '[%w_]+'
end

-- The installed version of the mod lacks the item: true only when the mod list names the namespace.
local function _installed_text(ns, item)
   if not V348._v1247 or V348._dep.mod_installed(ns) ~= true then
      return nil
   end
   return string.format(
      "This building template needs '%s', which the installed mod '%s' does not have (the template was probably "
      .. "made with another version of the mod). Update the mod, or use another template.",
      item, ns)
end

function V348._friendly_from(err)
   local s = tostring(err or '')
   local ns, alias = s:match("'(" .. _ns_class() .. ")' has no alias named '([^']+)'")
   if not ns then
      return nil
   end
   local installed = _installed_text(ns, ns .. ':' .. alias)
   if installed then
      return installed
   end
   -- English since 0.96.9: players of every language saw the Swedish text (voluntary diagnostics 2026-11-13)
   return string.format(
      "This building template needs the mod '%s' (it uses '%s:%s'), which is not installed. "
      .. "Subscribe to the mod the template needs, or use another template.",
      ns, ns, alias)
end

function V348._friendly_from_uri(uri)
   local s = tostring(uri or '')
   local ns = s:match('^/?(' .. _ns_class() .. ')[:/]')
   if not ns then
      ns = 'unknown mod'
   else
      local installed = _installed_text(ns, s)
      if installed then
         return installed
      end
   end
   return string.format(
      "This building template needs the mod '%s' (its item '%s' could not be loaded), which is not installed. "
      .. "Subscribe to the mod the template needs, or use another template.",
      ns, s)
end

-- Dep seam for the cell.
V348._dep = {
   remove_data = function(data) stonehearth.building:remove_data(data) end,
   destroy_entity = function(e) radiant.entities.destroy_entity(e) end,
   -- G-365: exact silent probe form -- no error logging, no throw.
   probe_json = function(uri)
      local ok, res = pcall(radiant.resources.load_json, uri, true, false)
      return ok and res or nil
   end,
   -- V-1247: true when the host's mod list names the namespace, false when it does not, nil when unreadable.
   mod_installed = function(ns)
      local ok, mods = pcall(function() return radiant.resources.get_mod_list() end)
      if not ok or type(mods) ~= 'table' then
         return nil
      end
      for k, v in pairs(mods) do
         if v == ns or (type(v) ~= 'string' and k == ns) then
            return true
         end
      end
      return false
   end,
}

-- Lua 5.1 pack with explicit n so nil inside a multireturn survives
-- (G-365: '{ pcall(...) }' truncates at embedded nil).
local function _pack(...)
   return { n = select('#', ...), ... }
end

-- Classify a failure against the captured frame. Returns friendly text
-- or nil (nil = foreign/legacy -> stock).
function V348._classify(err, frame)
   if frame and frame.legacy then
      return nil
   end
   local direct = V348._friendly_from(err)
   if direct then
      return direct
   end
   local s = tostring(err or '')
   if frame and frame.fixture_uri and s:sub(1, #V348.MISSING_MARK) == V348.MISSING_MARK then
      return V348._friendly_from_uri(frame.fixture_uri)
   end
   -- Third live-proven shape (2026-08-21 07:2x): the template DATA
   -- itself failed to load -- template_utils.lua:408 indexes .header
   -- on nil. Happens BEFORE entity creation, so cleanup is a no-op,
   -- but the raw popup is just as unreadable.
   if s:find(V348._target.header, 1, true)
         and s:find("attempt to index field 'header'", 1, true) then
      return "This building template could not be loaded (its file or id is missing or broken). "
         .. "Check that the template pack is installed, or remove the template."
   end
   if s:find(V348._target.follow, 1, true)
         and s:find("attempt to index local 'json'", 1, true)
         and frame and frame.fixture_uri then
      -- Follow-error shape: confirm the captured URI is a real silent
      -- resource miss before recovering.
      if V348._dep.probe_json(frame.fixture_uri) == nil then
         return V348._friendly_from_uri(frame.fixture_uri)
      end
   end
   return nil
end

-- Returns this frame's own result: confirmed (every registered data unregistered and the entity destroyed
-- without a fault), plus the local counts. Faults are still counted and never retried (G-932).
function V348._cleanup(frame)
   local tb = frame and frame.tb
   if tb == nil then
      _c.no_component = _c.no_component + 1
      return false, 0, 0
   end
   local removed, destroyed, faults = 0, 0, 0
   for _, data in pairs(tb._data or {}) do
      local okR = pcall(V348._dep.remove_data, data)
      if okR then
         _c.datas_unregistered = _c.datas_unregistered + 1
         removed = removed + 1
      else
         _c.cleanup_errors = _c.cleanup_errors + 1
         faults = faults + 1
      end
   end
   tb._data = {}
   if tb._entity then
      local okD = pcall(V348._dep.destroy_entity, tb._entity)
      if okD then
         _c.entity_destroyed = _c.entity_destroyed + 1
         destroyed = 1
      else
         _c.cleanup_errors = _c.cleanup_errors + 1
         faults = faults + 1
      end
   end
   return faults == 0, removed, destroyed
end

-- The guarded load body, driven with an injected orig by the cell.
function V348._guarded_load(orig, template_id, base_id)
   _c.loads = _c.loads + 1
   _stack[#_stack + 1] = { tb = nil, fixture_uri = nil, legacy = false }
   local rets = _pack(pcall(orig, template_id, base_id))
   local frame = _stack[#_stack]
   _stack[#_stack] = nil
   if rets[1] then
      return unpack(rets, 2, rets.n)
   end
   local friendly = V348._classify(rets[2], frame)
   if not friendly then
      if frame.legacy then
         _c.legacy_stock = _c.legacy_stock + 1
      else
         _c.foreign_rethrow = _c.foreign_rethrow + 1
      end
      error(rets[2], 0)
   end
   if V348._friendly_from(rets[2]) then
      _c.friendly_alias = _c.friendly_alias + 1
   else
      _c.friendly_probe = _c.friendly_probe + 1
   end
   -- The receipt books only a CONFIRMED recovery of this frame (its own cleanup clean and something actually
   -- cleaned); a fault, a missing component or the synthetic cell never consumes it (G-932).
   local clean_ok, removed, destroyed = V348._cleanup(frame)
   if clean_ok and (removed > 0 or destroyed == 1) then
      if V348._cell_active then
         _c.cell_recoveries = _c.cell_recoveries + 1
      elseif _c.delivered == 0 then
         _c.delivered = 1
         local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v348'))
         log:always(V348._target.receipt .. ' DELIVERED #1 a building template referencing a missing mod was cleaned up (%d data unregistered, entity destroyed=%d) and reported readably instead of the shipped raw exception', removed, destroyed)
      end
   else
      _c.unconfirmed_recovery = _c.unconfirmed_recovery + 1
   end
   error(friendly, 0)
end

-- Cell-only frame access.
function V348._test_frame()
   return _top()
end

local function _install(target)
   target = target or V348.TARGETS.ace
   local TU = radiant.mods.require(target.tu)
   assert(type(TU) == 'table', 'template_utils saknas')
   assert(rawget(TU, '_sperf_v348') == nil, 'already patched')
   assert(type(TU.load_template_as_temp) == 'function', 'load_template_as_temp saknas')
   assert(type(TU.load_legacy_template_as_temp) == 'function', 'load_legacy_template_as_temp saknas')

   local TB = radiant.mods.require('stonehearth.components.building2.temp_building')
   assert(type(TB) == 'table', 'TempBuilding saknas')
   assert(rawget(TB, '_sperf_v348') == nil, 'TempBuilding already patched')
   local sti = TB.set_template_id
   assert(type(sti) == 'function', 'set_template_id saknas')
   local ds = debug.getinfo(sti, 'S')
   assert(ds.short_src:find('temp_building', 1, true)
      and ds.linedefined == 47 and ds.lastlinedefined == 49,
      'set_template_id moved/wrapped: ' .. tostring(ds.short_src)
      .. '@' .. tostring(ds.linedefined) .. '-' .. tostring(ds.lastlinedefined))

   local FU = radiant.mods.require(target.fu)
   assert(type(FU) == 'table', 'fixture_utils saknas')
   local gcu = FU.get_cutter_from_uri
   assert(type(gcu) == 'function', 'get_cutter_from_uri saknas')
   local dg = debug.getinfo(gcu, 'S')
   assert(dg.short_src:find('fixture_utils', 1, true)
      and dg.linedefined == target.cutter[1] and dg.lastlinedefined == target.cutter[2],
      'get_cutter_from_uri moved/wrapped: ' .. tostring(dg.short_src)
      .. '@' .. tostring(dg.linedefined) .. '-' .. tostring(dg.lastlinedefined))

   assert(type(stonehearth.building) == 'table'
      and type(stonehearth.building.remove_data) == 'function',
      'building service saknas')

   TU._sperf_v348 = true
   TB._sperf_v348 = true
   V348._target = target

   -- Frame captures: exact stock calls, bookkeeping only when a modern
   -- load frame is in flight (empty stack = other flows, untouched).
   TB.set_template_id = function(self, tid)
      local f = _top()
      if f then f.tb = self end
      return sti(self, tid)
   end
   FU.get_cutter_from_uri = function(uri, rotation)
      local f = _top()
      if f then
         f.fixture_uri = uri
         if target.precheck and not f.legacy and V348._dep.probe_json(uri) == nil then
            _c.prechecked = (_c.prechecked or 0) + 1
            error(V348.MISSING_MARK .. tostring(uri), 0)
         end
      end
      return gcu(uri, rotation)
   end
   local legacy = TU.load_legacy_template_as_temp
   TU.load_legacy_template_as_temp = function(...)
      local f = _top()
      if f then f.legacy = true end
      return legacy(...)
   end

   local orig = TU.load_template_as_temp
   TU.load_template_as_temp = function(template_id, base_id)
      return V348._guarded_load(orig, template_id, base_id)
   end
end

--[[
   V348CELL v4 (gate template_dep_guard_cell): classification + cleanup
   arms via injected origs and the dep seam. Arms:
     1-4  translator: brush-live-text, fixture-live-text, foreign, nil
     5    success multireturn passthrough
     6    direct-alias site failure: full cleanup + friendly throw
     7    :159-follow failure + confirming probe: cleanup + URI-friendly
     8    :159-follow failure but probe SUCCEEDS: foreign rethrow,
          zero cleanup (the tightened G-363/override classification)
     9    legacy frame: stock rethrow, zero cleanup
     10   cleanup fail-closed: throwing remove_data booked, entity
          still destroyed
]]
local function _run_cell(log)
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   local savedR, savedD, savedP = V348._dep.remove_data, V348._dep.destroy_entity, V348._dep.probe_json
   local savedM = V348._dep.mod_installed
   V348._dep.mod_installed = function() return false end   -- the arms test the missing-mod text whatever is installed
   V348._cell_active = true   -- synthetic recoveries book cell_recoveries, never the receipt (G-932)
   local ok, err = pcall(function()
      local brush = "std::exception: ''cm' has no alias named 'build:brushes:pattern:wood_blended_diagonal' in the manifest.'"
      local fixture = "c++ exception: 'archipelago_biome' has no alias named 'decoration:fisher_sign' in the manifest."
      local follow = "stonehearth_ace/lib/building/fixture_utils.lua:159: attempt to index local 'json' (a nil value)"

      check(tostring(V348._friendly_from(brush)):find("the mod 'cm'", 1, true) ~= nil, 'arm1 brush oversatts')
      check(tostring(V348._friendly_from(fixture)):find("the mod 'archipelago_biome'", 1, true) ~= nil, 'arm2 fixture oversatts')
      check(V348._friendly_from('unrelated') == nil, 'arm3 foreign oversatts inte')
      check(V348._friendly_from(nil) == nil, 'arm4 nil oversatts inte')
      local hdr = "stonehearth_ace/lib/building/template_utils.lua:408: attempt to index field 'header' (a nil value)"
      check(tostring(V348._classify(hdr, { legacy = false })):find('could not be loaded', 1, true) ~= nil,
         'arm4b headerformen oversatts')
      check(V348._classify(hdr, { legacy = true }) == nil, 'arm4c legacy blockerar aven headerformen')

      local a, b = V348._guarded_load(function() return 'byggnad', true end, 't', 1)
      check(a == 'byggnad' and b == true, 'arm5 success multireturn')

      -- arm5b (G-365): nil INSIDE a success multireturn must survive.
      local n1, n2, n3 = V348._guarded_load(function() return nil, false, 'svans' end, 't5b', 2)
      check(n1 == nil and n2 == false and n3 == 'svans', 'arm5b nil i multireturn overlever')

      -- arm5c (G-365): nested/reentrant load -- inner frame must not
      -- corrupt the outer frame's context.
      local nestedOk = V348._guarded_load(function()
         local inner = V348._guarded_load(function() return 'inre' end, 'tin', 3)
         local f = V348._test_frame()
         return inner == 'inre' and f ~= nil and f.tb == nil
      end, 't5c', 4)
      check(nestedOk == true, 'arm5c nested load fail-safe')

      local removed, destroyed = {}, {}
      V348._dep.remove_data = function(d) removed[#removed + 1] = d end
      V348._dep.destroy_entity = function(e) destroyed[#destroyed + 1] = e end

      -- arm6: direct alias failure with captured component.
      local tb1 = { _data = { x = { bid = 1 }, y = { bid = 2 } }, _entity = { id = 99 } }
      local ok6, e6 = pcall(V348._guarded_load, function()
         V348._test_frame().tb = tb1
         error(fixture, 0)
      end, 't6', 5)
      check(ok6 == false and tostring(e6):find('archipelago_biome', 1, true) ~= nil, 'arm6 friendly')
      check(#removed == 2 and next(tb1._data) == nil and #destroyed == 1, 'arm6 full cleanup')

      -- arm7: follow-error + probe confirms miss.
      V348._dep.probe_json = function(uri) return nil end
      local tb2 = { _data = { x = { bid = 3 } }, _entity = { id = 7 } }
      local ok7, e7 = pcall(V348._guarded_load, function()
         local f = V348._test_frame()
         f.tb = tb2
         f.fixture_uri = 'cm:build:fixtures:fancy_door'
         error(follow, 0)
      end, 't7', 6)
      check(ok7 == false and tostring(e7):find("the mod 'cm'", 1, true) ~= nil
         and tostring(e7):find('fancy_door', 1, true) ~= nil, 'arm7 URI-friendly')
      check(#destroyed == 2, 'arm7 cleanup korde')

      -- arm8: follow-error but probe SUCCEEDS -> foreign, zero cleanup.
      V348._dep.probe_json = function(uri) return { ok = true } end
      local d0 = #destroyed
      local tb3 = { _data = { x = { bid = 4 } }, _entity = { id = 8 } }
      local ok8, e8 = pcall(V348._guarded_load, function()
         local f = V348._test_frame()
         f.tb = tb3
         f.fixture_uri = 'stonehearth:portals:wooden_door'
         error(follow, 0)
      end, 't8', 7)
      check(ok8 == false and tostring(e8) == follow, 'arm8 foreign rethrow oforandrad')
      check(#destroyed == d0 and next(tb3._data) ~= nil, 'arm8 noll cleanup')

      -- arm9: legacy frame -> stock rethrow, zero cleanup.
      local tb4 = { _data = { x = { bid = 5 } }, _entity = { id = 9 } }
      local ok9, e9 = pcall(V348._guarded_load, function()
         local f = V348._test_frame()
         f.tb = tb4
         f.legacy = true
         error(fixture, 0)
      end, 't9', 8)
      check(ok9 == false and tostring(e9) == fixture, 'arm9 legacy stock')
      check(#destroyed == d0 and next(tb4._data) ~= nil, 'arm9 noll cleanup')

      -- arm10: cleanup fail-closed and reported as unconfirmed.
      local ce0 = V348.counters.cleanup_errors
      V348._dep.remove_data = function() error('boom') end
      local ok10, removed10, destroyed10 = V348._cleanup({ tb = { _data = { x = { bid = 6 } }, _entity = { id = 10 } } })
      check(V348.counters.cleanup_errors == ce0 + 1, 'arm10 kast bokfort')
      check(#destroyed == d0 + 1, 'arm10 entity destroyad trots kast')
      check(ok10 == false and removed10 == 0 and destroyed10 == 1, 'arm10 ramens eget resultat ar obekraftat')
      -- arm11 (G-932): a recovery whose cleanup faulted books no receipt.
      V348._dep.destroy_entity = function() error('boom') end
      local ur0, cr0 = V348.counters.unconfirmed_recovery, V348.counters.cell_recoveries
      local ok11, e11 = pcall(V348._guarded_load, function()
         V348._test_frame().tb = { _data = { x = { bid = 7 } }, _entity = { id = 11 } }
         error(fixture, 0)
      end, 't11', 9)
      check(ok11 == false and tostring(e11):find('archipelago_biome', 1, true) ~= nil, 'arm11 friendly trots trasig cleanup')
      check(V348.counters.unconfirmed_recovery == ur0 + 1 and V348.counters.cell_recoveries == cr0, 'arm11 ingen kvittobokning')
      -- arm12 (G-932): a clean recovery inside the synthetic cell books cell provenance, never the receipt.
      V348._dep.remove_data = function(d) removed[#removed + 1] = d end
      V348._dep.destroy_entity = function(e) destroyed[#destroyed + 1] = e end
      local ok12 = pcall(V348._guarded_load, function()
         V348._test_frame().tb = { _data = { x = { bid = 8 } }, _entity = { id = 12 } }
         error(fixture, 0)
      end, 't12', 10)
      check(ok12 == false and V348.counters.cell_recoveries == cr0 + 1 and V348.counters.unconfirmed_recovery == ur0 + 1, 'arm12 cellprovenans, inget kvitto')
   end)
   V348._dep.remove_data, V348._dep.destroy_entity, V348._dep.probe_json = savedR, savedD, savedP
   V348._dep.mod_installed = savedM
   V348._cell_active = false
   if not ok then error(err) end
   log:always('V348CELL %s legs=29%s',
      #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V348.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v348'))

   if radiant.util.get_config('template_dep_guard', true) == false then
      log:always('PATCH template_dep_guard SKIPPED (kill switch mods.aoc.template_dep_guard=false)')
   else
      local ok, err = pcall(_install)
      log:always('PATCH template_dep_guard %s%s',
         ok and 'INSTALLED (contextstack dual-site missing-mod cleanup + readable error)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
      if ok then
         pcall(function()
            local PC = require 'lib.perf_counters'
            PC.register('v348', _c)
         end)
         if radiant.util.get_config('v1247_fix', true) == false then
            log:always('PATCH v1247_fix SKIPPED (kill switch mods.aoc.v1247_fix=false)')
         else
            V348._v1247 = true
            log:always('PATCH v1247_fix INSTALLED (template messages name hyphenated mods and tell an installed mod without the item from a missing mod)')
         end
      end
   end

   if radiant.util.get_config('template_dep_guard_cell', false) == true then
      local okc, errc = pcall(_run_cell, log)
      if not okc then
         log:always('V348CELL FAIL err=%s', tostring(errc))
      end
   end
end

-- V-1628: the guard on the game's own files, called from the client's path for a game without ACE (after V-520's
-- client half, as the ACE path installs it after V-520 too).
local _game_installed = false
function V348.install_game(ctx)
   if _game_installed or ctx ~= 'client' then return end
   _game_installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v348'))
   if radiant.util.get_config('v1628_fix', true) == false then
      log:always('PATCH v1628_fix SKIPPED (kill switch mods.aoc.v1628_fix=false)')
      return
   end
   local ok, err = pcall(_install, V348.TARGETS.game)
   log:always('PATCH v1628_fix %s', ok and 'INSTALLED (a building template that names a missing fixture is cleaned up and reported readably, on the game\'s own files)'
      or ('SKIPPED err=' .. tostring(err)))
   if ok then
      V348._v1247 = radiant.util.get_config('v1247_fix', true) ~= false
      pcall(function() require('lib.perf_counters').register('v348', _c) end)
   end
end

return V348
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 96707ceb
