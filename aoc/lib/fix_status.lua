--[[
   Fix status for Advanced Settings (kill switch mods.aoc.fix_status=false). Records every
   'PATCH <key> INSTALLED|SKIPPED ...' row an AOC module writes in this Lua VM, so the settings page can show whether a
   ticked fix is active in the current game and, when it is not, the reason the module logged.

   Every logger formats its line through radiant.log.format at write time (radiant/modules/log.lua:159-163 looks up
   Log.format on each call; V-127's shared write is the same stock closure), so one pass-through on that function sees
   the rows without touching any logger, category or level. Only enabled log lines reach it. The wrapper returns the
   original result unchanged and checks the format string's first six bytes; recording faults are swallowed and
   counted. Rows written before install (the V-785 catalog build, the V-446 early reserve) are not seen; the page shows
   no status for them.

   V-1267: the same pass-through keeps the key of every receipt row ('<key> DELIVERED #n ...', written once by a fix
   the first time it does its work), so the voluntary diagnostics can tell a fix that did something in this session
   from one that is only installed. The snapshot carries the keys as one comma-separated string. A receipt the quiet
   player log leaves out (lib/quiet_log.lua, the receipts every town writes) never reaches Log.format; the quiet log
   hands its text to note_receipt through the sink install sets.
]]

local FS = {}

local MAX_KEYS = 3000
local MAX_REASON = 200
local MAX_RECEIPTS = 300

local _rows = {}          -- key -> { s = 'I' | 'S', r = reason text }
local _n = 0
local _receipts = {}      -- receipt key -> true
local _receipt_list = {}
local _installed = false
local _c = { rows = 0, faults = 0, dropped = 0, receipts = 0 }
FS.counters = _c
FS.disabled = false

-- one formatted line; true when it was a new receipt row
function FS.note_receipt(text)
   local key = string.match(text, '^([%w_]+) DELIVERED #%d')
   if not key or #key > 24 or _receipts[key] or #_receipt_list >= MAX_RECEIPTS then return false end
   _receipts[key] = true
   _receipt_list[#_receipt_list + 1] = key
   _c.receipts = _c.receipts + 1
   return true
end

-- one formatted line; true when it was a PATCH status row
function FS.record(text)
   local key, st, rest = string.match(text, '^PATCH (%S+) (%u+)(.*)$')
   if not key or (st ~= 'INSTALLED' and st ~= 'SKIPPED') then return false end
   local row = _rows[key]
   if not row then
      if _n >= MAX_KEYS then
         _c.dropped = _c.dropped + 1
         return false
      end
      _n = _n + 1
      row = {}
      _rows[key] = row
   end
   rest = string.gsub(rest, '^%s+', '')
   if #rest > MAX_REASON then rest = string.sub(rest, 1, MAX_REASON) end
   row.s = (st == 'INSTALLED') and 'I' or 'S'
   row.r = rest
   _c.rows = _c.rows + 1
   return true
end

-- A module whose rows are written before install hands the same text over itself (the client's default-template pass
-- runs before this hook exists: the diagnostics of 2026-11-22 had V1217 from 0 of 74 installs although it is
-- written at every start). A PATCH row is recorded, a receipt row is noted; the same row seen again through
-- Log.format changes nothing. True when the text was one of the two.
function FS.early(text)
   if type(text) ~= 'string' then return false end
   local ok, took
   if string.sub(text, 1, 6) == 'PATCH ' then
      ok, took = pcall(FS.record, text)
   else
      ok, took = pcall(FS.note_receipt, text)
   end
   if not ok then _c.faults = _c.faults + 1 end
   return ok and took == true
end

-- Folder -> display name (the manifest's info.name, '' when it has none) of every loaded mod, read once per VM: the
-- settings page names the mod whose file a skip reason points at. The mod list does not change in a session.
local MAX_MODS = 400
local MAX_MOD_NAME = 60
local _mod_names = nil
function FS.mod_names()
   if _mod_names then return _mod_names end
   local out, n = {}, 0
   local ok, list = pcall(function() return radiant.resources.get_mod_list() end)
   if ok and type(list) == 'table' then
      for k, v in pairs(list) do
         local folder = (type(v) == 'string' and v) or (type(k) == 'string' and k) or nil
         if folder and #folder <= 64 and out[folder] == nil and n < MAX_MODS then
            local okm, man = pcall(function() return radiant.resources.load_manifest(folder) end)
            local info = okm and type(man) == 'table' and type(man.info) == 'table' and man.info or nil
            local name = info and type(info.name) == 'string' and info.name or ''
            out[folder] = string.sub(name, 1, MAX_MOD_NAME)
            n = n + 1
         end
      end
   end
   _mod_names = out
   return out
end

-- the reply for the settings page: strings only (V-446: no Lua booleans in call replies)
function FS.snapshot(side)
   local rows = {}
   for k, row in pairs(_rows) do
      rows[k] = { s = row.s, r = row.r }
   end
   local keys = {}
   for i, k in ipairs(_receipt_list) do keys[i] = k end
   table.sort(keys)
   local on = _installed and not FS.disabled
   local okm, mods = true, {}
   if on then okm, mods = pcall(FS.mod_names) end
   return { side = tostring(side or '?'), on = on and '1' or '0', rows = rows,
            delivered = table.concat(keys, ','), mods = okm and mods or {} }
end

function FS.install(side)
   if _installed then return true end
   if radiant.util.get_config('fix_status', true) == false then
      FS.disabled = true
      -- nothing is kept while the status is switched off, also not what a module handed over before this ran
      _rows, _n, _receipts, _receipt_list = {}, 0, {}, {}
      return false
   end
   local Log = radiant.log
   local orig = type(Log) == 'table' and rawget(Log, 'format')
   if type(orig) ~= 'function' or rawget(Log, '_aoc_fix_status') ~= nil then
      return false
   end
   _installed = true
   Log._aoc_fix_status = true
   -- receipts the quiet player log leaves out never reach Log.format: it hands them over itself
   pcall(function() require('lib.quiet_log').receipt_sink = function(text) FS.note_receipt(text) end end)
   -- a PATCH row the quiet player log leaves out (lib/quiet_log.lua) is recorded the same way
   pcall(function() require('lib.quiet_log').status_sink = function(text) FS.record(text) end end)
   Log.format = function(format, ...)
      local s = orig(format, ...)
      if type(format) == 'string' and type(s) == 'string' then
         if string.sub(format, 1, 6) == 'PATCH ' then
            if not pcall(FS.record, s) then _c.faults = _c.faults + 1 end
         elseif string.find(format, ' DELIVERED #', 1, true) then
            if not pcall(FS.note_receipt, s) then _c.faults = _c.faults + 1 end
         end
      end
      return s
   end
   require('lib.quiet_log').wrap(radiant.log.create_logger('fix_status')):always('PATCH fix_status INSTALLED (%s: settings page shows each fix\'s state)',
      tostring(side))
   return true
end

return FS
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 64f1f51f
