--[[
   V-570 (P16 blue; default on since its fix/control cells (C720), kill switch mods.aoc.v570_fix=false; SP only via
   lib.mp_gate): ACE's food and drink container filters repeat the catalog eligibility check of their inner canonical
   filter. The four consumers (get_food_from_container.lua:16-26, get_food_container_from_storage.lua:15-25,
   get_drink_from_container.lua:21-34, get_drink_container_from_storage.lua:18-28) call EatingLib.is_edible /
   DrinkingLib.is_drinkable, apply their owner rule, then call the inner filter, whose canonical body
   (ace_eating_lib.lua:110-120, drinking_lib.lua:106-111) runs the same catalog lookup again. Contract:
   research/BLUE20_NEXT_CPU_2026-09-11.json#supplement.v570.

   Producers. EatingLib.make_food_filter and DrinkingLib.make_drink_filter are exact replicas: they mint the canonical
   closure, call the live filter_from_key chain once and certify the RETURNED function only when it is the closure
   just minted and the library helper is still the install-time canonical one. The minted food closure keeps the
   original's live lookup of is_edible on ACE's private monkey-patch table (G-1062 SOURCE_STOP: a captured helper
   missed a later replacement there); a food certificate is valid only while that private table and the mixed
   library both hold the certified helper. A pre-existing, foreign or
   uncertified cached closure is returned unchanged and never certified later. Certificates sit in a weak-key map and
   hold only the kind, library, helper and captured intolerance, never their key.

   Consumers. The four base-action start_thinking bodies are exact replicas whose container closure keeps the first
   eligibility check and the owner rule in their original order. Only at the final inner call, a valid certificate
   replaces the call: food -> true; drink -> the captured intolerance predicate (drinking_lib.lua:28-34). The
   certificate is valid only when the helper the consumer just ran is the certified one and the live catalog getter
   and owner getter are the install-time ones, for a native (userdata) item, outside MP. Everything else calls the
   inner filter exactly as the original does. The replaced start_thinking only ever mints the replica closure; a
   cached closure of either form is returned as the registry holds it.

   Admission (fail-closed, stock kept): ACE 0.9.6.22; both makers and both helpers, the four start_thinking and
   compose_utility bodies, CatalogService:get_catalog_data and radiant.entities.get_player_id at their pinned spans
   and compiled-body hashes; no instance override of the catalog getter. Published through lib.txn_install.

   Receipt: one bounded `V570 DELIVERED #1` the first time a container closure minted by a non-cell start_thinking
   skips the inner call. Closures minted while V570._cell_active is set book cell_residual instead.
]]

local MPGate = require 'lib.mp_gate'
local TXN = require 'lib.txn_install'

local V570 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v570f'))
local _installed = false
local _c = { certified = 0, uncertified = 0, outer_minted = 0, outer_cached = 0, residual = 0, cell_residual = 0,
             full = 0, drift = 0, foreign_item = 0, delegated_mp = 0, delivered = 0, receipt_err = 0 }
V570.counters = _c
V570._cell_active = false

local ACE_VERSION_LOCK = '0.9.6.22/0.9.6.22b'   -- lib/ace_version.lua decides
local FOOD_KEY = 'any food! it\'s actually all the same filter!'
local EAT = { 'stonehearth_ace/monkey_patches/ace_eating_lib.lua' }
local DRINK = { 'stonehearth_ace/ai/lib/drinking_lib.lua' }
local PINS = {
   make_food_filter = { EAT, 110, 120, 'be3d97ca:449' },
   is_edible = { EAT, 22, 31, '31993374:328' },
   make_drink_filter = { DRINK, 106, 111, 'f2911d2e:537' },
   is_drinkable = { DRINK, 20, 35, 'ae2c31d9:543' },
   -- ACE overrides the stock catalog service file; either chunk name may carry the ACE body
   get_catalog_data = { { 'stonehearth_ace/services/server/catalog/catalog_service.lua',
                          'stonehearth/services/server/catalog/catalog_service.lua' }, 80, 82, '2a8365f3:183' },
   get_player_id = { { 'radiant/modules/entities.lua' }, 313, 315, 'ea03536c:114' },
}
local FOOD_GROUND = { 'stonehearth_ace/ai/actions/get_food_from_container.lua', 'stonehearth/ai/actions/get_food_from_container.lua' }
local FOOD_STORAGE = { 'stonehearth_ace/ai/actions/get_food_container_from_storage.lua',
                       'stonehearth/ai/actions/get_food_container_from_storage.lua' }
