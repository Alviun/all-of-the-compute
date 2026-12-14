--[[
   V-789 crafter info product lookups through the catalog's path key (kill switch mods.aoc.v789_fix=false; census
   mods.aoc.v789_verify).

   ACE's CrafterInfoController:_create_maps (stonehearth_ace/services/server/crafter_info/crafter_info_controller.lua
   :54-113) formats every recipe of every crafter per player, and _format_recipe (:115-243) loads each product with
   radiant.resources.load_json(product_alias, true, false) (:203). ACE's Lua json cache is keyed by the string passed,
   and the catalog already loaded the same files under their canonical path, so each alias pays a native lookup of
   its own and a second json -> Lua conversion (sampled Ottoman restore 2026-10-21: 1.42 s, on the server's critical
   path). R-159 (per-player corpus sharing) is a different mechanism and stays closed.

   While _create_maps runs, radiant.resources.load_json is swapped for a router that sends exactly the calls of that
   shape (enable_caching true, not-found report off, no replace) whose input V-785's census-certified rule resolves to
   a .json path (V785.resolve: '/<mod>/<path>' -> '<mod>/<path>', folders -> <leaf>.json; override targets, conflicts
   and unusual forms excluded) to load_json(<path>, true, false): the same file through the same native cache, the
   table the catalog converted. _format_recipe only reads that table (fields, split_string into a new table, ipairs);
   nothing in the call keeps or mutates it. Every other call goes to ACE's load_json unchanged, and the original is
   restored when _create_maps returns or raises. A load_json owned by anything but ACE's pinned body is left alone.
   Pins: _create_maps, _format_recipe, ACE resources.load_json. MPGate latched: ACE's method. Server only, ACE-bound.
]]

local V789 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v789'))
local _installed = false
local _c = { maps = 0, redirected = 0, routed_original = 0, original_calls = 0, census_ok = 0, census_bad = 0,
             from_record = 0, record_ok = 0, record_bad = 0 }
V789.counters = _c

local CIC_FILES = { 'stonehearth_ace/services/server/crafter_info/crafter_info_controller.lua' }
V789.PIN_CREATE_MAPS = { 54, 113, 'a2da48ed:2891' }
V789.PIN_FORMAT_RECIPE = { 115, 243, '3d377e1d:3929' }

-- V-1099 (mods.aoc.v1099_fix, default on, inside V-789). While ACE builds a player's crafter maps, every material
-- ingredient of every recipe asks for the cheapest entity of its material set (_get_recipe_cost :249-265 ->
-- _get_least_valued_entity :269-285), reading the catalog for every uri of the set each time. The sets come cached per
-- material string from CrafterInfoService:get_uris (the same table for the same material), and sets and prices are
-- written only while the catalog loads, so within one build a set's answer is fixed. A pinned replica of
-- _get_recipe_cost keeps the lowest value per set table for the length of one build; a set with
-- a uri that has no catalog data is never kept, so its error line is written every time as before. Outside a build
-- (no memo on the controller) the call goes to ACE's own function. MPGate latched: no memo is set.
V789.PIN_RECIPE_COST = { 249, 265, '2814ab33:746' }
V789.PIN_LEAST_VALUED = { 269, 285, 'e71a034c:776' }
_c.cost_hits, _c.cost_kept, _c.cost_builds, _c.cost_delivered = 0, 0, 0, 0

-- V-1271 (mods.aoc.v1271_fix, default on, inside V-789). ACE's _create_maps (pinned above) clears the recipe map and the
-- order lists (:55-56) and then needs the player's population (:61-62); a crafter info saved for a player who has no
-- population raises "attempt to index local 'pop'" from post_activate on every load and on every kingdom change
-- (players' diagnostics since 0.97.1, through V-789's wrapper). With no population the wrapper makes the same two
-- writes and returns: the state ACE leaves behind, without the error.
_c.nopop, _c.nopop_delivered = 0, 0

local function _all_catalogued(uris)
   local catalog = stonehearth.catalog
   for uri in pairs(uris) do
      if not catalog:get_catalog_data(uri) then return false end
   end
   return true
