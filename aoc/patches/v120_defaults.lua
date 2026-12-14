--[[
   V120DEFAULTS -- canonical server-side gameplay-setting defaults
   (V-120). ACE's server getter returns the CALLER's fallback argument
   until the client uploads settings (ace_client_state_service.lua:
   10-18), and callsite fallbacks provably drift from schema defaults
   (maintain orders, food-unfindable notification, auto-harvest stumps:
   JSON default false, caller fallback true). NPC and unknown player
   ids NEVER get an upload, so those conflicts are permanent (C-254).

   Fix (gate v120_fix, default OFF): wrap
   get_client_gameplay_setting so a nil stored setting resolves from
   the MERGED schema (stonehearth_ace:data:modded_settings) before the
   caller fallback. Schema misses fail open to the caller fallback
   unchanged. No behavior change for any uploaded setting.

   Cell (gate v120_cell, default OFF): synthetic unknown player id --
   (1) schema-backed key with a deliberately WRONG caller fallback must
   return the schema default (fix on), (2) unknown key falls open to
   the caller fallback, (3) must-alarm control: the captured stock body
   returns the wrong caller fallback for the same call (54-regeln).
]]

local V120 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v120'))

local _installed = false
local _c = { schema_hits = 0, schema_misses = 0, stored_pass = 0 }
V120.counters = _c

local _schema = nil
local function _load_schema()
   if _schema == nil then
      _schema = radiant.resources.load_json('stonehearth_ace:data:modded_settings') or false
   end
   return _schema or nil
end

local function _schema_default(mod, field)
   local s = _load_schema()
   local m = s and s[mod]
   local e = m and m[field]
   if type(e) == 'table' and e.default ~= nil then
      return e.default, true
   end
   return nil, false
end
V120._schema_default = _schema_default

-- Transactional install body (V-302 adoption).
function V120.txn_body(t)
   local CSS
   t:preflight(function()
      CSS = stonehearth.client_state
      assert(type(CSS) == 'table', 'client_state service saknas')
      assert(type(CSS.get_client_gameplay_setting) == 'function',
         'get_client_gameplay_setting saknas')
      local d = debug.getinfo(CSS.get_client_gameplay_setting, 'S')
      assert(d.short_src:find('ace_client_state_service', 1, true)
         and d.linedefined == 10 and d.lastlinedefined == 18,
         'getter okand kropp: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined))
      assert(rawget(CSS, '_sperf_v120_old_get') == nil, 'already patched')
      assert(_load_schema() ~= nil, 'modded_settings-schemat kunde inte laddas')
   end)

   t:mut(CSS, '_sperf_v120_old_get', CSS.get_client_gameplay_setting)
   t:fault('after_sentinel')
   t:mut(CSS, 'get_client_gameplay_setting', function(self, player_id, mod, field, default)
      local state = self:get_client_state(player_id)
      local setting = state and state:get_gameplay_setting(mod, field)
      if setting ~= nil then
         _c.stored_pass = _c.stored_pass + 1
         return setting
      end
      local sd, found = _schema_default(mod, field)
      if found then
         _c.schema_hits = _c.schema_hits + 1
         return sd
      end
      _c.schema_misses = _c.schema_misses + 1
      return default
   end)
   t:fault('after_getter')
   t:commit()
end

local function _install_fix()
   local TXN = require 'lib.txn_install'
   local ok, err = TXN.run('v120_fix', V120.txn_body)
   if not ok then
      error(err, 0)
   end
end

pcall(function()
   require('lib.txn_registry').add{
      name = 'v120_fix',
      body = V120.txn_body,
      faults = { 'after_sentinel', 'after_getter' },
      is_stock = function()
         local CSS = stonehearth.client_state
         return CSS and rawget(CSS, '_sperf_v120_old_get') == nil
            and debug.getinfo(CSS.get_client_gameplay_setting, 'S').linedefined == 10
      end,
      is_installed = function()
         local CSS = stonehearth.client_state
         return CSS and rawget(CSS, '_sperf_v120_old_get') ~= nil
            and debug.getinfo(CSS.get_client_gameplay_setting, 'S').short_src:find('aoc/patches/', 1, true) ~= nil
      end,
   }
end)

local function _run_cell()
   local CSS = stonehearth.client_state
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   local pid = 'aoc_v120_unknown_player'

   -- Pick a schema-backed boolean key dynamically.
   local s = _load_schema()
   check(type(s) == 'table', 'schema laddat')
   local mod_key, field_key, sdefault = nil, nil, nil
   for _, mod in ipairs({ 'stonehearth_ace', 'stonehearth' }) do
      local m = type(s) == 'table' and s[mod]
      if type(m) == 'table' then
         local fields = {}
         for f in pairs(m) do fields[#fields + 1] = f end
         table.sort(fields)
         for _, f in ipairs(fields) do
            local e = m[f]
            if type(e) == 'table' and type(e.default) == 'boolean' then
               mod_key, field_key, sdefault = mod, f, e.default
               break
            end
         end
      end
      if mod_key then break end
   end
   check(mod_key ~= nil, 'boolesk schemanyckel funnen')

   if mod_key then
      local wrong = not sdefault
      local fixed = rawget(CSS, '_sperf_v120_old_get') ~= nil
      if fixed then
         -- Arm 1: schema default wins over the drifted caller fallback.
         local got = CSS:get_client_gameplay_setting(pid, mod_key, field_key, wrong)
         check(got == sdefault, string.format(
            'arm1: %s.%s -> schema %s (fick %s)', mod_key, field_key,
            tostring(sdefault), tostring(got)))
         -- Arm 2: unknown key falls open to the caller fallback.
         local got2 = CSS:get_client_gameplay_setting(pid, mod_key, 'aoc_no_such_setting', 'sentinel')
         check(got2 == 'sentinel', 'arm2: okand nyckel fail-open')
         -- Arm 3 (must-alarm): stock body returns the wrong fallback.
         local got3 = CSS._sperf_v120_old_get(CSS, pid, mod_key, field_key, wrong)
         check(got3 == wrong, 'arm3: stockdriften LARMAR')
      else
         fails[#fails + 1] = 'fixen inte installerad (kor cellen med v120_fix=true)'
      end
   end

   log:always('V120CELL %s arms=3 key=%s.%s%s',
      #fails == 0 and 'PASS' or 'FAIL',
      tostring(mod_key), tostring(field_key),
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V120.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   -- Default ON in 0.70.0 (cell 3/3; retrospective regression coverage).
   local want_fix = radiant.util.get_config('v120_fix', true) == true
   local want_cell = radiant.util.get_config('v120_cell', false) == true
   if not want_fix and not want_cell then
      return
   end
   if want_fix then
      local ok, err = pcall(_install_fix)
      log:always('PATCH v120_fix %s%s',
         ok and 'INSTALLED (kanoniska schemadefaults fore upload)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
   end
   if want_cell then
      radiant.set_realtime_timer('sperf v120 cell', 30000, function()
         local ok, err = pcall(_run_cell)
         if not ok then
            log:always('V120CELL FAIL err=%s', tostring(err))
         end
      end)
   end
end

return V120
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a407944a
