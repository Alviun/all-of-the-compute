--[[
   V-512 census (P17 green research; gate mods.aoc.v512_census, default OFF; server, read-only, single-player only).

   ACE add_order's make branch (ace_craft_order_list.lua:282-294) asks every order list of the player's crafter info
   for _get_ingredient_amount_in_order_list(ingredient) (:599-622) and reads only `.make` (:288-291). The helper
   still prices every maintain order of both lists through the formatted recipe (:625-645, :647-649 ->
   stonehearth_ace/lib/util.lua:103-124: material split, product-material scan, product sums). This census measures
   the real distribution behind the next gate: per helper call the caller (the :289 consumer or other), the maintain
   orders, the distinct formatted recipes among them, their product keys and material entries, the ingredient kind and
   material word count, recipe/type fallbacks and the list/controller forms; per outermost add_order the carrier kind
   (normal, building-bound, recursive child) and recursion depth. For each consumer call it also evaluates, AFTER the
   original returned, the candidate make-only path with its complete passive gate (V512.make_only) and books its gate
   and skip walls next to the original's wall, the gate's fallback reason, and whether its make equals the original's.

   Seams: pass-through wrappers on the live CraftOrderList.add_order and ._get_ingredient_amount_in_order_list (both
   ACE bodies, pinned). A wrapper calls the original with the exact arguments and returns exactly its results; an
   error inside the original propagates unchanged and that call's bookkeeping is skipped. Bookkeeping runs under
   pcall. Nothing is written to game state; the candidate result is never returned. Traffic while V512._cell_active
   is set is booked in a separate cell bucket. No product receipt.
]]

local MPGate = require 'lib.mp_gate'
local TXN = require 'lib.txn_install'

local V512 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v512census'))
local getinfo = debug and debug.getinfo

local COL_PATH = 'stonehearth.components.workshop.craft_order_list'
local CO_PATH = 'stonehearth.components.workshop.craft_order'
local UTIL_PATH = 'stonehearth_ace.lib.util'
local ACE_VERSION_LOCK = '0.9.6.22/0.9.6.22b'   -- lib/ace_version.lua decides
local ACOL = 'ace_craft_order_list.lua'
local CONSUMER_LINE = 289   -- order_list:_get_ingredient_amount_in_order_list(ingredient) inside add_order (:201-359)
local PINS = {
   add_order = { ACOL, 201, 359, '7c3f66cc:5435' },
   helper = { ACOL, 599, 622, '87f92447:1111' },
   product_amount = { ACOL, 625, 645, '09e06581:898' },
   produces_materials = { ACOL, 647, 649, '5f6486ba:263' },
   get_crafter_info = { ACOL, 160, 165, '305c2292:290' },
   order_get_id = { 'craft_order.lua', 122, 124, 'c1e0b07f:170' },
   order_get_recipe = { 'craft_order.lua', 126, 128, '737c5823:98' },
   order_get_condition = { 'craft_order.lua', 145, 147, '5ab29a60:121' },
   util_sum = { 'util.lua', 103, 124, '8df2b3d3:853' },
   cic_get_formatted_recipe = { 'crafter_info_controller.lua', 298, 300, '12b3c8d1:189' },
   cic_get_recipe_key = { 'crafter_info_controller.lua', 302, 304, 'bd9bb00d:149' },
}
V512.PINS = PINS
local COL_SLOTS = { add_order = 'add_order', helper = '_get_ingredient_amount_in_order_list',
                    product_amount = '_get_order_product_amount', produces_materials = '_recipe_produces_materials',
                    get_crafter_info = '_get_crafter_info' }
local ORDER_SLOTS = { order_get_id = 'get_id', order_get_recipe = 'get_recipe', order_get_condition = 'get_condition' }
local CIC_SLOTS = { cic_get_formatted_recipe = 'get_formatted_recipe', cic_get_recipe_key = '_get_recipe_key' }