end

-- ACE crafter_info_controller.lua:249-265 with the per-build memo. ACE assigns the cheapest uri to its loop variable
-- `_` (a local, read by nothing), so only the value is kept; the global `_` is not written, as in ACE.
function V789._recipe_cost(self, ingredients)
   local memo = type(self) == 'table' and rawget(self, '_aoc_v1099_memo') or nil
   local orig_cost = V789._orig_cost
   if not memo and orig_cost then
      return orig_cost(self, ingredients)   -- outside a build, and in multiplayer: ACE's own function
   end
   local total_cost = 0

   for _, ingredient in pairs(ingredients) do
      local cost = 0
      if ingredient.kind == 'material' then
         local uris = stonehearth_ace.crafter_info:get_uris(ingredient.material)
         local kept = memo and memo[uris]
         if kept then
            cost = kept
            _c.cost_hits = _c.cost_hits + 1
         else
            _, cost = self:_get_least_valued_entity(uris)
            -- kept == false: a set with a uri outside the catalog; ACE's function writes its error line every time
            if memo and kept == nil then
               if _all_catalogued(uris) then
                  memo[uris] = cost
                  _c.cost_kept = _c.cost_kept + 1
               else
                  memo[uris] = false
               end
            end
         end
      else -- ingredient.kind == 'uri'
         _, cost = self:_get_least_valued_entity({[ingredient.uri] = true})
      end
      total_cost = total_cost + cost * ingredient.count
   end

   return total_cost
end

local function latched_fn()
   local ok, MPG = pcall(function()
      local m = require 'lib.mp_gate'   -- not a tail call: env.lua resolves the requiring module from this frame
      return m
   end)
   if ok and type(MPG) == 'table' and type(MPG.latched) == 'function' then
      return function()
         local okl, v = pcall(MPG.latched)
         return not okl or v == true
      end
   end
   return function() return true end
end

-- the router used while _create_maps runs
-- What _format_recipe reads from a product's file (:201-229): whether it has stonehearth:catalog entity data, its
-- category and its material tags.
local function same_facts(synth, real)
   if type(real) ~= 'table' then return false end
   local a = synth.entity_data and synth.entity_data['stonehearth:catalog']
   local b = real.entity_data and real.entity_data['stonehearth:catalog']
   if not a or not b then return (not a) == (not b) end
   local ca, cb = a.category, b.category
   if (ca or nil) ~= (cb or nil) then return false end
   local ta, tb = a.material_tags, b.material_tags
   if type(ta) ~= 'table' or type(tb) ~= 'table' then return (ta or nil) == (tb or nil) end
   if #ta ~= #tb then return false end
   for i = 1, #ta do
      if ta[i] ~= tb[i] then return false end
   end
   return true
end
V789._same_facts = same_facts

local function make_router(ace_load, resolve, verify, digest, facts)
   return function(uri, enable_caching, report_error_if_nonexistent, replace_existing_cache, ...)
      if enable_caching == true and report_error_if_nonexistent == false and replace_existing_cache == nil and select('#', ...) == 0 then
         -- V-1124: the product's catalog facts as the catalog build read them, without the file
         local okf, synth = pcall(facts, uri)
         if okf and synth ~= nil then
            _c.from_record = _c.from_record + 1
            if verify then
               local okA, ref = pcall(ace_load, uri, true, false)
               if okA and same_facts(synth, ref) then _c.record_ok = _c.record_ok + 1 else
                  _c.record_bad = _c.record_bad + 1
                  if _c.record_bad <= 5 then log:always('V789CENSUS record mismatch %s', tostring(uri)) end
               end
            end
            return synth
         end
         local ok, kind, p = pcall(resolve, uri)
         if ok and kind == 'json' and type(p) == 'string' then
            local json = ace_load(p, true, false)
            _c.redirected = _c.redirected + 1
            if verify then
               local okA, ref = pcall(ace_load, uri, true, false)
               local same = okA and ((ref == nil and json == nil) or (ref ~= nil and json ~= nil and digest(ref) == digest(json)))
               if same then _c.census_ok = _c.census_ok + 1 else
                  _c.census_bad = _c.census_bad + 1
                  if _c.census_bad <= 5 then log:always('V789CENSUS mismatch %s -> %s', tostring(uri), tostring(p)) end
               end
            end
            return json
         end
      end
      _c.routed_original = _c.routed_original + 1
      return ace_load(uri, enable_caching, report_error_if_nonexistent, replace_existing_cache, ...)
   end
