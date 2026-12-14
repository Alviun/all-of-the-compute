--[[
   V181TOAST -- no synthetic health-gain toast on presence offset init
   (V-181).

   ACE's expendable-resources renderer classifies a toast as
   gaining_resource whenever _y_offset_changed is true, regardless of
   whether the percentage changed
   (ace_expendable_resources_renderer.lua:89-93). Presence
   initialization therefore paints an animated heart over an entity at
   any partial health with zero heal/damage delta -- the
   player-observed "full-looking hearthling with a heart" case.

   Fix (gate v181_fix, default ON per G-462 source-GO; explicit false
   is the kill switch): replica
   of the live ACE _update body (:62-107, line-locked) where offset
   placement is separated from gain/loss classification:
     - percentage increased -> gaining (stock),
     - percentage decreased -> losing (vanilla-correct; ACE's offset
       flag no longer masks a loss as a gain),
     - percentage unchanged + offset changed -> re-issue only an
       ALREADY ACTIVE toast uri so it moves to the new offset; never
       synthesize a new toast.
   ACE's reload purpose is preserved: a fresh renderer still has
   last_percentage=1, so partial resources keep getting their toast
   after reload through the ordinary loss branch. The stop branch at
   exact 0/1 is verbatim stock.

   Cell (gate v181_cell): mechanical arms on a fake render entity --
   unchanged percentage + changed offset must not start a toast (old
   body does: control), active toast is re-issued on offset change,
   gain/loss parity with the old body, decreased percentage during
   offset init classifies as loss, stop-branch parity at percentage 1.
]]

local V181 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v181'))

local _installed = false
local _c = { updates = 0, offset_moves = 0, gain_suppressed = 0 }
V181.counters = _c

local DEFAULT_EFFECT_DEFINITIONS_JSON = nil

-- Transactional install body (V-302 adoption).
function V181.txn_body(t)
   local ER
   t:preflight(function()
      ER = radiant.mods.require('stonehearth.renderers.expendable_resources.expendable_resources_renderer')
      assert(type(ER) == 'table', 'ExpendableResourcesRenderer saknas')
      for _, name in ipairs({ '_update', '_change_toast', '_get_quartile' }) do
         assert(type(ER[name]) == 'function', name .. ' saknas')
      end
      local du = debug.getinfo(ER._update, 'S')
      assert(du.short_src:find('ace_expendable_resources_renderer', 1, true)
         and du.linedefined == 62 and du.lastlinedefined == 107,
         '_update okand kropp: ' .. tostring(du.short_src) .. ':' .. tostring(du.linedefined))
      DEFAULT_EFFECT_DEFINITIONS_JSON = radiant.resources.load_json('stonehearth:expendable_resources:effects:default')
      assert(DEFAULT_EFFECT_DEFINITIONS_JSON and DEFAULT_EFFECT_DEFINITIONS_JSON.resources,
         'effektdefinitionerna saknas')
      assert(rawget(ER, '_sperf_v181') == nil, 'already patched')
   end)
   t:sentinel(ER, '_sperf_v181', true)
   t:fault('after_sentinel')

   -- Replica of ACE's _update (:62-107): verbatim except the
   -- classification block separates offset moves from gain/loss.
   t:mut(ER, '_sperf_old_update', ER._update)
   t:mut(ER, '_update', function(self)
      if not self._y_offset or not self._started then
         return
      end
      _c.updates = _c.updates + 1

      local data = self._datastore:get_data()
      local resource_percentages = data.resource_percentages
      if resource_percentages then
         for resource_name, resource_percentage in pairs(resource_percentages) do
            assert(DEFAULT_EFFECT_DEFINITIONS_JSON, 'default effect definitions is missing or failed to load')
            local effect_definitions = DEFAULT_EFFECT_DEFINITIONS_JSON.resources[resource_name]
            if effect_definitions then
               if resource_percentage > 0 and resource_percentage < 1 then
                  local last_percentage = self._last_percentages[resource_name] or 1

                  -- V-1066: the quartile and the effect set are read only by a real gain or loss
                  local current_quartile, effect_definitions_to_use
                  if resource_percentage > last_percentage or resource_percentage < last_percentage then
                     current_quartile = self:_get_quartile(resource_percentage, effect_definitions)

                     local is_current_player = (radiant.entities.get_player_id(self._entity) == _radiant.client.get_player_id())
                     effect_definitions_to_use = effect_definitions.default
                     if is_current_player and effect_definitions.current_player then
                        effect_definitions_to_use = effect_definitions.current_player
                     elseif effect_definitions.other_player and stonehearth.presence_client:is_non_npc(radiant.entities.get_player_id(self._entity)) then
                        effect_definitions_to_use = effect_definitions.other_player
                     end
                  end

                  -- V-181: classification depends only on the delta;
                  -- an offset change may move an ACTIVE toast but
                  -- never synthesize a new one.
                  local uri_table = nil
                  if resource_percentage > last_percentage then
                     uri_table = effect_definitions_to_use.gaining_resource
                     if V181._verbose then
                        log:always('V181TOAST gain res=%s pct=%.4f last=%.4f', resource_name, resource_percentage, last_percentage)
                     end
                  elseif resource_percentage < last_percentage then
                     uri_table = effect_definitions_to_use.losing_resource
                     if V181._verbose then
                        log:always('V181TOAST loss res=%s pct=%.4f last=%.4f', resource_name, resource_percentage, last_percentage)
                     end
                  elseif self._y_offset_changed then
                     if self._current_uris[resource_name] and self._started_effects[resource_name] then
                        _c.offset_moves = _c.offset_moves + 1
                        self:_change_toast(resource_name, self._current_uris[resource_name])
                     else
                        _c.gain_suppressed = _c.gain_suppressed + 1
                     end
                  end
                  if uri_table then
                     self:_change_toast(resource_name, uri_table[current_quartile])
                  end
               else
                  if self._started_effects[resource_name] then
                     self._render_entity:stop_client_only_effect(self._started_effects[resource_name])
                     self._started_effects[resource_name] = nil
                  end
               end
               self._last_percentages[resource_name] = resource_percentage
            end
         end
      end
   end)
   t:commit()