local EDGES_US = { 5, 10, 25, 50, 100, 250, 1000, 5000 }   -- wall histogram upper bounds, plus one overflow bucket
local EDGES_N = { 0, 1, 4, 9, 49, 199 }                     -- maintain/unique count buckets: 0, 1, 2-4, 5-9, 10-49, 50-199, 200+
local REASONS = { 'to_order_id', 'cold_crafter_info', 'self_form', 'crafter_info_form', 'list_form', 'ingredient_form',
                  'order_form', 'condition_form', 'condition_type', 'recipe_form', 'formatted_form', 'products_form',
                  'product_materials_form', 'uri_value', 'at_least', 'class_drift' }

function V512.body_hash(fn)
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

local function _basename(short_src)
   local s = tostring(short_src):gsub('\\', '/')
   return (s:match('([^/]+)%.lua$') or s) .. '.lua'
end

local function _matches(fn, p)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = getinfo(fn, 'S')
   if not (_basename(d.short_src) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3]) then
      return false, tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
   end
   local h, why = V512.body_hash(fn)
   if h ~= p[4] then return false, 'body ' .. tostring(h or why) .. ' pinned ' .. p[4] end
   return true
end

local function _pin(fn, name)
   local ok, why = _matches(fn, PINS[name])
   assert(ok, name .. ' drifted: ' .. tostring(why))
end

---------------------------------------------------------------------------------------------------------------------
-- The candidate: make-only with a complete passive gate. Reads data with rawget/getmetatable only, calls no getter on
-- maintain orders, and calls the pinned original _get_order_product_amount for make orders in list order (so a make
-- order that throws in the original throws the same error here). Returns true, make or false, reason.
local CERT = { COL = nil, CO = nil, CO_FNS = nil, COL_FNS = nil }
local _cic_cert = setmetatable({}, { __mode = 'k' })   -- controller class table -> its certified getter functions

local function _plain(t) return type(t) == 'table' and getmetatable(t) == nil end

local function _cic_ok(ci)
   if type(ci) ~= 'table' then return false end
   local K = getmetatable(ci)
   if type(K) ~= 'table' then return false end
   for _, slot in pairs(CIC_SLOTS) do
      if rawget(ci, slot) ~= nil then return false end
   end
   local cert = _cic_cert[K]
   if cert == nil then
      cert = {}
      for name, slot in pairs(CIC_SLOTS) do
         local fn = rawget(K, slot)
         if not _matches(fn, PINS[name]) then cert = false; break end
         cert[slot] = fn
      end
      _cic_cert[K] = cert
   end
   if not cert then return false end
   for slot, fn in pairs(cert) do
      if not rawequal(rawget(K, slot), fn) then _cic_cert[K] = nil; return false end
   end
   return _plain(rawget(ci, '_formatted_recipes'))
end

-- Material-independent shape of one formatted recipe (validated once per distinct recipe object per call).
local function _recipe_shape(fr)
   if not _plain(fr) then return 'formatted_form' end
   local products = rawget(fr, 'products')
   if not _plain(products) then return 'products_form' end
   local pm = rawget(fr, 'product_materials')
   if not _plain(pm) then return 'product_materials_form' end
   for match_key, key_map in pairs(pm) do
      if not _plain(key_map) or type(rawget(products, match_key)) ~= 'number' then return 'product_materials_form' end
   end
   return nil
end

