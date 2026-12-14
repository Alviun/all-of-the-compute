--[[
   V-785 catalog alias resolution without the redundant native lookup (kill switch mods.aoc.v785_fix=false; default ON
   since 2026-10-21: census exact for 10589/10589 fast inputs, catalog digest identical with and without, ABBA Ottoman
   load -4.5 s; diagnostics: mods.aoc.v785_verify census, mods.aoc.v785_digest catalog digest).

   ACE catalog_lib.load_catalog (stonehearth_ace/lib/catalog/catalog_lib.lua:65-101) passes every manifest alias of
   every mod -- and the iconic/ghost paths of every entity (:264, :278) -- to _load_json (148-158), which resolves the
   input natively (convert_to_canonical_path) only to test the .json suffix and then loads that path. On a cold
   resource cache each native resolution canonicalises against the file system (boost weakly_canonical/canonical in
   the resource manager). The client builds this catalog inside stonehearth's radiant:init while the server waits
   (sampled Ottoman load 2026-10-21: client catalog 12.3 s CPU, 5.1 s of it in convert_to_canonical_path; 12330
   calls per session).

   AOC's mixinto enables this module in stonehearth_ace/scripts/catalog_scripts.json; load_catalog requires every
   enabled script (37-61) before its alias loop, and the module returns no update_catalog_data, so it adds no
   per-alias callback. The fix replaces catalog_lib._load_json by a resolver that answers without the native lookup
   only where the answer is fixed by the input itself (census 2026-10-21: load_manifest values are expanded to
   '/<mod>/<path>' and the native canonical path is that string without the leading '/'):
     - a manifest alias (aliases, then deprecated_aliases, as load_catalog merges them; a key with two different
       values is excluded) or an absolute path input, whose path is clean (no '.', '..', '//' or '\' segment) and
       whose last component ends in .json: load_json(<path without '/'>, nil, false) -- the same call and cache key
       as stock; the third argument only silences the not-found report, because stock skips a missing file silently
       (its native lookup returns nil);
     - the same with a known non-JSON extension (sounds, scripts, cursors, models, images): nil, as stock (its
       canonical path cannot end in .json);
     - a clean folder form (last component without a '.'): load_json(<folder>/<leaf>.json, nil, false), the file the
       native lookup resolves it to (census rule_folder);
   and every other input -- override targets, alias-to-alias values, unknown mods, conflicting keys, unusual paths --
   goes to the original. A latched multiplayer session, or a server already open to remote players when the catalog
   is built, keeps the original.

   This file runs inside ACE's catalog build in every session: an error escaping it aborts the catalog service and
   the service creation after it (2026-10-21: os.clock, absent from the game's sandbox, cost a boot). Install runs
   under pcall and restores the original on any fault; the resolver itself never raises outside the original's own
   calls. The registry rawset on catalog_lib (__v785 = { wrapper, original, mod }) lets V-098 pin the original.
]]

local V785 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v785'))

-- ACE 0.9.6.22, as the game loads it (same pins as V-098)
local CL_FILES = { 'stonehearth_ace/lib/catalog/catalog_lib.lua', 'stonehearth/lib/catalog/catalog_lib.lua' }
V785.PIN_LOAD_JSON = { 148, 158, '35f0f720:432' }
V785.PIN_LOAD_CATALOG = { 32, 135, '05aafc14:4267' }
-- ACE's radiant.resources override: load_json(uri, enable_caching, report_error_if_nonexistent, replace_existing_cache)
V785.RES_FILES = { 'stonehearth_ace/radiant/modules/resources.lua' }
V785.PIN_RES_LOAD_JSON = { 28, 45, 'f1db75b4:582' }
V785.NONJSON = { ogg = true, wav = true, mp3 = true, lua = true, cur = true, qb = true, png = true, tga = true,
                 jpg = true, dds = true, obj = true, fbx = true, js = true, html = true, css = true, less = true,
                 ttf = true, txt = true }

local _c = { calls = 0, fast_json = 0, fast_skip = 0, fallback = 0, wrapper_us = 0, replayed = 0,
             -- loads whose JSON is not an entity: load_catalog only reads their type (catalog_lib.lua:80-81)
             nonentity = 0, nonentity_us = 0, nonentity_alias = 0, nonentity_alias_us = 0,
             -- census (stock body + comparison)
             convert_us = 0, load_us = 0, loads = 0, rule_json = 0, rule_json_ok = 0, rule_json_nil = 0,
             rule_skip = 0, rule_skip_native_json = 0, rule_none = 0, rule_none_native_json = 0, conflicts = 0 }
V785.counters = _c
local _mismatch, _examples = {}, {}
local _loaded = {}      -- canonical paths a catalog load returned a table for (V-788 uses it as proof of existence)
local _values = {}      -- mod -> merged alias values (false for a key with two different values)
local _state = 'not_run'
local _mode = nil

function V785.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil end
   local len = 0
   for k = sizet, 1, -1 do len = len * 256 + d:byte(12 + k) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil end
   local h = 5381
   for k = 1, #body do h = (h * 33 + body:byte(k)) % 4294967296 end
   return string.format('%08x:%d', h, #body)
end

local function _pinned(fn, pin, files)
   if type(fn) ~= 'function' then return false end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local file_ok = false
   for _, f in ipairs(files or CL_FILES) do
      if src:sub(-#f) == f then file_ok = true end
   end
   return file_ok and d.linedefined == pin[1] and d.lastlinedefined == pin[2] and V785.body_hash(fn) == pin[3]
end

local function _merged(mod)
   local m = _values[mod]
   if m == nil then
      m = {}
      local manifest = radiant.resources.load_manifest(mod)
      if type(manifest) == 'table' then
         for k, v in pairs(manifest.aliases or {}) do m[k] = v end
         for k, v in pairs(manifest.deprecated_aliases or {}) do
            if m[k] ~= nil and m[k] ~= v then m[k] = false; _c.conflicts = _c.conflicts + 1 else m[k] = v end
         end
      end
      _values[mod] = m
   end
   return m
end

-- Paths some mod's manifest overrides (census 2026-10-21: the native lookup of an alias whose target is overridden
-- returns the override's path, e.g. stonehearth:knight:aggro_shout_2 -> stonehearth_ace/...): those keep the original.
local _overridden = nil      -- set of overridden paths; false when it could not be built (everything overridden)
local function _is_overridden(p)
   if _overridden == nil then
      local ok, set = pcall(function()
         local s = {}
         for _, mod in ipairs(radiant.resources.get_mod_list()) do
            local manifest = radiant.resources.load_manifest(mod)
            for k in pairs(type(manifest) == 'table' and manifest.overrides or {}) do
               if type(k) == 'string' then s[k:gsub('^/', ''):lower()] = true end
            end
         end
         return s
      end)
      _overridden = ok and type(set) == 'table' and set or false
   end
   if _overridden == false then return true end
   return _overridden[p:lower()] == true
end

-- 'json', path | 'skip' | nil (no fixed answer: the original decides)
function V785.resolve(input)
   if type(input) ~= 'string' then return nil end
   local v = input
   if input:sub(1, 1) ~= '/' then
      local mod, alias = input:match('^([%w_%-]+):(.+)$')
      if not mod then return nil end
      v = _merged(mod)[alias]
      if type(v) ~= 'string' or v:sub(1, 1) ~= '/' then return nil end
   end
   local p = v:sub(2)
   if p == '' or p:find('\\', 1, true) or p:find('//', 1, true) or p:sub(-1) == '/'
      or ('/' .. p .. '/'):find('/%.%.?/') then
      return nil
   end
   local leaf = p:match('([^/]+)$')
   if leaf:sub(1, 1) == '.' then return nil end
   local ext = leaf:match('%.([%w_]+)$')
   if not ext then
      -- folder form: the native lookup resolves <folder> to <folder>/<leaf>.json (census rule_folder)
      if leaf:find('.', 1, true) then return nil end
      p = p .. '/' .. leaf .. '.json'
      ext = 'json'
   end
   if _is_overridden(p) then return nil end
   -- exact spellings only: stock's suffix test (catalog_lib.lua:152) is case-sensitive, and whether the native
   -- canonical path keeps the case is not certified, so '.JSON' and friends go to the original
   if ext == 'json' then return 'json', p end
   if V785.NONJSON[ext] then return 'skip' end
   return nil
end

local function _note(t, s)
   if #t < 12 then t[#t + 1] = s end
end

local HC = nil
local function _now()
   if HC == nil then return nil end
   return HC.now_us()
end

-- census: compare the stock answer with the rule for one input
local function _tally(input, native)
   local kind, p = V785.resolve(input)
   local native_json = type(native) == 'string' and native:sub(-5) == '.json'
   if kind == 'json' then
      _c.rule_json = _c.rule_json + 1
      if native == p then _c.rule_json_ok = _c.rule_json_ok + 1
      elseif native == nil then _c.rule_json_nil = _c.rule_json_nil + 1; _note(_mismatch, 'json->nil ' .. input)
      else _note(_mismatch, 'json ' .. input .. ' native=' .. tostring(native) .. ' rule=' .. p) end
   elseif kind == 'skip' then
      _c.rule_skip = _c.rule_skip + 1
      if native_json then _c.rule_skip_native_json = _c.rule_skip_native_json + 1; _note(_mismatch, 'skip->json ' .. input .. ' native=' .. native) end
   else
      _c.rule_none = _c.rule_none + 1
      if native_json then _c.rule_none_native_json = _c.rule_none_native_json + 1 end
      if #_examples < 6 then _note(_examples, 'original ' .. input .. ' -> ' .. tostring(native)) end
   end
end

local function _latched_fn()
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
   return function() return true end   -- unreadable gate: the original only
end

local function _install()
   -- AOC's master switch (README: patches_enabled=false skips the patches); this module installs from the catalog
   -- build, outside aoc_server's install lists, so it reads the switch itself
   if radiant.util.get_config('patches_enabled', true) == false then
      _state = 'patches_disabled'
      log:always('PATCH v785_fix SKIPPED (mods.aoc.patches_enabled=false)')
      return
   end
   local verify = radiant.util.get_config('v785_verify', false) == true
   local fix = radiant.util.get_config('v785_fix', true) ~= false
   if not verify and not fix then
      _state = 'kill_switch'
      log:always('PATCH v785_fix SKIPPED (kill switch mods.aoc.v785_fix=false)')
      return
   end
   local cl = radiant.mods.require('stonehearth.lib.catalog.catalog_lib')
   if type(cl) == 'table' and rawget(cl, '__v785') ~= nil then
      _state = 'second_instance'   -- the instance that wrapped this table owns it
      return
   end
   if type(cl) ~= 'table' or not _pinned(cl._load_json, V785.PIN_LOAD_JSON) or not _pinned(cl.load_catalog, V785.PIN_LOAD_CATALOG) then
      _state = 'pin_mismatch'
      log:always('PATCH v785_fix SKIPPED (catalog_lib._load_json/load_catalog drifted from ACE 0.9.6.22)')
      return
   end
   pcall(function()
      local m = require 'lib.host_clock'   -- not a tail call (see above)
      if m.certify() then HC = m end
   end)
   local orig = cl._load_json
   V785._orig = orig
   local res = radiant.resources
   local wrapper
   if verify then
      _mode = 'census'
      wrapper = function(full_alias)
         _c.calls = _c.calls + 1
         local t0 = _now()
         local path = res.convert_to_canonical_path(full_alias)
         local t1 = _now()
         if t0 and t1 then _c.convert_us = _c.convert_us + (t1 - t0) end
         pcall(_tally, full_alias, path)
         -- the original body (catalog_lib.lua:148-158)
         if not path or string.sub(path, -5) ~= '.json' then
            return nil
         end
         local json = res.load_json(path)
         local t2 = _now()
         if t1 and t2 then _c.load_us = _c.load_us + (t2 - t1) end
         _c.loads = _c.loads + 1
         if json ~= nil then _loaded[path] = true end
         return json
      end
   else
      local open = false
      if radiant.is_server then
         local ok, v = pcall(function() return _radiant.sim.is_game_open_to_remote_players() end)
         open = not ok or v == true
         if open then
            local okx, x = pcall(function()
               local m = require 'lib.mp_gate'
               return m.experimental()
            end)
            if okx and x == true then
               open = false
               log:always('V785 server open to remote players, mods.aoc.mp_all_fixes=true: fix stays active (experimental)')
            end
         end
      end
      if open then
         _state = 'mp_open'
         log:always('PATCH v785_fix SKIPPED (server open to remote players: stock catalog)')
         return
      end
      if not _pinned(rawget(res, 'load_json'), V785.PIN_RES_LOAD_JSON, V785.RES_FILES) then
         _state = 'pin_mismatch'
         log:always('PATCH v785_fix SKIPPED (radiant.resources.load_json is not ACE 0.9.6.22)')
         return
      end
      _mode = 'fix'
      local latched = _latched_fn()
      -- V-790 (alias type cache), consulted only for load_catalog's alias-loop call (line 79 of the pinned body)
      local TC = nil
      pcall(function()
         local m = require 'patches.v790_typecache'   -- not a tail call (see _latched_fn)
         if m.attach() then TC = m end
      end)
      V785._tc = TC
      -- the stock answer for one input, without the alias loop's shortcuts (V-1124's fallback)
      V785.load_real = function(full_alias)
         local okr, kind, p = pcall(V785.resolve, full_alias)
         if okr and kind == 'json' then
            local json = res.load_json(p, nil, false)
            if json ~= nil then _loaded[p] = true end
            return json
         elseif okr and kind == 'skip' then
            return nil
         end
         return orig(full_alias)
      end
      -- V-1124 (the whole catalog from a record bound to the mods' content hashes), consulted at the same call site
      local REC = nil
      pcall(function()
         local m = require 'patches.v1124_catalogrecord'   -- not a tail call (see _latched_fn)
         if m.attach(cl, V785) then REC = m end
      end)
      V785._rec = REC
      local getinfo = debug.getinfo
      local function alias_loop_site()
         -- level 1 is this function, 2 the wrapper, 3 the wrapper's caller (load_catalog for the alias loop)
         local info = getinfo(3, 'Sl')
         if not info or info.currentline ~= 79 then return false end
         local src = tostring(info.source or ''):gsub('\\', '/'):lower()
         return src:sub(-#'lib/catalog/catalog_lib.lua') == 'lib/catalog/catalog_lib.lua'
      end
      wrapper = function(full_alias)
         if latched() then return orig(full_alias) end
         -- called directly (no pcall frame): level 3 is the wrapper's caller
         local site = alias_loop_site()
         if REC then
            if site then
               local handled, v = REC.alias(full_alias)
               if handled then
                  _c.replayed = _c.replayed + 1
                  return v
               end
            else
               REC.note_load(full_alias)
            end
         end
         local t0 = _now()
         local okr, kind, p = pcall(V785.resolve, full_alias)
         _c.calls = _c.calls + 1
         if okr and kind == 'json' then
            _c.fast_json = _c.fast_json + 1
            if TC then
               if site and TC.skip(full_alias) then
                  if not TC.verifying() then return nil end
                  local json = res.load_json(p, nil, false)   -- census: the stock result, checked
                  TC.verify_result(json)
                  return json
               end
            end
            local json = res.load_json(p, nil, false)
            local t1 = _now()
            if t0 and t1 then _c.wrapper_us = _c.wrapper_us + (t1 - t0) end
            if json ~= nil then
               _loaded[p] = true
               if type(json) == 'table' and json.type ~= 'entity' then
                  _c.nonentity = _c.nonentity + 1
                  if t0 and t1 then _c.nonentity_us = _c.nonentity_us + (t1 - t0) end
                  if site and TC then
                     _c.nonentity_alias = _c.nonentity_alias + 1
                     if t0 and t1 then _c.nonentity_alias_us = _c.nonentity_alias_us + (t1 - t0) end
                     pcall(TC.record, full_alias)
                  end
               end
            end
            return json
         elseif okr and kind == 'skip' then
            _c.fast_skip = _c.fast_skip + 1
            return nil
         end
         _c.fallback = _c.fallback + 1
         local json = orig(full_alias)
         local t1 = _now()
         if t0 and t1 then _c.wrapper_us = _c.wrapper_us + (t1 - t0) end
         return json
      end
   end
   cl._load_json = wrapper
   rawset(cl, '__v785', { wrapper = wrapper, original = orig, mod = V785 })
   _state = _mode .. '_armed'
   if _mode == 'fix' then
      log:always('PATCH v785_fix INSTALLED (catalog aliases resolve from their manifest value; native lookup kept for overridden and unusual forms)')
   end
end

-- This file is required from inside ACE's load_catalog (catalog_lib.lua:41) in every session: an error escaping it
-- aborts the catalog service and with it the rest of the service creation. Any fault restores the original body.
function V785.install()
   local ok, err = pcall(_install)
   if not ok then
      _state = 'fault'
      pcall(function()
         local cl = radiant.mods.require('stonehearth.lib.catalog.catalog_lib')
         if type(cl) == 'table' and V785._orig then
            cl._load_json = V785._orig
            local reg = rawget(cl, '__v785')
            if type(reg) == 'table' and reg.mod == V785 then rawset(cl, '__v785', nil) end
         end
      end)
      pcall(function() log:always('PATCH v785_fix SKIPPED (fault: %s)', tostring(err)) end)
   end
end

-- Order-independent digest of a catalog table (sorted keys, numbers as %.17g; shared sub-tables are serialised where
-- they occur, depth-capped). Harness only (v785_digest): it walks every entry.
local function _ser(v, depth, out)
   local t = type(v)
   if t == 'table' then
      if depth > 6 then out[#out + 1] = '<deep>'; return end
      local keys = {}
      for k in pairs(v) do keys[#keys + 1] = k end
      table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
      out[#out + 1] = '{'
      for _, k in ipairs(keys) do
         out[#out + 1] = tostring(k)
         out[#out + 1] = '='
         _ser(v[k], depth + 1, out)
         out[#out + 1] = ';'
      end
      out[#out + 1] = '}'
   elseif t == 'number' then
      out[#out + 1] = string.format('%.17g', v)
   else
      out[#out + 1] = t:sub(1, 1) .. tostring(v)
   end
end

function V785.digest(catalog)
   if type(catalog) ~= 'table' then return 'none', 0 end
   local keys = {}
   for k in pairs(catalog) do keys[#keys + 1] = k end
   table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
   local h = 5381
   for _, k in ipairs(keys) do
      local out = { tostring(k), '=' }
      _ser(catalog[k], 1, out)
      local s = table.concat(out)
      local n8 = #s - #s % 8
      for i = 1, n8, 8 do
         -- V-1389: eight bytes into locals, no table per block; the same arithmetic in the same order
         local b1, b2, b3, b4, b5, b6, b7, b8 = s:byte(i, i + 7)
         h = (h * 33 + b1) % 4294967296; h = (h * 33 + b2) % 4294967296; h = (h * 33 + b3) % 4294967296
         h = (h * 33 + b4) % 4294967296; h = (h * 33 + b5) % 4294967296; h = (h * 33 + b6) % 4294967296
         h = (h * 33 + b7) % 4294967296; h = (h * 33 + b8) % 4294967296
      end
      for i = n8 + 1, #s do h = (h * 33 + s:byte(i)) % 4294967296 end
   end
   return string.format('%08x', h), #keys
end

-- True when a catalog load in this VM returned a table for exactly this canonical path (the file exists).
function V785.loaded(p)
   return _loaded[p] == true
end

-- V-1124: the set as a list (written with the catalog record), and the recorded list back into the set of a session
-- that replays the catalog. The record is bound to the mods' content, so the same files exist.
function V785.loaded_list()
   local out = {}
   for p in pairs(_loaded) do out[#out + 1] = p end
   table.sort(out)
   return out
end

function V785.mark_loaded(list)
   for _, p in ipairs(type(list) == 'table' and list or {}) do
      if type(p) == 'string' then _loaded[p] = true end
   end
end

-- What a missing .json path gives with the not-found report off (the fix's call for a missing alias target).
local function _load_absent()
   local j = radiant.resources.load_json('aoc/v785_absent_probe.json', false, false)
   return type(j) .. (type(j) == 'table' and (next(j) == nil and ':empty' or ':nonempty') or '')
end

function V785.report(ctx)
   local cl = radiant.mods.require('stonehearth.lib.catalog.catalog_lib')
   local reg = type(cl) == 'table' and rawget(cl, '__v785')
   if type(reg) == 'table' and reg.mod ~= V785 and type(reg.mod) == 'table' then return reg.mod.report(ctx) end
   -- a session that replayed the catalog loaded no alias: the type cache has nothing to add and must not be rewritten
   if V785._tc and not (V785._rec and V785._rec.replaying()) then
      pcall(V785._tc.finish, ctx)
      pcall(V785._tc.report, ctx)
   end
   if V785._rec then pcall(V785._rec.report, ctx) end
   if radiant.util.get_config('v785_verify', false) ~= true and radiant.util.get_config('v785_digest', false) ~= true then
      if _mode == 'fix' and _c.fast_json + _c.fast_skip > 0 then
         log:always('V785 DELIVERED #1 %s catalog: %d json and %d non-json aliases resolved without the native lookup, %d by the original',
                    tostring(ctx), _c.fast_json, _c.fast_skip, _c.fallback)
      end
      return
   end
   local parts = {}
   for k, v in pairs(_c) do parts[#parts + 1] = string.format('%s=%s', k, tostring(v)) end
   table.sort(parts)
   log:always('V785CENSUS ctx=%s state=%s clock=%s %s', tostring(ctx), _state, HC and 'host_us' or 'none', table.concat(parts, ' '))
   for _, s in ipairs(_examples) do log:always('V785CENSUS ctx=%s example %s', tostring(ctx), s) end
   for _, s in ipairs(_mismatch) do log:always('V785CENSUS ctx=%s mismatch %s', tostring(ctx), s) end
   if _mode == 'census' then
      local ok, a = pcall(_load_absent)
      log:always('V785CENSUS ctx=%s absent_load ok=%s -> %s', tostring(ctx), tostring(ok), tostring(a))
   end
end

function V785.report_digest(ctx, catalog)
   if radiant.util.get_config('v785_digest', false) ~= true then return end
   local t0 = _now()
   local ok, h, n = pcall(V785.digest, catalog)
   local t1 = _now()
   log:always('V785DIGEST ctx=%s ok=%s digest=%s entries=%s us=%s', tostring(ctx), tostring(ok), tostring(h), tostring(n),
              tostring(t0 and t1 and (t1 - t0) or -1))
end

V785.install()

-- V-1125: the server VM's applied manifests are counted from here on, before the first service applies one
pcall(function()
   if radiant.is_server then
      local P = require 'patches.v1125_jsonpack'
      P.early()
   end
end)

return V785
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b2d7a60b
