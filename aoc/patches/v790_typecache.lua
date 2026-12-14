--[[
   V-790 catalog alias type cache (kill switch mods.aoc.v790_fix=false; default ON since 2026-10-22: census 2444/2444
   skipped aliases confirmed non-entity in three catalogs, catalog digest identical, Ottoman ABBA load -1.4 s and game
   start -1.3 s; census mods.aoc.v790_verify).

   ACE catalog_lib.load_catalog loads every manifest alias of every mod (catalog_lib.lua:77-81) and keeps only those
   whose JSON has type 'entity'; for any other alias it reads nothing but the type, and passes the JSON on only to
   enabled type_scripts (:96-99). Each such load is a cold native load in the first catalog of a session (2026-10-22
   Ottoman census: 3662 non-entity loads per session including iconic/ghost forms, 1.76 s in the title session's
   server catalog and 1.96 s in the load session's client catalog).

   V-785's wrapper consults this module only for the alias-loop call site (load_catalog line 79, pinned with
   load_catalog): an alias recorded as non-entity in an earlier session returns nil without a load, which load_catalog
   treats exactly as a non-entity JSON. Iconic and ghost forms (:264, :278) are always loaded, whatever their type.
   The record lives in AOC's saved_objects ('v790_catalog_types') and is bound to:
     - global: schema, AOC version, the ordered mod list, and every mod's overrides and mixintos (an override or
       mixin can replace a file);
     - per mod: its merged aliases (aliases, then deprecated_aliases, as load_catalog merges them) and its info.
   A mod whose binding differs is loaded in full and re-recorded; a stale global binding drops the whole record.
   Residual risk (accepted, bounded): a file whose type changes to 'entity' with no manifest change anywhere keeps
   being skipped; the record is therefore rebuilt from a full catalog after REFRESH_AFTER server sessions (a small
   counter object; a partial rewrite of stale mods keeps counting, only a full rebuild restarts it), and the census
   gate re-checks every skipped alias.
   Refused while any type_script is enabled. Faults leave the alias loaded (the module returns false).
]]

local V790 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v790'))
local OBJECT = 'v790_catalog_types'
local USES = 'v790_catalog_types_uses'
local SCHEMA = 1
V790.REFRESH_AFTER = 8

local _c = { attached = 0, skipped = 0, recorded = 0, stale_mods = 0, valid_mods = 0, written = 0, write_err = 0,
             read_err = 0, census_ok = 0, census_bad = 0, global_ok = 0 }
V790.counters = _c

-- 64-bit (two 32-bit lanes) string hash; chunked byte reads keep the Lua call count low
local function hash(s, h1, h2)
   h1, h2 = h1 or 5381, h2 or 52711
   local n8 = #s - #s % 8
   for i = 1, n8, 8 do
      -- V-1389: eight bytes into locals, no table per block; the same arithmetic in the same order
      local b1, b2, b3, b4, b5, b6, b7, b8 = s:byte(i, i + 7)
      h1 = (h1 * 33 + b1) % 4294967296; h2 = (h2 * 31 + b1 + 7) % 4294967291
      h1 = (h1 * 33 + b2) % 4294967296; h2 = (h2 * 31 + b2 + 7) % 4294967291
      h1 = (h1 * 33 + b3) % 4294967296; h2 = (h2 * 31 + b3 + 7) % 4294967291
      h1 = (h1 * 33 + b4) % 4294967296; h2 = (h2 * 31 + b4 + 7) % 4294967291
      h1 = (h1 * 33 + b5) % 4294967296; h2 = (h2 * 31 + b5 + 7) % 4294967291
      h1 = (h1 * 33 + b6) % 4294967296; h2 = (h2 * 31 + b6 + 7) % 4294967291
      h1 = (h1 * 33 + b7) % 4294967296; h2 = (h2 * 31 + b7 + 7) % 4294967291
      h1 = (h1 * 33 + b8) % 4294967296; h2 = (h2 * 31 + b8 + 7) % 4294967291
   end
   for i = n8 + 1, #s do
      local b = s:byte(i)
      h1 = (h1 * 33 + b) % 4294967296
      h2 = (h2 * 31 + b + 7) % 4294967291
   end
   return h1, h2
end