-- out (optional): the profile of this call, filled while the gate walks the orders.
function V512.make_only(self, ingredient, to_order_id, out)
   if to_order_id ~= nil then return false, 'to_order_id' end
   local COL, CO = CERT.COL, CERT.CO
   if COL == nil or not rawequal(getmetatable(self), COL) then return false, 'self_form' end
   for slot, fn in pairs(CERT.COL_FNS) do
      if rawget(self, slot) ~= nil or not rawequal(rawget(COL, slot), fn) then return false, 'class_drift' end
   end
   for slot, fn in pairs(CERT.CO_FNS) do
      if not rawequal(rawget(CO, slot), fn) then return false, 'class_drift' end
   end
   local ci = rawget(self, '_crafter_info')
   if ci == nil then return false, 'cold_crafter_info' end
   if not _cic_ok(ci) then return false, 'crafter_info_form' end
   local formatted = rawget(ci, '_formatted_recipes')
   local sv = rawget(self, '_sv')
   if not _plain(sv) then return false, 'list_form' end
   local lists = { rawget(sv, 'orders'), rawget(sv, 'secondary_orders') }
   if not _plain(lists[1]) or not _plain(lists[2]) then return false, 'list_form' end
   if not _plain(ingredient) then return false, 'ingredient_form' end
   local uri, material = rawget(ingredient, 'uri'), rawget(ingredient, 'material')
   if (uri ~= nil and type(uri) ~= 'string') or (material ~= nil and type(material) ~= 'string') then return false, 'ingredient_form' end
   local seen = {}
   local n_make, n_maint, n_unique, n_nil, keys, pms = 0, 0, 0, 0, 0, 0
   local counts = { 0, 0 }
   for li = 1, 2 do
      local list = lists[li]
      local i = 1
      -- ipairs' extent: raw reads up to the first nil
      while rawget(list, i) ~= nil do
         local order = rawget(list, i)
         i = i + 1
         if type(order) ~= 'table' or not rawequal(getmetatable(order), CO) then return false, 'order_form' end
         for _, slot in pairs(ORDER_SLOTS) do
            if rawget(order, slot) ~= nil then return false, 'order_form' end
         end
         local osv = rawget(order, '_sv')
         if not _plain(osv) then return false, 'order_form' end
         local cond = rawget(osv, 'condition')
         if not _plain(cond) then return false, 'condition_form' end
         local ctype = rawget(cond, 'type')
         if ctype == 'make' then
            n_make = n_make + 1
         elseif ctype == 'maintain' or ctype == 'total' then
            -- the skipped pricing must be one the original completes without a throw
            n_maint = n_maint + 1
            local recipe = rawget(order, '_recipe')
            if not _plain(recipe) then return false, 'recipe_form' end
            local key = rawget(recipe, 'recipe_name')
            if key == nil or key == false then key = recipe end
            local fr = rawget(formatted, key)
            if fr == nil or fr == false then
               n_nil = n_nil + 1
            else
               local shape = seen[fr]
               if shape == nil then
                  shape = _recipe_shape(fr) or true
                  seen[fr] = shape
                  if shape == true then
                     n_unique = n_unique + 1
                     for _ in pairs(rawget(fr, 'products')) do keys = keys + 1 end
                     for _ in pairs(rawget(fr, 'product_materials')) do pms = pms + 1 end
                  end
               end
               if shape ~= true then return false, shape end
               if uri ~= nil then
                  local v = rawget(rawget(fr, 'products'), uri)
                  if v ~= nil and v ~= false and type(v) ~= 'number' then return false, 'uri_value' end
               end
               if type(rawget(cond, 'at_least')) ~= 'number' then return false, 'at_least' end
            end
         else
            return false, 'condition_type'
         end
      end
      counts[li] = i - 1
   end
   if out then
      out.n_make, out.n_maint, out.n_unique, out.n_nil, out.keys, out.pms = n_make, n_maint, n_unique, n_nil, keys, pms
      out.n_primary, out.n_secondary = counts[1], counts[2]
   end
   -- the skip: make orders only, the original arithmetic in list order over the same extent
   local make = 0
   for li = 1, 2 do
      local list = lists[li]
      for i = 1, counts[li] do
         local order = rawget(list, i)
         if rawget(rawget(rawget(order, '_sv'), 'condition'), 'type') == 'make' then
            make = make + self:_get_order_product_amount(order, ingredient)
         end
      end
   end
   return true, make
end

