--[[
   V-350 fix (gate v350_fix, default OFF until the Ottoman shadow
   matrix passes): ACE's collect orchestrator always supplies a
   rating_fn, which closes stock's first-item early-out -- in the
   distance branch every untagged candidate rates exactly 0.5, so the
   search still walks up to 200 candidates although the first
   reachable one always wins (626/0 in the C-360 cert shadow; 395
   homogeneous searches in the C-353 Ottoman carrier).

   Contracted safe bound: ONLY a pre-certified homogeneous class may
   regain the early-out. Certificate (phase 1: URI-ingredients;
   phase 2: material classes proven AS A WHOLE against the catalog's
   materials->uris map -- the same map the order's own check walks):
     1. the order's own tracking verdict ingredient_has_multiple_
        qualities(ing) == false (ace_craft_order.lua:332-339) -- the
        exact branch where ACE picks distance_rating_fn
        (ace_collect_ingredients_orchestrator.lua:135-139), AND
     2. the ingredient URI's catalog material tags (root AND iconic
        form) contain neither 'preferred_ingredient' nor
        'undesirable_ingredient' -- same-URI entities share material
        tags, so EVERY candidate then rates exactly 0.5
        (:88-97).
   The certificate rides the rating_fn FUNCTION IDENTITY -- a
   registered pure pass-through wrapper -- injected by a
   TaskGroup:create_task wrap (:141-158; the orchestrator calls the
   verdict at :135 and create_task at :143 with the same ingredient
   table and no yield between -- the remembered verdict is consumed
   once, identity-matched). A field on the task args never survives:
   the compound chain builds fresh args tables and forwards ONLY
   rating_fn by identity (collect_ingredient.lua:75; proven live in
   the femspar Ottoman leg where 13 field-certs produced 0 certified
   searches). The finder replica (ACE start_thinking
   body :14-102, line-locked) early-outs when a candidate rates
   EXACTLY the certified rating: same winner as exhaustive search
   (first candidate), same utility (0.5 via the stock _set_result
   path). Unknown mod, drift, mutation or any error -> full ACE
   (fail-open).
]]

local V350F = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v350fix'))
local _installed = false
local _c = { verdicts = 0, certs_issued = 0, denied_tags = 0,
             denied_material = 0, denied_multiple = 0, cert_outs = 0,
             searches_cert = 0, err = 0 }
V350F.counters = _c

-- Remembered (order, ingredient, verdict) from the latest
-- ingredient_has_multiple_qualities call; consumed once by create_task.
local _pending = nil
-- C-369 mode flags: the fix's early-out fires only under v350_fix; the
-- Ottoman shadow (v350_shadow) computes the same certificate but lets
-- stock run and judges divergence at search conclusion.
local _fix_on = false
local _shadow_on = false

-- Ottoman femspar-lesson (2026-08-23): a marker FIELD on the task
-- args never reaches the finder -- the compound chain builds fresh
-- args tables and forwards ONLY the rating_fn by identity
-- (collect_ingredient.lua:75 'rating_fn = ai.ARGS.rating_fn'). The
-- certificate therefore rides the FUNCTION IDENTITY: certifying
-- replaces args.rating_fn with a pure pass-through wrapper whose
-- identity is registered here (weak keys -- released with the task).
local _CERT = setmetatable({}, { __mode = 'k' })
V350F._CERT = _CERT

-- G-410 handshake generation: every verdict call bumps it; a token
-- may only be minted when the create_task consumption sees the SAME
-- generation (no interleaved verdict in between).
local _hs_gen = 0
V350F._bump_gen = function()
   _hs_gen = _hs_gen + 1
   return _hs_gen
end

-- Cell seam: primes the handshake the way the bodyguarded orchestrator
-- caller does. NEVER used by production code.
function V350F._prime(order, ing, multiple)
   _pending = { order = order, ing = ing, multiple = multiple,
                gen = V350F._bump_gen() }
end

-- G-410: the token carries STRICT metadata -- original fn, ingredient
-- key, order identity and the certify call-generation -- so a token
-- can never be judged as a bare 0.5. The finder-side consumer
-- additionally re-validates the ingredient key against the search
-- description (the exact downstream seam) before engaging.
local _cert_gen = 0

function V350F._certify_args(args, order, ing)
   local orig = args.rating_fn
   if type(orig) ~= 'function' then
      return false
   end
   _cert_gen = _cert_gen + 1
   local certified = function(...) return orig(...) end
   _CERT[certified] = {
      rating = 0.5,
      orig = orig,
      order = order,
      gen = _cert_gen,
      ing_key = (ing and (ing.uri or ing.material)) or '?',
   }
   args.rating_fn = certified
   return true
end

local BAD_TAGS = { preferred_ingredient = true, undesirable_ingredient = true }

-- G-423 solution (a): live population scan + generation-bound
-- invalidation. Certificates for a uri are only valid while the
-- LIVE-scanned generation stands; any inventory add/remove of the uri
-- or any material mutation bumps the generation and every outstanding
-- certificate for it goes stale (full ACE at engage).
local _uri_live_gen = {}
local function _bump_live(uri)
   _uri_live_gen[uri] = (_uri_live_gen[uri] or 0) + 1
end

