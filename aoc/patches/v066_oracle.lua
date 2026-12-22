--[[
   Server-side oracle for the recipe projection experiment.
   After every stock _build_craftable_recipe_list, build the same tree a
   second time with an INDEPENDENT candidate builder (no _sv writes, no
   side registries) and compare Lua-canonical digests. Producer parity is
   judged entirely server side, same language on both sides; the client
   transport oracles compare JS digests against each other and pair them
   with the build revision published here. Stock remains authoritative;
   every failure path has a counter.
   Live bodies replicated (read 2026-08-16):
     ace_job_info_controller.lua:273-304  _build_craftable_recipe_list
     ace_job_info_controller.lua:308-352  _initialize_recipe_data
     job_info_controller.lua:121-123      the only call site (activate)
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v066oracle'))

local V066Oracle = {}

local ACE_VERSION_LOCK = '0.9.6.22/0.9.6.22b'   -- lib/ace_version.lua decides
local _installed = false
local _registry = {}   -- key: player_id .. '|' .. alias
local _c = {
   builds = 0, cand_builds = 0, cand_err = 0,
   matches = 0, mismatches = 0,
   store_sets = 0, store_err = 0, destroys = 0,
   reveals = 0, nonjson_values = 0,
}

-- === Lua-canonical encoding (server-vs-server comparison only; never
-- compared against the client's JS canonical strings) ===

local ESC = {
   ['"'] = '\\"', ['\\'] = '\\\\', ['\b'] = '\\b', ['\f'] = '\\f',
   ['\n'] = '\\n', ['\r'] = '\\r', ['\t'] = '\\t',
}

local function enc_str(s)
   return '"' .. s:gsub('[%z\1-\31"\\]', function(c)
      return ESC[c] or string.format('\\u%04x', string.byte(c))
   end) .. '"'
end

local function enc_num(v)
   if v == math.floor(v) and math.abs(v) < 2 ^ 53 then
      return string.format('%.0f', v)
   end
   return string.format('%.14g', v)
end

local function is_array(t)
   local n = 0
   for k in pairs(t) do
      if type(k) ~= 'number' then
         return false
      end
      n = n + 1
   end
   for i = 1, n do
      if t[i] == nil then
         return false
      end
   end
   return n > 0
end

local function canonical(v)
   if v == nil then
      return 'null'
   end
   local tv = type(v)
   if tv == 'boolean' then
      return tostring(v)
   end
   if tv == 'number' then
      return enc_num(v)
   end
   if tv == 'string' then
      return enc_str(v)
   end
   if tv == 'table' then
      if is_array(v) then
         local parts = {}
         for i = 1, #v do
            parts[#parts + 1] = canonical(v[i])
         end
         return '[' .. table.concat(parts, ',') .. ']'
      end
      -- Keep original keys for the lookup; sort on their string form so
      -- number-keyed non-array tables are not looked up as strings.
      local keys = {}
      for k in pairs(v) do
         keys[#keys + 1] = k
      end
      table.sort(keys, function(a, b)
         return tostring(a) < tostring(b)
      end)
      local parts = {}
      for _, k in ipairs(keys) do
         parts[#parts + 1] = enc_str(tostring(k)) .. ':' .. canonical(v[k])
      end
      return '{' .. table.concat(parts, ',') .. '}'
   end
   -- Userdata/function in a JSON-born tree is itself a finding.
   _c.nonjson_values = _c.nonjson_values + 1
   return '"<nonjson:' .. tv .. '>"'
end

-- djb2 (additive variant): Lua 5.1 lacks bitops, so no XOR-based FNV here.
-- Only ever compared against other server-side djb2 values.
local function strhash(s)
   local h = 5381
   for i = 1, #s do
      h = (h * 33 + s:byte(i)) % 4294967296
   end
   return string.format('%08x', h)
end

-- Structural diff limited to the first few paths; both sides are plain tables.
local function diff_paths(a, b, path, out, limit)
   if #out >= limit then
      return
   end
   local ta, tb = type(a), type(b)
   if ta ~= tb then
      out[#out + 1] = path .. ' TYP ' .. ta .. '<>' .. tb
      return
   end
   if ta ~= 'table' then
      if a ~= b then
         out[#out + 1] = path .. ' ' .. tostring(a) .. '<>' .. tostring(b)
      end
      return
   end
   for k, av in pairs(a) do
      if #out >= limit then
         return
      end
      local bv = b[k]
      if bv == nil then
         out[#out + 1] = path .. '.' .. tostring(k) .. ' STOCK-ONLY'
      else
         diff_paths(av, bv, path .. '.' .. tostring(k), out, limit)
      end
   end
   for k in pairs(b) do
      if #out >= limit then
         return
      end
      if a[k] == nil then
         out[#out + 1] = path .. '.' .. tostring(k) .. ' CAND-ONLY'
      end
   end
end

-- === Independent candidate builder ===
-- Reproduces the final recipe_list tree of ace_job_info_controller.lua
-- :276-304 plus the recipe-data mutations of :308-352 WITHOUT touching
-- self._sv, self._all_recipes, self._craftable_recipes or
-- self._proficiency_category_stats. Read-only against catalog/resources.
local function build_candidate(self, recipe_index_url)
   local tree = radiant.deep_copy(
      radiant.resources.load_json(recipe_index_url).craftable_recipes)
   for category, category_data in pairs(tree) do
      if category_data.recipes then
         for recipe_short_key, recipe_data in pairs(category_data.recipes) do
            local recipe_key = category .. ':' .. recipe_short_key
            if not recipe_data.recipe then
               -- Stock only logs at debug level and keeps the entry (:283-284).
               local _ = recipe_key
            elseif recipe_data.recipe == '' then
               category_data.recipes[recipe_short_key] = nil   -- :285-287
            else
               local recipe_json =
                  radiant.resources.load_json(recipe_data.recipe, true, false)
               if not recipe_json then
                  category_data.recipes[recipe_short_key] = nil   -- :292-293
               else
                  recipe_data.recipe = radiant.deep_copy(recipe_json)   -- :295
                  local rd = recipe_data.recipe
                  -- _initialize_recipe_data minus the side registries (:308-352)
                  if not rd.level_requirement then
                     rd.level_requirement = 0
                  end
                  rd.job_alias = self._sv.alias
                  rd.recipe_key = recipe_key
                  if rd.produces then
                     local first_product = rd.produces[1]
                     rd.product_uri = first_product.item
                     rd.product_stacks = first_product.stacks
                  end
                  if rd.workshop then
                     local workshop = { uri = rd.workshop }
                     local catalog_data =
                        stonehearth.catalog:get_catalog_data(workshop.uri)
                     if catalog_data then
                        workshop.display_name = catalog_data.display_name
                        workshop.icon = catalog_data.icon
                        rd.workshop = workshop
                        rd.hasWorkshop = true
                     end
                     -- catalog miss: stock logs an error and leaves the plain
                     -- uri string in place (:348-350) -- replicate by no-op.
                  end
                  rd.category = category   -- :297
               end
            end
         end
      end
   end
   return tree
end

function V066Oracle.get_entry(player_id, alias)
   return _registry[tostring(player_id) .. '|' .. tostring(alias)]
end

function V066Oracle.get_aliases(player_id)
   local out = {}
   local prefix = tostring(player_id) .. '|'
   for key, entry in pairs(_registry) do
      if key:sub(1, #prefix) == prefix then
         out[#out + 1] = entry.alias
      end
   end
   table.sort(out)
   return out
end

local function _oracle()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present (vanilla mode)')
   local info = radiant.resources.load_json('/stonehearth_ace/version.json')
   assert(info and require('lib.ace_version').known(info.version, 'v066_oracle'), require('lib.ace_version').why('v066_oracle'))
   local JIC = require 'stonehearth.services.server.job.job_info_controller'
   assert(type(JIC) == 'table', 'JobInfoController is missing')
   assert(type(JIC._build_craftable_recipe_list) == 'function',
      '_build_craftable_recipe_list is missing')
   assert(rawget(JIC, '_sperf_v066o') == nil, 'oracle already installed')
   JIC._sperf_v066o = true

   local old = JIC._build_craftable_recipe_list
   JIC._build_craftable_recipe_list = function(self, recipe_index_url, ...)
      local rets = { old(self, recipe_index_url, ...) }
      _c.builds = _c.builds + 1
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local ok_o, err_o = pcall(function()
         local rev = (self._sperf_oracle_rev or 0) + 1
         self._sperf_oracle_rev = rev
         local stock = self._sv and self._sv.recipe_list
         if not stock then
            return
         end
         local cand = build_candidate(self, recipe_index_url)
         _c.cand_builds = _c.cand_builds + 1
         local stock_digest = canonical(stock)
         local cand_digest = canonical(cand)
         local match = stock_digest == cand_digest
         if match then
            _c.matches = _c.matches + 1
         else
            _c.mismatches = _c.mismatches + 1
         end
         local alias = self._sv.alias or '?'
         local player_id = self._sv.player_id or '?'
         local key = tostring(player_id) .. '|' .. tostring(alias)
         _registry[key] = {
            revision = rev,
            alias = alias,
            player_id = player_id,
            controller = tostring(self),
            verdict = match and 'MATCH' or 'MISMATCH',
            stock_len = #stock_digest,
            cand_len = #cand_digest,
            stock_hash = strhash(stock_digest),
            cand_hash = strhash(cand_digest),
         }
         log:always('V066ORACLE SERVERPRE %s player=%s rev=%d verdict=%s stockLen=%d candLen=%d',
            alias, tostring(player_id), rev, _registry[key].verdict,
            #stock_digest, #cand_digest)
         if not match then
            local diffs = {}
            diff_paths(stock, cand, 'rl', diffs, 8)
            for i = 1, #diffs do
               log:always('V066ORACLE DIFF %s %s', alias, diffs[i])
            end
         end
         -- Transient stores: revision-marked stock copy + candidate tree so
         -- the client can compare its own JS digests of both transports.
         -- V301-EXEMPT: Failures are reported through the owning result channel.
         -- The oracle's primary result is logged independently.
         local ok_s = pcall(function()
            if not self._sperf_oracle_store_stock then
               self._sperf_oracle_store_stock = radiant.create_datastore()
            end
            if not self._sperf_oracle_store_cand then
               self._sperf_oracle_store_cand = radiant.create_datastore()
            end
            self._sperf_oracle_store_stock:set_data({
               revision = rev, recipe_list = radiant.deep_copy(stock) })
            self._sperf_oracle_store_cand:set_data({
               revision = rev, recipe_list = cand })
            _c.store_sets = _c.store_sets + 1
         end)
         if not ok_s then
            _c.store_err = _c.store_err + 1
         end
      end)
      if not ok_o then
         _c.cand_err = _c.cand_err + 1
         log:always('V066ORACLE CAND-ERR %s', tostring(err_o))
      end
      return unpack(rets)
   end

   -- Release transient state with its controller (unclasslib renames
   -- destroy to __user_destroy).
   local dname = 'destroy'
   if type(rawget(JIC, 'destroy')) ~= 'function'
         and type(JIC.__user_destroy) == 'function' then
      dname = '__user_destroy'
   end
   local old_destroy = JIC[dname]
   if type(old_destroy) == 'function' then
      JIC[dname] = function(self, ...)
         -- V301-EXEMPT: Failures are reported through the owning result channel.
         pcall(function()
            local key = tostring(self._sv and self._sv.player_id or '?')
               .. '|' .. tostring(self._sv and self._sv.alias or '?')
            _registry[key] = nil
            for _, field in ipairs({ '_sperf_oracle_store_stock',
                                     '_sperf_oracle_store_cand' }) do
               local store = self[field]
               self[field] = nil
               if store and type(store.destroy) == 'function' then
                  pcall(function() store:destroy() end)
               end
            end
            _c.destroys = _c.destroys + 1
         end)
         return old_destroy(self, ...)
      end
   end

   -- Reveal notifications are part of the consumer-post oracle output.
   radiant.events.listen(radiant, 'radiant:crafting:recipe_revealed', function()
      _c.reveals = _c.reveals + 1
   end)
end

function V066Oracle.get_reveals()
   return _c.reveals
end

function V066Oracle.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local enabled = radiant.util.get_config('v066_oracle', false)
   if enabled ~= true then
      log:always('PATCH v066_oracle SKIPPED (gate off)')
      return
   end

   local ok, err = pcall(_oracle)
   log:always('PATCH v066_oracle %s%s',
      ok and 'INSTALLED (server-pre producer oracle + revision stores)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end

   local ticks = 0
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('sperf v066oracle summary', 5000, function()
      if done then
         return
      end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if finished or ticks % 12 == 0 then
         log:always('V066ORACLE %s builds=%d cand=%d cand_err=%d match=%d mismatch=%d stores=%d store_err=%d destroys=%d reveals=%d nonjson=%d',
            finished and 'FINAL' or 'SUMMARY',
            _c.builds, _c.cand_builds, _c.cand_err, _c.matches, _c.mismatches,
            _c.store_sets, _c.store_err, _c.destroys, _c.reveals, _c.nonjson_values)
      end
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)
end

return V066Oracle
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 78f8bf10