---------------------------------------------------------------------------------------------------------------------
-- bookkeeping
local _installed = false
local _live = false
local _c = { err = 0, mp = 0, summaries = 0 }
local function _hist(edges) local h = {}; for i = 1, #edges + 1 do h[i] = 0 end; return h end
local function _bucket(h, edges, v)
   for i = 1, #edges do
      if v <= edges[i] then h[i] = h[i] + 1; return end
   end
   h[#edges + 1] = h[#edges + 1] + 1
end
local function _new_stats()
   local s = { calls = 0, consumer = 0, other = 0, to_order = 0, uri = 0, material = 0, mat_words = _hist({ 1, 2, 3 }),
               orders = 0, make_orders = 0, maint_orders = 0, maint_unique = 0, maint_repeat_calls = 0, recipe_nil = 0,
               product_keys = 0, product_materials = 0, maint_n = _hist(EDGES_N), unique_n = _hist(EDGES_N),
               orig_us = 0, orig_max = 0, orig_h = _hist(EDGES_US), gate_us = 0, skip_us = 0, cand_h = _hist(EDGES_US),
               gate_pass = 0, gate_fail = 0, parity_ok = 0, parity_bad = 0, cand_err = 0, cand_faster = 0, cand_slower = 0,
               reasons = {}, outer_normal = 0, outer_building = 0, recursive = 0, max_depth = 0, depth_resets = 0,
               outer_us = 0, outer_helper_calls = _hist(EDGES_N), first_bad = '' }
   for _, r in ipairs(REASONS) do s.reasons[r] = 0 end
   return s
end
local _nat, _cell = _new_stats(), _new_stats()
V512._cell_active = false
local function _stats() if V512._cell_active then return _cell end return _nat end

local _host_obj, _host_us = nil, nil
local function _bind_clock()
   local h = rawget(_G, '_host')
   if h ~= nil and type(h.get_realtime_us) == 'function' then _host_obj, _host_us = h, h.get_realtime_us end
end
local function _now()
   if _host_us ~= nil then return _host_us(_host_obj) end
   return radiant.get_realtime() * 1000000
end

local _err_logged = false
local function _fault(e)
   _c.err = _c.err + 1
   if not _err_logged then
      _err_logged = true
      log:always('V512CENSUS ERR first=%s', tostring(e))
   end
end

-- caller of the helper wrapper: the :289 consumer inside the pinned add_order, or anything else
local function _caller()
   local d = getinfo(3, 'Sl')
   if d and d.currentline == CONSUMER_LINE and _basename(d.short_src) == ACOL then return true end
   return false
end

local _depth, _outer_calls = 0, 0

local function _observe(self, ingredient, to_order_id, consumer, orig_us, result)
   local s = _stats()
   s.calls = s.calls + 1
   _outer_calls = _outer_calls + 1
   if consumer then s.consumer = s.consumer + 1 else s.other = s.other + 1 end
   if orig_us < 0 then orig_us = 0 end
   s.orig_us = s.orig_us + orig_us
   if orig_us > s.orig_max then s.orig_max = orig_us end
   _bucket(s.orig_h, EDGES_US, orig_us)
   if to_order_id ~= nil then s.to_order = s.to_order + 1 end
   local mat = type(ingredient) == 'table' and rawget(ingredient, 'material')
   if type(mat) == 'string' then
      s.material = s.material + 1
      local words = 0
      for _ in mat:gmatch('%S+') do words = words + 1 end
      _bucket(s.mat_words, { 1, 2, 3 }, words)
   elseif type(ingredient) == 'table' and rawget(ingredient, 'uri') ~= nil then
      s.uri = s.uri + 1
   end
   if not consumer then return end
   local prof = {}
   local t0 = _now()
   local okc, pass, val = pcall(V512.make_only, self, ingredient, to_order_id, prof)
   local t1 = _now()
   if not okc then
      s.cand_err = s.cand_err + 1
      if s.first_bad == '' then s.first_bad = 'candidate threw: ' .. tostring(pass) end
      return
   end
   if not pass then
      s.gate_fail = s.gate_fail + 1
      s.reasons[val] = (s.reasons[val] or 0) + 1
      return
   end
   s.gate_pass = s.gate_pass + 1
   local cand_us = t1 - t0
   if cand_us < 0 then cand_us = 0 end
   s.gate_us = s.gate_us + cand_us   -- gate + skip, one wall (the gate walk dominates; the split is below)
   _bucket(s.cand_h, EDGES_US, cand_us)
   if cand_us < orig_us then s.cand_faster = s.cand_faster + 1 else s.cand_slower = s.cand_slower + 1 end
   local omake = type(result) == 'table' and result.make
   if omake == val then
      s.parity_ok = s.parity_ok + 1
   else
      s.parity_bad = s.parity_bad + 1
      if s.first_bad == '' then s.first_bad = 'make original=' .. tostring(omake) .. ' candidate=' .. tostring(val) end
   end
   s.orders = s.orders + prof.n_make + prof.n_maint
   s.make_orders = s.make_orders + prof.n_make
   s.maint_orders = s.maint_orders + prof.n_maint
   s.maint_unique = s.maint_unique + prof.n_unique
   s.recipe_nil = s.recipe_nil + prof.n_nil
   s.product_keys = s.product_keys + prof.keys
   s.product_materials = s.product_materials + prof.pms
   if prof.n_maint - prof.n_nil > prof.n_unique then s.maint_repeat_calls = s.maint_repeat_calls + 1 end
   _bucket(s.maint_n, EDGES_N, prof.n_maint)
   _bucket(s.unique_n, EDGES_N, prof.n_unique)
end

local function _helper_done(self, ingredient, to_order_id, consumer, t0, ...)
   local t1 = _now()
   local ok, e = pcall(_observe, self, ingredient, to_order_id, consumer, t1 - t0, (...))
   if not ok then _fault(e) end
   return ...
end

local function _make_helper(old)
   return function(self, ingredient, to_order_id)
      if not _live then return old(self, ingredient, to_order_id) end
      local consumer = _caller()   -- a direct call: getinfo level 3 is this wrapper's caller
      local t0 = _now()
      return _helper_done(self, ingredient, to_order_id, consumer, t0, old(self, ingredient, to_order_id))
   end
end

local function _outer_done(s, kind, t0, calls0, ...)
   _depth = _depth - 1
   if kind ~= 'recursive' then
      local us = _now() - t0
      if us > 0 then s.outer_us = s.outer_us + us end
      _bucket(s.outer_helper_calls, EDGES_N, _outer_calls - calls0)
   end
   return ...
end

local function _make_add_order(old)
   return function(self, player_id, recipe, condition, building, associated_orders)
      if not _live then return old(self, player_id, recipe, condition, building, associated_orders) end
      local s = _stats()
      local kind = 'normal'
      if associated_orders ~= nil then kind = 'recursive' elseif building ~= nil then kind = 'building' end
      if kind ~= 'recursive' then
         if _depth ~= 0 then s.depth_resets = s.depth_resets + 1; _depth = 0 end
         if kind == 'building' then s.outer_building = s.outer_building + 1 else s.outer_normal = s.outer_normal + 1 end
      else
         s.recursive = s.recursive + 1
      end
      _depth = _depth + 1
      if _depth > s.max_depth then s.max_depth = _depth end
      return _outer_done(s, kind, _now(), _outer_calls, old(self, player_id, recipe, condition, building, associated_orders))
   end
end

---------------------------------------------------------------------------------------------------------------------
-- rows
local function _h(h) return table.concat(h, '/') end
local function _emit(tag, s, which)
   _c.summaries = _c.summaries + 1
   log:always('V512CENSUS SUMMARY %s src=%s live=%d mp=%d calls=%d consumer=%d other=%d to_order=%d uri=%d material=%d mat_words=%s outer_normal=%d outer_building=%d recursive=%d max_depth=%d depth_resets=%d outer_us=%.0f outer_helper_calls=%s err=%d',
      tag, which, _live and 1 or 0, _c.mp, s.calls, s.consumer, s.other, s.to_order, s.uri, s.material, _h(s.mat_words),
      s.outer_normal, s.outer_building, s.recursive, s.max_depth, s.depth_resets, s.outer_us, _h(s.outer_helper_calls), _c.err)
   log:always('V512CENSUS DIST %s src=%s gated_calls=%d orders=%d make=%d maintain=%d maintain_unique=%d repeat_calls=%d recipe_nil=%d product_keys=%d product_materials=%d maint_n=%s unique_n=%s edges_n=0/1/4/9/49/199',
      tag, which, s.gate_pass, s.orders, s.make_orders, s.maint_orders, s.maint_unique, s.maint_repeat_calls, s.recipe_nil,
      s.product_keys, s.product_materials, _h(s.maint_n), _h(s.unique_n))
   log:always('V512CENSUS TIME %s src=%s orig_us=%.0f orig_max=%.0f orig_h=%s cand_us=%.0f cand_h=%s faster=%d slower=%d edges_us=5/10/25/50/100/250/1000/5000 (candidate measured after the original, warm)',
      tag, which, s.orig_us, s.orig_max, _h(s.orig_h), s.gate_us, _h(s.cand_h), s.cand_faster, s.cand_slower)
   local parts = {}
   for _, r in ipairs(REASONS) do if (s.reasons[r] or 0) > 0 then parts[#parts + 1] = r .. '=' .. s.reasons[r] end end
   log:always('V512CENSUS GATE %s src=%s pass=%d fail=%d reasons=%s parity_ok=%d parity_bad=%d cand_err=%d first_bad=%s',
      tag, which, s.gate_pass, s.gate_fail, #parts > 0 and table.concat(parts, ',') or 'none', s.parity_ok, s.parity_bad, s.cand_err, s.first_bad)
end

function V512.report(tag)
   local ok, e = pcall(_emit, tag or 'REPORT', _nat, 'natural')
   if not ok then _fault(e) end
end

function V512.stats(which) if which == 'cell' then return _cell end return _nat end
function V512.reset_cell() _cell = _new_stats() end

---------------------------------------------------------------------------------------------------------------------
-- install
local function _body(deps)
   return function(t)
      local COL, CO, U = deps.col, deps.co, deps.util
      t:preflight(function()
         assert(require('lib.ace_version').known(deps.version, 'v512_census'), 'ACE ' .. tostring(deps.version) .. ' != locked ' .. ACE_VERSION_LOCK)
         assert(type(COL) == 'table' and type(CO) == 'table' and type(U) == 'table', 'class/module missing')
         assert(rawget(COL, '_aoc_v512c') == nil, 'already patched')
         for name, slot in pairs(COL_SLOTS) do _pin(rawget(COL, slot), name) end
         for name, slot in pairs(ORDER_SLOTS) do _pin(rawget(CO, slot), name) end
         _pin(rawget(U, 'sum_where_all_keys_present'), 'util_sum')
      end)
      local fns, ofns = {}, {}
      for name, slot in pairs(COL_SLOTS) do
         if name ~= 'add_order' and name ~= 'helper' then fns[slot] = rawget(COL, slot) end
      end
      for _, slot in pairs(ORDER_SLOTS) do ofns[slot] = rawget(CO, slot) end
      local helper = _make_helper(rawget(COL, COL_SLOTS.helper))
      local outer = _make_add_order(rawget(COL, COL_SLOTS.add_order))
      t:mut(COL, COL_SLOTS.helper, helper)
      t:fault('after_helper')
      t:mut(COL, COL_SLOTS.add_order, outer)
      t:fault('after_add_order')
      t:sentinel(COL, '_aoc_v512c', true)
      t:commit()
      CERT.COL, CERT.CO, CERT.COL_FNS, CERT.CO_FNS = COL, CO, fns, ofns
      V512.helper_wrapper, V512.add_order_wrapper = helper, outer
   end
end

-- deps = { col, co, util, version, fault_arm }
function V512.arm(deps)
   local ok, err = TXN.run('v512_census', _body(deps), deps.fault_arm)
   if ok then
      _live = not MPGate.latched()
      _bind_clock()
   end
   return ok, err
end

function V512.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v512_census', false) ~= true then
      log:always('PATCH v512_census SKIPPED (gate off)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v512_census SKIPPED (ACE not present)')
      return
   end
   if MPGate.latched() then
      log:always('PATCH v512_census SKIPPED (MP session; single-player census only)')
      return
   end
   local info = radiant.resources.load_json('/stonehearth_ace/version.json')
   local ok, err = V512.arm({ col = radiant.mods.require(COL_PATH), co = radiant.mods.require(CO_PATH),
                              util = radiant.mods.require(UTIL_PATH), version = info and tostring(info.version) })
   if not ok then
      log:always('PATCH v512_census SKIPPED err=%s', tostring(err))
      return
   end
   pcall(MPGate.subscribe, 'v512_census', function()
      _live = false
      _c.mp = 1
   end)
   pcall(function()
      radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
         V512.report('FINAL')
      end)
   end)
   log:always('PATCH v512_census INSTALLED (read-only smart-crafting helper census: consumer :%d, maintain distribution, original vs gated make-only wall and parity; nothing returned from the candidate)', CONSUMER_LINE)
end

V512._debug = function() return { c = _c, cert = CERT, depth = _depth } end
return V512
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f1291c38