local DRINK_GROUND = { 'stonehearth_ace/ai/actions/drinking/get_drink_from_container.lua' }
local DRINK_STORAGE = { 'stonehearth_ace/ai/actions/drinking/get_drink_container_from_storage.lua' }
local ACTIONS = {
   { name = 'food_ground', path = 'stonehearth.ai.actions.get_food_from_container', does = 'stonehearth:get_food',
     start = { FOOD_GROUND, 28, 34, 'f2519d77:668' }, compose = { FOOD_GROUND, 36, 38, '9c2ce6c7:283' },
     ns = 'food_container_filter', kind = 'food', storage = false },
   { name = 'food_storage', path = 'stonehearth.ai.actions.get_food_container_from_storage', does = 'stonehearth:get_food',
     start = { FOOD_STORAGE, 27, 34, 'c6683778:701' }, compose = { FOOD_STORAGE, 36, 38, '6b223c1a:299' },
     ns = 'food_container_filter', kind = 'food', storage = true },
   { name = 'drink_ground', path = 'stonehearth_ace.ai.actions.drinking.get_drink_from_container', does = 'stonehearth_ace:get_drink',
     start = { DRINK_GROUND, 36, 42, '0d32f39b:672' }, compose = { DRINK_GROUND, 44, 46, '926f67ff:283' },
     ns = 'drink_container_filter', kind = 'drink', storage = false },
   { name = 'drink_storage', path = 'stonehearth_ace.ai.actions.drinking.get_drink_container_from_storage', does = 'stonehearth_ace:get_drink',
     start = { DRINK_STORAGE, 30, 37, '6e2afe6f:713' }, compose = { DRINK_STORAGE, 39, 41, '921a788f:299' },
     ns = 'drink_container_storage_filter', kind = 'drink', storage = true },
}
V570.PINS, V570.ACTIONS = PINS, ACTIONS

-- inner canonical closure -> { kind, lib, helper, intol }; weak keys, values never reference their key
local CERT = setmetatable({}, { __mode = 'k' })
V570._cert = CERT

-- Compiled body after the dump header and source name (same digest as V-617/V-618).
function V570.body_hash(fn)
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
   local file_ok = false
   for _, f in ipairs(p[1]) do
      if _ends_with_path(src, f) then file_ok = true end
   end
   if not (file_ok and d.linedefined == p[2] and d.lastlinedefined == p[3]) then
      return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
   end
   local h, why = V570.body_hash(fn)
   if h ~= p[4] then return false, 'body ' .. tostring(h or why) .. ' pinned ' .. p[4] end
   return true
end
V570._matches = _matches

local D = nil   -- install-time dependencies, set once by arm()

local function _receipt(kind)
   log:always('V570 DELIVERED #1 a %s container filter answered from its certified inner filter without repeating the catalog eligibility call (the original calls the inner filter)',
      tostring(kind))
end

local function _hit(cell, kind)
   if cell then
      _c.cell_residual = _c.cell_residual + 1
      return
   end
   _c.residual = _c.residual + 1
   if _c.delivered == 0 then
      _c.delivered = 1
      if not pcall(_receipt, kind) then _c.receipt_err = _c.receipt_err + 1 end
   end
end

