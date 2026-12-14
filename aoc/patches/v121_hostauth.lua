--[[
   V121HOSTAUTH -- server-owned authority for host_only gameplay
   settings (V-121).

   ACE marks settings host_only in the schema
   (data/gameplay_settings/gameplay_settings.json) but enforces it in
   the UI ONLY (settings.js:1206 hides them for non-hosts). The server
   accepts any session on the generic setter
   (settings_call_handler.lua:17-21) and on almost every on_change
   handler; e.g. limit_network_data_setting_changed (:46-49) mutates
   HOST-GLOBAL presence state with no session check. Exactly one
   handler already has the correct form:
   water_signal_update_frequency_setting_changed (:59-63) compares
   session.player_id against _radiant.sim.get_host_player_id(). This
   fix generalizes that form from the schema itself.

   Fix (gate v121_fix, default on since the two-player fix/control pair of
   2026-11-02; kill switch mods.aoc.v121_fix=false -- intentionally NOT
   MPGate-gated since multiplayer is its purpose):
     - the host-only keyset and their on_change handler names are
       DERIVED FROM THE SCHEMA at install, so new host_only settings
       are covered automatically;
     - every derived on_change handler is wrapped: a non-host session
       is rejected with zero state/event (response:reject when
       available);
     - the generic set_client_gameplay_setting_command rejects
       non-host writes to host_only fields before any mutation;
     - the BULK set_client_gameplay_settings_command (G-389: the path
       the ACE client actually uses for whole-object uploads) strips
       host_only fields from a copied object for non-host sessions;
     - unreadable host id fails OPEN (no rejection) so settings can
       never brick.

   Cell (gate v121_cell): synthetic session/spoof matrix -- schema
   derivation non-empty, non-host handler call rejected without
   delegate invocation, host call passes, non-host write of a
   host_only field rejected pre-mutation, host write passes, non-host
   write of a normal field untouched, unreadable host id fails open.
]]

local V121 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v121'))

local _installed = false
local _c = { host_only_keys = 0, handler_calls = 0, rejected_calls = 0,
             setting_writes = 0, rejected_writes = 0,
             bulk_calls = 0, bulk_stripped = 0 }
V121.counters = _c

-- Seam for the cell.
function V121._host_player_id()
   return _radiant.sim.get_host_player_id()
end

local function _is_host(session)
   local ok, host = pcall(V121._host_player_id)
   if not ok then
      return true   -- Fail open: an unreadable host id must never brick settings.
   end
   return session ~= nil and session.player_id == host
end
V121._is_host = _is_host