end

local function _install()
   local TXN = require 'lib.txn_install'
   local ok, err = TXN.run('v181_fix', V181.txn_body)
   if not ok then
      error(err, 0)
   end
end

-- ==========================================================================
-- Mechanical cell (gate v181_cell).
-- ==========================================================================
local function _mk_renderer(ER, pct, last, offset_changed, active_uri)
   local rec = { started = 0, stopped = 0, started_uris = {} }
   local inst = setmetatable({
      _y_offset = -0.9,
      _y_offset_changed = offset_changed,
      _started = true,
      _entity = 'fake-ent',
      _datastore = { get_data = function()
         return { resource_percentages = { health = pct } }
      end },
      _render_entity = {
         start_client_only_effect = function(_, uri, opts)
            rec.started = rec.started + 1
            rec.started_uris[#rec.started_uris + 1] = uri
            return { uri = uri }
         end,
         stop_client_only_effect = function() rec.stopped = rec.stopped + 1 end,
      },
      _last_percentages = { health = last },
      _current_uris = {},
      _started_effects = {},
   }, { __index = ER })
   if active_uri then
      inst._current_uris.health = active_uri
      inst._started_effects.health = { uri = active_uri }
   end
   return inst, rec
end

local function _run_cell()
   local ER = radiant.mods.require('stonehearth.renderers.expendable_resources.expendable_resources_renderer')
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   if rawget(ER, '_sperf_v181') == nil then
      log:always('V181CELL FAIL fails=[fixen inte installerad (v181_fix=true kravs)]')
      return
   end
   local old_update = ER._sperf_old_update

   -- The is_current_player path calls player-id APIs with the fake
   -- entity; stub them for the cell (v264-cell pattern) and restore.
   local re = radiant.entities
   local saved_gpid = re.get_player_id
   re.get_player_id = function() return 'cellplayer' end
   local rc = _radiant.client
   local saved_cpid = rc.get_player_id
   rc.get_player_id = function() return 'cellplayer' end

   local ok, err = pcall(function()
      -- Arm 1 (the field bug): unchanged percentage + changed offset,
      -- no active toast -> new body starts NOTHING; old body starts a
      -- synthetic gain toast (control).
      local i1, r1 = _mk_renderer(ER, 0.95, 0.95, true, nil)
      i1:_update()
      check(r1.started == 0, 'arm1: ingen syntetisk gain-toast vid oforandrad procent')
      local i1o, r1o = _mk_renderer(ER, 0.95, 0.95, true, nil)
      old_update(i1o)
      check(r1o.started == 1, 'arm1: kontroll -- gamla kroppen visar buggen')

      -- Arm 2: unchanged percentage + changed offset + ACTIVE toast ->
      -- the active uri is re-issued (moved), nothing new classified.
      local i2, r2 = _mk_renderer(ER, 0.5, 0.5, true, 'uri:active')
      i2:_update()
      check(r2.stopped == 1 and r2.started == 1
         and r2.started_uris[1] == 'uri:active',
         'arm2: aktiv toast flyttas till nya offseten')

      -- Arm 3: gain parity -- increased percentage classifies gaining
      -- in both bodies.
      local i3, r3 = _mk_renderer(ER, 0.6, 0.4, nil, nil)
      i3:_update()
      local i3o, r3o = _mk_renderer(ER, 0.6, 0.4, nil, nil)
      old_update(i3o)
      check(r3.started == 1 and r3o.started == 1
         and r3.started_uris[1] == r3o.started_uris[1],
         'arm3: gain-paritet med stock')

      -- Arm 4: decreased percentage DURING offset init classifies as
      -- loss (old body masks it as gain).
      local i4, r4 = _mk_renderer(ER, 0.3, 0.6, true, nil)
      i4:_update()
      local i4o, r4o = _mk_renderer(ER, 0.3, 0.6, true, nil)
      old_update(i4o)
      check(r4.started == 1 and r4o.started == 1
         and r4.started_uris[1] ~= r4o.started_uris[1],
         'arm4: forlust klassas som forlust aven vid offsetinit')

      -- Arm 5: stop-branch parity at exact full.
      local i5, r5 = _mk_renderer(ER, 1, 0.5, nil, 'uri:active')
      i5:_update()
      check(r5.stopped == 1 and r5.started == 0
         and i5._started_effects.health == nil,
         'arm5: exakt full stoppar aktiv toast (stockgren)')

      -- Arm 6 (G-453 raw-health): the quartile map over the dossier
      -- percentages must give DISTINCT sections; log raw values.
      local defs = DEFAULT_EFFECT_DEFINITIONS_JSON.resources.health
      local q999 = i5._get_quartile and i5:_get_quartile(0.999, defs) or ER._get_quartile(i5, 0.999, defs)
      local q875 = ER._get_quartile(i5, 0.875, defs)
      local q500 = ER._get_quartile(i5, 0.5, defs)
      local q130 = ER._get_quartile(i5, 0.13, defs)
      log:always('V181RAW quartiles pct=0.999->%s 0.875->%s 0.5->%s 0.13->%s',
         tostring(q999), tostring(q875), tostring(q500), tostring(q130))
      check(q999 ~= q500 and q875 ~= q130 and q500 ~= q130,
         'arm6: kvartilkartan skiljer dossierprocenten')

      -- Arm 7 (damage->heal sequence on ONE instance): loss then gain,
      -- last_percentages advances correctly between updates.
      local pct7 = 0.9
      local i7, r7 = _mk_renderer(ER, 0.9, 0.9, nil, nil)
      i7._datastore = { get_data = function()
         return { resource_percentages = { health = pct7 } }
      end }
      pct7 = 0.4
      i7:_update()   -- damage: 0.9 -> 0.4
      local lossStarts = r7.started
      pct7 = 0.7
      i7:_update()   -- heal: 0.4 -> 0.7
      log:always('V181RAW seq loss_starts=%d total_starts=%d last=%.3f',
         lossStarts, r7.started, i7._last_percentages.health)
      check(lossStarts == 1 and r7.started == 2
         and math.abs(i7._last_percentages.health - 0.7) < 1e-9,
         'arm7: damage foljt av heal ger exakt en toast per delta')

      -- Arm 8 (same-URI repeat): two deltas inside the SAME quartile
      -- re-issue the SAME uri, replica in parity with the old body.
      -- Percentages picked mid-section (verified via arm6's live map:
      -- 0.5 -> section 4) so both deltas stay inside ONE section.
      local pct8 = 0.58
      local i8, r8 = _mk_renderer(ER, 0.58, 0.58, nil, nil)
      i8._datastore = { get_data = function()
         return { resource_percentages = { health = pct8 } }
      end }
      pct8 = 0.55
      i8:_update()
      pct8 = 0.52
      i8:_update()
      local pct8o = 0.58
      local i8o, r8o = _mk_renderer(ER, 0.58, 0.58, nil, nil)
      i8o._datastore = { get_data = function()
         return { resource_percentages = { health = pct8o } }
      end }
      pct8o = 0.55
      old_update(i8o)
      pct8o = 0.52
      old_update(i8o)
      log:always('V181RAW same-uri uris=%s,%s old=%s',
         tostring(r8.started_uris[1]), tostring(r8.started_uris[2]),
         tostring(r8o.started_uris[1]))
      -- The second delta resolves to the SAME uri, and _change_toast's
      -- stock semantics keep the running effect instead of restarting
      -- it: exactly ONE start, identical in both bodies (proven live:
      -- uris=<health_5_to_4>, nil in replica AND old).
      check(#r8.started_uris == 1 and #r8o.started_uris == 1
         and r8.started_uris[1] == r8o.started_uris[1],
         'arm8: same-URI-repeat startar inte om effekten, paritet med stock')

      -- Arm 9 (G-459 divergence form): first partial init with EMPTY
      -- last-map and a changed offset. Fallback-last is 1, so the fix
      -- correctly classifies losing_resource, while the old body lets
      -- _y_offset_changed mask it as gaining_resource. Exactly one
      -- start each, DIFFERENT URIs (loss vs gain).
      local i9, r9 = _mk_renderer(ER, 0.999, nil, true, nil)
      i9._last_percentages = {}
      i9:_update()
      local i9o, r9o = _mk_renderer(ER, 0.999, nil, true, nil)
      i9o._last_percentages = {}
      old_update(i9o)
      log:always('V181RAW init fix_starts=%d old_starts=%d uri fix=%s old=%s',
         r9.started, r9o.started,
         tostring(r9.started_uris[1]), tostring(r9o.started_uris[1]))
      check(r9.started == 1 and r9o.started == 1
         and r9.started_uris[1] ~= r9o.started_uris[1],
         'arm9: init+offset -- fixen valjer loss, stock syntetiserar gain (olika URI)')

      -- Arm 10 (NPC<->non-NPC): the other_player branch must engage on
      -- a foreign non-NPC owner when definitions carry it; verify the
      -- effective definition set switches with the presence answer.
      -- G-459/G-460: the presence stub lives in a protected section
      -- with exact restore on EVERY path so an unexpected throw can
      -- never poison the live client.
      local pc = stonehearth.presence_client
      if pc and defs.other_player then
         local savedNpc = pc.is_non_npc
         local ok10, err10 = pcall(function()
            pc.is_non_npc = function() return true end
            re.get_player_id = function() return 'foreignplayer' end
            local i10, r10 = _mk_renderer(ER, 0.6, 0.4, nil, nil)
            i10:_update()
            pc.is_non_npc = function() return false end
            local i10b, r10b = _mk_renderer(ER, 0.6, 0.4, nil, nil)
            i10b:_update()
            local diff = (defs.other_player.gaining_resource and defs.default.gaining_resource
               and defs.other_player.gaining_resource[q500] ~= defs.default.gaining_resource[q500])
            check(r10.started == 1 and r10b.started == 1
               and ((not diff) or r10.started_uris[1] ~= r10b.started_uris[1]),
               'arm10: other_player-grenen vaxlar med presence-svaret')
         end)
         pc.is_non_npc = savedNpc
         re.get_player_id = function() return 'cellplayer' end
         check(pc.is_non_npc == savedNpc, 'arm10b: presence-stubben exakt aterstalld')
         if not ok10 then fails[#fails + 1] = 'arm10-kast: ' .. tostring(err10) end
      else
         log:always('V181RAW arm10: other_player-definitioner saknas i denna build -- armen N/A, uttalat')
      end
   end)

   re.get_player_id = saved_gpid
   rc.get_player_id = saved_cpid
   if not ok then
      log:always('V181CELL FAIL err=%s', tostring(err))
      return
   end

   log:always('V181CELL %s arms=10 mutant_units=1 control_seen=1 (destroy/F5: klient-Lua overlever browserreload; bootben tacker install)%s',
      #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V181.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true
   -- Default ON (G-462 source-GO after the 10/10 cell + divergence
   -- proof); explicit v181_fix=false is the kill switch.
   local want_fix = radiant.util.get_config('v181_fix', true) ~= false
   local want_cell = radiant.util.get_config('v181_cell', false) == true
   -- Live-leg diagnosis: log every toast classification with raw
   -- percentages so a boot-time heart can be told apart from the bug.
   V181._verbose = radiant.util.get_config('v181_verbose', false) == true
   if not want_fix and not want_cell then
      log:always('PATCH v181_fix SKIPPED (kill switch)')
      return
   end
   if want_fix then
      local ok, err = pcall(_install)
      log:always('PATCH v181_fix %s%s',
         ok and 'INSTALLED (no synthetic gain toast on offset init)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
   end
   if want_cell then
      radiant.set_realtime_timer('sperf v181 cell', 45000, function()
         local ok, err = pcall(_run_cell)
         if not ok then
            log:always('V181CELL FAIL err=%s', tostring(err))
         end
      end)
   end
end

return V181
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b8966e19