-- A certificate is usable for this call only when the helper the consumer just ran is the certified one, the
-- catalog and owner getters are still the install-time ones and, for food, ACE's private monkey-patch table still
-- holds the certified helper (the canonical closure looks it up there on every call), for a native entity.
local function _usable(cert, kind, ran_helper, item)
   if cert == nil or cert.kind ~= kind then return false end
   if not (rawequal(ran_helper, cert.helper) and rawequal(stonehearth.catalog.get_catalog_data, D.catalog_fn)
           and rawequal(radiant.entities.get_player_id, D.owner_fn)
           and (kind ~= 'food' or rawequal(D.AceEatingLib.is_edible, cert.helper))) then
      _c.drift = _c.drift + 1
      return false
   end
   if type(item) ~= 'userdata' then
      _c.foreign_item = _c.foreign_item + 1
      return false
   end
   return true
end

-- Replica of get_food_from_container.lua:16-26 and get_food_container_from_storage.lua:15-25 (identical bodies).
local function _food_container(owner_id, food_filter_fn, cell)
   local EatingLib = D.EatingLib
   return function(item)
      local mp = MPGate.latched()
      local edible = EatingLib.is_edible
      if not edible(item) then
         return false
      end
      if owner_id ~= '' and radiant.entities.get_player_id(item) ~= owner_id then
         return false
      end
      if mp then
         _c.delegated_mp = _c.delegated_mp + 1
      elseif _usable(CERT[food_filter_fn], 'food', edible, item) then
         _hit(cell, 'food')
         return true
      end
      _c.full = _c.full + 1
      return food_filter_fn(item)
   end
end

-- Residual of the certified inner drink filter: drinking_lib.lua:28-34 with the captured intolerance.
local function _drink_residual(item, intol)
   if intol and intol ~= '' then
      if radiant.entities.is_material(item, intol) then
         return false
      end
   end
   return true
end

-- Replica of get_drink_from_container.lua:21-34 (an unowned item passes).
local function _drink_ground(owner_id, drink_filter_fn, cell)
   local DrinkingLib = D.DrinkingLib
   return function(item)
      local mp = MPGate.latched()
      local drinkable = DrinkingLib.is_drinkable
      if not drinkable(item) then
         return false
      end
      if owner_id ~= '' then
         local player_id = radiant.entities.get_player_id(item)
         if player_id ~= '' and player_id ~= owner_id then
            return false
         end
      end
      if mp then
         _c.delegated_mp = _c.delegated_mp + 1
      else
         local cert = CERT[drink_filter_fn]
         if _usable(cert, 'drink', drinkable, item) then
            _hit(cell, 'drink')
            return _drink_residual(item, cert.intol)
         end
      end
      _c.full = _c.full + 1
      return drink_filter_fn(item)
   end
end

-- Replica of get_drink_container_from_storage.lua:18-28 (strict owner equality).
local function _drink_storage(owner_id, drink_filter_fn, cell)
   local DrinkingLib = D.DrinkingLib
   return function(item)
      local mp = MPGate.latched()
      local drinkable = DrinkingLib.is_drinkable
      if not drinkable(item) then
         return false
      end
      if owner_id ~= '' and radiant.entities.get_player_id(item) ~= owner_id then
         return false
      end
      if mp then
         _c.delegated_mp = _c.delegated_mp + 1
      else
         local cert = CERT[drink_filter_fn]
         if _usable(cert, 'drink', drinkable, item) then
            _hit(cell, 'drink')
            return _drink_residual(item, cert.intol)
         end
      end
      _c.full = _c.full + 1
      return drink_filter_fn(item)
   end
end

local MINT = { food_ground = _food_container, food_storage = _food_container, drink_ground = _drink_ground, drink_storage = _drink_storage }

local function _book_outer(fn, minted)
   if rawequal(fn, minted) then _c.outer_minted = _c.outer_minted + 1 else _c.outer_cached = _c.outer_cached + 1 end
   return fn
end

