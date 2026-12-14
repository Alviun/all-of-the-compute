(window._aocUiEntries = window._aocUiEntries || []).push('v1572_loadguard');
// V-1572 A save the game cannot load is not left on disk, and one that is already there is not loaded blind (gate
// mods.aoc.v1572_fix, default on, kill switch mods.aoc.v1572_fix=false; this page plus the server call
// aoc:loadguard_pad; control bit mods.aoc.v1572_warn=false keeps the padding and drops the warning).
// The bug (the game's engine, found 2026-12-11 on two players' saves): right after a save's objects are loaded the
// engine walks its object table and calls every object's load hook. An effect list's hook restarts its default
// effect, which adds an object to the table that is being walked. The table grows at fixed sizes (a prime list,
// doubling: 7517, 15173, 30727, 62233, 126271, 256279, 520241, 1056323, ...); when a save holds N objects with
// N <= step < N + K (K = its effect lists with a default effect) the table is rebuilt in the middle of the walk and
// the walk goes on in the freed old table. At 256279 the game closes without an error, every time, on any PC; at
// 126271 it closed in one load of two (the freed table is smaller there and is not always given back to the system).
// When the freed table stays readable the walk finds it empty and stops: the objects it had not reached get no load
// hook. It happens before any server Lua runs, so the load itself cannot be fixed from a mod.
// What this does:
//   - After every save that leaves this page, the save file is read back through the engine's own route for the save
//     list's screenshots (/r/screenshot/<save>/server_state.bin serves any file of the save's folder). The engine sends
//     it in pieces, so the page reads it as text only until the object directory at its start is complete (2.2 MB of
//     a 120 MB file for 231,000 objects) and stops the read there. Nearly always that is all. When the save is within
//     reach of a step (fewer objects below it than the save has effect lists, plus a margin: wider than the band that
//     was seen to crash), the server adds empty regions (aoc:loadguard_pad; kept in the world generation service's
//     saved data, so they stay in every later save) until the count is past the step, and the same save is made
//     again. One bounded DELIVERED row.
//   - Before a save is loaded from this page (also through the mod list's Apply and continue), the same count is
//     made; near a step the whole file is read for the effect lists' default effects. A save that would close the
//     game raises a confirm dialog (Cancel / Load anyway) instead of loading. AOC cannot repair a file on disk.
//   - The 32-bit game (or an unknown architecture) never reads a whole save file into the page: it pads from the
//     directory alone and gives no warning.
// Every doubt is the game's own behaviour: a file that cannot be read or parsed, a slow answer and a failed call all
// mean "save and load as before".
(function () {
   'use strict';
   var TAG = '[aoc] PATCH v1572_fix';
   var MOD = 'mods.aoc', KEY = 'v1572_fix';
   // the growth steps of the engine's object table (its prime list, doubling). A save is padded past every one of
   // them; a save on disk is warned about from the smallest step that was seen to close the game.
   var STEPS = [7517, 15173, 30727, 62233, 126271, 256279, 520241, 1056323, 2144977, 4355707];
   var WARN_FROM = 126271;
   var MARGIN = 64, HEADROOM = 2048, MAX_PAD = 65536, CALL_WAIT_MS = 4000, READ_WAIT_MS = 45000;
   var EFFECT_LIST = 1016;
   var counters = { install_state: '', read_mode: '', busy: 0, checked: 0, read_fail: 0, doomed: 0, padded: 0, pad_fail: 0,
                    resaved: 0, still_doomed: 0, load_checked: 0, warned: 0, cancelled: 0, loaded_anyway: 0, faults: 0,
                    delivered: 0, dir_reads: 0, full_reads: 0 };
   var api = window._aocLoadGuard = { counters: counters, STEPS: STEPS, WARN_FROM: WARN_FROM };
   var warnOn = true;
   var fullMode = true;   // false in the 32-bit game: only the object directory is ever read
   // The confirm view passes its texts through i18n.t once more, which splits a text at a ':': none of them has one.
   var FALLBACK = {
      title: 'This save cannot be loaded',
      message: 'Stonehearth closes without an error when it loads a save of exactly this size. That is a bug in the game itself, not in the save. This save holds [str(objects)] data objects, [str(left)] below a limit of [str(step)]. AOC keeps new saves away from that size, but it cannot repair a save file that already has it. Loading it will most likely close the game. Load an earlier save instead.',
      btn_cancel: 'Cancel',
      btn_load: 'Load anyway'
   };

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { (api._call || radiant.call).call(radiant, 'radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }
   function fault(where, e) {
      if (++counters.faults <= 3) { jslog(TAG + ' FAULT (' + where + ': ' + errText(e) + ')'); }
   }
   function state(installed, why) {
      counters.install_state = installed ? 'installed' : 'skipped';
      jslog(TAG + (installed ? ' INSTALLED (' : ' SKIPPED (') + why + ')');
   }
   function tr(key, data) {
      var k = 'aoc:load_guard.' + key, s = null;
      try { s = i18n.t(k, data || {}); } catch (e) { s = null; }
      if (s && s !== k && s !== 'load_guard.' + key) { return s; }
      s = FALLBACK[key] || key;
      for (var n in (data || {})) {
         if (Object.prototype.hasOwnProperty.call(data, n)) { s = s.split('[str(' + n + ')]').join(String(data[n])); }
      }
      return s;
   }

   // ---- the save file: [u32 hl][header][u32 al][{1: version, 106: {repeated 1: {1: id, 2: type}}}][u32 records]
   // then records x [u32 len][{1: id, 2: generation, 3: data, 4: type}]
   function reader(buf) {
      var b = new Uint8Array(buf), dv = new DataView(buf), r = { b: b, dv: dv, o: 0 };
      r.vint = function () { var v = 0, s = 1, c; do { c = b[r.o++]; v += (c & 0x7f) * s; s *= 128; } while (c & 0x80); return v; };
      return r;
   }
   // objects and effect lists from the directory; throws on a file that is not a save
   function directory(buf) {
      var r = reader(buf), b = r.b;
      var hl = r.dv.getUint32(0, true), a0 = 4 + hl;
      if (!(hl > 0 && hl < 256 && a0 + 8 < b.length)) { throw new Error('header'); }
      var al = r.dv.getUint32(a0, true), end = a0 + 4 + al, n = 0, lists = 0;
      if (!(al > 0 && end + 4 <= b.length)) { throw new Error('directory'); }
      r.o = a0 + 4;
      while (r.o < end) {
         var key = r.vint(), w = key % 8, f = (key - w) / 8;
         if (w === 0) { r.vint(); continue; }
         if (w !== 2) { throw new Error('wire'); }
         var len = r.vint(), e2 = r.o + len;
         if (f !== 106) { r.o = e2; continue; }
         while (r.o < e2) {
            r.vint();
            var el = r.vint(), e3 = r.o + el, type = 0;
            while (r.o < e3) { var k2 = r.vint(), v2 = r.vint(); if ((k2 - k2 % 8) / 8 === 2) { type = v2; } }
            n++;
            if (type === EFFECT_LIST) { lists++; }
         }
      }
      return { objects: n, lists: lists, records: end };
   }
   // one record's fields: fn(field, wire, value or start, end)
   function eachField(r, start, end, fn) {
      r.o = start;
      while (r.o < end) {
         var key = r.vint(), w = key % 8, f = (key - w) / 8;
         if (w === 0) { fn(f, 0, r.vint(), 0); }
         else if (w === 2) { var len = r.vint(), s = r.o; r.o = s + len; fn(f, 2, s, s + len); }
         else { throw new Error('wire'); }
      }
   }
   // the effect lists whose default effect is set: each list names the record of its "default" field, and that
   // record holds the effect's name (empty when the list has no default)
   function defaults(buf, recordsAt) {
      var r = reader(buf), b = r.b, dv = r.dv, size = b.length;
      var want = {}, wanted = 0, p = recordsAt + 4, len, s, e;
      while (p + 4 <= size) {
         len = dv.getUint32(p, true); s = p + 4; e = s + len; p = e;
         // an effect list record ends with its type field: 20 f8 07
         if (len < 8 || b[e - 3] !== 0x20 || b[e - 2] !== 0xf8 || b[e - 1] !== 0x07) { continue; }
         var ds = 0, de = 0;
         eachField(r, s, e, function (f, w, a, z) { if (f === 3 && w === 2) { ds = a; de = z; } });
         eachField(r, ds, de, function (f, w, a, z) {
            if (w !== 2) { return; }
            var keep = r.o, isDefault = false, fid = 0;
            eachField(r, a, z, function (f2, w2, a2, z2) {
               if (f2 === 1 && w2 === 2) {
                  isDefault = (z2 - a2 === 7 && b[a2] === 0x64 && b[a2 + 1] === 0x65 && b[a2 + 2] === 0x66 && b[a2 + 3] === 0x61 &&
                               b[a2 + 4] === 0x75 && b[a2 + 5] === 0x6c && b[a2 + 6] === 0x74);
               } else if (f2 === 2 && w2 === 0) { fid = a2; }
            });
            r.o = keep;
            if (isDefault && fid > 0 && !want[fid]) { want[fid] = 1; wanted++; }
         });
      }
      if (!wanted) { return 0; }
      var k = 0;
      p = recordsAt + 4;
      while (p + 4 <= size) {
         len = dv.getUint32(p, true); s = p + 4; e = s + len; p = e;
         if (b[s] !== 0x08) { continue; }
         r.o = s + 1;
         var id = r.vint();
         if (want[id] !== 1) { continue; }
         want[id] = 2;
         var set = false;
         eachField(r, s, e, function (f, w, a, z) {
            if (f !== 3 || w !== 2) { return; }
            var keep = r.o;
            eachField(r, a, z, function (f2, w2, a2, z2) { if (w2 === 2 && z2 > a2) { set = true; } });
            r.o = keep;
         });
         if (set) { k++; }
      }
      return k;
   }
   // { objects, lists, defaults, step, left, close, doomed, warn }
   //   close   within reach of a step: fewer objects below it than the save has effect lists (the most a load could
   //           add; only the lists with a default effect are known to add one) plus a margin. Such a save is padded.
   //   doomed  the load rebuilds the table in the middle of its walk: the lists with a default effect alone take it
   //           past the step; defaults is counted only for a save that is close.
   //   warn    doomed at a step where that was seen to close the game: such a save on disk is warned about.
   function classify(d) {
      var step = 0;
      for (var i = 0; i < STEPS.length; i++) { if (STEPS[i] >= d.objects) { step = STEPS[i]; break; } }
      return { objects: d.objects, lists: d.lists, defaults: -1, step: step, left: step ? step - d.objects : -1, doomed: false,
               close: step > 0 && d.objects + d.lists + MARGIN > step, warn: false };
   }
   function analyze(buf) {
      var d = directory(buf), out = classify(d);
      if (!out.close) { return out; }
      out.defaults = defaults(buf, d.records);
      out.doomed = d.objects + out.defaults > out.step;
      out.warn = out.doomed && out.step >= WARN_FROM;
      return out;
   }
   api.analyze = analyze;

   function validId(id) { return /^[A-Za-z0-9_.-]{1,64}$/.test(String(id)); }
   function url(id) { return '/r/screenshot/' + id + '/server_state.bin'; }
   // a text read with charset x-user-defined gives one character per byte (bytes from 0x80 arrive as U+F780..U+F7FF)
   function byteAt(s, i) { return s.charCodeAt(i) & 255; }
   function u32At(s, i) { return byteAt(s, i) + byteAt(s, i + 1) * 256 + byteAt(s, i + 2) * 65536 + byteAt(s, i + 3) * 16777216; }
   // the object directory from the first characters of a text read: undefined while it is not complete, throws on a
   // file that is not a save
   function directoryOfText(s) {
      if (s.length < 8) { return undefined; }
      var hl = u32At(s, 0), a0 = 4 + hl;
      if (!(hl > 0 && hl < 256)) { throw new Error('header'); }
      if (s.length < a0 + 4) { return undefined; }
      var need = a0 + 4 + u32At(s, a0) + 4;
      if (s.length < need) { return undefined; }
      var u = new Uint8Array(need);
      for (var i = 0; i < need; i++) { u[i] = s.charCodeAt(i) & 255; }
      return directory(u.buffer);
   }
   // the save file's object directory: read as text until it is complete, then the read is stopped; cb(dir or null)
   function readDirectory(id, cb) {
      var settled = false, x = null;
      function finish(v) {
         if (settled) { return; }
         settled = true;
         var y = x;
         x = null;
         if (y) { try { y.onprogress = y.onload = y.onerror = null; y.abort(); } catch (e) {} }
         cb(v);
      }
      function look(complete) {
         var d;
         try { d = directoryOfText(String((x && x.responseText) || '')); } catch (e) { finish(null); return; }
         if (d !== undefined) { finish(d); } else if (complete) { finish(null); }
      }
      if (!validId(id)) { finish(null); return; }
      try {
         x = new XMLHttpRequest();
         x.open('GET', url(id), true);
         x.overrideMimeType('text/plain; charset=x-user-defined');
         x.onprogress = function () { if (x && x.status === 200) { look(false); } };
         x.onload = function () { if (x && x.status === 200) { look(true); } else { finish(null); } };
         x.onerror = function () { finish(null); };
         counters.dir_reads++;
         x.send();
      } catch (e) { fault('read', e); finish(null); return; }
      setTimeout(function () { finish(null); }, READ_WAIT_MS);
   }
   // the whole save file (64-bit game only); cb(ArrayBuffer or null)
   function readFile(id, cb) {
      var settled = false, x = null;
      function finish(v) { if (!settled) { settled = true; var y = x; x = null; if (v === null && y) { try { y.abort(); } catch (e) {} } cb(v); } }
      if (!validId(id)) { finish(null); return; }
      try {
         x = new XMLHttpRequest();
         x.open('GET', url(id), true);
         x.responseType = 'arraybuffer';
         x.onload = function () { finish((x && x.status === 200 && x.response) ? x.response : null); };
         x.onerror = function () { finish(null); };
         counters.full_reads++;
         x.send();
      } catch (e) { fault('read', e); finish(null); return; }
      setTimeout(function () { finish(null); }, READ_WAIT_MS);
   }
   // cb(analysis or null): the directory alone decides nearly every save; near a step the 64-bit game also reads the
   // whole file for the default effects (when that read fails, the directory's answer stands: padded, no warning)
   function inspect(id, cb) {
      readDirectory(id, function (d) {
         if (!d) { cb(null); return; }
         var a = classify(d);
         if (!a.close || !fullMode) { cb(a); return; }
         readFile(id, function (buf) {
            var full = null;
            try { if (buf) { full = analyze(buf); } } catch (e) { full = null; }
            cb(full || a);
         });
      });
   }
   api.inspect = inspect;
   api.readFile = readFile;   // V-1233 reads a new save whole through the same route
   api.directory = directory;

   // ---- after a save
   function afterSave(self, args, round) {
      var id = String(args[1]);
      counters.busy++;
      function done() { counters.busy--; }
      inspect(id, function (a) {
         if (!a) { counters.read_fail++; done(); return; }
         counters.checked++;
         if (!a.close) { done(); return; }
         counters.doomed++;
         var need = Math.min(MAX_PAD, a.step - a.objects + 1 + HEADROOM), settled = false;
         function fail(why) { if (!settled) { settled = true; counters.pad_fail++; jslog(TAG + ' the save "' + id + '" stays as it is (' + why + ')'); done(); } }
         try {
            api._call.call(radiant, 'aoc:loadguard_pad', need)
               .done(function (p) {
                  if (settled) { return; }
                  if (!(p && p.ok_n === 1)) { fail('the server did not add the objects'); return; }
                  settled = true;
                  counters.padded++;
                  var again;
                  try { again = api._call.apply(self, args); } catch (e) { fault('save again', e); done(); return; }
                  if (!(again && typeof again.done === 'function')) { done(); return; }
                  again.done(function () {
                     counters.resaved++;
                     inspect(id, function (a2) {
                        if (a2 && !a2.close) {
                           if (!counters.delivered) {
                              counters.delivered = 1;
                              jslog('[aoc] V1572 DELIVERED #1 a save with ' + a.objects + ' objects, ' + a.left + ' below the engine\'s limit of ' + a.step +
                                    (a.warn ? ', could not have been loaded: ' : ', was within reach of it: ') + p.added +
                                    ' empty objects were added and it was saved again (' + a2.objects + ')');
                           }
                        } else if (a2 && round < 2) {
                           counters.still_doomed++;
                           afterSave(self, args, round + 1);
                        } else { counters.still_doomed++; }
                        done();
                     });
                  });
                  if (typeof again.fail === 'function') { again.fail(function () { done(); }); }
               })
               .fail(function () { fail('the server call failed'); });
         } catch (e) { fault('pad', e); fail('the server call could not be made'); return; }
         setTimeout(function () { fail('the server did not answer'); }, CALL_WAIT_MS * 4);
      });
   }

   // ---- before a load
   function warn(a, go, cancel) {
      var host = null;
      try { host = (App.getCurrentScreenName && App.getCurrentScreenName() === 'game') ? App.gameView : App.shellView; } catch (e) { host = null; }
      if (!host || !App.StonehearthConfirmView) { go(); return; }
      var msg = tr('message', { objects: a.objects, left: a.left, step: a.step });
      var view = host.addView(App.StonehearthConfirmView, { title: tr('title'), message: msg, buttons: [
         { id: 'aocLoadGuardCancel', label: tr('btn_cancel'), click: function () { counters.cancelled++; cancel(); } },
         { id: 'aocLoadGuardLoad', label: tr('btn_load'), click: function () { counters.loaded_anyway++; setTimeout(go, 0); } }
      ] });
      // the message paragraph gets an id of its own once the view is in the page, so a test reads what the player reads
      var tries = 0;
      var mark = setInterval(function () {
         var el = null;
         try { el = view && view.$ ? view.$('.window p').first() : null; } catch (e) { el = null; }
         if (el && el.length) { el.attr('id', 'aocLoadGuardText'); }
         if ((el && el.length) || ++tries > 20) { clearInterval(mark); }
      }, 100);
   }
   function guardedLoad(self, args) {
      var d = $.Deferred(), id = String(args[1]), went = false;
      function go() {
         if (went) { return; }
         went = true;
         try {
            var ret = api._call.apply(self, args);
            if (ret && typeof ret.done === 'function') { ret.done(function (v) { d.resolve(v); }); if (typeof ret.fail === 'function') { ret.fail(function (v) { d.reject(v); }); } }
            else { d.resolve(ret); }
         } catch (e) { d.reject(e); }
      }
      try {
         inspect(id, function (a) {
            counters.load_checked++;
            if (!a || !a.warn) { go(); return; }
            counters.warned++;
            jslog(TAG + ' the save "' + id + '" would close the game (' + a.objects + ' objects, ' + a.defaults + ' effects restart, limit ' + a.step + '): asking before loading');
            try { warn(a, go, function () { d.reject('cancelled'); }); } catch (e) { fault('warn', e); go(); }
         });
      } catch (e) { fault('load check', e); go(); }
      return d.promise();
   }

   function install() {
      if (radiant._aocLoadGuard) { return; }
      radiant._aocLoadGuard = true;
      var inner = radiant.call;
      api._call = inner;
      radiant.call = function () {
         var name = arguments[0];
         // the mod list dialog's Apply and continue applies the save's mods and then loads it
         if ((name === 'radiant:client:load_game' || name === 'radiant:apply_saved_mods_and_join') && warnOn && arguments.length >= 2) {
            try { return guardedLoad(this, arguments); } catch (e) { fault('load', e); return inner.apply(this, arguments); }
         }
         var ret = inner.apply(this, arguments);
         if (name === 'radiant:client:save_game' && arguments.length >= 2) {
            try {
               var self = this, args = Array.prototype.slice.call(arguments);
               if (ret && typeof ret.done === 'function') { ret.done(function () { try { afterSave(self, args, 1); } catch (e) { fault('after save', e); } }); }
            } catch (e) { fault('save watch', e); }
         }
         return ret;
      };
      if (fullMode) {
         state(true, 'every save is counted from its object directory after it is written and padded past the engine\'s table steps when it is close to one; a save on disk that would close the game asks before it loads, also through Apply and continue' + (warnOn ? '' : ' (warning off: v1572_warn=false)'));
      } else {
         state(true, '32-bit game or unknown architecture: every save is counted from its object directory after it is written and padded past the engine\'s table steps when it is close to one; no warning before a load (that needs the whole file)');
      }
   }

   function run() {
      var settled = false;
      function finish(ok, reply, about) {
         if (settled) { return; }
         settled = true;
         if (!ok || !reply || typeof reply !== 'object') { state(false, 'the mod settings could not be read: saves and loads run as they are'); return; }
         var t = (reply[MOD] && typeof reply[MOD] === 'object') ? reply[MOD] : {};
         if (t[KEY] === false) { state(false, 'kill switch ' + MOD + '.' + KEY + '=false'); return; }
         if (t.patches_enabled === false) { state(false, 'patches disabled -- baseline mode'); return; }
         var arch = String((about && about.architecture) || '').toLowerCase();
         fullMode = arch.indexOf('64') >= 0;
         counters.read_mode = fullMode ? 'full' : 'directory';
         warnOn = fullMode && t.v1572_warn !== false;
         // AOC's own load wrapper (ui_ready_signal.js) starts the menu music's fade when a load is asked for and sends
         // the load on later; it installs once its settings are read. The guard goes outside it, so a load the player
         // cancels has faded nothing. Bounded: after 5 s it installs where it is.
         var n = 0;
         (function outside() {
            var decided = window._sperfMusicAllowed === false || radiant._sperfLoadHooked === true;
            if (!decided && ++n <= 20) { setTimeout(outside, 250); return; }
            try { install(); } catch (e) { state(false, 'install fault: ' + errText(e)); }
         })();
      }
      try {
         var call = window._aocConfig || radiant;
         call.call('radiant:get_config', MOD)
            .done(function (o) {
               radiant.call('radiant:client_about_info')
                  .done(function (a) { finish(true, o, a); })
                  .fail(function () { finish(true, o, null); });
            })
            .fail(function () { finish(false); });
      } catch (e) { fault('settings', e); finish(false); return; }
      setTimeout(function () { finish(false); }, CALL_WAIT_MS * 2);
   }

   var tries = 0;
   var ready = setInterval(function () {
      var have = typeof App !== 'undefined' && typeof radiant !== 'undefined' && typeof $ !== 'undefined' && App && radiant.call;
      if (!have) {
         if (++tries > 600) { clearInterval(ready); state(false, 'the game page never became ready'); }
         return;
      }
      clearInterval(ready);
      try { run(); } catch (e) { state(false, 'start fault: ' + errText(e)); }
   }, 500);

   api._internals = { directory: directory, defaults: defaults, afterSave: afterSave, guardedLoad: guardedLoad, warn: warn };
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 584da1de */