end

local function _install()
   local verify = radiant.util.get_config('v789_verify', false) == true
   if radiant.util.get_config('v789_fix', true) == false then
      log:always('PATCH v789_fix SKIPPED (kill switch mods.aoc.v789_fix=false)')
      log:always('PATCH v1099_fix SKIPPED (it runs inside v789_fix, which is off)')
      log:always('PATCH v1271_fix SKIPPED (it runs inside v789_fix, which is off)')
      return
   end
   local V785 = require 'patches.v785_catalog'   -- not a tail call (see latched_fn)
   assert(type(V785) == 'table' and type(V785.resolve) == 'function' and type(V785.body_hash) == 'function', 'V785 resolver missing')
   local CIC = radiant.mods.require('stonehearth_ace.services.server.crafter_info.crafter_info_controller')
   assert(type(CIC) == 'table', 'CrafterInfoController missing')
   local function pinned(fn, pin, files)
      if type(fn) ~= 'function' then return false end
      local d = debug.getinfo(fn, 'S')
      local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
      local file_ok = false
      for _, f in ipairs(files) do
         if src:sub(-#f) == f then file_ok = true end
      end
      return file_ok and d.linedefined == pin[1] and d.lastlinedefined == pin[2] and V785.body_hash(fn) == pin[3]
   end
   local orig = rawget(CIC, '_create_maps')
   local res = radiant.resources
   local ace_load = rawget(res, 'load_json')
   if not pinned(orig, V789.PIN_CREATE_MAPS, CIC_FILES) or not pinned(rawget(CIC, '_format_recipe'), V789.PIN_FORMAT_RECIPE, CIC_FILES)
      or not pinned(ace_load, V785.PIN_RES_LOAD_JSON, V785.RES_FILES) then
      log:always('PATCH v789_fix SKIPPED (crafter info / resources.load_json drifted from ACE 0.9.6.22)')
      log:always('PATCH v1099_fix SKIPPED (it runs inside v789_fix, which did not install)')
      log:always('PATCH v1271_fix SKIPPED (it runs inside v789_fix, which did not install)')
      return
   end
   local nopop_on = radiant.util.get_config('v1271_fix', true) ~= false
   -- V-1099: the cost replica goes in only over ACE's two pinned cost bodies
   local memo_on = false
   if radiant.util.get_config('v1099_fix', true) == false then
      log:always('PATCH v1099_fix SKIPPED (kill switch mods.aoc.v1099_fix=false)')
   elseif pinned(rawget(CIC, '_get_recipe_cost'), V789.PIN_RECIPE_COST, CIC_FILES)
         and pinned(rawget(CIC, '_get_least_valued_entity'), V789.PIN_LEAST_VALUED, CIC_FILES) then
      V789._orig_cost = rawget(CIC, '_get_recipe_cost')
      CIC._get_recipe_cost = V789._recipe_cost
      memo_on = true
      log:always('PATCH v1099_fix INSTALLED (a crafter map build asks once per material set for its cheapest entity)')
   else
      log:always('PATCH v1099_fix SKIPPED (ACE\'s recipe cost functions are not the pinned bodies)')
   end
   local latched = latched_fn()
   local facts = function() return nil end
   pcall(function()
      local REC = require 'patches.v1124_catalogrecord'   -- not a tail call (see latched_fn)
      if type(REC.product_json) == 'function' then facts = REC.product_json end
   end)
   local router = make_router(ace_load, V785.resolve, verify, V785.digest, facts)
   V789._orig = orig
   CIC._create_maps = function(self, ...)
      if latched() or rawget(res, 'load_json') ~= ace_load then
         _c.original_calls = _c.original_calls + 1
         return orig(self, ...)
      end
      -- V-1271: no population for this player: ACE's first two writes (:55-56), then no build instead of its error
      if nopop_on and type(self) == 'table' and type(self._sv) == 'table' then
         local okp, pop = pcall(function() return stonehearth.population:get_population(self._sv.player_id) end)
         if okp and pop == nil then
            self._recipe_map:clear()
            self._sv._order_lists = {}
            _c.nopop = _c.nopop + 1
            if _c.nopop_delivered == 0 and not V789._cell_active then
               _c.nopop_delivered = 1
               log:always('V1271 DELIVERED #1 a crafter info without a population left its maps empty instead of raising')
            end
            return
         end
      end
      _c.maps = _c.maps + 1
      res.load_json = router
      local hits0 = _c.cost_hits
      local memo_set = memo_on and type(self) == 'table'
      if memo_set then
         rawset(self, '_aoc_v1099_memo', {})   -- V-1099: lives for this build only; a plain field, never saved
         _c.cost_builds = _c.cost_builds + 1
      end
      local ok, err = pcall(orig, self, ...)
      if memo_set then rawset(self, '_aoc_v1099_memo', nil) end
      -- owner-exact: a slot replaced during the window belongs to its new owner
      if rawget(res, 'load_json') == router then res.load_json = ace_load end
      if not ok then error(err, 0) end
      if memo_on and _c.cost_delivered == 0 and _c.cost_hits > hits0 then
         _c.cost_delivered = 1
         log:always('V1099 DELIVERED #1 a crafter map build reused the cheapest entity of %d material sets %d times', _c.cost_kept, _c.cost_hits - hits0)
      end
   end
   radiant.events.listen_once(radiant, 'radiant:game_loaded', function() pcall(V789.report) end)
   _installed = true
   log:always('PATCH v789_fix INSTALLED (crafter info product lookups use the catalog path key)')
   if nopop_on then
      log:always('PATCH v1271_fix INSTALLED (a crafter info whose player has no population leaves its maps empty instead of raising)')
   else
      log:always('PATCH v1271_fix SKIPPED (kill switch mods.aoc.v1271_fix=false)')
   end
end

function V789.install(ctx)
   if _installed or ctx ~= 'server' then return end
   local ok, err = pcall(_install)
   if not ok then
      pcall(function()
         local CIC = radiant.mods.require('stonehearth_ace.services.server.crafter_info.crafter_info_controller')
         if V789._orig and type(CIC) == 'table' then CIC._create_maps = V789._orig end
         if V789._orig_cost and type(CIC) == 'table' and rawget(CIC, '_get_recipe_cost') == V789._recipe_cost then
            CIC._get_recipe_cost = V789._orig_cost
         end
      end)
      log:always('PATCH v789_fix SKIPPED (fault: %s)', tostring(err))
      if V789._orig_cost then log:always('PATCH v1099_fix SKIPPED (v789_fix faulted at install; ACE\'s cost function is back)') end
      log:always('PATCH v1271_fix SKIPPED (v789_fix faulted at install)')
   end
end

-- one bounded receipt per session; the census row under its harness gate
function V789.report()
   if radiant.util.get_config('v789_verify', false) == true then
      log:always('V789CENSUS maps=%d redirected=%d routed_original=%d original_calls=%d census_ok=%d census_bad=%d from_record=%d record_ok=%d record_bad=%d',
                 _c.maps, _c.redirected, _c.routed_original, _c.original_calls, _c.census_ok, _c.census_bad, _c.from_record, _c.record_ok, _c.record_bad)
   elseif _c.redirected + _c.from_record > 0 then
      log:always('V789 DELIVERED #1 crafter info: %d product lookups from the catalog record and %d through the catalog path key over %d map builds',
                 _c.from_record, _c.redirected, _c.maps)
   end
end

return V789
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 899be882