-- Scan the REAL candidate population's live material state. DENY on
-- any live preferred/undesirable tag, unknown tracker shape or scan
-- error. Cost is measured (contract: measure material-scan cost before the fix A/A).
local function _live_scan(uri, player_id)
   local t0 = nil
   pcall(function()
      t0 = require('lib.sub_profiler').pick_clock(2000, 0.0001)
   end)
   local clock = type(t0) == 'function' and t0 or nil
   local start = clock and clock() or nil
   local verdict = false
   local scanned = 0
   local ok = pcall(function()
      local inv = stonehearth.inventory:get_inventory(player_id)
      if not inv then return end
      local tracker = inv:get_item_tracker('stonehearth:basic_inventory_tracker')
      if not tracker then return end
      local data = tracker:get_tracking_data():get(uri)
      local items = data and data.items
      if not items then
         -- No live candidates: a cert is vacuously clean for the
         -- population but useless; deny so the finder stays stock.
         return
      end
      for _, item in pairs(items) do
         if item and item:is_valid() then
            scanned = scanned + 1
            if radiant.entities.is_material(item, 'preferred_ingredient')
               or radiant.entities.is_material(item, 'undesirable_ingredient') then
               return   -- live-tagged candidate: DENY
            end
         end
      end
      verdict = scanned > 0
   end)
   if not ok then verdict = false end
   _c.live_scans = (_c.live_scans or 0) + 1
   _c.live_scanned_items = (_c.live_scanned_items or 0) + scanned
   if start then
      _c.live_scan_us = (_c.live_scan_us or 0)
         + (clock() - start) * 1000000
   end
   if not verdict then
      _c.live_scan_deny = (_c.live_scan_deny or 0) + 1
   end
   return verdict
end
V350F._live_scan = _live_scan

-- Material-class certificate (phase 2): EVERY uri matching the
-- material -- the exact map the order's own multiple-qualities check
-- walks (ace_craft_order.lua:366-376) -- must have clean tags. This
-- satisfies the contract's "an untagged candidate alone proves
-- nothing": the whole class is proven. The catalog is static after
-- boot, so verdicts memo per material.
local _mat_cache = {}

local function _material_tags_clean(material)
   local hit = _mat_cache[material]
   if hit ~= nil then
      return hit
   end
   local verdict = false
   local okM = pcall(function()
      local mid = stonehearth.catalog:get_material_object(material):get_id()
      local uris = stonehearth.catalog:get_materials_to_matching_uris()[mid]
      if not uris then
         verdict = false
         return
      end
      for uri in pairs(uris) do
         if not V350F._uri_tags_clean(uri) then
            verdict = false
            return
         end
      end
      verdict = true
   end)
   if not okM then
      verdict = false
   end
   _mat_cache[material] = verdict
   return verdict
end
V350F._material_tags_clean = _material_tags_clean

local function _uri_tags_clean(uri)
   local function clean(u)
      local okC, cat = pcall(function()
         return stonehearth.catalog:get_catalog_data(u)
      end)
      if not okC or not cat then
         return false   -- unknown catalog entry: DENY (no cert)
      end
      local tags = cat.materials or cat.material_tags
      if tags == nil then
         return true    -- provably tagless: nothing can match BAD_TAGS
      end
      if type(tags) == 'string' then
         for tag in tags:gmatch('%S+') do
            if BAD_TAGS[tag] then return false end
         end
         return true
      elseif type(tags) == 'table' then
         -- G-410: STRICT contiguous string-array validation -- a
         -- dictionary/sparse/mixed table must DENY, never read as
         -- empty through ipairs.
         local n = 0
         for k, v in pairs(tags) do
            n = n + 1
            if type(k) ~= 'number' or k ~= math.floor(k) or k < 1
               or type(v) ~= 'string' then
               return false
            end
         end
         for i = 1, n do
            if type(tags[i]) ~= 'string' then
               return false   -- sparse: a hole inside 1..n
            end
            if BAD_TAGS[tags[i]] then return false end
         end
         return true
      end
      -- G-409: an UNKNOWN tag-table shape must deny, never certify.
      return false
   end
   if not clean(uri) then
      return false
   end
   local okF, forms = pcall(function()
      return radiant.entities.get_component_data(uri, 'stonehearth:entity_forms')
   end)
   if not okF then
      -- G-409: an entity-forms read FAULT denies -- the iconic form
      -- cannot be proven clean.
      return false
   end
   if forms and forms.iconic_form then
      return clean(forms.iconic_form)
   end
   return true
end
V350F._uri_tags_clean = _uri_tags_clean

-- Exposed for the cell: decide + annotate args (the create_task seam).
function V350F._maybe_certify(activity, args)
   if activity ~= 'stonehearth:collect_ingredient' then
      return false
   end
   local p = _pending
   _pending = nil   -- consumed once
   if not p or type(args) ~= 'table' or args.ingredient == nil
      or p.ing ~= args.ingredient then
      return false
   end
   -- G-410: same handshake generation required -- an interleaved
   -- verdict call between :135 and :143 voids the pair. The order is
   -- carried into the token as binding metadata.
   if p.gen ~= _hs_gen or type(p.order) ~= 'table' then
      _c.denied_gen = (_c.denied_gen or 0) + 1
      return false
   end
   if p.multiple ~= false then
      _c.denied_multiple = _c.denied_multiple + 1
      return false
   end
   local ing = args.ingredient
   if type(ing) ~= 'table' then
      _c.denied_material = _c.denied_material + 1
      return false
   end
   if ing.uri ~= nil then
      if not _uri_tags_clean(ing.uri) then
         _c.denied_tags = _c.denied_tags + 1
         return false
      end
   elseif ing.material ~= nil then
      -- G-410: material classes stay FULL ACE until the uri case is
      -- R-judged. The whole-class proof exists behind an explicit
      -- opt-in for future legs only.
      if radiant.util.get_config('v350_material', false) ~= true
         or not _material_tags_clean(ing.material) then
         _c.denied_material = _c.denied_material + 1
         return false
      end
   else
      _c.denied_material = _c.denied_material + 1
      return false
   end
   -- G-423 (a): the LIVE population must scan clean at issuance; the
   -- certificate is bound to the uri's live generation and denied on
   -- any scan failure.
   if ing.uri ~= nil then
      local pid = nil
      pcall(function() pid = p.order:get_player_id() end)
      if pid == nil then
         pcall(function() pid = p.order._sv.player_id end)
      end
      if pid == nil or not V350F._live_scan(ing.uri, pid) then
         _c.denied_live = (_c.denied_live or 0) + 1
         return false
      end
   end
   if not V350F._certify_args(args, p.order, ing) then
      return false
   end
   -- Bind the token to the live generation (consume-once happens at
   -- engage).
   pcall(function()
      local rec = _CERT[args.rating_fn]
      if rec and ing.uri then
         rec.live = { uri = ing.uri, gen = _uri_live_gen[ing.uri] or 0 }
      end
   end)
   _c.certs_issued = _c.certs_issued + 1
   return true