local function sorted_keys(t)
   local k = {}
   for key in pairs(t or {}) do
      if type(key) == 'string' then k[#k + 1] = key end
   end
   table.sort(k)
   return k
end

local function ser_value(v)
   if type(v) == 'table' then
      local parts = {}
      for _, k in ipairs(sorted_keys(v)) do parts[#parts + 1] = k .. '=' .. ser_value(v[k]) end
      return '{' .. table.concat(parts, ';') .. '}'
   end
   return type(v):sub(1, 1) .. tostring(v)
end

-- V-1389: hash(ser_value(v), h1, h2) without building the text: the same bytes in the same order
local function hash_value(v, h1, h2)
   if type(v) == 'table' then
      h1, h2 = hash('{', h1, h2)
      for i, k in ipairs(sorted_keys(v)) do
         if i > 1 then h1, h2 = hash(';', h1, h2) end
         h1, h2 = hash(k, h1, h2)
         h1, h2 = hash('=', h1, h2)
         h1, h2 = hash_value(v[k], h1, h2)
      end
      return hash('}', h1, h2)
   end
   h1, h2 = hash(type(v):sub(1, 1), h1, h2)
   return hash(tostring(v), h1, h2)
end
V790._ser_value, V790._hash_value, V790._hash = ser_value, hash_value, hash   -- for the offline test

local function hex(h1, h2)
   return string.format('%08x%08x', h1, h2)
end

local function global_binding(mods)
   local h1, h2 = hash('schema=' .. SCHEMA)
   local aoc = radiant.resources.load_manifest('aoc')
   h1, h2 = hash('aoc=' .. tostring(aoc and aoc.info and aoc.info.mod_version), h1, h2)
   for _, mod in ipairs(mods) do
      local m = radiant.resources.load_manifest(mod) or {}
      -- V-1389: '|mod=<mod>|o=<overrides>|x=<mixintos>' fed piece by piece (the same bytes, no joined text)
      h1, h2 = hash(mod, hash('|mod=', h1, h2))
      h1, h2 = hash_value(m.overrides, hash('|o=', h1, h2))
      h1, h2 = hash_value(m.mixintos, hash('|x=', h1, h2))
   end
   return hex(h1, h2)
end

local function mod_binding(mod)
   local m = radiant.resources.load_manifest(mod) or {}
   local merged = {}
   for k, v in pairs(m.aliases or {}) do merged[k] = v end
   for k, v in pairs(m.deprecated_aliases or {}) do merged[k] = v end
   local h1, h2 = hash_value(m.info, hash('info='))
   for _, k in ipairs(sorted_keys(merged)) do
      -- V-1389: '<alias>\0<value>\n' fed piece by piece, no string per alias
      h1, h2 = hash(k, h1, h2)
      h1, h2 = hash('\0', h1, h2)
      h1, h2 = hash(tostring(merged[k]), h1, h2)
      h1, h2 = hash('\n', h1, h2)
   end
   return hex(h1, h2)
end

-- state of one VM
local _old = nil          -- the stored record, or nil
local _global = nil       -- this session's global binding
local _valid = {}         -- mod -> true/false once checked
local _bindings = {}      -- mod -> this session's binding
local _ne_old = {}        -- mod -> set of non-entity aliases from the record
local _ne_new = {}        -- mod -> list recorded this session
local _verify = false
local _mods = {}

local function mod_of(input)
   return input:match('^([%w_%-]+):')
end

local function check_mod(mod)
   local v = _valid[mod]
   if v == nil then
      local ok, b = pcall(mod_binding, mod)
      _bindings[mod] = ok and b or false
      local rec = _old and _old.mods and _old.mods[mod]
      v = ok and type(rec) == 'table' and rec.digest == b and type(rec.ne) == 'table'
      if v then
         local set = {}
         for _, a in ipairs(rec.ne) do set[a] = true end
         _ne_old[mod] = set
         _c.valid_mods = _c.valid_mods + 1
      else
         _c.stale_mods = _c.stale_mods + 1
      end
      _valid[mod] = v and true or false
   end
   return v
end

-- true: the alias-loop input is a recorded non-entity alias of a mod whose binding is unchanged (skip the load)
function V790.skip(input)
   if _old == nil then return false end
   local mod = mod_of(input)
   if not mod or not check_mod(mod) then return false end
   if _ne_old[mod][input] ~= true then return false end
   _c.skipped = _c.skipped + 1
   return true
end

-- census: a skipped input loaded anyway must still be absent or non-entity
function V790.verify_result(json)
   if json ~= nil and type(json) == 'table' and json.type == 'entity' then
      _c.census_bad = _c.census_bad + 1
   else
      _c.census_ok = _c.census_ok + 1
   end
end

function V790.verifying()
   return _verify
end

-- an alias-loop input whose JSON loaded and is not an entity
function V790.record(input)
   local mod = mod_of(input)
   if not mod then return end
   local l = _ne_new[mod]
   if not l then l = {}; _ne_new[mod] = l end
   l[#l + 1] = input
   _c.recorded = _c.recorded + 1
end

local function scripts_allow()
   local s = radiant.resources.load_json('stonehearth_ace/scripts/catalog_scripts.json')
   for _, run in pairs(type(s) == 'table' and s.type_scripts or {}) do
      if run then return false end
   end
   return true
end

-- Called by V-785's install (inside the catalog build, before the alias loop). Returns true when attached.
local _uses = 0

function V790.attach()
   _verify = radiant.util.get_config('v790_verify', false) == true
   if radiant.util.get_config('v790_fix', true) == false and not _verify then
      log:always('PATCH v790_fix SKIPPED (kill switch mods.aoc.v790_fix=false)')
      return false
   end
   local ok, err = pcall(function()
      assert(scripts_allow(), 'a catalog type_script is enabled')
      _mods = radiant.resources.get_mod_list()
      _global = global_binding(_mods)
      -- radiant.mods.read_object names the calling mod from stack level 3 (radiant/modules/mods.lua:23-25 via
      -- env.lua's __get_current_module_name): it must be called from a Lua frame of this file. Passed straight to
      -- pcall, level 3 is the C function and a nil mod name reaches the native call (0xc0000005, 2026-10-22).
      local obj, uses = nil, nil
      local okr = pcall(function()
         obj = radiant.mods.read_object(OBJECT)
         uses = radiant.mods.read_object(USES)
      end)
      if not okr then _c.read_err = _c.read_err + 1; obj = nil end
      _uses = (type(uses) == 'table' and uses.global == _global and type(uses.sessions) == 'number') and uses.sessions or 0
      if type(obj) == 'table' and obj.schema == SCHEMA and obj.global == _global and type(obj.mods) == 'table'
         and _uses < V790.REFRESH_AFTER then
         _old = obj
         _c.global_ok = 1
      end
   end)
   if not ok then
      log:always('PATCH v790_fix SKIPPED (%s)', tostring(err))
      return false
   end
   _c.attached = 1
   log:always('PATCH v790_fix INSTALLED (catalog alias types from the bound record: %s, %d/%d sessions)',
              _c.global_ok == 1 and 'valid' or 'rebuilding', _uses, V790.REFRESH_AFTER)
   return true
end

-- Called from V-785's report (after the catalog): write the record when this session found anything stale.
function V790.finish(ctx)
   if _c.attached ~= 1 then return end
   if _c.global_ok == 1 and _c.stale_mods == 0 then
      -- the server counts sessions that used the record (one small write). Not the key 'n': the native writer turned
      -- { global = s, n = 1 } into [] (2026-10-22).
      if radiant.is_server then
         pcall(function()
            radiant.mods.write_object(USES, { global = _global, sessions = _uses + 1 })
         end)
      end
      return
   end
   local ok, err = pcall(function()
      if _old == nil then
         -- a full rebuild: every alias was loaded in this session, the record's age restarts
         radiant.mods.write_object(USES, { global = _global, sessions = 0 })
      elseif radiant.is_server then
         -- a partial rewrite copies the valid mods' entries unchecked, so their age goes on counting; only the server
         -- counts (a client write could replace the server's count with an older one)
         radiant.mods.write_object(USES, { global = _global, sessions = _uses + 1 })
      end
      local obj = { schema = SCHEMA, global = _global, mods = {} }
      for _, mod in ipairs(_mods) do
         if _valid[mod] == true then
            obj.mods[mod] = _old.mods[mod]
         else
            -- not valid (or never consulted because there was no usable record): every alias of this mod was loaded
            -- in this session, so the recorded list is complete
            local b = _bindings[mod]
            if b == nil then b = mod_binding(mod) end
            if b then obj.mods[mod] = { digest = b, ne = _ne_new[mod] or {} } end
         end
      end
      radiant.mods.write_object(OBJECT, obj)
   end)
   if ok then _c.written = _c.written + 1 else _c.write_err = _c.write_err + 1; log:always('V790 write failed: %s', tostring(err)) end
end

function V790.report(ctx)
   if _c.attached ~= 1 then return end
   if _verify or radiant.util.get_config('v785_digest', false) == true then
      log:always('V790CENSUS ctx=%s global_ok=%d valid_mods=%d stale_mods=%d skipped=%d recorded=%d written=%d write_err=%d read_err=%d census_ok=%d census_bad=%d',
                 tostring(ctx), _c.global_ok, _c.valid_mods, _c.stale_mods, _c.skipped, _c.recorded, _c.written, _c.write_err,
                 _c.read_err, _c.census_ok, _c.census_bad)
   elseif _c.skipped > 0 then
      log:always('V790 DELIVERED #1 %s catalog: %d non-entity aliases not loaded (recorded type, bindings unchanged)', tostring(ctx), _c.skipped)
   end
end

return V790
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file cd22a46b