local function _install()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
   local SCH = radiant.mods.require('stonehearth_ace.call_handlers.settings_call_handler')
   assert(type(SCH) == 'table', 'SettingsCallHandler saknas')
   assert(rawget(SCH, '_sperf_v121') == nil, 'already patched')
   assert(type(SCH.set_client_gameplay_setting_command) == 'function', 'settern saknas')
   -- The known-good host-gated form (:59-63) must still exist -- it is
   -- the exact pattern this fix generalizes.
   local dw = debug.getinfo(SCH.water_signal_update_frequency_setting_changed, 'S')
   assert(dw.short_src:find('settings_call_handler', 1, true)
      and dw.linedefined == 59 and dw.lastlinedefined == 63,
      'referensformen driftad: ' .. tostring(dw.linedefined))

   -- Derive the host-only keyset and handler names FROM THE SCHEMA.
   local schema = radiant.resources.load_json('/stonehearth_ace/data/gameplay_settings/gameplay_settings.json')
   assert(type(schema) == 'table', 'gameplay_settings-schemat saknas')
   local host_fields = {}    -- mod -> { field = true }
   local host_handlers = {}  -- on_change handler name -> true
   for mod, settings in pairs(schema) do
      if type(settings) == 'table' then
         for field, spec in pairs(settings) do
            if type(spec) == 'table' and spec.host_only == true then
               host_fields[mod] = host_fields[mod] or {}
               host_fields[mod][field] = true
               _c.host_only_keys = _c.host_only_keys + 1
               local oc = spec.on_change
               if type(oc) == 'table' and type(oc.call) == 'string' then
                  host_handlers[oc.call] = true
               end
            end
         end
      end
   end
   assert(_c.host_only_keys > 0, 'schemat gav noll host_only-nycklar')
   V121._host_fields = host_fields
   V121._host_handlers = host_handlers

   -- 1) Authority on every schema-derived host_only on_change handler.
   -- Dispatch goes through the stored class field so the cell can swap
   -- in probes.
   for name in pairs(host_handlers) do
      local fn = SCH[name]
      if type(fn) == 'function' then
         local store = '_sperf_v121_old_' .. name
         SCH[store] = fn
         SCH[name] = function(self, session, response, ...)
            _c.handler_calls = _c.handler_calls + 1
            if not _is_host(session) then
               _c.rejected_calls = _c.rejected_calls + 1
               log:always('V121 REJECT handler=%s player=%s (ej host)',
                  name, tostring(session and session.player_id))
               if response and response.reject then
                  pcall(function() response:reject('host-only setting') end)
               end
               return
            end
            return SCH[store](self, session, response, ...)
         end
      else
         log:always('V121 WARNING: schema handler %s missing from the call handler', tostring(name))
      end
   end

   -- 2) Authority on the generic setter for host_only fields.
   SCH._sperf_v121_old_set = SCH.set_client_gameplay_setting_command
   SCH.set_client_gameplay_setting_command = function(self, session, response, mod, field, value)
      _c.setting_writes = _c.setting_writes + 1
      local hf = host_fields[mod]
      if hf and hf[field] and not _is_host(session) then
         _c.rejected_writes = _c.rejected_writes + 1
         log:always('V121 REJECT write %s.%s player=%s (ej host)',
            tostring(mod), tostring(field), tostring(session and session.player_id))
         if response and response.reject then
            pcall(function() response:reject('host-only setting') end)
         end
         return
      end
      return SCH._sperf_v121_old_set(self, session, response, mod, field, value)
   end
   -- 3) Authority on the BULK upload (G-389): the ACE client uploads
   -- the WHOLE settings object through
   -- set_client_gameplay_settings_command
   -- (gameplay_settings_service.lua:43-51 -> settings_call_handler.lua
   -- :11-15); host_only fields from a non-host session are stripped
   -- from a copied object before any mutation. Unknown shapes pass
   -- through stock (the validator owns them); an unreadable host id
   -- fails open (no stripping).
   assert(type(SCH.set_client_gameplay_settings_command) == 'function', 'bulksettern saknas')
   SCH._sperf_v121_old_set_bulk = SCH.set_client_gameplay_settings_command
   SCH.set_client_gameplay_settings_command = function(self, session, response, settings)
      _c.bulk_calls = _c.bulk_calls + 1
      if type(settings) == 'table' and not _is_host(session) then
         local filtered = nil
         for mod, fields in pairs(settings) do
            local hf = host_fields[mod]
            if hf and type(fields) == 'table' then
               for field in pairs(fields) do
                  if hf[field] then
                     if not filtered then
                        filtered = {}
                        for m2, f2 in pairs(settings) do
                           if type(f2) == 'table' then
                              local c2 = {}
                              for k2, v2 in pairs(f2) do c2[k2] = v2 end
                              filtered[m2] = c2
                           else
                              filtered[m2] = f2
                           end
                        end
                     end
                     filtered[mod][field] = nil
                     _c.bulk_stripped = _c.bulk_stripped + 1
                     log:always('V121 REJECT bulk %s.%s player=%s (ej host)',
                        tostring(mod), tostring(field), tostring(session and session.player_id))
                  end
               end
            end
         end
         if filtered then
            return SCH._sperf_v121_old_set_bulk(self, session, response, filtered)
         end
      end
      return SCH._sperf_v121_old_set_bulk(self, session, response, settings)
   end
   SCH._sperf_v121 = true
end