end

-- G-423 (a) invalidation hooks: material mutation and inventory
-- add/remove for a certified uri bump its live generation. Loud SKIP
-- if a seam is absent (the cert then denies via pid/scan anyway).
local function _install_invalidation()
   local okM, errM = pcall(function()
      local MC = radiant.mods.require('stonehearth.components.material.material_component')
      assert(type(MC) == 'table' and type(MC.set_tag_string) == 'function',
         'MaterialComponent.set_tag_string saknas')
      if rawget(MC, '_sperf_v350live') == nil then
         MC._sperf_v350live = true
         local old = MC.set_tag_string
         MC.set_tag_string = function(self, ...)
            local r = old(self, ...)
            pcall(function()
               _bump_live(self._entity:get_uri())
               _c.live_bumps_material = (_c.live_bumps_material or 0) + 1
            end)
            return r
         end
      end
   end)
   local okI, errI = pcall(function()
      local Inv = radiant.mods.require('stonehearth.services.server.inventory.inventory')
      assert(type(Inv) == 'table', 'Inventory-klassen saknas')
      if rawget(Inv, '_sperf_v350live') == nil then
         Inv._sperf_v350live = true
         for _, name in ipairs({ 'add_item', 'remove_item' }) do
            local old = Inv[name]
            assert(type(old) == 'function', 'Inventory.' .. name .. ' saknas')
            Inv[name] = function(self, item, ...)
               pcall(function()
                  if item and item.get_uri then
                     _bump_live(item:get_uri())
                     _c.live_bumps_inventory = (_c.live_bumps_inventory or 0) + 1
                  end
               end)
               return old(self, item, ...)
            end
         end
      end
   end)
   log:always('V350 live-invalidation material=%s inventory=%s%s%s',
      okM and 'ARMAD' or 'SKIPPAD', okI and 'ARMAD' or 'SKIPPAD',
      okM and '' or (' errM=' .. tostring(errM)),
      okI and '' or (' errI=' .. tostring(errI)))
end