-- Replicas of the four start_thinking bodies (pins in ACTIONS); MP runs the captured original.
local function _make_start_thinking(spec, old)
   local mint, ns = MINT[spec.name], spec.ns
   if spec.kind == 'food' then
      return function(self, ai, entity, args)
         if MPGate.latched() then
            _c.delegated_mp = _c.delegated_mp + 1
            return old(self, ai, entity, args)
         end
         local owner_id = radiant.entities.get_player_id(entity)
         local key = tostring(args.food_filter_fn) .. ':' .. owner_id
         local minted = mint(owner_id, args.food_filter_fn, V570._cell_active == true)
         local out = { food_container_filter_fn = _book_outer(stonehearth.ai:filter_from_key(ns, key, minted), minted) }
         if spec.storage then out.owner_player_id = owner_id end
         ai:set_think_output(out)
      end
   end
   return function(self, ai, entity, args)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(self, ai, entity, args)
      end
      local owner_id = radiant.entities.get_player_id(entity)
      local key = tostring(args.drink_filter_fn) .. ':' .. owner_id
      local minted = mint(owner_id, args.drink_filter_fn, V570._cell_active == true)
      local out = { drink_container_filter_fn = _book_outer(stonehearth.ai:filter_from_key(ns, key, minted), minted) }
      if spec.storage then out.owner_player_id = owner_id end
      ai:set_think_output(out)
   end
end

-- Replica of ace_eating_lib.lua:110-120. Like the original, the minted closure looks up is_edible on ACE's private
-- monkey-patch table on every call (radiant.mixin copied the function into the mixed library, not the table), so a
-- later replacement on either table is seen exactly as stock sees it. Certified only while both tables hold the
-- install-time helper.
local function _make_food_maker(old)
   return function(...)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(...)
      end
      local AceEatingLib, edible = D.AceEatingLib, D.edible
      local minted = function(item)
         return AceEatingLib.is_edible(item)
      end
      local filter_fn = stonehearth.ai:filter_from_key('food_filter', FOOD_KEY, minted)
      if rawequal(filter_fn, minted) then
         if rawequal(D.EatingLib.is_edible, edible) and rawequal(AceEatingLib.is_edible, edible) then
            CERT[filter_fn] = { kind = 'food', lib = D.EatingLib, helper = edible }
            _c.certified = _c.certified + 1
         else
            _c.uncertified = _c.uncertified + 1
         end
      end
      return filter_fn
   end
end

-- Replica of drinking_lib.lua:106-111.
local function _make_drink_maker(old)
   return function(drink_intolerances, ...)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(drink_intolerances, ...)
      end
      local DrinkingLib = D.DrinkingLib
      local key = tostring(drink_intolerances or '')
      local minted = function(item)
         return DrinkingLib.is_drinkable(item, drink_intolerances)
      end
      local filter_fn = stonehearth.ai:filter_from_key('drink_filter', key, minted)
      if rawequal(filter_fn, minted) then
         if rawequal(DrinkingLib.is_drinkable, D.drinkable) then
            CERT[filter_fn] = { kind = 'drink', lib = DrinkingLib, helper = D.drinkable, intol = drink_intolerances }
            _c.certified = _c.certified + 1
         else
            _c.uncertified = _c.uncertified + 1
         end
      end
      return filter_fn
   end
end

