(window._aocUiEntries = window._aocUiEntries || []).push('v1453_unitbuffs');
// V-1453 (gate mods.aoc.v1453_fix, default on, kill switch mods.aoc.v1453_fix=false; client page only, no save state;
// Codex G-1383 UNIT-BUFF-UNCHANGED-AXIS). ACE's StonehearthUnitFrameView._updateBuffs (unit_frame.js:212-251) observes
// model.stonehearth:buffs and, on every buff change of the selected hearthling, sets fresh positiveBuffs and
// negativeBuffs arrays; the {{#each}} rows are torn down and built again although a hidden buff (carrying an item, for
// example) changed nothing that is shown: 13 hidden changes with 18 shown buffs built and tore down 234 rows each.
//
// Fix (body pinned, normalized FNV-1a 32 + length, and its observed path): the same method through the class's own
// reopen, with the same observed path, which builds the same two lists and sets each one only when the frame shows
// another entity than last time, or the list's rows differ from the rows it set last time. Rows are compared by a
// bounded value signature (plain objects and arrays of strings, finite numbers, booleans, undefined and null, at most
// 4 levels, 96 keys and 128 values per row); a row outside that shape is never called equal and the list is set as
// stock. A kept list leaves the rows as they are: same uri, icon, stacks and every other field, so tooltips and the
// shown rows are the ones stock would have built. One bounded `V1453 DELIVERED #1` the first time a natural update
// keeps a list; cell traffic (window._aocV1453.cell_active) is booked separately. ES5.
(function () {
   var TAG = '[aoc] PATCH v1453_fix';
   var counters = { install_state: 'none', installed: 0, updates: 0, kept: 0, set: 0, unsigned: 0, cell_kept: 0, delivered: 0 };
   var api = window._aocV1453 = { counters: counters, cell_active: false, pins: null };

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
   function signatureOf(fn) {
      if (typeof fn !== 'function' || fn.wrappedFunction) { return null; }
      var b = normText(fn);
      return fnv1a(b) + '/' + b.length;
   }
   // ACE 0.9.6.21b-0.9.6.22b unit_frame.js :212-251
   var PIN = '600d30f0/969';
   var OBSERVES = ['model.stonehearth:buffs'];
   api.pins = { updateBuffs: PIN, observes: OBSERVES };
   api.signatureOf = signatureOf;

   // a row's value signature, or null when a row is not plain data (then the list is never called equal)
   var GPO = Object.getPrototypeOf;
   var OPROTO = Object.prototype;
   function rowSignature(rows) {
      var accepted = true;
      function val(v, depth, budget) {
         if (v === null) { return ['null']; }
         var typ = typeof v;
         if (typ === 'string' || typ === 'undefined' || typ === 'boolean' || (typ === 'number' && isFinite(v))) { return [typ, v]; }
         if (typ !== 'object' || depth > 4 || --budget.n < 0) { accepted = false; return null; }
         var isArr = Object.prototype.toString.call(v) === '[object Array]';
         if (!isArr && GPO(v) !== OPROTO) { accepted = false; return null; }
         var keys = Object.keys(v);
         if (keys.length > 96) { accepted = false; return null; }
         var out = [isArr ? 'a' : 'o'];
         for (var i = 0; i < keys.length; i++) {
            var desc = Object.getOwnPropertyDescriptor(v, keys[i]);
            if (!desc || !('value' in desc)) { accepted = false; return null; }
            out.push([keys[i], val(desc.value, depth + 1, budget)]);
            if (!accepted) { return null; }
         }
         return out;
      }
      var s = [];
      for (var r = 0; r < rows.length; r++) {
         s.push(val(rows[r], 0, { n: 128 }));
         if (!accepted) { return null; }
      }
      return JSON.stringify(s);
   }
   api.rowSignature = rowSignature;

   function keep(view, key, rows) {
      var entity = view.get('model.__self');
      var sig = rowSignature(rows);
      if (sig === null) { counters.unsigned++; }
      var same = sig !== null && view._aocV1453Entity === entity && view['_aocV1453Sig_' + key] === sig;
      view['_aocV1453Sig_' + key] = sig;
      if (!same) {
         counters.set++;
         view.set(key, rows);
         return;
      }
      if (api.cell_active === true) { counters.cell_kept++; return; }
      counters.kept++;
      if (counters.delivered === 0) {
         counters.delivered = 1;
         jslog('[aoc] V1453 DELIVERED #1 a unit frame kept its shown buff rows when only a hidden buff changed');
      }
   }

   // unit_frame.js:212-251 with the two set() calls behind the row comparison
   var BODY = function () {
      var self = this;
      counters.updates++;
      self._buffs = [];
      var attributeMap = self.get('model.stonehearth:buffs.buffs');

      if (attributeMap) {
         radiant.each(attributeMap, function(name, buff) {
            //only push public buffs (buffs who have an is_private unset or false)
            if (typeof buff === 'object' && (buff.invisible_to_player == undefined || !buff.invisible_to_player)) {
               var this_buff = radiant.shallow_copy(buff);
               // only show stacks if greater than 1
               if (this_buff.stacks > 1) {
                  this_buff.hasStacks = true;
               }
               self._buffs.push(this_buff);
            }
         });
      }

      self._buffs.sort(function(a, b){
         var aUri = a.uri;
         var bUri = b.uri;
         return (aUri && bUri) ? aUri.localeCompare(bUri) : -1;
      });

      var positiveBuffs = [];
      var negativeBuffs = [];
      radiant.each(self._buffs, function(_, buff) {
         if (buff.axis == 'debuff') {
            negativeBuffs.push(buff);
         }
         else {
            positiveBuffs.push(buff);
         }
      });

      keep(self, 'positiveBuffs', positiveBuffs);
      keep(self, 'negativeBuffs', negativeBuffs);
      self._aocV1453Entity = self.get('model.__self');
   };
   api.replica = BODY;

   function skip(reason, state) {
      counters.install_state = state || 'skipped';
      jslog(TAG + ' SKIPPED (' + reason + ')');
      return false;
   }
   function install() {
      if (counters.install_state === 'installed') { return skip('already applied on this page', 'installed'); }
      var V = window.App && App.StonehearthUnitFrameView;
      if (!V || typeof V.proto !== 'function' || typeof V.reopen !== 'function') { return skip('UnitFrame view is not an Ember class'); }
      if (!window.Ember || typeof Ember.observer !== 'function') { return skip('Ember API missing'); }
      if (!window.radiant || typeof radiant.each !== 'function' || typeof radiant.shallow_copy !== 'function') { return skip('radiant helpers missing'); }
      var live = V.proto()._updateBuffs;
      if (live === BODY || (live && live.wrappedFunction === BODY)) { return skip('already applied', 'installed'); }
      if (signatureOf(live) !== PIN) { return skip('_updateBuffs differs: read ' + signatureOf(live)); }
      var obs = live.__ember_observes__;
      if (!obs || obs.length !== 1 || obs[0] !== OBSERVES[0]) { return skip('_updateBuffs observes other paths'); }
      try {
         V.reopen({ _updateBuffs: Ember.observer(OBSERVES[0], BODY) });
         V.proto();   // flush the lazy reopen now
      } catch (e) {
         return skip('reopen threw: ' + errText(e), 'failed');
      }
      var now = V.proto()._updateBuffs;
      if (now !== BODY && !(now && now.wrappedFunction === BODY)) { return skip('reopen did not land', 'failed'); }
      api.original = live;
      counters.installed = 1;
      counters.install_state = 'installed';
      jslog(TAG + ' INSTALLED (a unit frame keeps its buff rows when the shown buffs did not change; _updateBuffs '
         + PIN + ' through the class reopen, same observed path; default on, kill switch mods.aoc.v1453_fix=false)');
      return true;
   }
   api.install = install;

   function query(key, cb) {
      var settled = false;
      (window._aocConfig || radiant).call('radiant:get_config', key)
         .done(function (o) { if (!settled) { settled = true; cb(true, o ? o[key] : undefined); } })
         .fail(function () { if (!settled) { settled = true; cb(false); } });
      setTimeout(function () { if (!settled) { settled = true; cb(false); } }, 8000);
   }
   function waitReady(tries) {
      if (window.App && App.StonehearthUnitFrameView && typeof App.StonehearthUnitFrameView.proto === 'function' && window.Ember) {
         try { install(); } catch (e) { skip('install fault: ' + errText(e), 'failed'); }
         return;
      }
      if (tries >= 90) { skip('UnitFrame class never became available'); return; }
      setTimeout(function () { waitReady(tries + 1); }, 1000);
   }
   var bridgeWaits = 0;
   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call) {
         if (++bridgeWaits > 30) { skip('radiant bridge never became ready'); return; }
         setTimeout(gate, 1000);
         return;
      }
      query('mods.aoc.patches_enabled', function (ok1, master) {
         if (!ok1) { skip('master gate unanswered -- fail-closed'); return; }
         if (master === false) { skip('patches_enabled=false -- disabled via config'); return; }
         query('mods.aoc.v1453_fix', function (ok2, val) {
            if (!ok2) { skip('config reply missing -- fail-closed'); return; }
            if (val === false) { skip('kill switch mods.aoc.v1453_fix=false'); return; }
            waitReady(0);
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3e683bfc */
