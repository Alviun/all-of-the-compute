--[[
   V-122 (gate v122_fix, default ON since 2026-09-11 after green fix/control
   cells and G-895; kill switch mods.aoc.v122_fix=false; SP-only via
   lib.mp_gate; cell gate through aoc:drive_v122): ACE's client sends its
   whole merged gameplay-settings schema on every load
   (gameplay_settings_service.lua:40-52 -- about 41 KB of metadata for 50
   settings) and the server stores it verbatim per player
   (ace_client_state.lua:47-75), saved and remoted, although every server
   consumer reads only `.value` (ace_client_state.lua:36-44 via
   ace_client_state_service.lua:10-18) and the only metadata consumer is the
   Settings UI endpoint (settings_call_handler.lua:6-9), whose client already
   holds the same schema file.

   Form (VERIFIED V-122): the set path stores { value = v } for every setting
   whose (mod, field) exists in the server's own copy of the schema
   (stonehearth_ace:data:modded_settings, the mixinto-merged JSON); a setting
   unknown to that schema keeps its full object (fail-open for third-party or
   drifted keys). The UI endpoint's service getter
   get_client_gameplay_settings(player_id) returns a FRESH reconstruction --
   schema metadata plus the stored value per setting, full objects passed
   through -- so the UI sees identical values, types and ordering (ordinal
   from the schema); the stored tables are never handed out for mutation.
   Single-setting sets, the per-mod getter and every `.value` getter run stock.
   Old saves migrate at the next client load (the client resends the full
   schema every load). A latched multiplayer session runs stock on both seams.

   V-996 (gate v996_fix, default on; kill switch mods.aoc.v996_fix=false):
   ACE's settings page builds the stored rows of every listed mod, also of a
   mod that is turned off (radiant:get_all_mods lists it, settings.js:330-336,
   1177-1204), while the client resends metadata only for loaded mods. A
   values-only row of a turned-off mod has no type, so
   _createGameplaySettingElements builds no setValue and throws "setting.setValue
   is not a function" (settings.js:1244-1358): turning AOC off broke the page.
   Only stonehearth_ace's rows (the page exists only with ACE) and stonehearth's
   (the page never builds them) are trimmed now; another mod's rows keep their
   full object, and rows trimmed by older builds get it back at the next full set.
]]

local V122 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v122'))
local _installed = false
local _c = { sets = 0, trimmed = 0, passthrough = 0, ui_gets = 0, rebuilt = 0, cell_sets = 0, delivered = 0, err = 0,
             kept_mod = 0, v996_delivered = 0 }
-- V-996: the only mods whose rows are stored as values only
local TRIM_MODS = { stonehearth_ace = true, stonehearth = true }
V122.counters = _c
V122._cell_active = false

local _schema = nil
local function _load_schema()
   if _schema == nil then
      local ok, j = pcall(radiant.resources.load_json, 'stonehearth_ace:data:modded_settings')
      _schema = (ok and type(j) == 'table') and j or {}
   end
   return _schema
end
V122._load_schema = _load_schema
function V122._reset_schema() _schema = nil end

-- True when the entry carries nothing but its value (the stored form).
local function _values_only(setting)
   for k in pairs(setting) do
      if k ~= 'value' then return false end
   end
   return true
end

-- Values-only copy of one client payload (exposed for the cell). Returns the
-- copy plus the trimmed/passthrough/kept counts.
function V122._trim(settings)
   local sch = _load_schema()
   local keep_others = radiant.util.get_config('v996_fix', true) ~= false
   local out = {}
   local trimmed, passthrough, kept = 0, 0, 0
   for mod, mod_settings in pairs(settings) do
      if type(mod_settings) == 'table' then
         local o = {}
         local smod = type(sch[mod]) == 'table' and sch[mod] or nil
         for field, setting in pairs(mod_settings) do
            if type(setting) == 'table' and smod and type(smod[field]) == 'table' then
               if keep_others and not TRIM_MODS[mod] then
                  -- V-996: a mod that can be turned off while ACE stays keeps its metadata
                  o[field] = setting
                  kept = kept + 1
               else
                  o[field] = { value = setting.value }
                  trimmed = trimmed + 1
               end
            else
               -- Unknown to the server's schema: keep the full object.
               o[field] = setting
               passthrough = passthrough + 1
            end
         end
         out[mod] = o
      else
         out[mod] = mod_settings
      end
   end
   return out, trimmed, passthrough, kept
end

