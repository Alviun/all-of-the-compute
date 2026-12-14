--[[
   V-122 host cell on demand (route aoc:drive_v122 via call_handlers/cell_dispatch_handler.lua,
   gated by mods.aoc.drive_rpc; harness only). The real client sends its merged settings schema
   on load (gameplay_settings_service.lua:51), so the stored per-player table exists in every
   boot; the cell only reads it and drives the same seams the UI uses.
     state    shape of player_1's stored gameplay settings: settings total, values-only entries,
              entries with metadata, canonical serialized length (bytes proxy) and digest
     ui       the UI endpoint's table through the wrapped service getter (what
              get_all_client_gameplay_settings_command returns): settings, entries carrying
              metadata, canonical digest and length; plus the schema's own count. An optional
              mod name is left out of the measured copy (the cell's own probe mod below)
     roundtrip cell-provenance: feed the stored table through a deep plain copy (save/load
              model) and rebuild again; digest must equal the live UI table
     inject   save leg: store one entry of a mod unknown to the schema WHOLE through the same
              setter the client uses (aoc_v122_cell.probe = { value = 42, note = 'whole' }) and
              flip one schema boolean (aoc.ui_digital_clock, a UI-only AOC setting) through the
              stock single-set path, so the saved bytes carry a non-default and a non-schema value
     values   canonical digest of every schema setting's stored value, nil/missing counts and the
              two injected values through the stock getter
     loaded   the snapshot of the RESTORED table taken by the armed cell (below)
     raw      V-996: player_1's stored rows of one mod exactly as stored (no UI rebuild), what ACE's
              settings page gets for a mod that is turned off; state also splits its shape into the
              trimmed group (stonehearth_ace, stonehearth) and every other mod
   Save/load leg (gate v122_cell, default OFF; -ExtraGates v122_cell on a -LoadSave boot):
   install() wraps the live set_gameplay_settings once and listens once for radiant:game_loaded;
   whichever fires first snapshots player_1's restored table BEFORE the client's load send
   overwrites it, together with the V122 set counters at that moment (0 proves the order).
   Cell traffic only: the product receipt is never consumed (V122._cell_active around the cell's
   own sets).
]]

local CELL = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v122_cell'))
local _installed = false

CELL.PROBE_MOD, CELL.PROBE_FIELD, CELL.PROBE_VALUE = 'aoc_v122_cell', 'probe', 42
CELL.FLIP_MOD, CELL.FLIP_FIELD = 'aoc', 'ui_digital_clock'
local PROBE_MOD, PROBE_FIELD, PROBE_VALUE = CELL.PROBE_MOD, CELL.PROBE_FIELD, CELL.PROBE_VALUE
local FLIP_MOD, FLIP_FIELD = CELL.FLIP_MOD, CELL.FLIP_FIELD
CELL._snapshot = nil