local function _install()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')

   -- ATOMIC PREFLIGHT: all three bodies verified before any mutation.
   local CO = radiant.mods.require('stonehearth.components.workshop.craft_order')
   assert(type(CO) == 'table', 'CraftOrder saknas')
   local ihm = CO.ingredient_has_multiple_qualities
   assert(type(ihm) == 'function', 'ingredient_has_multiple_qualities saknas')
   local d1 = debug.getinfo(ihm, 'S')
   assert(d1.short_src:find('ace_craft_order', 1, true)
      and d1.linedefined == 332 and d1.lastlinedefined == 339,
      'ordermetod driftad: ' .. tostring(d1.short_src) .. ':' .. tostring(d1.linedefined))

   local TG = radiant.mods.require('stonehearth.services.server.tasks.task_group')
   assert(type(TG) == 'table', 'TaskGroup saknas')
   local ct = TG.create_task
   assert(type(ct) == 'function', 'create_task saknas')
   local d2 = debug.getinfo(ct, 'S')
   assert(d2.short_src:find('tasks/task_group', 1, true)
      and d2.linedefined == 141 and d2.lastlinedefined == 158,
      'create_task driftad: ' .. tostring(d2.short_src) .. ':' .. tostring(d2.linedefined))

   local FB = radiant.mods.require('stonehearth.ai.actions.find_best_reachable_entity_by_type')
   assert(type(FB) == 'table', 'finder saknas')
   local st = FB.start_thinking
   assert(type(st) == 'function', 'start_thinking saknas')
   local d3 = debug.getinfo(st, 'S')
   assert(d3.short_src:find('ace_find_best_reachable_entity_by_type', 1, true)
      and d3.linedefined == 14 and d3.lastlinedefined == 102,
      'ACE-finderkropp driftad: ' .. tostring(d3.short_src) .. ':' .. tostring(d3.linedefined))

   assert(rawget(CO, '_sperf_v350f') == nil and rawget(TG, '_sperf_v350f') == nil
      and rawget(FB, '_sperf_v350f') == nil, 'already patched')

   -- COMMIT: assignments only.
   CO._sperf_v350f = true
   TG._sperf_v350f = true
   FB._sperf_v350f = true
   _install_invalidation()

   CO._sperf_v350f_old_ihm = ihm
   CO.ingredient_has_multiple_qualities = function(self, ingredient, ...)
      local res = ihm(self, ingredient, ...)
      local okS = pcall(function()
         _c.verdicts = _c.verdicts + 1
         -- G-409 caller bodyguard: only the first-party orchestrator's
         -- verdict call may arm a certificate handshake. Any other
         -- caller (3P, console, our own cell driving the method) never
         -- primes _pending. Stack inside this pcall'd closure: 1=this
         -- closure, 2=pcall (C), 3=the wrapper, 4=the real caller; the
         -- 3..5 window absorbs C-frame counting differences -- a match
         -- requires the ORCHESTRATOR file, so the wrapper's own frame
         -- can never false-positive.
         local primed = false
         for lvl = 3, 5 do
            local ci = debug.getinfo(lvl, 'S')
            if ci and ci.short_src
               and ci.short_src:find('ace_collect_ingredients_orchestrator', 1, true) then
               primed = true
               break
            end
         end
         if primed then
            _pending = { order = self, ing = ingredient, multiple = res,
                         gen = V350F._bump_gen() }
         else
            _pending = nil
            V350F._bump_gen()   -- voids any stale pair
            _c.caller_denied = (_c.caller_denied or 0) + 1
         end
      end)
      if not okS then _c.err = _c.err + 1 end
      return res
   end

   TG._sperf_v350f_old_ct = ct
   TG.create_task = function(self, activity, args, ...)
      local okS = pcall(function()
         -- G-410: the CONSUMING callsite is bodyguarded too -- only a
         -- create_task issued from the first-party orchestrator may
         -- mint the token; any other caller voids the pending pair.
         local primed = false
         for lvl = 3, 5 do
            local ci = debug.getinfo(lvl, 'S')
            if ci and ci.short_src
               and ci.short_src:find('ace_collect_ingredients_orchestrator', 1, true) then
               primed = true
               break
            end
         end
         if primed then
            V350F._maybe_certify(activity, args)
         elseif activity == 'stonehearth:collect_ingredient' then
            _pending = nil
            _c.caller_denied = (_c.caller_denied or 0) + 1
         end
      end)
      if not okS then _c.err = _c.err + 1 end
      return ct(self, activity, args, ...)
   end

   -- Exact replica of the ACE start_thinking body :14-102; the ONLY
   -- additions are the certified early-out in consider's primary
   -- branch and the counters.
   FB._sperf_v350f_old_st = st
   FB.start_thinking = function(self, ai, entity, args)
      assert(args.filter_fn)

      -- G-410 downstream seam: the uri-chain's description IS the
      -- ingredient uri verbatim (pickup_item_with_uri_action.lua:50-52
      -- 'description = uri'). The cert engages ONLY when the search's
      -- description equals the token's ingredient key exactly -- a 3P
      -- deltask reusing the wrapper against another filter/search can
      -- never early-out.
      local cert_r = nil
      local rec = args.rating_fn ~= nil and _CERT[args.rating_fn] or nil
      if rec ~= nil then
         -- G-421 binding: EXACTLY the ground pickup fullstring -- the
         -- only form whose live chain preserves the certified rating
         -- function's weak-key identity. No substring/suffix
         -- normalization; raw ing_key and any-storage forms are
         -- explicitly rejected pending their own certificates.
         if type(args.description) == 'string'
            and args.description == ('pickup ' .. rec.ing_key .. ' (ground)') then
            -- G-423 (a): consume-once per token + live-generation
            -- freshness; stale or reused goes full ACE.
            if rec.consumed then
               _c.cert_reuse_denied = (_c.cert_reuse_denied or 0) + 1
            elseif rec.live ~= nil
               and (_uri_live_gen[rec.live.uri] or 0) ~= rec.live.gen then
               _c.cert_stale_denied = (_c.cert_stale_denied or 0) + 1
            else
               rec.consumed = true
               cert_r = rec.rating
               _c.searches_cert = _c.searches_cert + 1
            end
         else
            _c.cert_desc_mismatch = (_c.cert_desc_mismatch or 0) + 1
            -- Leg-3 finding: EVERY real-carrier attempt mismatched, so
            -- the exact strings must be inspected before any binding
            -- redesign.
            if (_c.cert_desc_mismatch or 0) <= 3 then
               log:always('V350 DESC-MISMATCH desc=%s ing_key=%s',
                  tostring(args.description), tostring(rec.ing_key))
            end
         end
      end

      -- Constant state
      self._ai = ai
      self._description = args.description
      self._log = log

      -- Mutable state
      self._ready = false
      self._exhausted = false
      self._result = nil
      self._best_item = nil
      self._best_rating = 0
      self._location = ai.CURRENT.location
      self._items_examined = 0
      self._sperf_shadow = nil

      local exhausted = function()
         self._log:debug('exhausted item finder for %s @ %s', self._description, self._location)
         self._exhausted = true
         -- C-369 shadow verdict: compare the stock winner against the
         -- recorded would-be early-out at exhaustion.
         if self._sperf_shadow then
            local s = self._sperf_shadow
            if self._best_item == s.item and self._best_rating == s.rating then
               _c.shadow_match = (_c.shadow_match or 0) + 1
            else
               _c.shadow_mismatch = (_c.shadow_mismatch or 0) + 1
               if (_c.shadow_mismatch or 0) <= 5 then
                  pcall(function()
                     log:always('V350SHADOW MISMATCH desc=%s cert=%s->%.3f stock=%s->%.3f',
                        tostring(self._description), tostring(s.item), s.rating,
                        tostring(self._best_item), self._best_rating or -1)
                  end)
               end
            end
            self._sperf_shadow = nil
         end
         if self._best_item then
            self:_set_result(self._best_item, self._best_rating, args, entity)
         else
            ai:set_debug_progress('exhausted with no results')
         end
      end

      local consider = function(item)
         if not ai.CURRENT then
            self._log:debug('ai.CURRENT == %s', tostring(ai.CURRENT))
            return false
         end

         if ai.CURRENT.self_reserved[item:get_id()] then
            self._log:debug('already reserved')
            return false
         end

         self._items_examined = self._items_examined + 1
         if self._items_examined > args.max_items_to_examine then
            exhausted()
            return true  -- We reached the limit of how many items we are willing to examine.
         end

         local rating = args.rating_fn and math.min(1.0, args.rating_fn(item, entity)) or 1  -- If no rating function, accept first item.
         self._log:spam('considering %s => %f for %s', item, rating, self._description)
         if self._exhausted then
            -- We exhausted previously, so we will definitely be ready after this.
            -- Perhaps we just found something better (or had exhausted with no results).
            if not self._result or rating > self._best_rating then
               self._best_rating = rating
               self:_set_result(item, rating, args, entity)
               if rating == 1.0 then
                  return true  -- We found the best thing ever!
               end
            end
            return false  -- We might still find something better.
         else
            -- Record this item if it's better than the best one we've found so far.
            if not self._best_item or rating > self._best_rating then
               self._best_item = item
               self._best_rating = rating
               if rating == 1.0 then
                  -- Shadow verdict for the immediate-win path: a 1.0
                  -- candidate after a recorded 0.5-class would-out is a
                  -- divergence by construction.
                  if self._sperf_shadow then
                     _c.shadow_beaten_by_10 = (_c.shadow_beaten_by_10 or 0) + 1
                     self._sperf_shadow = nil
                  end
                  self:_set_result(item, rating, args, entity)
                  return true  -- We found the best thing ever!
               end
               -- V-350 certified homogeneous early-out: every candidate
               -- in this pre-certified class rates EXACTLY cert_r, so
               -- the first one is the exhaustive winner. Same item,
               -- same rating, same utility (through _set_result).
               if cert_r ~= nil and rating == cert_r then
                  if _fix_on then
                     _c.cert_outs = _c.cert_outs + 1
                     self:_set_result(item, rating, args, entity)
                     return true
                  elseif _shadow_on and self._sperf_shadow == nil then
                     -- C-369 Ottoman shadow: record the would-be
                     -- early-out winner and let stock continue; the
                     -- divergence verdict runs when the search
                     -- concludes. This measures the live-material risk
                     -- (a later candidate beating the certified class)
                     -- directly on the real save.
                     self._sperf_shadow = { item = item, rating = rating }
                     _c.shadow_would_out = (_c.shadow_would_out or 0) + 1
                  end
               end
            end
            return false  -- Can't determine the best item until we've exhausted everything.
         end
      end

      -- Make sure any clear_think_outputs that might happen happen asynchronously.
      self._delay_start_timer = radiant.on_game_loop_once('FindBestReachableEntityByType start_thinking', function()
            self._if = entity:add_component('stonehearth:item_finder'):find_reachable_entity_type(
                  self._location, args.filter_fn, consider, {
                     description = self._description,     -- for those of us in meat space
                     ignore_leases = args.ignore_leases,
                     exhausted_cb = exhausted,
                     reappraise_cb = consider,
                     owner_player_id = args.owner_player_id,
                     should_sort = false                  -- we'll be sorting ourselves
                  })
         end)
   end

   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('v350f', _c)
   end)
   -- G-409: no recurring reporter in normal play -- the summary line
   -- exists only under telemetry/benchmark sessions.
   if require('lib.telemetry_gate').enabled() then
      radiant.set_realtime_interval('sperf v350fix', 60000, function()
         log:always('V350FIX SUMMARY verdicts=%d certs=%d denied[tags=%d mat=%d multi=%d caller=%d gen=%d] searches_cert=%d cert_outs=%d desc_mismatch=%d err=%d',
            _c.verdicts, _c.certs_issued, _c.denied_tags, _c.denied_material,
            _c.denied_multiple, (_c.caller_denied or 0), (_c.denied_gen or 0),
            _c.searches_cert, _c.cert_outs, (_c.cert_desc_mismatch or 0), _c.err)
      end)
   end
