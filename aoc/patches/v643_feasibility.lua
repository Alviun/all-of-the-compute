--[[
   V-643 (gate v643_fix, default ON since 2026-09-28 under C-720 rule 1 after the corrected fix/control pair and
   G-993; kill switch mods.aoc.v643_fix=false; blue contract G-928 2026-09-11): ACE's CraftOrder:has_ingredients
   (monkey_patches/ace_craft_order.lua:277-330) checks every recipe requirement against the same usable item
   tracker, and the material/uri helpers (:391-463) count matching entities without subtracting what an earlier
   requirement already claimed. A recipe needing one strong bone and one bone is "ready" with a single ogre bone
   that carries both materials, so the order starts work that cannot be completed.

   Fix (Codex's bounded count-only unique-identity feasibility veto): wrap the ACE has_ingredients; MPGate first;
   the stock body runs exactly once and its false/nil result is returned unchanged; an auto-crafter argument keeps
   the stock result. Only after stock said true, and only for an admitted recipe (dense ingredients, each entry
   exactly one uri OR material string, a positive finite integer count, no min_stacks, within the explicit caps), an
   ephemeral snapshot enumerates the SAME tracker items the helpers read (uri resolved to its iconic form exactly
   like _has_uri_ingredients_for_item, material through catalog:get_material_object():get_id() and
   get_materials_to_matching_uris()), canonicalises candidates by valid entity id (one item counts once across all
   buckets and requirements; stacks are never multiplied) and expands counts into slots. Pairwise-disjoint candidate
   sets return the stock true at once; otherwise a standard augmenting-path bipartite matching decides, and the wrapper
   vetoes (false) only when no full assignment exists. Any malformed shape, unknown material, invalid candidate, a
   duplicate id mapping two live objects, a cap overflow or a snapshot error returns the captured stock result before
   any veto (bounded diagnostics). No leases, reservations, inventory writes, caches, timers, listeners, RNG, yields or
   sorting; every table dies on return, so nested calls are independent. Caps: 16 requirements, 32 slots, 128
   candidate ids, 512 bucket lookups, 1024 candidate visits; each requirement collects at most (total slots) distinct
   candidates, which keeps feasibility exact (Hall) and keeps a plentiful background resource inside the budget.

   Certification: has_ingredients and both helpers pinned by file + span + body hash (ACE AD25933F...). Receipt: one
   bounded `V643 DELIVERED #1` on the first natural veto; cell-driven vetoes go to cell_vetoed via V643._cell_active.
]]

local MPGate = require 'lib.mp_gate'

local V643 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v643'))
local _installed = false
local LIMITS = { requirements = 16, slots = 32, candidates = 128, bucket_lookups = 512, visits = 1024 }
V643.LIMITS = LIMITS
local _c = { calls = 0, delegated_mp = 0, stock_false = 0, autocrafter = 0, not_admitted = 0, na_min_stacks = 0,
   na_malformed = 0, na_over_budget = 0, na_unknown_material = 0, na_invalid_candidate = 0, na_duplicate_identity = 0,
   na_snapshot_error = 0, disjoint_fast = 0, matched = 0, vetoed = 0, cell_vetoed = 0, delivered = 0, single_fast = 0 }
V643.counters = _c
V643._cell_active = false
-- V-988 (default on since 0.96.4 after the c146 fix/control cells; kill switch v988_fix=false): a recipe with exactly
-- one ingredient entry can never be vetoed.
-- The snapshot dedupes each requirement's candidates, so _feasible answers 'disjoint' for one requirement, and every
-- non-admitted shape returns the stock true as well. Skipping the snapshot changes no result; only the diagnostics
-- differ (single_fast counts these calls; their disjoint_fast or na_* reason is no longer recorded).
V643.single_fast = false

local FILE = 'ace_craft_order.lua'
local PINS = {
   has_ingredients = { 277, 330, 'c84c3f94:1631' },
   _has_uri_ingredients_for_item = { 391, 427, '2683d748:1176' },
   _has_material_ingredients_for_item = { 429, 463, 'f990aaae:1319' },
}

-- Lua 5.1 dump layout: 12-byte header, then the top-level prototype whose first field is the source string
-- (size_t length + bytes); nested protos carry an empty source. Skipping that string makes the checksum
-- independent of the load path while it still covers code, constants, line info, upvalue names and nested closures.
function V643.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil, 'no dump' end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil, 'dump failed' end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil, 'unexpected size_t ' .. tostring(sizet) end
   local len = 0
   for i = sizet, 1, -1 do len = len * 256 + d:byte(12 + i) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil, 'empty body' end
   local h = 5381
   for i = 1, #body do
      h = (h * 33 + body:byte(i)) % 4294967296
   end
   return string.format('%08x:%d', h, #body)
end

local function _basename(short_src)
   local s = tostring(short_src):gsub('\\', '/')
   return s:match('([^/]+)%.lua$') or s
end

local function _pin(fn, name)
   local p = PINS[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(_basename(d.short_src) .. '.lua' == FILE and d.linedefined == p[1] and d.lastlinedefined == p[2],
      name .. ' drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = V643.body_hash(fn)
   assert(h == p[3], name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. p[3])
   return fn
end

local function _is_object(v)
   local t = type(v)
   return t == 'table' or t == 'userdata'
end

-- Admission + ephemeral snapshot. Returns the requirement list ({count, ids, set} per ingredient) or nil, reason.
function V643._snapshot(order)
   local recipe = order._recipe
   local ingredients = recipe and recipe.ingredients
   if type(ingredients) ~= 'table' then return nil, 'malformed' end
   local n = #ingredients
   local seen_keys = 0
   for _ in pairs(ingredients) do seen_keys = seen_keys + 1 end
   if n == 0 or seen_keys ~= n then return nil, 'malformed' end
   if n > LIMITS.requirements then return nil, 'over_budget' end
   local td = order._usable_item_tracking_data
   if not _is_object(td) or type(td.contains) ~= 'function' or type(td.get) ~= 'function' then return nil, 'malformed' end
   local reqs = {}
   local objects = {}      -- canonical id -> the live object it was first seen as
   local candidates, lookups, visits, slots = 0, 0, 0, 0
   -- Shape and total demand first: the per-requirement candidate cap below is the total slot count.
   for i = 1, n do
      local ing = ingredients[i]
      if type(ing) ~= 'table' then return nil, 'malformed' end
      if ing.min_stacks ~= nil then return nil, 'min_stacks' end
      local has_uri, has_mat = type(ing.uri) == 'string', type(ing.material) == 'string'
      if has_uri == has_mat then return nil, 'malformed' end
      local count = ing.count
      if type(count) ~= 'number' or count < 1 or count ~= math.floor(count) or count == math.huge then return nil, 'malformed' end
      slots = slots + count
      if slots > LIMITS.slots then return nil, 'over_budget' end
   end
   -- A requirement keeps at most `slots` distinct candidates (any of them). This preserves feasibility exactly
   -- (Hall): a slot set touching a capped requirement already has >= slots >= |set| neighbours, and a set of
   -- uncapped requirements keeps its full neighbourhood. A plentiful background resource (183 logs) therefore no
   -- longer exhausts the candidate budget.
   local per_req = slots
   for i = 1, n do
      local ing = ingredients[i]
      local has_uri = type(ing.uri) == 'string'
      local count = ing.count
      local uris = {}
      if has_uri then
         -- the helper's own iconic resolution (:392-398)
         local data = radiant.entities.get_component_data(ing.uri, 'stonehearth:entity_forms')
         uris[1] = (data and data.iconic_form) or ing.uri
      else
         -- the helper's own material resolution (:430-432)
         local mobj = stonehearth.catalog:get_material_object(ing.material)
         local mid = mobj and mobj:get_id()
         if mid == nil then return nil, 'unknown_material' end
         local matching = stonehearth.catalog:get_materials_to_matching_uris()[mid]
         if matching ~= nil and type(matching) ~= 'table' then return nil, 'malformed' end
         for uri in pairs(matching or {}) do uris[#uris + 1] = uri end
      end
      local req = { count = count, ids = {}, set = {} }
      for _, uri in ipairs(uris) do
         if #req.ids >= per_req then break end
         lookups = lookups + 1
         if lookups > LIMITS.bucket_lookups then return nil, 'over_budget' end
         if td:contains(uri) then
            local bucket = td:get(uri)
            local items = bucket and bucket.items
            if type(items) ~= 'table' then return nil, 'malformed' end
            for _, item in pairs(items) do
               if #req.ids >= per_req then break end
               visits = visits + 1
               if visits > LIMITS.visits then return nil, 'over_budget' end
               if not _is_object(item) or type(item.is_valid) ~= 'function' or type(item.get_id) ~= 'function' then return nil, 'malformed' end
               if not item:is_valid() then return nil, 'invalid_candidate' end
               local id = item:get_id()
               if type(id) ~= 'number' then return nil, 'malformed' end
               local known = objects[id]
               if known == nil then
                  candidates = candidates + 1
                  if candidates > LIMITS.candidates then return nil, 'over_budget' end
                  objects[id] = item
               elseif known ~= item then
                  return nil, 'duplicate_identity'
               end
               if not req.set[id] then
                  req.set[id] = true
                  req.ids[#req.ids + 1] = id
               end
            end
         end
      end
      reqs[i] = req
   end
   return reqs
end

-- Pure feasibility on the snapshot: true,'disjoint' | true,'matched' | false,'vetoed'.
function V643._feasible(reqs)
   local seen_any, disjoint = {}, true
   for _, r in ipairs(reqs) do
      for _, id in ipairs(r.ids) do
         if seen_any[id] then disjoint = false; break end
         seen_any[id] = true
      end
      if not disjoint then break end
   end
   if disjoint then return true, 'disjoint' end
   local slots = {}
   for ri, r in ipairs(reqs) do
      for _ = 1, r.count do slots[#slots + 1] = ri end
   end
   local owner = {}   -- candidate id -> slot index
   local function try(s, seen)
      local r = reqs[slots[s]]
      for _, id in ipairs(r.ids) do
         if not seen[id] then
            seen[id] = true
            if owner[id] == nil or try(owner[id], seen) then
               owner[id] = s
               return true
            end
         end
      end
      return false
   end
   for s = 1, #slots do
      if not try(s, {}) then return false, 'vetoed' end
   end
   return true, 'matched'
end

local function _describe(reqs)
   local slots, ids = 0, {}
   for _, r in ipairs(reqs) do
      slots = slots + r.count
      for _, id in ipairs(r.ids) do ids[id] = true end
   end
   local n = 0
   for _ in pairs(ids) do n = n + 1 end
   return slots, n
end

-- Wraps the live CraftOrder class (the ACE mixin's bodies); exposed for the offline test.
function V643._wrap(C)
   assert(type(C) == 'table', 'CraftOrder class missing')
   assert(rawget(C, '_aoc_v643') == nil, 'already patched')
   local old = _pin(C.has_ingredients, 'has_ingredients')
   _pin(C._has_uri_ingredients_for_item, '_has_uri_ingredients_for_item')
   _pin(C._has_material_ingredients_for_item, '_has_material_ingredients_for_item')
   C._aoc_v643 = true
   C.has_ingredients = function(self, auto_crafter)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(self, auto_crafter)
      end
      local r = old(self, auto_crafter)   -- exactly once; its errors propagate
      _c.calls = _c.calls + 1
      if r ~= true then
         _c.stock_false = _c.stock_false + 1
         return r
      end
      if auto_crafter ~= nil then
         _c.autocrafter = _c.autocrafter + 1
         return r
      end
      if V643.single_fast then
         local rec = self._recipe
         local ings = type(rec) == 'table' and rec.ingredients
         if type(ings) == 'table' and next(ings) == 1 and next(ings, 1) == nil then
            _c.single_fast = _c.single_fast + 1
            return r
         end
      end
      local ok, reqs, why = pcall(V643._snapshot, self)
      if not ok then
         _c.not_admitted = _c.not_admitted + 1
         _c.na_snapshot_error = _c.na_snapshot_error + 1
         if _c.na_snapshot_error <= 3 then
            log:error('v643: readiness snapshot failed (stock result kept): %s', tostring(reqs))
         end
         return r
      end
      if not reqs then
         _c.not_admitted = _c.not_admitted + 1
         local key = 'na_' .. tostring(why)
         _c[key] = (_c[key] or 0) + 1
         return r
      end
      local ok2, feasible, how = pcall(V643._feasible, reqs)
      if not ok2 then
         _c.not_admitted = _c.not_admitted + 1
         _c.na_snapshot_error = _c.na_snapshot_error + 1
         if _c.na_snapshot_error <= 3 then
            log:error('v643: feasibility check failed (stock result kept): %s', tostring(feasible))
         end
         return r
      end
      if feasible then
         if how == 'disjoint' then _c.disjoint_fast = _c.disjoint_fast + 1 else _c.matched = _c.matched + 1 end
         return r
      end
      if V643._cell_active then
         _c.cell_vetoed = _c.cell_vetoed + 1
      else
         _c.vetoed = _c.vetoed + 1
         if _c.delivered == 0 then
            _c.delivered = 1
            local slots, n = _describe(reqs)
            log:always('V643 DELIVERED #1 readiness of order %s vetoed: %d requirement slots but no assignment of the %d distinct usable items satisfies them (the shipped check counted the same item for several requirements)',
               tostring(self.get_id and self:get_id() or '?'), slots, n)
         end
      end
      return false
   end
end

local function _install()
   local C = radiant.mods.require('stonehearth.components.workshop.craft_order')
   V643._wrap(C)
end

function V643.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v643_fix', true) == false then
      log:always('PATCH v643_fix SKIPPED (kill switch mods.aoc.v643_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v643_fix %s', ok and 'INSTALLED (craft readiness vetoed only when no distinct-item assignment exists after the shipped check said true; bounded snapshot, no allocation; MP delegates to stock)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v643', _c) end)
      -- the wrapper's MPGate branch runs before this fast path, so multiplayer keeps stock either way
      if radiant.util.get_config('v988_fix', true) ~= false then
         V643.single_fast = true
         log:always('PATCH v988_fix INSTALLED (one-ingredient recipes skip the readiness snapshot that can never veto them)')
      else
         log:always('PATCH v988_fix SKIPPED (kill switch mods.aoc.v988_fix=false)')
      end
   end
end

return V643
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 52a5d95f
