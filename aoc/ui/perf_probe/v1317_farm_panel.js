(window._aocUiEntries = window._aocUiEntries || []).push('v1317_farm_panel');
// ACE's field panel (ui/game/modes/zones_mode/farm/farm.js, App.StonehearthFarmView; client page only, no save state,
// nothing the field or its farmers do changes). Two display fixes from Codex G-1345 (CR-614) and one CPU fix (CR-331):
//   V-1317 (mods.aoc.v1317_fix): init fetches the property texts with $.getJSON (:85-91); a crop that arrives first
//     makes _selectedCropUpdated (:379-416) return without them, and nothing runs it again when they arrive, so the
//     detail and status rows stay empty until the next crop notification. When the texts arrive, the same function runs
//     once for the field shown now (only for a live view whose field has a crop it has not computed).
//   V-1319 (mods.aoc.v1319_fix): flood and frost are built only inside the water-affinity branch (:480-541, :651-754),
//     and both table cells share showWater (farm.html :39, :68), so a crop whose ordinary water level does not matter
//     (carrot: flooded x3, frozen x2) shows neither. For such a crop whose flood or frost multiplier is not 1, or that
//     needs flooding, the flood property and status are built with stock's own rules (:505-535, :686-753, and the
//     stopped growth row :817-821) and the two flood cells follow _aocShowFlood; crops with a water range are unchanged
//     and a crop neither affects stays hidden.
//   V-1318 (another field or size keeps the last field's water range) and V-1320 (the light status at the top of the
//     best range) are ACE's own since 0.9.6.23 (:390-397 and :762, AOC small fixes #5): both edits and their switches
//     are gone.
//   V-1067 (mods.aoc.v1067_fix): _applyStatus (:945-956) removes every status class and adds one back on each field
//     update, two className writes for an icon that already shows that status. It returns early only for one element
//     whose className is single-spaced and trimmed, holds exactly one known status class, the wanted one, last: exactly
//     the cases where removeClass + addClass end on the same string.
// All three are reopens of the class installed before a farm view exists (observers keep stock's paths); each fix pins
// the bodies it relies on (normalized FNV-1a 32 + length) and is SKIPPED alone when one differs. One bounded DELIVERED
// row per fix; cell traffic (window._aocV1317.cell_active) is booked apart. ES5.
(function () {
   var TAG = '[aoc] PATCH ';
   var KEYS = ['v1317', 'v1319', 'v1067'];
   var counters = { install_state: 'none', strings_reruns: 0, flood_rows: 0, flood_statuses: 0,
                    status_skips: 0, cell_effects: 0, faults: 0 };
   var api = window._aocV1317 = { counters: counters, on: {}, reasons: {}, delivered: {}, cell_active: false };

   // ACE 0.9.6.23 farm.js
   var PINS = {
      init: '0d8efca2/952',                    // :69-104
      _selectedCropUpdated: 'c28e7c0a/1282',   // :379-416
      _doUpdateProperties: 'c2a50683/5146',    // :419-577
      _doUpdateStatuses: '1ebfae28/7597',      // :596-855
      _applyStatus: '2bd43678/244'             // :945-956
   };
   var CROP_PATH = 'model.stonehearth:farmer_field.current_crop_details';
   var NEEDS = {
      v1317: ['init', '_selectedCropUpdated'],
      v1319: ['_doUpdateProperties', '_doUpdateStatuses'],
      v1067: ['_applyStatus']
   };
   var TEXT = {
      v1317: ['a field\'s crop properties are filled when their texts arrive after the crop',
              'a field\'s crop details were filled when their texts arrived after the crop'],
      v1319: ['flood and frost show for a crop whose water level does not matter',
              'a crop whose water level does not matter showed its flood and frost row'],
      v1067: ['a status icon that already shows its status keeps its class',
              'a status icon that already showed its status kept its class without a rewrite']
   };
   api.pins = PINS;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }
   function normText(s) {
      return String(s).replace(/\s+/g, ' ')
         .replace(/function\s*(\w*)\s*\(/g, function (m, name) { return name ? 'function ' + name + '(' : 'function('; })
         .replace(/^\s+|\s+$/g, '');
   }
   function fnv1a(s) {
      var h = 0x811c9dc5;
      for (var i = 0; i < s.length; i++) {
         h ^= s.charCodeAt(i);
         h = (h + (h << 1) + (h << 4) + (h << 7) + (h << 8) + (h << 24)) >>> 0;
      }
      var x = h.toString(16);
      while (x.length < 8) { x = '0' + x; }
      return x;
   }
   // the class's own body; Ember wraps a method that overrides a superclass one (init) once
   function signatureOf(fn) {
      if (fn && typeof fn.wrappedFunction === 'function') { fn = fn.wrappedFunction; }
      if (typeof fn !== 'function') { return null; }
      var b = normText(fn);
      return fnv1a(b) + '/' + b.length;
   }
   api.signatureOf = signatureOf;

   function effect(key) {
      if (api.cell_active === true) { counters.cell_effects++; return; }
      if (api.delivered[key]) { return; }
      api.delivered[key] = 1;
      jslog('[aoc] ' + key.toUpperCase() + ' DELIVERED #1 ' + TEXT[key][1]);
   }
   function fault(key, e) {
      counters.faults++;
      if (counters.faults <= 3) { jslog(TAG + key + '_fix FAULT ' + errText(e) + ' (stock\'s display kept)'); }
   }
   function alive(v) { return v && !v.isDestroyed && !v.isDestroying; }

   // ---- V-1319: stock's flood rules for a crop without a water range -------------------------------------------
   function floodApplies(d) {
      var fm = d.flood_period_multiplier, zm = d.frozen_period_multiplier;
      return !!(d.require_flooding_to_grow || fm < 1 || fm > 1 || zm < 1 || zm > 1);
   }
   // farm.js :505-531
   function floodPreferenceOf(v, loc, details) {
      var floodType = v._FLOOD_ICONS.DRY;
      var floodTooltip = loc.flooded.prefers_not;
      var requireFlooding = details.require_flooding_to_grow;
      var floodingMultiplier = details.flood_period_multiplier;
      var frozenMultiplier = details.frozen_period_multiplier;
      if (requireFlooding) {
         floodType = v._FLOOD_ICONS.REQUIRED;
         floodTooltip = loc.flooded.requires;
      } else if (floodingMultiplier < 1) {
         floodType = v._FLOOD_ICONS.FASTER;
         floodTooltip = loc.flooded.prefers;
      } else if (floodingMultiplier > 1) {
         floodType = v._FLOOD_ICONS.DRY;
         floodTooltip = loc.flooded.prefers_not;
      }
      return {
         name: 'floodPreference',
         tooltipTitle: loc.flooded.property_name,
         requireFlooding: requireFlooding,
         floodingMultiplier: floodingMultiplier,
         frozenMultiplier: frozenMultiplier,
         icon: v._IMAGES_DIR + 'property_flood_' + floodType + '.png',
         tooltip: floodTooltip
      };
   }
   function addFloodProperty(v, props, loc, field_sv) {
      if (!props) { return; }   // a destroyed view: stock returned nothing
      var show = true;
      if (!props.waterAffinity) {
         var details = (field_sv && field_sv.current_crop_details) || {};
         show = floodApplies(details);
         if (show) {
            var fp = floodPreferenceOf(v, loc, details);
            props.floodPreference = fp;
            v._setTooltipData(fp);
            v._createPropertyTooltip(v.$('#floodPreference'), fp.name);
            counters.flood_rows++;
            effect('v1319');
         }
      }
      v.set('_aocShowFlood', show);
   }
   // farm.js :686-748
   function floodStatusOf(v, cp, loc, field_sv) {
      var S = v._STATUSES, F = v._FLOOD_ICONS, pref = cp.floodPreference;
      var is_flooded = field_sv.flooded, is_frozen = field_sv.frozen;
      var status = S.AVERAGE;
      var flood_icon = F.DRY;
      var flood_tooltip = loc.flooded.current_not_flooded;
      if (is_frozen) {
         flood_tooltip = loc.frozen.current_frozen;
         flood_icon = F.FROZEN;
         if (pref.frozenMultiplier < 1) {
            status = S.OPTIMAL;
         } else if (pref.frozenMultiplier > 1) {
            status = S.POOR;
         }
      } else {
         if (is_flooded) {
            flood_tooltip = loc.flooded.current_flooded;
         }
         if (pref.requireFlooding) {
            if (!is_flooded) {
               status = S.BAD;
               flood_icon = F.DRY_STOPPED;
            } else {
               status = S.OPTIMAL;
               flood_icon = F.REQUIRED;
            }
         } else if (pref.floodingMultiplier < 1) {
            if (!is_flooded) {
               status = S.POOR;
               flood_icon = F.DRY_SLOWER;
            } else {
               status = S.OPTIMAL;
               flood_icon = F.FASTER;
            }
         } else if (pref.floodingMultiplier > 1) {
            if (is_flooded) {
               status = S.POOR;
               flood_icon = F.SLOWER;
            } else {
               status = S.OPTIMAL;
            }
         } else if (is_flooded) {
            flood_icon = F.REQUIRED;
         }
      }
      return {
         name: 'currentFlooded',
         icon: v._IMAGES_DIR + 'property_flood_' + flood_icon + '.png',
         status: status,
         tooltipTitle: loc.flooded.status_name,
         tooltip: flood_tooltip,
         i18n_data: { flooded_status: 'text-' + status }
      };
   }
   function addFloodStatus(v, st) {
      var cp = v.get('cropProperties');
      if (!cp || cp.waterAffinity || !cp.floodPreference) { return; }   // stock's own branch, or nothing to show
      var loc = v.get('propertyLocalizations');
      var field_sv = v.get('model.stonehearth:farmer_field');
      var cf = floodStatusOf(v, cp, loc, field_sv);
      st.currentFlooded = cf;
      v._setTooltipData(cf);
      v._createPropertyTooltip(v.$('#currentFlooded'), cf.name);
      v._applyStatus(v.$('#currentFlooded'), cf.status);
      counters.flood_statuses++;
      if (cf.status == v._STATUSES.BAD) {
         // farm.js :817-821 and :838-852: a stopped crop's growth row takes precedence over its growth modifier
         var rel = {
            name: 'relativeGrowthTime',
            icon: v._IMAGES_DIR + 'property_growth_time_' + v._GROWTH_TIMES.LONGER + '.png',
            status: v._STATUSES.BAD,
            tooltipTitle: loc.growth_time.status_name,
            tooltip: loc.growth_time.stopped,
            i18n_data: { growth_time_percent: v._formatMultiplierValue(1 / field_sv.growth_time_modifier) }
         };
         st.relativeGrowthTime = rel;
         v._setTooltipData(rel);
         v._createPropertyTooltip(v.$('#relativeGrowthTime'), rel.name);
         v._applyStatus(v.$('#relativeGrowthTime'), rel.status);
      }
   }
   // the two flood cells carry farm.html's {{bind-attr class=view.showWater::hidden}}, which Ember updates in the
   // render queue only when showWater changes; this runs after it (afterRender) and on insertion
   function syncFloodCells() {
      var v = this;
      if (!alive(v) || !v.$()) { return; }
      var cells = v.$('#floodPreference').parent('td').add(v.$('#currentFlooded').parent('td'));
      if (cells.length !== 2) { return; }
      cells.toggleClass('hidden', !(v.get('showWater') || v.get('_aocShowFlood')));
   }

   // ---- V-1067 -------------------------------------------------------------------------------------------------
   function statusUnchanged(v, div, status) {
      if (!div || div.length !== 1 || !div[0]) { return false; }
      var cls = div[0].className;
      if (typeof cls !== 'string' || !cls || /[\t\r\n\f]/.test(cls)) { return false; }
      var tokens = cls.split(' ');
      if (tokens.indexOf('') >= 0) { return false; }
      var want = 'status-' + status, known = {};
      for (var s in v._STATUSES) { known['status-' + v._STATUSES[s]] = true; }
      if (known[want] !== true || tokens[tokens.length - 1] !== want) { return false; }
      var hits = 0;
      for (var i = 0; i < tokens.length; i++) { if (known[tokens[i]] === true) { hits++; } }
      return hits === 1;
   }

   function mixFor(on) {
      var mix = {};
      if (on.v1317) {
         mix._aocV1317Texts = Ember.observer('propertyLocalizations', function () {
            var self = this;
            try {
               if (!alive(self) || !self.get('propertyLocalizations')) { return; }
               var details = self.get(CROP_PATH);
               if (!details || !details.uri || self._oldURI === details.uri) { return; }
            } catch (e) { fault('v1317', e); return; }
            counters.strings_reruns++;
            effect('v1317');
            self._selectedCropUpdated();
         });
      }
      if (on.v1319) {
         mix._doUpdateProperties = function (localizations, field_sv) {
            var props = this._super.apply(this, arguments);
            try { addFloodProperty(this, props, localizations, field_sv); } catch (e) { fault('v1319', e); }
            return props;
         };
         mix._aocV1319Cells = Ember.observer('showWater', '_aocShowFlood', function () {
            Ember.run.scheduleOnce('afterRender', this, syncFloodCells);
         });
         mix.didInsertElement = function () {
            var r = this._super.apply(this, arguments);
            try { syncFloodCells.call(this); } catch (e) { fault('v1319', e); }
            return r;
         };
      }
      if (on.v1319) {
         mix._doUpdateStatuses = function () {
            var st = this._super.apply(this, arguments);
            if (st) {
               try { addFloodStatus(this, st); } catch (e) { fault('v1319', e); }
            }
            return st;
         };
      }
      if (on.v1067) {
         mix._applyStatus = function (div, status) {
            var same = false;
            try { same = statusUnchanged(this, div, status); } catch (e) { fault('v1067', e); }
            if (same) {
               counters.status_skips++;
               effect('v1067');
               return;
            }
            return this._super.apply(this, arguments);
         };
      }
      return mix;
   }

   function logAll(state, reason) {
      counters.install_state = state;
      for (var i = 0; i < KEYS.length; i++) {
         var k = KEYS[i];
         jslog(TAG + k + '_fix ' + (api.on[k] ? 'INSTALLED (' + TEXT[k][0] + ')' : 'SKIPPED (' + (api.reasons[k] || reason) + ')'));
      }
      return state === 'installed';
   }
   function install(want) {
      var i, k;
      for (i = 0; i < KEYS.length; i++) {
         k = KEYS[i];
         api.on[k] = false;
         if (!want[k]) { api.reasons[k] = 'kill switch mods.aoc.' + k + '_fix=false'; }
      }
      if (counters.install_state === 'installed') { return logAll('installed', 'already applied on this page'); }
      var V = window.App && App.StonehearthFarmView;
      if (!V || typeof V.proto !== 'function' || typeof V.reopen !== 'function') { return logAll('skipped', 'FarmView is not an Ember class'); }
      if (!window.Ember || typeof Ember.observer !== 'function' || !Ember.run || typeof Ember.run.scheduleOnce !== 'function') {
         return logAll('skipped', 'Ember API missing');
      }
      var p = V.proto(), read = {};
      for (var m in PINS) { read[m] = signatureOf(p[m]); }
      var obs = p._selectedCropUpdated && p._selectedCropUpdated.__ember_observes__;
      var obsOk = !!(obs && obs.length === 1 && obs[0] === CROP_PATH);
      var on = {}, any = false;
      for (i = 0; i < KEYS.length; i++) {
         k = KEYS[i];
         if (!want[k]) { continue; }
         var why = null;
         for (var j = 0; j < NEEDS[k].length && !why; j++) {
            var n = NEEDS[k][j];
            if (read[n] !== PINS[n]) { why = n + ' differs from ACE\'s: read ' + read[n]; }
            else if (n === '_selectedCropUpdated' && !obsOk) { why = n + ' observes other paths'; }
         }
         if (why) { api.reasons[k] = why; } else { on[k] = true; any = true; }
      }
      if (!any) { return logAll('skipped', 'nothing to install'); }
      var mix = mixFor(on);
      try {
         V.reopen(mix);
         V.proto();   // flush the lazy reopen now
      } catch (e) {
         return logAll('failed', 'reopen threw: ' + errText(e));
      }
      var now = V.proto();
      for (var name in mix) {
         var f = now[name];
         if (f !== mix[name] && !(f && f.wrappedFunction === mix[name])) { return logAll('failed', 'reopen did not land on ' + name); }
      }
      for (k in on) { api.on[k] = true; }
      return logAll('installed');
   }
   api.install = install;

   function query(key, cb) {
      var settled = false;
      (window._aocConfig || radiant).call('radiant:get_config', key)
         .done(function (o) { if (!settled) { settled = true; cb(true, o ? o[key] : undefined); } })
         .fail(function () { if (!settled) { settled = true; cb(false); } });
      setTimeout(function () { if (!settled) { settled = true; cb(false); } }, 8000);
   }
   function skipAll(reason) {
      for (var i = 0; i < KEYS.length; i++) { api.on[KEYS[i]] = false; }
      return logAll('skipped', reason);
   }
   function waitReady(tries, want) {
      if (window.App && App.StonehearthFarmView && typeof App.StonehearthFarmView.proto === 'function' && window.Ember) {
         try { install(want); } catch (e) { skipAll('install fault: ' + errText(e)); }
         return;
      }
      if (tries >= 90) { skipAll('FarmView never became available'); return; }
      setTimeout(function () { waitReady(tries + 1, want); }, 1000);
   }
   var bridgeWaits = 0;
   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call) {
         if (++bridgeWaits > 30) { skipAll('radiant bridge never became ready'); return; }
         setTimeout(gate, 1000);
         return;
      }
      query('mods.aoc.patches_enabled', function (ok0, master) {
         if (!ok0) { skipAll('master gate unanswered -- fail-closed'); return; }
         if (master === false) { skipAll('patches_enabled=false -- disabled via config'); return; }
         var want = {}, i = 0, anyOn = false;
         (function next() {
            if (i >= KEYS.length) {
               if (!anyOn) {
                  for (var j = 0; j < KEYS.length; j++) { api.reasons[KEYS[j]] = 'kill switch mods.aoc.' + KEYS[j] + '_fix=false'; }
                  skipAll('kill switches off');
                  return;
               }
               waitReady(0, want);
               return;
            }
            var k = KEYS[i++];
            query('mods.aoc.' + k + '_fix', function (ok, val) {
               if (!ok) { skipAll('config reply missing -- fail-closed'); return; }
               want[k] = val !== false;
               if (want[k]) { anyOn = true; }
               next();
            });
         })();
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3123c2cc */