local function _run_cell()
   local SCH = radiant.mods.require('stonehearth_ace.call_handlers.settings_call_handler')
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   if rawget(SCH, '_sperf_v121') == nil then
      log:always('V121CELL FAIL fails=[fixen inte installerad (v121_fix=true kravs)]')
      return
   end

   local saved_host = V121._host_player_id
   local ok, err = pcall(function()
      V121._host_player_id = function() return 'host_p' end
      local host = { player_id = 'host_p' }
      local rejected = 0
      local spoof = { player_id = 'spoof_p' }
      local resp = { reject = function() rejected = rejected + 1 end }

      -- Arm 1: schema derivation found host_only keys and the known
      -- reference handler.
      check(_c.host_only_keys >= 2, 'arm1: schemat gav host_only-nycklar')
      check(V121._host_handlers['limit_network_data_setting_changed'] == true,
         'arm1: limit_network_data harledd ur schemat')

      -- Arm 2/3: non-host handler call rejected without delegate
      -- invocation; host call passes through.
      local hname = 'limit_network_data_setting_changed'
      local store = '_sperf_v121_old_' .. hname
      local saved_old = SCH[store]
      local probe_calls = 0
      SCH[store] = function() probe_calls = probe_calls + 1 end
      local r0 = _c.rejected_calls
      SCH[hname](SCH, spoof, resp, true)
      check(probe_calls == 0 and _c.rejected_calls == r0 + 1 and rejected == 1,
         'arm2: non-host handleranrop avvisas fore mutation')
      SCH[hname](SCH, host, resp, true)
      check(probe_calls == 1, 'arm3: host-anrop passerar')
      SCH[store] = saved_old

      -- Arm 4/5/6: generic setter authority.
      local saved_set = SCH._sperf_v121_old_set
      local writes = {}
      SCH._sperf_v121_old_set = function(_, _, _, mod, field, value)
         writes[#writes + 1] = tostring(mod) .. '.' .. tostring(field)
      end
      local w0 = _c.rejected_writes
      SCH.set_client_gameplay_setting_command(SCH, spoof, resp, 'stonehearth_ace', 'limit_network_data', 'none')
      check(#writes == 0 and _c.rejected_writes == w0 + 1,
         'arm4: non-host-write av host_only-falt ger noll mutation')
      SCH.set_client_gameplay_setting_command(SCH, host, resp, 'stonehearth_ace', 'limit_network_data', 'none')
      check(#writes == 1, 'arm5: host-write passerar')
      SCH.set_client_gameplay_setting_command(SCH, spoof, resp, 'stonehearth_ace', 'soundtrack_override', 'none')
      check(#writes == 2, 'arm6: vanligt falt orort av gaten')
      SCH._sperf_v121_old_set = saved_set

      -- Arm 7: unreadable host id fails OPEN (never bricks settings).
      V121._host_player_id = function() error('ingen host') end
      check(V121._is_host(spoof) == true, 'arm7: olasbar host-id failar oppet')
      V121._host_player_id = function() return 'host_p' end

      -- Arms 8-11 (G-389): the bulk upload path.
      local saved_bulk = SCH._sperf_v121_old_set_bulk
      local bulk_seen = nil
      SCH._sperf_v121_old_set_bulk = function(_, _, _, settings)
         bulk_seen = settings
      end
      local mixed = {
         stonehearth_ace = { limit_network_data = 'none', soundtrack_override = 'x' },
         stonehearth = { auto_loot = true },
      }
      -- Arm 8: non-host mixed bulk -> host_only stripped, normal kept,
      -- and the CALLER'S table is untouched (copy semantics).
      local st0 = _c.bulk_stripped
      SCH.set_client_gameplay_settings_command(SCH, spoof, resp, mixed)
      check(bulk_seen ~= nil and bulk_seen ~= mixed
         and bulk_seen.stonehearth_ace.limit_network_data == nil
         and bulk_seen.stonehearth_ace.soundtrack_override == 'x'
         and bulk_seen.stonehearth.auto_loot == true
         and mixed.stonehearth_ace.limit_network_data == 'none'
         and _c.bulk_stripped == st0 + 1,
         'arm8: non-host bulk strippas pa host_only, resten kvar, originalet orort')
      -- Arm 9: host bulk passes untouched (same table).
      bulk_seen = nil
      SCH.set_client_gameplay_settings_command(SCH, host, resp, mixed)
      check(bulk_seen == mixed, 'arm9: host-bulk passerar oforandrad')
      -- Arm 10: unknown shape passes to stock unchanged.
      bulk_seen = nil
      SCH.set_client_gameplay_settings_command(SCH, spoof, resp, 'konstig form')
      check(bulk_seen == 'konstig form', 'arm10: okand form gar stock')
      -- Arm 11: unreadable host id -> fail-open, no stripping.
      V121._host_player_id = function() error('ingen host') end
      bulk_seen = nil
      SCH.set_client_gameplay_settings_command(SCH, spoof, resp, mixed)
      check(bulk_seen == mixed, 'arm11: olasbar host ger fail-open utan strip')
      V121._host_player_id = function() return 'host_p' end
      SCH._sperf_v121_old_set_bulk = saved_bulk
   end)
   V121._host_player_id = saved_host
   if not ok then
      log:always('V121CELL FAIL err=%s', tostring(err))
      return
   end
   log:always('V121CELL %s arms=11 keys=%d rejected_calls=%d rejected_writes=%d bulk_stripped=%d%s',
      #fails == 0 and 'PASS' or 'FAIL', _c.host_only_keys, _c.rejected_calls, _c.rejected_writes,
      _c.bulk_stripped,
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V121.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   -- Default on since its two-player fix/control pair (c43, 2026-11-02: a real P2 changing the host-only
   -- limit_network_data was rejected with the fix and changed the host's value without it); kill switch
   -- mods.aoc.v121_fix=false. Intentionally NOT MPGate-gated: multiplayer authority is the purpose.
   local want_fix = radiant.util.get_config('v121_fix', true) ~= false
   local want_cell = radiant.util.get_config('v121_cell', false) == true
   if not want_fix and not want_cell then
      log:always('PATCH v121_fix SKIPPED (kill switch mods.aoc.v121_fix=false)')
      return
   end
   if want_fix then
      local ok, err = pcall(_install)
      log:always('PATCH v121_fix %s%s',
         ok and 'INSTALLED (schema-derived host_only authority)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
      if ok then
         pcall(function()
            local PC = require 'lib.perf_counters'
            PC.register('v121', _c)
         end)
      end
   end
   if want_cell then
      radiant.set_realtime_timer('sperf v121 cell', 45000, function()
         local ok, err = pcall(_run_cell)
         if not ok then
            log:always('V121CELL FAIL err=%s', tostring(err))
         end
      end)
   end
end

return V121
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c4e8acac