-- deps = { version, eating_lib, drinking_lib, actions = { name -> compound factory }, catalog, entities, fault_arm }
function V570.arm(deps)
   return TXN.run('v570_fix', function(t)
      local EL, DL, cat, ents, AEL = deps.eating_lib, deps.drinking_lib, deps.catalog, deps.entities, deps.ace_eating_lib
      local classes = {}
      t:preflight(function()
         assert(require('lib.ace_version').known(deps.version, 'v570_filtercert'), 'ACE ' .. tostring(deps.version) .. ' != locked ' .. ACE_VERSION_LOCK)
         assert(D == nil, 'already armed')
         assert(type(EL) == 'table' and type(DL) == 'table', 'eating/drinking library missing')
         assert(rawget(EL, '_aoc_v570') == nil and rawget(DL, '_aoc_v570') == nil, 'already patched')
         for name, lib in pairs({ make_food_filter = EL, is_edible = EL, make_drink_filter = DL, is_drinkable = DL }) do
            local ok, why = _matches(rawget(lib, name), PINS[name])
            assert(ok, name .. ' drifted: ' .. tostring(why))
         end
         -- the private ACE table the canonical food closure reads must hold the same pinned helper
         assert(type(AEL) == 'table', 'ACE eating monkey-patch table missing')
         assert(rawequal(AEL.is_edible, rawget(EL, 'is_edible')), 'private ACE is_edible differs from the mixed library helper')
         assert(type(cat) == 'table', 'catalog service missing')
         assert(rawget(cat, 'get_catalog_data') == nil, 'live catalog service overrides get_catalog_data')
         local okC, whyC = _matches(cat.get_catalog_data, PINS.get_catalog_data)
         assert(okC, 'get_catalog_data drifted: ' .. tostring(whyC))
         assert(type(ents) == 'table', 'radiant.entities missing')
         local okO, whyO = _matches(ents.get_player_id, PINS.get_player_id)
         assert(okO, 'get_player_id drifted: ' .. tostring(whyO))
         for _, spec in ipairs(ACTIONS) do
            local factory = deps.actions and deps.actions[spec.name]
            local C = type(factory) == 'table' and rawget(factory, '_base_action')
            assert(type(C) == 'table', spec.name .. ': compound factory has no _base_action')
            assert(C.does == spec.does, spec.name .. ': unexpected action ' .. tostring(C.does))
            assert(rawget(C, '_aoc_v570') == nil, spec.name .. ': already patched')
            local ok1, why1 = _matches(rawget(C, 'start_thinking'), spec.start)
            assert(ok1, spec.name .. '.start_thinking drifted: ' .. tostring(why1))
            local ok2, why2 = _matches(rawget(C, 'compose_utility'), spec.compose)
            assert(ok2, spec.name .. '.compose_utility drifted: ' .. tostring(why2))
            classes[spec.name] = C
         end
      end)
      local deps_now = { EatingLib = EL, AceEatingLib = AEL, DrinkingLib = DL, edible = rawget(EL, 'is_edible'), drinkable = rawget(DL, 'is_drinkable'),
                         catalog_fn = cat.get_catalog_data, owner_fn = ents.get_player_id }
      D = deps_now
      local ok, err = pcall(function()
         t:mut(EL, 'make_food_filter', _make_food_maker(rawget(EL, 'make_food_filter')))
         t:mut(DL, 'make_drink_filter', _make_drink_maker(rawget(DL, 'make_drink_filter')))
         t:fault('after_makers')
         for _, spec in ipairs(ACTIONS) do
            local C = classes[spec.name]
            t:mut(C, 'start_thinking', _make_start_thinking(spec, rawget(C, 'start_thinking')))
            t:sentinel(C, '_aoc_v570', true)
         end
         t:fault('after_actions')
         t:sentinel(EL, '_aoc_v570', true)
         t:sentinel(DL, '_aoc_v570', true)
         t:commit()
      end)
      if not ok then
         D = nil
         error(err, 0)
      end
   end, deps.fault_arm)
end

function V570.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v570_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v570_fix', true) == false then
      log:always('PATCH v570_fix SKIPPED (kill switch mods.aoc.v570_fix=false)')
      return
   end
   local ok, err = pcall(function()
      assert(rawget(_G, 'stonehearth_ace'), 'ACE not present (vanilla mode)')
      local info = radiant.resources.load_json('/stonehearth_ace/version.json')
      local actions = {}
      for _, spec in ipairs(ACTIONS) do actions[spec.name] = radiant.mods.require(spec.path) end
      local okA, errA = V570.arm({
         version = info and tostring(info.version),
         eating_lib = radiant.mods.require('stonehearth.ai.lib.eating_lib'),
         ace_eating_lib = radiant.mods.require('stonehearth_ace.monkey_patches.ace_eating_lib'),
         drinking_lib = radiant.mods.require('stonehearth_ace.ai.lib.drinking_lib'),
         actions = actions,
         catalog = stonehearth.catalog,
         entities = radiant.entities,
      })
      assert(okA, errA)
   end)
   log:always('PATCH v570_fix %s', ok and 'INSTALLED (certified food/drink container filters skip the repeated catalog eligibility call; MP delegates to stock)'
      or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v570f', _c) end)
   end
end

return V570
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c3b32787