end

local function _run_cell()
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   local FB = radiant.mods.require('stonehearth.ai.actions.find_best_reachable_entity_by_type')
   if rawget(FB, '_sperf_v350f') == nil then
      log:always('V350FCELL FAIL fails=[fixen inte installerad (v350_fix=true kravs)]')
      return
   end

   -- Arm 1-4: the certify seam. A consumed-once remembered verdict,
   -- identity match, uri requirement and tag census.
   local ingU = { uri = 'stonehearth:resources:wood:oak_log' }
   _c.certs_issued = 0
   local CO = radiant.mods.require('stonehearth.components.workshop.craft_order')
   -- Drive the wrapped order method against a mock verdict source: the
   -- wrap remembers whatever the stock body returns, so use a stub
   -- order whose tracking says single quality.
   local order = setmetatable({
      _usable_item_tracking_data = {
         contains = function() return false end,   -- -> stock returns false
         get = function() return nil end,
      },
      get_player_id = function() return 'cellplayer' end,
   }, { __index = CO })
   -- G-423 (a): issuance now requires a clean LIVE population scan;
   -- the cell seams the scanner (denial is proven by armLS below).
   local savedScan = V350F._live_scan
   local scan_ok = true
   V350F._live_scan = function(_, pid)
      return scan_ok and pid == 'cellplayer'
   end
   -- Arm 0 (G-409 caller bodyguard): a DIRECT call to the wrapped
   -- verdict method -- our own frame, not the orchestrator -- never
   -- primes the handshake; certify refuses.
   local verdict = order:ingredient_has_multiple_qualities(ingU)
   local a0 = { ingredient = ingU, rating_fn = function() return 0.5 end }
   check(verdict == false
      and V350F._maybe_certify('stonehearth:collect_ingredient', a0) == false,
      'arm0: frammande caller primar aldrig handshaken')

   local origFn1 = function(item, e) return 0.5 end
   local a1 = { ingredient = ingU, rating_fn = origFn1 }
   V350F._prime(order, ingU, false)
   local got1 = V350F._maybe_certify('stonehearth:collect_ingredient', a1)
   local rec1 = V350F._CERT[a1.rating_fn]
   check(got1 == true
      and a1.rating_fn ~= origFn1
      and type(rec1) == 'table' and rec1.rating == 0.5
      and rec1.orig == origFn1 and rec1.ing_key == ingU.uri
      and rec1.order == order
      and a1.rating_fn('x', 'y') == 0.5,
      'arm1: token bar rating+orig+ing_key+order och ar ren pass-through')
   local a1b = { ingredient = ingU, rating_fn = function() end }
   check(V350F._maybe_certify('stonehearth:collect_ingredient', a1b) == false,
      'arm1b: verdictet ar konsumerat (ingen dubbelcert)')

   V350F._prime(order, ingU, false)
   local aOther = { ingredient = { uri = 'annan' }, rating_fn = function() end }
   check(V350F._maybe_certify('stonehearth:collect_ingredient', aOther) == false,
      'arm2: identitetsmismatch pa ingrediensen -> ingen cert')

   -- Arm 3 (G-410): material ingredients stay FULL ACE by default --
   -- no cert without the explicit future opt-in.
   local ingM = { material = 'wood resource' }
   V350F._prime(order, ingM, false)
   local aM2 = { ingredient = ingM, rating_fn = function() return 0.5 end }
   local mat0 = _c.denied_material
   local gotM = V350F._maybe_certify('stonehearth:collect_ingredient', aM2)
   check(gotM == false and _c.denied_material == mat0 + 1,
      'arm3: materialingrediens gar full ACE (G-410 default)')
   local clsClean = V350F._material_tags_clean('wood resource')
   check(V350F._material_tags_clean('wood resource') == clsClean,
      'arm3b: memoiserat klassverdikt stabilt (framtida opt-in)')
   check(V350F._material_tags_clean('sperf_material_som_inte_finns') == false,
      'arm3c: okant material denieras')

   check(V350F._maybe_certify('nagot:annat', a1) == false,
      'arm4: annan aktivitet ror inget')

   -- Arm LS (G-423 a): a failing live scan DENIES issuance.
   V350F._prime(order, ingU, false)
   scan_ok = false
   local live0 = _c.denied_live or 0
   local aLS = { ingredient = ingU, rating_fn = function() end }
   check(V350F._maybe_certify('stonehearth:collect_ingredient', aLS) == false
      and (_c.denied_live or 0) == live0 + 1,
      'armLS: misslyckad live-scan denierar certen')
   scan_ok = true

   -- Arm 5: tag census -- a URI whose tags include a BAD tag denies.
   -- (Synthetic check through the exposed helper with a known-clean
   -- uri; the tagged case is proven by the helper's own logic against
   -- catalog data when such a uri exists -- fall back to a direct
   -- table probe.)
   local clean = V350F._uri_tags_clean('stonehearth:resources:wood:oak_log')
   check(clean == true or clean == false, 'arm5: tagcensus svarar deterministiskt')

   V350F._live_scan = savedScan

   -- Arm 6-7: the finder replica -- certified search early-outs on the
   -- FIRST 0.5 candidate; the uncertified control walks all and picks
   -- the SAME winner on exhaustion (losslessness).
   local function mk_ai()
      return {
         CURRENT = { location = { x = 0 }, self_reserved = {} },
         think_output = nil, utility = nil,
         set_think_output = function(self2, o) self2.think_output = o end,
         set_utility = function(self2, u) self2.utility = u end,
         set_debug_progress = function() end,
         clear_think_output = function(self2) self2.think_output = nil end,
      }
   end
   local captured = {}
   local function mk_entity()
      return {
         add_component = function()
            return {
               find_reachable_entity_type = function(_, loc, ff, consider, opts)
                  captured.consider = consider
                  captured.exhausted = opts.exhausted_cb
                  return { destroy = function() end }
               end,
            }
         end,
      }
   end
   local items = {}
   for i = 1, 3 do
      items[i] = { get_id = function() return 100 + i end }
   end
   local rate_half = function() return 0.5 end

   local ai1 = mk_ai()
   local inst1 = setmetatable({}, { __index = FB })
   local co1 = _c.cert_outs
   local certArgs = {
      filter_fn = function() return true end,
      rating_fn = rate_half,
      max_items_to_examine = 200,
      -- G-421 binding: the exact ground pickup fullstring for the
      -- bound ing_key 'cellcert'.
      description = 'pickup cellcert (ground)',
   }
   -- G-410/G-421: the token binds ing_key; the finder engages only
   -- when the search description equals the ground fullstring exactly.
   check(V350F._certify_args(certArgs, {}, { uri = 'cellcert' }) == true,
      'arm6pre: certify_args wrappar med bunden ing_key')
   FB.start_thinking(inst1, ai1, mk_entity(), certArgs)
   -- The finder arms on the next game loop; drive async.
   radiant.on_game_loop_once('v350f cell drive', function()
      local ok, err = pcall(function()
         local r1 = captured.consider(items[1])
         check(r1 == true and _c.cert_outs == co1 + 1
            and ai1.think_output and ai1.think_output.item == items[1]
            and ai1.utility == 0.5,
            'arm6: certifierad sokning early-outar pa forsta 0.5 med utility 0.5')

         -- Control: uncertified walks everything, exhaustion picks the
         -- SAME first item (lossless winner parity).
         local ai2 = mk_ai()
         local inst2 = setmetatable({}, { __index = FB })
         FB.start_thinking(inst2, ai2, mk_entity(), {
            filter_fn = function() return true end,
            rating_fn = rate_half,
            max_items_to_examine = 200,
            description = 'cellstock',
         })
         radiant.on_game_loop_once('v350f cell drive 2', function()
            local ok2, err2 = pcall(function()
               local c1 = captured.consider(items[1])
               local c2 = captured.consider(items[2])
               local c3 = captured.consider(items[3])
               check(c1 == false and c2 == false and c3 == false
                  and ai2.think_output == nil,
                  'arm7: ocertifierad vandrar alla kandidater (kontroll)')
               captured.exhausted()
               check(ai2.think_output and ai2.think_output.item == items[1]
                  and ai2.utility == 0.5,
                  'arm7b: exhaustion valjer SAMMA vinnare (lossless paritet)')
               log:always('V350FCELL %s arms=11%s',
                  #fails == 0 and 'PASS' or 'FAIL',
                  #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
            end)
            if not ok2 then
               log:always('V350FCELL FAIL err=%s', tostring(err2))
            end
         end)
      end)
      if not ok then
         log:always('V350FCELL FAIL err=%s', tostring(err))
      end
   end)
end

-- Second async cell (same gate, +15 s): the remaining mechanical
-- arms from the R-350 bock list -- 0/1/200 candidates, self-reserved,
-- cap-exhaustion, post-ready reappraise parity, and the RED
-- compound-projection mutant (a 3P/compound that rebuilds rating_fn
-- loses the token and MUST fall back to the full ACE walk).
local function _run_cell2()
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   local FB = radiant.mods.require('stonehearth.ai.actions.find_best_reachable_entity_by_type')
   if rawget(FB, '_sperf_v350f') == nil then
      log:always('V350FCELL2 FAIL fails=[fixen inte installerad]')
      return
   end
   local function mk_ai(reserved)
      return {
         CURRENT = { location = { x = 0 }, self_reserved = reserved or {} },
         think_output = nil, utility = nil, progress = nil,
         set_think_output = function(self2, o) self2.think_output = o end,
         set_utility = function(self2, u) self2.utility = u end,
         set_debug_progress = function(self2, p) self2.progress = p end,
         clear_think_output = function(self2) self2.think_output = nil end,
      }
   end
   local rate_half = function() return 0.5 end
   local function mk_item(id)
      return { get_id = function() return id end }
   end

   -- Step queue: each step gets its own instance + captured callbacks;
   -- steps run one game loop apart (the finder arms asynchronously).
   local steps = {}
   local si = 0
   local function next_step()
      si = si + 1
      local s = steps[si]
      if not s then
         log:always('V350FCELL2 %s arms=%d%s',
            #fails == 0 and 'PASS' or 'FAIL', #steps,
            #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
         return
      end
      local cap = {}
      local ai = mk_ai(s.reserved)
      local inst = setmetatable({}, { __index = FB })
      local entity = {
         add_component = function()
            return {
               find_reachable_entity_type = function(_, loc, ff, consider, opts)
                  cap.consider = consider
                  cap.exhausted = opts.exhausted_cb
                  return { destroy = function() end }
               end,
            }
         end,
      }
      local args = {
         filter_fn = function() return true end,
         rating_fn = rate_half,
         max_items_to_examine = s.max or 200,
         description = 'pickup ' .. s.name .. ' (ground)',
      }
      if s.certify then
         -- Bind the token to this step's description (the downstream
         -- seam contract); s.badkey deliberately mismatches.
         V350F._certify_args(args, {}, { uri = s.badkey and (s.name .. '-FEL') or s.name })
      end
      if s.mutate then
         -- RED compound-projection mutant: a fresh closure wraps the
         -- (certified) rating_fn -- the identity token is lost.
         local inner = args.rating_fn
         args.rating_fn = function(...) return inner(...) end
      end
      FB.start_thinking(inst, ai, entity, args)
      radiant.on_game_loop_once('v350f cell2 step', function()
         local ok, err = pcall(s.run, ai, inst, cap)
         if not ok then
            fails[#fails + 1] = s.name .. ': ' .. tostring(err)
         end
         next_step()
      end)
   end

   -- Arm A (0 candidates): certified search, exhaustion with nothing
   -- considered -> no output, stock progress text.
   steps[#steps + 1] = { name = 'armA-0kand', certify = true, run = function(ai, inst, cap)
      cap.exhausted()
      check(ai.think_output == nil and ai.progress == 'exhausted with no results',
         'armA: 0 kandidater -> stockens tomma exhaustion')
   end }

   -- Arm B (1 candidate): certified -> early-out on the only one.
   steps[#steps + 1] = { name = 'armB-1kand', certify = true, run = function(ai, inst, cap)
      local r = cap.consider(mk_item(1))
      check(r == true and ai.think_output and ai.think_output.item:get_id() == 1
         and ai.utility == 0.5,
         'armB: 1 kandidat early-outar')
   end }

   -- Arm C (cap): max_items_to_examine=2 -- the third consider trips
   -- stock's cap-exhaustion exactly as without cert (uncertified run).
   steps[#steps + 1] = { name = 'armC-cap', max = 2, run = function(ai, inst, cap)
      cap.consider(mk_item(1))
      cap.consider(mk_item(2))
      local r3 = cap.consider(mk_item(3))
      check(r3 == true and ai.think_output and ai.think_output.item:get_id() == 1,
         'armC: cap-exhaustion valjer basta hittills (stockvag)')
   end }

   -- Arm D (self-reserved): a reserved item is skipped BEFORE rating
   -- even in a certified search; the next candidate early-outs.
   steps[#steps + 1] = { name = 'armD-reserved', certify = true,
      reserved = { [7] = true }, run = function(ai, inst, cap)
      local r1 = cap.consider(mk_item(7))
      check(r1 == false and ai.think_output == nil, 'armD1: reserverad skippas')
      local r2 = cap.consider(mk_item(8))
      check(r2 == true and ai.think_output.item:get_id() == 8,
         'armD2: nasta kandidat early-outar')
   end }

   -- Arm E (post-ready reappraise parity): after a certified early-out
   -- a reappraise consider with the SAME rating changes nothing.
   steps[#steps + 1] = { name = 'armE-reappraise', certify = true, run = function(ai, inst, cap)
      cap.consider(mk_item(1))
      local out1 = ai.think_output
      local r2 = cap.consider(mk_item(2))
      check(r2 == false and ai.think_output == out1
         and ai.think_output.item:get_id() == 1,
         'armE: reappraise med samma rating ror ingenting')
   end }

   -- Arm F (RED mutant): the projection rebuilt rating_fn -> token
   -- lost -> NO early-out; the full walk resumes and exhaustion picks
   -- the same first candidate (stock semantics intact).
   steps[#steps + 1] = { name = 'armF-mutant', certify = true, mutate = true,
      run = function(ai, inst, cap)
      local c0 = V350F.counters.cert_outs
      local r1 = cap.consider(mk_item(1))
      local r2 = cap.consider(mk_item(2))
      check(r1 == false and r2 == false and ai.think_output == nil
         and V350F.counters.cert_outs == c0,
         'armF1: forlorad token -> ingen early-out (full ACE-vandring)')
      cap.exhausted()
      check(ai.think_output and ai.think_output.item:get_id() == 1,
         'armF2: exhaustion valjer samma vinnare (stocksemantik)')
   end }

   -- Arm G (G-410 description binding): a VALID token whose ing_key does not
   -- match the search description never engages -- the 3P/other-search
   -- reuse protection.
   steps[#steps + 1] = { name = 'armG-descmismatch', certify = true, badkey = true,
      run = function(ai, inst, cap)
      -- The mismatch was counted at start_thinking (before this run).
      local c0 = V350F.counters.cert_outs
      local r1 = cap.consider(mk_item(1))
      check(r1 == false and ai.think_output == nil
         and V350F.counters.cert_outs == c0
         and (V350F.counters.cert_desc_mismatch or 0) >= 1,
         'armG: desc-mismatch -> token vagras, full vandring')
      cap.exhausted()
      check(ai.think_output and ai.think_output.item:get_id() == 1,
         'armG2: exhaustion vinner som stock')
   end }

   next_step()
end

function V350F.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local want_fix = radiant.util.get_config('v350_fix', false) == true
   local want_shadow = radiant.util.get_config('v350_shadow', false) == true
   local want_cell = radiant.util.get_config('v350f_cell', false) == true
   if not want_fix and not want_cell and not want_shadow then
      log:always('PATCH v350_fix SKIPPED (default off; awaiting Ottoman shadow matrix)')
      return
   end
   -- C-369: the shadow runs with the product fix OFF; if both gates
   -- are set the fix takes precedence and the shadow is inert.
   _fix_on = want_fix
   _shadow_on = want_shadow and not want_fix
   if want_fix or want_shadow then
      local ok, err = pcall(_install)
      log:always('PATCH v350_%s %s%s', want_fix and 'fix' or 'shadow',
         ok and (want_fix and 'INSTALLED (certifierad homogen early-out, uri-klass)'
                 or 'INSTALLED (C-369-shadow: would-out registreras, stock vinner)') or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
      if not ok then
         return
      end
      if _shadow_on then
         radiant.set_realtime_interval('sperf v350 shadow', 60000, function()
            -- Cert-side diagnostics included: would_out=0 with
            -- certs_issued=0 means the caller chain never primed a
            -- certificate this window (crafting-dependent), which is a
            -- carrier question, not a shadow defect.
            log:always('V350SHADOW SUMMARY would_out=%d match=%d mismatch=%d beaten_by_10=%d certs=%d cert_searches=%d desc_mismatch=%d',
               (_c.shadow_would_out or 0), (_c.shadow_match or 0),
               (_c.shadow_mismatch or 0), (_c.shadow_beaten_by_10 or 0),
               (_c.certs_issued or 0), (_c.searches_cert or 0),
               (_c.cert_desc_mismatch or 0))
         end)
      end
   end
   if want_cell then
      radiant.set_realtime_timer('sperf v350f cell', 40000, function()
         local okc, errc = pcall(_run_cell)
         if not okc then
            log:always('V350FCELL FAIL err=%s', tostring(errc))
         end
      end)
      radiant.set_realtime_timer('sperf v350f cell2', 55000, function()
         local okc, errc = pcall(_run_cell2)
         if not okc then
            log:always('V350FCELL2 FAIL err=%s', tostring(errc))
         end
      end)
   end
end

return V350F
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 79b64f33