local function _canon(t, out, depth)
   if depth > 10 then out[#out + 1] = '<deep>'; return end
   local ty = type(t)
   if ty == 'table' then
      out[#out + 1] = '{'
      local keys = {}
      for k in pairs(t) do keys[#keys + 1] = { key = k, sort = type(k) .. '\1' .. tostring(k) } end
      table.sort(keys, function(a, b) return a.sort < b.sort end)
      for _, e in ipairs(keys) do
         out[#out + 1] = type(e.key) .. ':' .. tostring(e.key) .. '='
         _canon(t[e.key], out, depth + 1)
      end
      out[#out + 1] = '}'
   elseif ty == 'string' then out[#out + 1] = 's:' .. t
   elseif ty == 'number' then out[#out + 1] = 'n:' .. tostring(t)
   elseif ty == 'boolean' then out[#out + 1] = 'b:' .. tostring(t)
   else out[#out + 1] = 'o:' .. ty end
end

local function _digest(t)
   local out = {}
   _canon(t, out, 1)
   local s = table.concat(out)
   local h = 5381
   for i = 1, #s do h = (h * 33 + s:byte(i)) % 2147483647 end
   return h, #s
end

local function _shape(tbl)
   local total, values_only, with_meta = 0, 0, 0
   for _, mod_settings in pairs(tbl or {}) do
      if type(mod_settings) == 'table' then
         for _, setting in pairs(mod_settings) do
            total = total + 1
            local only = type(setting) == 'table'
            if only then
               for k in pairs(setting) do if k ~= 'value' then only = false break end end
            end
            if only then values_only = values_only + 1 else with_meta = with_meta + 1 end
         end
      end
   end
   return total, values_only, with_meta
end

local function _without(tbl, mod)
   if type(mod) ~= 'string' then return tbl end
   local copy = {}
   for k, v in pairs(tbl or {}) do if k ~= mod then copy[k] = v end end
   return copy
end

-- Canonical digest of every schema setting's stored value (mod.field=type:value in sorted
-- order), the number of schema settings, how many are stored without a value and how many
-- have no stored entry at all. Exposed for the offline test.
function CELL._values_digest(stored, schema)
   local rows = {}
   local nil_values, missing = 0, 0
   local mods = {}
   for mod, t in pairs(schema or {}) do if type(t) == 'table' then mods[#mods + 1] = mod end end
   table.sort(mods)
   for _, mod in ipairs(mods) do
      local fields = {}
      for f in pairs(schema[mod]) do fields[#fields + 1] = f end
      table.sort(fields)
      local smod = type(stored[mod]) == 'table' and stored[mod] or {}
      for _, f in ipairs(fields) do
         local e = smod[f]
         if type(e) ~= 'table' then
            missing = missing + 1
            rows[#rows + 1] = mod .. '.' .. f .. '=<missing>'
         else
            local v = e.value
            if v == nil then nil_values = nil_values + 1 end
            rows[#rows + 1] = mod .. '.' .. f .. '=' .. type(v) .. ':' .. tostring(v)
         end
      end
   end
   local s = table.concat(rows, '\n')
   local h = 5381
   for i = 1, #s do h = (h * 33 + s:byte(i)) % 2147483647 end
   return h, #rows, nil_values, missing
end

local function _stored()
   local state = stonehearth.client_state:get_client_state('player_1')
   assert(state, 'player_1 client state missing')
   return state._sv._gameplay_settings or {}, state
end

local TRIM_GROUP = { stonehearth_ace = true, stonehearth = true }

function CELL.state()
   local stored = _stored()
   local total, values_only, with_meta = _shape(stored)
   local ace, other = {}, {}
   for mod, t in pairs(stored) do
      if TRIM_GROUP[mod] then ace[mod] = t else other[mod] = t end
   end
   local ace_total, ace_values_only = _shape(ace)
   local other_total, other_values_only, other_with_meta = _shape(other)
   local h, len = _digest(stored)
   local V122 = require 'patches.v122_settingsvalues'
   local B = radiant.mods.require('stonehearth.services.server.client_state.client_state')
   local c = V122.counters or {}
   return { ok = true, ok_n = 1, total = total, values_only = values_only, with_meta = with_meta,
            ace_total = ace_total, ace_values_only = ace_values_only,
            other_total = other_total, other_values_only = other_values_only, other_with_meta = other_with_meta,
            aoc_rows = type(stored.aoc) == 'table' and select(1, _shape({ aoc = stored.aoc })) or 0,
            v996_on = radiant.util.get_config('v996_fix', true) ~= false and 1 or 0, kept_mod = c.kept_mod or 0,
            digest = h, bytes = len, fix_installed = (rawget(B, '_aoc_v122') ~= nil) and 1 or 0,
            sets = c.sets or 0, cell_sets = c.cell_sets or 0, trimmed = c.trimmed or 0, passthrough = c.passthrough or 0,
            ui_gets = c.ui_gets or 0, rebuilt = c.rebuilt or 0, delivered = c.delivered or 0, fix_err = c.err or 0 }
end

-- V-996: one mod's rows exactly as stored, as a plain copy
function CELL.raw(mod)
   assert(type(mod) == 'string' and mod ~= '', 'mod name required')
   local stored = _stored()
   local rows, count, typed = {}, 0, 0
   for field, setting in pairs(type(stored[mod]) == 'table' and stored[mod] or {}) do
      if type(setting) == 'table' then
         local copy = {}
         for k, v in pairs(setting) do copy[k] = v end
         rows[field] = copy
         count = count + 1
         if setting.type ~= nil then typed = typed + 1 end
      end
   end
   return { ok = true, ok_n = 1, mod = mod, rows_n = count, typed = typed, rows = rows }
end

function CELL.ui(exclude)
   local ui = _without(stonehearth.client_state:get_client_gameplay_settings('player_1') or {}, exclude)
   local total, values_only, with_meta = _shape(ui)
   local h, len = _digest(ui)
   local V122 = require 'patches.v122_settingsvalues'
   local sch = V122._load_schema()
   local schema_total = 0
   for _, mod in pairs(sch) do if type(mod) == 'table' then for _ in pairs(mod) do schema_total = schema_total + 1 end end end
   return { ok = true, ok_n = 1, total = total, values_only = values_only, with_meta = with_meta,
            digest = h, bytes = len, schema_total = schema_total, excluded = type(exclude) == 'string' and exclude or '' }
end

local function _deep_plain(t)
   local o = {}
   for k, v in pairs(t) do
      if type(v) == 'table' then o[k] = _deep_plain(v) else o[k] = v end
   end
   return o
end

function CELL.roundtrip()
   local V122 = require 'patches.v122_settingsvalues'
   V122._cell_active = true
   local ok, r = pcall(function()
      local stored = _stored()
      local copy = _deep_plain(stored)   -- save/load model: plain values only
      local rebuilt = V122._rebuild(copy)
      local live = stonehearth.client_state:get_client_gameplay_settings('player_1') or {}
      local h1 = _digest(rebuilt)
      local h2 = _digest(live)
      return { rebuilt_digest = h1, live_digest = h2, same = (h1 == h2) }
   end)
   V122._cell_active = false
   if not ok then return { ok = false, ok_n = 0, err = tostring(r) } end
   r.ok = true; r.ok_n = 1; r.same_n = r.same and 1 or 0
   return r
end

-- Save leg: one whole entry of an unknown mod through the client's setter and one schema
-- boolean flipped through the stock single-set path. Both are cell traffic.
function CELL.inject()
   local V122 = require 'patches.v122_settingsvalues'
   V122._cell_active = true
   local ok, r = pcall(function()
      local _, state = _stored()
      local svc = stonehearth.client_state
      svc:set_client_gameplay_settings('player_1', { [PROBE_MOD] = { [PROBE_FIELD] = { value = PROBE_VALUE, note = 'whole' } } })
      local before = state:get_gameplay_setting(FLIP_MOD, FLIP_FIELD)
      local flipped = not before
      svc:set_client_gameplay_setting('player_1', FLIP_MOD, FLIP_FIELD, flipped)
      local after = state:get_gameplay_setting(FLIP_MOD, FLIP_FIELD)
      local now = _stored()
      local p = type(now[PROBE_MOD]) == 'table' and now[PROBE_MOD][PROBE_FIELD] or nil
      return { probe_value = type(p) == 'table' and p.value or -1, probe_note = type(p) == 'table' and tostring(p.note) or '',
               flip_mod = FLIP_MOD, flip_field = FLIP_FIELD, flip_before_type = type(before),
               flip_before_n = before and 1 or 0, flip_expected_n = flipped and 1 or 0,
               flip_after_n = after and 1 or 0, flip_after_type = type(after) }
   end)
   V122._cell_active = false
   if not ok then return { ok = false, ok_n = 0, err = tostring(r) } end
   r.ok = true; r.ok_n = 1
   return r
end

-- The stock getter creates a missing mod table, so it is only asked for mods that are stored.
local function _probe_reads(stored, state)
   local pm = type(stored[PROBE_MOD]) == 'table' and stored[PROBE_MOD] or nil
   local p = pm and pm[PROBE_FIELD] or nil
   local pg = nil
   if pm then pg = state:get_gameplay_setting(PROBE_MOD, PROBE_FIELD) end
   local fv = nil
   if type(stored[FLIP_MOD]) == 'table' then fv = state:get_gameplay_setting(FLIP_MOD, FLIP_FIELD) end
   return { probe_present_n = (type(p) == 'table') and 1 or 0,
            probe_value = type(p) == 'table' and p.value or -1,
            probe_note = type(p) == 'table' and tostring(p.note) or '',
            probe_getter = pg or -1,
            flip_getter_n = fv and 1 or 0, flip_getter_type = type(fv) }
end

function CELL.values()
   local V122 = require 'patches.v122_settingsvalues'
   local stored, state = _stored()
   local h, count, nil_values, missing = CELL._values_digest(stored, V122._load_schema())
   local r = _probe_reads(stored, state)
   r.ok = true; r.ok_n = 1
   r.values_digest = h; r.values_n = count; r.nil_values = nil_values; r.missing = missing
   return r
end

function CELL.loaded()
   local snap = CELL._snapshot
   if not snap then return { ok = false, ok_n = 0, err = 'no snapshot taken (gate v122_cell off, or no load in this boot)' } end
   local out = {}
   for k, v in pairs(snap) do out[k] = v end
   return out
end

-- The restored table before the client's load send: shape, whole-table digest, per-value
-- digest, the injected values through the stock getter and the UI reconstruction from disk.
local function _take(reason)
   if CELL._snapshot then return end
   local snap = { reason = reason }
   CELL._snapshot = snap
   local ok, err = pcall(function()
      local V122 = require 'patches.v122_settingsvalues'
      local c = V122.counters or {}
      snap.sets_at_snapshot = (c.sets or 0) + (c.cell_sets or 0)
      local stored, state = _stored()
      snap.total, snap.values_only, snap.with_meta = _shape(stored)
      snap.digest, snap.bytes = _digest(stored)
      snap.values_digest, snap.values_n, snap.nil_values, snap.missing = CELL._values_digest(stored, V122._load_schema())
      for k, v in pairs(_probe_reads(stored, state)) do snap[k] = v end
      local ui = _without((V122._rebuild(stored)), PROBE_MOD)
      snap.ui_digest_restored, snap.ui_bytes_restored = _digest(ui)
      snap.ui_total_restored = _shape(ui)
   end)
   snap.ok = ok
   snap.ok_n = ok and 1 or 0
   if not ok then snap.err = tostring(err) end
   log:always('V122CELL SNAPSHOT reason=%s sets_at_snapshot=%s total=%s values_only=%s with_meta=%s values_digest=%s probe=%s err=%s',
      tostring(reason), tostring(snap.sets_at_snapshot), tostring(snap.total), tostring(snap.values_only),
      tostring(snap.with_meta), tostring(snap.values_digest), tostring(snap.probe_value), tostring(snap.err))
end

function CELL.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v122_cell', false) ~= true then
      return
   end
   local ok, err = pcall(function()
      local CS = radiant.mods.require('stonehearth.services.server.client_state.client_state')
      local live = CS.set_gameplay_settings
      assert(type(live) == 'function', 'set_gameplay_settings missing')
      -- Read-only census wrapper on whatever body is live (V122's wrapper when the fix is on).
      CS.set_gameplay_settings = function(self, ...)
         if not CELL._snapshot then _take('first_set') end
         return live(self, ...)
      end
      radiant.events.listen_once(radiant, 'radiant:game_loaded', function() _take('game_loaded') end)
   end)
   log:always('PATCH v122_cell %s', ok and 'ARMED (snapshot of the restored gameplay settings before the first client set)' or ('SKIPPED err=' .. tostring(err)))
end

function CELL.drive(cmd, arg)
   local fn = cmd and CELL[cmd]
   assert(cmd ~= 'drive' and cmd ~= 'install' and type(fn) == 'function', 'unknown command')
   return fn(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 175395f0