-- Reconstruction for the UI endpoint (exposed for the cell): schema metadata
-- plus the stored value per values-only entry; entries that still carry
-- metadata (old saves, unknown keys) pass through unchanged.
function V122._rebuild(stored)
   local sch = _load_schema()
   local out = {}
   local rebuilt = 0
   for mod, mod_settings in pairs(stored or {}) do
      if type(mod_settings) == 'table' then
         local o = {}
         local smod = type(sch[mod]) == 'table' and sch[mod] or nil
         for field, setting in pairs(mod_settings) do
            local meta = smod and smod[field]
            if type(setting) == 'table' and type(meta) == 'table' and _values_only(setting) then
               local m = {}
               for k, v in pairs(meta) do m[k] = v end
               m.value = setting.value
               o[field] = m
               rebuilt = rebuilt + 1
            else
               o[field] = setting
            end
         end
         out[mod] = o
      else
         out[mod] = mod_settings
      end
   end
   return out, rebuilt
end

local function _pin(T, name, src, lo, hi)
   local fn = T[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(d.short_src:find(src, 1, true) and d.linedefined == lo and d.lastlinedefined == hi,
      name .. ' drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   return fn
end

local function _install()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
   local CS = radiant.mods.require('stonehearth.services.server.client_state.client_state')
   local CSS = radiant.mods.require('stonehearth.services.server.client_state.client_state_service')
   assert(type(CS) == 'table', 'ClientState missing')
   assert(type(CSS) == 'table', 'ClientStateService missing')
   assert(rawget(CS, '_aoc_v122') == nil, 'already patched')
   -- ACE bodies: the verbatim store (:47-75), the value getter every server
   -- consumer uses (:36-44), the single-setting setter (:82-90) and the
   -- service getter behind the UI endpoint (:5-8).
   local old_set = _pin(CS, 'set_gameplay_settings', 'ace_client_state', 47, 75)
   _pin(CS, 'get_gameplay_setting', 'ace_client_state', 36, 44)
   _pin(CS, '_set_gameplay_setting', 'ace_client_state', 82, 90)
   local old_get = _pin(CSS, 'get_client_gameplay_settings', 'ace_client_state_service', 5, 8)
   assert(next(_load_schema()) ~= nil, 'modded_settings schema not loadable on the server')
   CS._aoc_v122 = true
   local MPG = require 'lib.mp_gate'

   CS.set_gameplay_settings = function(self, settings, ...)
      if MPG.latched() or type(settings) ~= 'table' then return old_set(self, settings, ...) end
      local ok, out, trimmed, passthrough, kept = pcall(V122._trim, settings)
      if not ok then
         _c.err = _c.err + 1
         return old_set(self, settings, ...)
      end
      _c.kept_mod = _c.kept_mod + (kept or 0)
      if V122._cell_active then
         _c.cell_sets = _c.cell_sets + 1
      else
         _c.sets = _c.sets + 1
         _c.trimmed = _c.trimmed + trimmed
         _c.passthrough = _c.passthrough + passthrough
         if (kept or 0) > 0 and _c.v996_delivered == 0 then
            _c.v996_delivered = 1
            log:always('V996 DELIVERED #1 %d gameplay settings of mods other than ACE kept whole, so the settings page still builds them after such a mod is turned off', kept)
         end
         -- One bounded receipt per VM at the first real delivery: the client's
         -- metadata copy is no longer stored, saved or remoted.
         if trimmed > 0 and _c.delivered == 0 then
            _c.delivered = 1
            log:always('V122 DELIVERED #1 %d gameplay settings stored as values only (stock stored the whole schema per player; %d unknown kept whole)', trimmed, passthrough)
         end
      end
      -- Stock body stores exactly what it receives and keeps its log and event.
      return old_set(self, out, ...)
   end

   CSS.get_client_gameplay_settings = function(self, player_id, mod, ...)
      if MPG.latched() then return old_get(self, player_id, mod, ...) end
      local stored = old_get(self, player_id, mod, ...)
      -- Only the whole-table read (the UI endpoint) is reconstructed; the
      -- per-mod read stays the live stored table for stock's own mutation path.
      if mod ~= nil or type(stored) ~= 'table' then return stored end
      _c.ui_gets = _c.ui_gets + 1
      local ok, out, rebuilt = pcall(V122._rebuild, stored)
      if not ok then
         _c.err = _c.err + 1
         return stored
      end
      _c.rebuilt = _c.rebuilt + rebuilt
      return out
   end
end

function V122.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v122_fix', true) ~= true then
      log:always('PATCH v122_fix SKIPPED (kill switch mods.aoc.v122_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v122_fix %s%s',
      ok and 'INSTALLED (gameplay settings stored as values only; UI endpoint rebuilt from the server schema; MP delegates to stock)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v122', _c) end)
   end
   if not ok then
      log:always('PATCH v996_fix SKIPPED (v122_fix not installed)')
   elseif radiant.util.get_config('v996_fix', true) == false then
      log:always('PATCH v996_fix SKIPPED (kill switch mods.aoc.v996_fix=false)')
   else
      log:always('PATCH v996_fix INSTALLED (only ACE\'s and stonehearth\'s settings stored as values only; other mods keep theirs whole)')
   end
end

return V122
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 284d7007
