--[[
   Crafting and score batch, 2026-11-25 (Codex G-1348). Four fixes, each with its own kill switch, INSTALLED/SKIPPED
   row, MPGate.latched_for first and one bounded receipt (never while V._cell_active). The two replicas are the
   reference bodies with the one edit named here (offline: tools/tests/v1335_craft.test.lua runs each against the real
   body and checks the replica text against the reference lines).
   V-1335 (v1335_fix) ScoreComponent:change_score (score_component.lua 143-164) and :_set_score (171-183) formatted
     their three assertion messages before the condition on every valid change. The replicas test the same conditions
     and format nothing; when one fails they run the original, which formats the message and raises it from its own
     line (the same text and position as before). A key that string.format's %s would reject (not a string or number)
     runs the original, which raises in the format as before.
   V-1339 (v1339_fix) ACE's AceInventory:_update_score_for_item (ace_inventory.lua 43-79) read item:get_id() and never
     used it. Install order: before GoldCensus and V1085Gold, so V-1086's dispatch wrapper (v1085_gold.lua) keeps this
     replica as the function it delegates to.
   V-1341 (v1341_fix) ACE's AceCollectIngredients:run (ace_collect_ingredients_orchestrator.lua 9-179; stock run 6-76
     when it is the live one) serializes every ingredient it looks for with radiant.util.table_tostring as an argument of
     log:detail (:141; stock :38), also when that logger writes nothing. The body is not replicated: V-111 recognises
     ACE's rating closure by its source line (:42), so a copy would disarm that crash fix. Instead the ingredient
     the live IngredientList:get_next_ingredient (ingredient_list.lua 38-40) hands out is remembered, and the next
     table_tostring of exactly that table whose calling frame is the pinned run at that line returns '' unbuilt, but
     only while the logger's level is below DETAIL. The logger is a file local of the orchestrator (no getupvalue in the
     game): its category is (__get_current_module_name(3) or 'c') .. '.crafter' from the run's chunk source, and the
     stock factory fixed its detail method from Log.get_log_level(category), whose per-category cache never changes
     (log.lua 40-47, 124-185). The factory, env.lua's module-name rule and Log.DETAIL are pinned as V-282 pins them; at
     DETAIL or an unknown level the original builds the text and the logger writes it as before.
   V-1342 (v1342_fix, a behaviour change) a resumed craft order checks its crafter's pack (stock
     CollectIngredients:_check_off_crafter_pack_ingredients, collect_ingredients_orchestrator.lua 80-87, live under ACE)
     by passing each stored entity to IngredientList:check_off_ingredient (ingredient_list.lua 43-50), which compares
     row.material == entity.material or row.uri == entity.uri; an entity has neither field, so two missing fields
     match and the first remaining row goes for any item (tin checked off for silver, or for an unrelated item). Now a
     row is matched only on the field it has, by the rules ACE's own pickups use (a uri row: the item's uri, or its
     root's uri when the item is the iconic form, and min_stacks; a material row: radiant.entities.is_material and the
     same iconic rule; pickup_item_with_uri_action.lua 33-69, material_to_filter_fn_for_pickup_action.lua 20-42, without
     the owner test), an invalid item matches nothing, and the items are matched to the rows as a maximum matching that
     prefers earlier rows (overlapping materials cannot steal a row another item needs). A pack that holds the items of
     the first rows, the normal resume, checks off exactly those rows as before. A pack entry that is not an entity, a
     list with another check_off_ingredient or a fault while matching runs the original.
]]
local MPGate = require 'lib.mp_gate'
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1335'))

local V = {}
local _installed = false
local _c = { score_changes = 0, score_sets = 0, texts_saved = 0, inv_scores = 0, ids_saved = 0,
             log_arms = 0, log_sites = 0, log_texts_saved = 0, log_texts_built = 0,
             pack_checks = 0, pack_items = 0, pack_rows = 0, pack_unmatched = 0, pack_corrected = 0, pack_stock = 0, pack_faults = 0,
             delivered_v1335 = 0, delivered_v1339 = 0, delivered_v1341 = 0, delivered_v1342 = 0 }
V.counters = _c
V._cell_active = false
V.on = {}
V.orig = {}

local function _receipt(key, msg)
   if V._cell_active or _c['delivered_' .. key] ~= 0 then return end
   _c['delivered_' .. key] = 1
   pcall(function() log:always('%s DELIVERED #1 %s', key:upper(), msg) end)
end

-- a function's chunk source (the full path: short_src is cut at 60 characters) ends with the pinned path
local function _src(fn)
   local d = debug.getinfo(fn, 'S')
   local s = tostring(d and (d.source or d.short_src) or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   return d, s
end
local function _ends(src, suffix)
   if src == suffix then return true end
   local n = #suffix
   return #src > n and src:sub(-n) == suffix and src:sub(-n - 1, -n - 1) == '/'
end
local function _pin(fn, suffix, first, last)
   if type(fn) ~= 'function' then return false, 'not a function' end
   local d, src = _src(fn)
   if not _ends(src, suffix) or d.linedefined ~= first or d.lastlinedefined ~= last then
      return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
   end
   return true
end

-- Lua 5.1 dump minus the chunk name (V-282's body hash): code, constants, line info and nested closures
function V.body_hash(fn)
   if type(fn) ~= 'function' then return nil, 'not a function' end
   local ok, d = pcall(function()
      local BD = require('lib.body_dump')
      local s = BD.dump(fn)
      return s
   end)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil, 'dump failed' end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil, 'unexpected size_t ' .. tostring(sizet) end
   local len = 0
   for k = sizet, 1, -1 do len = len * 256 + d:byte(12 + k) end
   local b = d:sub(12 + sizet + len + 1)
   if #b == 0 then return nil, 'empty body' end
   local h = 5381
   for k = 1, #b do h = (h * 33 + b:byte(k)) % 4294967296 end
   return string.format('%08x:%d', h, #b)
end

-- radiant/lib/env.lua 31-42 applied to a chunk source
function V.module_name(source)
   if type(source) ~= 'string' or source:sub(1, 1) ~= '@' then return nil end
   local modname = source:match('@([^/\\]*)')
   if not modname then modname = source:match('@\\.[/\\]([^/\\]*)') end
   return modname
end

local _stock_change, _stock_set = nil, nil   -- the pinned originals, bound at install

-- V-1335: score_component.lua 143-164, the two check messages formatted only when a check fails
local function R1335_change(self, key, modifier, journal_data)
   local score_data = self:_get_score_data(key)
   -- V-1335: a failing check runs the original, which formats its message and raises it from its own line
   if not score_data or self._sv._contributes_to[key] ~= nil then return _stock_change(self, key, modifier, journal_data) end

   self:_set_score(key, score_data.score + modifier)

   --Since the score should trigger a journal entry, have that pop in
   --If every score-related thing is going to prompt a journal entry, make an assert instead of an if statement
   if journal_data then
      local score_metadata = {score_name = key, score_mod = modifier}
      stonehearth.personality:log_journal_entry(journal_data, score_metadata)
   end

   --Mostly for autotests, trigger that the score has changed
   radiant.events.trigger_async(self._entity, 'stonehearth:score_changed', {
         key = key,
         new_score = score_data.score,
      })

   self.__saved_variables:mark_changed()
end

-- V-1335: score_component.lua 171-183, the check message formatted only when the check fails
local function R1335_set(self, key, value)
   local score_data = self:_get_score_data(key)
   -- V-1335: a failing check runs the original, which formats its message and raises it from its own line
   if not score_data then return _stock_set(self, key, value) end

   score_data.score = math.min(math.max(value, score_data.min), score_data.max)
   stonehearth.score:change_score(self._entity, key, 'aggregate_average', score_data.score)

   -- Change dependent scores
   local aggregate = score_data.contributes_to
   if aggregate then
      self:_update_aggregate(aggregate)
   end
end

local function _id_saved()
   _c.ids_saved = _c.ids_saved + 1
   if _c.delivered_v1339 == 0 then _receipt('v1339', "an inventory score was worked out without ACE's unused item id read") end
end

-- V-1339: ace_inventory.lua 43-79 without the unused item:get_id()
local function R1339(self, item, stacks_changed)
   if item and item:is_valid() then
      -- if this is an icon, find the root entity
      local ic = item:get_component('stonehearth:iconic_form')
      if ic then
         item = ic:get_root_entity()
         if not item or not item:is_valid() then
            return
         end
      end

      local category = radiant.entities.get_category(item)
      -- if it's a stacks change and it's not wealth (e.g., food/drink/etc.), no update necessary
      if stacks_changed and category ~= 'wealth' then
         return
      end

      -- if it's raw resources, don't score it
      if category == 'resources' or category == 'resources_animal' or category == 'resources_mineral' or category == 'resources_fiber' then
         return
      end

      -- compute the score
      local score = self:_get_score_for_item(item, category)
      _id_saved()   -- V-1339: ACE read item:get_id() here and never used it

      -- add to 'edibles' and 'net_worth' categories
      -- ACE: add 'food_prepared' but don't count 'food_animal'
      if category == 'food' or category == 'food_prepared' then
         -- if this is an edible item, add it to edibles
         stonehearth.score:change_score(item, 'edibles', 'food_inventory', score)
      else
         -- if not edible item, add to net_worth
         stonehearth.score:change_score(item, 'net_worth', 'inventory', score)
      end
   end
end

-- V-1341 ----------------------------------------------------------------------------------------------------------------
local DETAIL = 8
local _armed = nil          -- the ingredient the live get_next_ingredient handed out last
local _site_fn, _site_line, _cat, _get_level, _tts_orig = nil, nil, nil, nil, nil

local function _next_ingredient(orig)
   return function(self, ...)
      if MPGate.latched_for('v1341_fix') then return orig(self, ...) end
      local ing = orig(self, ...)
      _armed = ing
      _c.log_arms = _c.log_arms + 1
      return ing
   end
end

local function _table_tostring(tbl, ...)
   if _armed ~= nil and rawequal(tbl, _armed) and not MPGate.latched_for('v1341_fix') then
      local f = debug.getinfo(2, 'fl')
      if f and rawequal(f.func, _site_fn) and f.currentline == _site_line then
         _armed = nil
         _c.log_sites = _c.log_sites + 1
         local lvl = _get_level(_cat)
         if type(lvl) == 'number' and lvl < DETAIL then
            -- the orchestrator's detail method is the factory's no-op at this level: the text would be dropped unread
            _c.log_texts_saved = _c.log_texts_saved + 1
            if _c.delivered_v1341 == 0 then _receipt('v1341', 'a crafter looked for an ingredient without serializing it for its disabled detail log') end
            return ''
         end
         _c.log_texts_built = _c.log_texts_built + 1
      end
   end
   return _tts_orig(tbl, ...)
end

-- V-1342 ----------------------------------------------------------------------------------------------------------------
local _get_forms = nil      -- entity_forms_lib.get_forms
local _check_off = nil      -- the pinned IngredientList:check_off_ingredient the remaining-rows table belongs to

-- what a stored item is, by the tests ACE's pickups apply (owner test left out: the item is already in the pack)
local function _fits(item, row)
   if not item:is_valid() then return false end
   local uri, material = row.uri, row.material
   if uri ~= nil then
      local ms = row.min_stacks
      if type(ms) == 'number' and ms > 0 then
         local sc = item:get_component('stonehearth:stacks')
         if not sc or sc:get_stacks() < ms then return false end
      end
      local root, iconic = _get_forms(item)
      if root and iconic then
         return iconic:get_id() == item:get_id() and (item:get_uri() == uri or root:get_uri() == uri)
      end
      return item:get_uri() == uri
   elseif material ~= nil then
      if not radiant.entities.is_material(item, material) then return false end
      local root, iconic = _get_forms(item)
      local id = item:get_id()
      if root and iconic then return iconic:get_id() == id end
      if root or iconic then return (root ~= nil and root:get_id() == id) or (iconic ~= nil and iconic:get_id() == id) end
      return true
   end
   return false
end

-- rows matched to items: rows in list order, each kept once matched (augmenting paths only swap partners), items by id
local function _plan(pack, rows)
   local ids = {}
   for id, item in pairs(pack) do
      if type(id) ~= 'number' or type(item) ~= 'userdata' then return nil end
      ids[#ids + 1] = id
   end
   if #ids == 0 then return false end
   for i = 1, #rows do
      if type(rows[i]) ~= 'table' then return nil end
   end
   table.sort(ids)
   local fit, owner = {}, {}
   local function fits(i, j)
      local r = fit[i]
      if not r then r = {}; fit[i] = r end
      local v = r[j]
      if v == nil then
         v = _fits(pack[ids[j]], rows[i]) == true
         r[j] = v
      end
      return v
   end
   local try
   try = function(i, seen)
      for j = 1, #ids do
         if not seen[j] and fits(i, j) then
            seen[j] = true
            if owner[j] == nil or try(owner[j], seen) then
               owner[j] = i
               return true
            end
         end
      end
      return false
   end
   local matched, count = {}, 0
   for i = 1, #rows do
      if count == #ids then break end
      if try(i, {}) then
         matched[i] = true
         count = count + 1
      end
   end
   return matched, count, #ids
end

local function _check_off_pack(orig)
   return function(self, ingredient_list, ...)
      if MPGate.latched_for('v1342_fix') then return orig(self, ingredient_list, ...) end
      local rows = type(ingredient_list) == 'table' and rawget(ingredient_list, '_remaining_ingredients')
      if type(rows) ~= 'table' or not rawequal(ingredient_list.check_off_ingredient, _check_off) then
         _c.pack_stock = _c.pack_stock + 1
         return orig(self, ingredient_list, ...)
      end
      -- stock :81-82 (a crafter without its component raises in the original, as before)
      local crafter = self._crafter
      local comp = crafter and crafter:get_component('stonehearth:crafter')
      if not comp then return orig(self, ingredient_list, ...) end
      local crafting_ingredients = comp:get_crafting_ingredients()
      if not crafting_ingredients then return end
      if type(crafting_ingredients) ~= 'table' then
         _c.pack_stock = _c.pack_stock + 1
         return orig(self, ingredient_list, ...)
      end
      local ok, matched, count, items = pcall(_plan, crafting_ingredients, rows)
      if not ok or matched == nil then
         if not ok then _c.pack_faults = _c.pack_faults + 1 end
         _c.pack_stock = _c.pack_stock + 1
         return orig(self, ingredient_list, ...)
      end
      if matched == false then return end
      local n = #rows
      -- the stock comparison gave the first min(items, rows) rows for entities
      local leading = math.min(items, n)
      local corrected = count ~= leading
      for i = n, 1, -1 do
         if matched[i] then
            if i > count then corrected = true end
            table.remove(rows, i)
         end
      end
      _c.pack_checks = _c.pack_checks + 1
      _c.pack_items = _c.pack_items + items
      _c.pack_rows = _c.pack_rows + count
      _c.pack_unmatched = _c.pack_unmatched + (items - count)
      if corrected then
         _c.pack_corrected = _c.pack_corrected + 1
         _receipt('v1342', string.format('a resumed craft order checked off the %d of %d ingredients its crafter\'s pack holds, not the first %d rows', count, items, leading))
      end
   end
end
V._plan = _plan

-- the wrappers ----------------------------------------------------------------------------------------------------------
local function _w1335_change(orig)
   return function(self, key, ...)
      local kt = type(key)
      if MPGate.latched_for('v1335_fix') or (kt ~= 'string' and kt ~= 'number') then return orig(self, key, ...) end
      _c.score_changes = _c.score_changes + 1
      R1335_change(self, key, ...)
      _c.texts_saved = _c.texts_saved + 2
      if _c.delivered_v1335 == 0 then _receipt('v1335', 'a score change ran its checks without formatting their messages') end
   end
end
local function _w1335_set(orig)
   return function(self, key, ...)
      local kt = type(key)
      if MPGate.latched_for('v1335_fix') or (kt ~= 'string' and kt ~= 'number') then return orig(self, key, ...) end
      _c.score_sets = _c.score_sets + 1
      R1335_set(self, key, ...)
      _c.texts_saved = _c.texts_saved + 1
   end
end
local function _w1339(orig)
   return function(self, item, stacks_changed, ...)
      if MPGate.latched_for('v1339_fix') then return orig(self, item, stacks_changed, ...) end
      _c.inv_scores = _c.inv_scores + 1
      return R1339(self, item, stacks_changed)
   end
end

V.R = { change = R1335_change, set = R1335_set, inventory = R1339, fits = _fits }
local SCORE = 'stonehearth.components.score.score_component'
local INV = 'stonehearth.services.server.inventory.inventory'
local CI = 'stonehearth.services.server.town.orchestrators.collect_ingredients_orchestrator'
local IL = 'stonehearth.components.workshop.ingredient_list'
V.PINS = {
   v1335_change = { SCORE, 'change_score', 'components/score/score_component.lua', 143, 164 },
   v1335_set = { SCORE, '_set_score', 'components/score/score_component.lua', 171, 183 },
   v1339 = { INV, '_update_score_for_item', 'monkey_patches/ace_inventory.lua', 43, 79 },
   v1341_next = { IL, 'get_next_ingredient', 'components/workshop/ingredient_list.lua', 38, 40 },
   v1342 = { CI, '_check_off_crafter_pack_ingredients', 'services/server/town/orchestrators/collect_ingredients_orchestrator.lua', 80, 87 },
   v1342_check_off = { IL, 'check_off_ingredient', 'components/workshop/ingredient_list.lua', 43, 50 },
   -- unclasslib keeps a user __init as __user_init (radiant/lib/unclasslib.lua 84)
   v1342_init = { IL, '__user_init', 'components/workshop/ingredient_list.lua', 22, 30 },
}
-- the live run and the line of its detail row: ACE's, else stock's
V.SITES = {
   { 'monkey_patches/ace_collect_ingredients_orchestrator.lua', 9, 179, 141 },
   { 'services/server/town/orchestrators/collect_ingredients_orchestrator.lua', 6, 76, 38 },
}
V.TTS_PIN = { 'lib/util.lua', 288, 395 }
-- the logger factory as the game loads it (byte-identical to references/), as V-282 pins it
local LOG_SRC = 'radiant/modules/log.lua'
V.LOG_PINS = {
   get_log_level = { LOG_SRC, 40, 47, 'eaa9e42e:245' },
   is_enabled = { LOG_SRC, 49, 51, '7735aedc:198' },
   return_logger = { LOG_SRC, 113, 122, 'fb34b872:381' },
   create_logger = { LOG_SRC, 124, 185, '684d3ee1:2650' },
}
V.ENV_PIN = { 'radiant/lib/env.lua', 23, 43, '737cafdd:693' }
-- AOC's V-127 replaces both with replicas of stock's free-list reuse and level rule (v127_share.lua 100-126); its stock
-- factory stays at Log._sperf_v127_stock_create
V.V127_PINS = {
   create_logger = { 'aoc/patches/v127_share.lua', 100, 114 },
   return_logger = { 'aoc/patches/v127_share.lua', 116, 126 },
}

local TEXT = {
   v1335_fix = 'a score change formats its three check messages only when a check fails; same scores and messages',
   v1339_fix = 'ACE\'s inventory score no longer reads an item id it never uses; same scores',
   v1341_fix = 'a crafter\'s detail log builds the text of each ingredient it looks for only when it writes (logger %s, level %s)',
   v1342_fix = 'a resumed craft order checks off the ingredients its crafter\'s pack really holds',
}

local function _hashed(fn, pin, what)
   local ok, why = _pin(fn, pin[1], pin[2], pin[3])
   if not ok then return false, what .. ' drifted: ' .. tostring(why) end
   local h, e = V.body_hash(fn)
   if h ~= pin[4] then return false, what .. ' body differs: read ' .. tostring(h or e) .. ' pinned ' .. pin[4] end
   return true
end

local function _class(path)
   return radiant.mods.require(path)
end
local function _slot(id)
   local P = V.PINS[id]
   local C = _class(P[1])
   assert(type(C) == 'table', P[1] .. ' missing')
   local f = rawget(C, P[2])
   local okp, got = _pin(f, P[3], P[4], P[5])
   assert(okp, P[2] .. ' is not the pinned body ' .. P[3] .. ':' .. P[4] .. '-' .. P[5] .. ' (read ' .. tostring(got) .. ')')
   return C, f
end

-- V-1341's provenance: the live run, the table_tostring it calls, the logger factory and the category
local function _plan1341()
   local CIc = _class(CI)
   assert(type(CIc) == 'table', 'CollectIngredients missing')
   local run, line = rawget(CIc, 'run'), nil
   assert(type(run) == 'function', 'CollectIngredients.run missing')
   for _, s in ipairs(V.SITES) do
      if _pin(run, s[1], s[2], s[3]) then line = s[4]; break end
   end
   local _, rsrc = _src(run)
   assert(line, 'run is not a pinned body (read ' .. tostring(rsrc) .. ')')
   local IL_C, nxt = _slot('v1341_next')
   local U = radiant.util
   local tts = rawget(U, 'table_tostring')
   local okt, why = _pin(tts, V.TTS_PIN[1], V.TTS_PIN[2], V.TTS_PIN[3])
   assert(okt, 'table_tostring is not util.lua\'s (read ' .. tostring(why) .. ')')
   local L = radiant.log
   assert(type(L) == 'table', 'radiant.log missing')
   local v127 = rawget(L, '_sperf_v127') == true
   for _, name in ipairs({ 'get_log_level', 'is_enabled', 'return_logger', 'create_logger' }) do
      local p = v127 and V.V127_PINS[name]
      if p then
         local okv, wv = _pin(rawget(L, name), p[1], p[2], p[3])
         assert(okv, name .. ' is not V-127\'s (read ' .. tostring(wv) .. ')')
      else
         local ok, w = _hashed(rawget(L, name), V.LOG_PINS[name], name)
         assert(ok, w)
      end
   end
   if v127 then
      local ok, w = _hashed(rawget(L, '_sperf_v127_stock_create'), V.LOG_PINS.create_logger, 'V-127\'s stock create_logger')
      assert(ok, w)
   end
   local oke, we = _hashed(rawget(_G, '__get_current_module_name'), V.ENV_PIN, '__get_current_module_name')
   assert(oke, we)
   assert(rawget(L, 'DETAIL') == DETAIL, 'Log.DETAIL changed: ' .. tostring(rawget(L, 'DETAIL')))
   local get_level = rawget(L, 'get_log_level')
   local cat = (V.module_name(debug.getinfo(run, 'S').source) or 'c') .. '.crafter'
   local level = get_level(cat)
   assert(type(level) == 'number', 'log level for ' .. cat .. ' is ' .. type(level))
   return { run = run, line = line, IL = IL_C, next = nxt, U = U, tts = tts, get_level = get_level, cat = cat, level = level }
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   local keys = { 'v1335_fix', 'v1339_fix', 'v1341_fix', 'v1342_fix' }
   if radiant.util.get_config('patches_enabled', true) == false then
      for _, k in ipairs(keys) do log:always('PATCH %s SKIPPED (patches disabled -- baseline mode)', k) end
      return
   end
   local want, err, text = {}, {}, {}
   for _, k in ipairs(keys) do want[k] = radiant.util.get_config(k, true) ~= false end
   local ok, why
   -- every check of one switch before its first slot is written
   local p35, p39, p41, p42
   if want.v1335_fix then
      ok, why = pcall(function()
         local C, fc = _slot('v1335_change')
         local _, fs = _slot('v1335_set')
         p35 = { C = C, change = fc, set = fs }
      end)
      if not ok then err.v1335_fix = tostring(why) end
   end
   if want.v1339_fix then
      ok, why = pcall(function()
         local C, f = _slot('v1339')
         p39 = { C = C, f = f }
      end)
      if not ok then err.v1339_fix = tostring(why) end
   end
   if want.v1341_fix then
      ok, why = pcall(function() p41 = _plan1341() end)
      if not ok then err.v1341_fix = tostring(why) end
   end
   if want.v1342_fix then
      ok, why = pcall(function()
         local C, f = _slot('v1342')
         local _, co = _slot('v1342_check_off')
         _slot('v1342_init')
         local efl = _class('stonehearth.lib.entity_forms.entity_forms_lib')
         assert(type(efl) == 'table' and type(efl.get_forms) == 'function', 'entity_forms_lib.get_forms missing')
         assert(type(radiant.entities.is_material) == 'function', 'radiant.entities.is_material missing')
         p42 = { C = C, f = f, check_off = co, get_forms = efl.get_forms }
      end)
      if not ok then err.v1342_fix = tostring(why) end
   end
   if p35 and not err.v1335_fix then
      V.orig.change_score, V.orig._set_score = p35.change, p35.set
      _stock_change, _stock_set = p35.change, p35.set
      p35.C.change_score = _w1335_change(p35.change)
      p35.C._set_score = _w1335_set(p35.set)
      V.on.v1335_fix = true
   end
   if p39 and not err.v1339_fix then
      V.orig._update_score_for_item = p39.f
      p39.C._update_score_for_item = _w1339(p39.f)
      V.on.v1339_fix = true
   end
   if p41 and not err.v1341_fix then
      _site_fn, _site_line, _cat, _get_level, _tts_orig = p41.run, p41.line, p41.cat, p41.get_level, p41.tts
      V.orig.get_next_ingredient, V.orig.table_tostring, V.orig.run = p41.next, p41.tts, p41.run
      p41.IL.get_next_ingredient = _next_ingredient(p41.next)
      p41.U.table_tostring = _table_tostring
      V.category, V.site_line = p41.cat, p41.line
      text.v1341_fix = string.format(TEXT.v1341_fix, p41.cat, tostring(p41.level))
      V.on.v1341_fix = true
   end
   if p42 and not err.v1342_fix then
      _get_forms, _check_off = p42.get_forms, p42.check_off
      V.orig._check_off_crafter_pack_ingredients = p42.f
      p42.C._check_off_crafter_pack_ingredients = _check_off_pack(p42.f)
      V.on.v1342_fix = true
   end
   for _, k in ipairs(keys) do
      if not want[k] then
         log:always('PATCH %s SKIPPED (kill switch mods.aoc.%s=false)', k, k)
      elseif err[k] then
         log:always('PATCH %s SKIPPED err=%s', k, err[k])
      else
         log:always('PATCH %s INSTALLED (%s)', k, text[k] or TEXT[k])
      end
   end
   pcall(function() require('lib.perf_counters').register('v1335', _c) end)
end

function V.state()
   local o = {}
   for k, v in pairs(_c) do o[k] = v end
   for _, k in ipairs({ 'v1335_fix', 'v1339_fix', 'v1341_fix', 'v1342_fix' }) do o['on_' .. k] = V.on[k] and 1 or 0 end
   o.category = V.category
   if _get_level and _cat then
      local okl, lvl = pcall(_get_level, _cat)
      o.level = okl and lvl or -1
   end
   return o
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2bd9128b
