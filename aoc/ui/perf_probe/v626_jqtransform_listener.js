(window._aocUiEntries = window._aocUiEntries || []).push('v626_jqtransform_listener');
// V-626 (P17, blue contract 2026-09-11): jqTransform's entry (jquery.jqtransform.js :321-364) calls its private binder
// jqTransformAddDocumentListener (:66-68) for every new container whose select transform returned a non-empty set
// (:336). The binder runs $(document).mousedown(jqTransformCheckExternalClick) each time; jQuery 2.1.4's event.add keeps
// every copy, so N opened mod-upload forms (stock mod_upload.js :89) leave N identical document handlers and every
// outside mousedown runs N global '.jqTransformSelectWrapper ul:visible' queries (:52-63). Only the container's own
// class guard (:327) prevents a repeat, and the view teardown (mod_upload.js :98-104) never removes the handler.
//
// Fix (gate mods.aoc.v626_fix, default on since its fix/control cells (C-720), kill switch mods.aoc.v626_fix=false; client page only, no server body,
// no save state): $.fn.jqTransform is replaced by a literal replica of the entry and of the private HideSelect,
// CheckExternalClick and Reset helpers. Everything else is unchanged and in the original order: the container class
// guard, the option merge, the public jqTrans* calls through $.fn, the reset binding with its 10 ms timeout. The only
// difference is the binder: one page-wide outside-click callback, bound with the same $(document).mousedown path the
// first time a select container needs it and then reused. Its state is committed only after a successful bind; a
// bind that throws is classified from the event registry and the error still reaches the caller, as in stock:
//   * registry shows the callback  -> bound (ownership kept, never registered twice);
//   * registry readable, no entry  -> unbound (the next select container binds again);
//   * registry unreadable          -> ambiguous: never registered again, a visible fault row is written.
// A bound callback that foreign code removed (for example a broad off('mousedown')) is bound again by the next select
// container, exactly where stock would add a fresh handler. The original private binder is never called.
// Install (once per page, before any select container exists): jQuery 2.1.4 with the pinned event.add/on/mousedown/
// _data bodies, the pinned plugin entry and six public jqTrans* bodies, the plugin file fetched from the page's own
// resource path matching its whole-source pin (the private helpers have no other proof), no special-event hook for
// mousedown, and a readable document event registry with no original private callback in it (a transformed form,
// even a detached one, keeps its callback, so that page stays stock). Any miss is SKIPPED; nothing is removed or
// adopted. The callback stays bound for the page's lifetime like stock's; a CEF reload starts a new page.
// Bounded receipt: one `V626 DELIVERED #1` row the first time a natural select container reused the bound callback
// with the registry confirming a single entry (stock would have added another). Cell traffic (window._aocV626
// .cell_active, or a container carrying data-aoc-v626-cell="1") is booked as cell_reused and never emits it. ES5.
(function () {
   var TAG = '[aoc] PATCH v626_fix';
   var MAX_FAULT_ROWS = 3;
   var SRC_URL = '/stonehearth/ui/root/js/libs/jquery.jqtransform.js';
   var counters = { install_state: 'none', installed: 0, entries: 0, containers: 0, binder_calls: 0, binds: 0,
                    reused: 0, cell_reused: 0, rebinds: 0, bind_faults: 0, ambiguous_skips: 0, unreadable_reuse: 0,
                    receipt_unconfirmed: 0, delivered: 0 };
   var api = window._aocV626 = { counters: counters, cell_active: false, wrapper: null, original: null, callback: null,
                                 bind_state: 'unbound', pins: null };
   var faultRows = 0;
   var $ = null;
   var ORIGINAL = null;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }
   function hasOwn(o, k) { return Object.prototype.hasOwnProperty.call(o, k); }

   // ---- body guard (the v683_focus_owner form: normalized text, FNV-1a 32 + length) ------------------------------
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
      if (typeof fn !== 'function') { return null; }
      var t = normText(fn);
      return fnv1a(t) + '/' + t.length;
   }
   function matchesAny(list, fn) {
      var sig = signatureOf(fn);
      for (var i = 0; i < list.length; i++) { if (sig === list[i]) { return true; } }
      return false;
   }

   // jquery-2.1.4.min.js as the page loads it, then jquery-2.1.4.js (both shipped in radiant/js/external).
   var JQ_PINS = {
      add: ['87c202d3/888', '97e17b9b/2947'],
      on: ['53d2d72a/428', 'a1564df4/1151'],
      mousedown: ['24234265/76', '36347860/110'],
      data: ['3d508a1f/39', '849951fc/77']
   };
   // jquery.jqtransform.js 08C28A7CF611D7056F0AD6824685434F1ADFC916042B9C59CE11724ECE6F272E
   var PLUGIN_PINS = {
      jqTransform: '2c917823/1508',
      jqTransInputButton: 'ceb16126/526',
      jqTransInputText: 'cf583abb/1129',
      jqTransCheckBox: '4a5af8ce/1022',
      jqTransRadio: '3ae00774/1020',
      jqTransTextarea: 'f3ab660b/1493',
      jqTransSelect: 'a55b9b34/2724'
   };
   var SOURCE_PIN = '4680fa7b/15723';            // whole file, CRLF folded to LF, FNV-1a/length
   var PRIVATE_CALLBACK = '694930a6/134';  // jqTransformCheckExternalClick :61-63, normalized

   // ---- the replica: jquery.jqtransform.js :19, :52-63, :71-76 and :321-364 with only the binder replaced --------
   var defaultOptions = {preloadImg:true};

   /* Hide all open selects */
   var jqTransformHideSelect = function(oTarget){
      var ulVisible = $('.jqTransformSelectWrapper ul:visible');
      ulVisible.each(function(){
         var oSelect = $(this).parents(".jqTransformSelectWrapper:first").find("select").get(0);
         //do not hide if click on the label object associated to the select
         if( !(oTarget && oSelect.oLabel && oSelect.oLabel.get(0) == oTarget.get(0)) ){$(this).hide();}
      });
   };
   /* Check for an external click */
   var jqTransformCheckExternalClick = function(event) {
      if ($(event.target).parents('.jqTransformSelectWrapper').length === 0) { jqTransformHideSelect($(event.target)); }
   };

   /* Add a new handler for the reset action */
   var jqTransformReset = function(f){
      var sel;
      $('.jqTransformSelectWrapper select', f).each(function(){sel = (this.selectedIndex<0) ? 0 : this.selectedIndex; $('ul', $(this).parent()).each(function(){$('a:eq('+ sel +')', this).click();});});
      $('a.jqTransformCheckbox, a.jqTransformRadio', f).removeClass('jqTransformChecked');
      $('input:checkbox, input:radio', f).each(function(){if(this.checked){$('a', $(this).parent()).addClass('jqTransformChecked');}});
   };

   // ---- the page-wide binder ------------------------------------------------------------------------------------------
   // Entries of the callback in the document's mousedown registry; -1 when the registry cannot be read.
   function registered() {
      try {
         var ev = $._data(document, 'events');
         if (ev === undefined || ev === null) { return 0; }
         if (typeof ev !== 'object') { return -1; }
         var md = hasOwn(ev, 'mousedown') ? ev.mousedown : undefined;
         if (md === undefined) { return 0; }
         if (!md || typeof md.length !== 'number') { return -1; }
         var n = 0;
         for (var i = 0; i < md.length; i++) { if (md[i] && md[i].handler === jqTransformCheckExternalClick) { n++; } }
         return n;
      } catch (e) { return -1; }
   }
   function fault(msg) {
      counters.bind_faults++;
      if (faultRows < MAX_FAULT_ROWS) { faultRows++; jslog(TAG + ' FAULT ' + msg); }
   }
   function ownTrueAttr(el) {
      try { return !!el && typeof el.getAttribute === 'function' && el.getAttribute('data-aoc-v626-cell') === '1'; } catch (e) { return false; }
   }
   // The reused callback is the changed outcome: stock would have bound one more identical handler right here.
   function booked(container) {
      if (api.cell_active === true || ownTrueAttr(container)) { counters.cell_reused++; return; }
      counters.reused++;
      if (counters.delivered > 0) { return; }
      if (registered() !== 1) { counters.receipt_unconfirmed++; return; }
      counters.delivered = 1;
      jslog('[aoc] V626 DELIVERED #1 a new jqTransform select container reused the page\'s one outside-click handler ('
         + counters.containers + ' containers, 1 document mousedown entry; stock would hold one entry per select container)');
   }
   function jqTransformAddDocumentListener(container) {
      counters.binder_calls++;
      if (api.bind_state === 'ambiguous') { counters.ambiguous_skips++; return; }
      if (api.bind_state === 'bound') {
         var have = registered();
         if (have !== 0) {
            if (have < 0) { counters.unreadable_reuse++; }
            try { booked(container); } catch (e) { counters.receipt_unconfirmed++; }
            return;
         }
         // removed by foreign code: the next container binds again, as stock would
         api.bind_state = 'unbound';
         counters.rebinds++;
      }
      try {
         $(document).mousedown(jqTransformCheckExternalClick);
      } catch (e) {
         var after = registered();
         if (after > 0) { api.bind_state = 'bound'; fault('bind threw after registering (callback kept, never bound twice): ' + errText(e)); }
         else if (after < 0) { api.bind_state = 'ambiguous'; fault('bind threw and the registry is unreadable (no further registration on this page): ' + errText(e)); }
         else { fault('bind threw before registering (the next select container binds again): ' + errText(e)); }
         throw e;
      }
      api.bind_state = 'bound';
      counters.binds++;
   }

   var WRAP = function(options){
      var opt = $.extend({},defaultOptions,options);
      counters.entries++;

      /* each form */
       return this.each(function(){
         var selfForm = $(this);
         if(selfForm.hasClass('jqtransformdone')) {return;}
         selfForm.addClass('jqtransformdone');
         counters.containers++;

         $('input:submit, input:reset, input[type="button"]', this).jqTransInputButton();
         $('input:text, input:password', this).jqTransInputText();
         $('input:checkbox', this).jqTransCheckBox();
         $('input:radio', this).jqTransRadio();
         $('textarea', this).jqTransTextarea();

         if( $('select', this).jqTransSelect().length > 0 ){jqTransformAddDocumentListener(this);}
         selfForm.bind('reset',function(){var action = function(){jqTransformReset(this);}; window.setTimeout(action, 10);});
      }); /* End Form each */
   };

   api.wrapper = WRAP;
   api.callback = jqTransformCheckExternalClick;
   api.registered = function () { return $ ? registered() : -1; };
   api.signatureOf = signatureOf;
   api.normText = normText;
   api.fnv1a = fnv1a;
   api.pins = { jq: JQ_PINS, plugin: PLUGIN_PINS, source: SOURCE_PIN, private_callback: PRIVATE_CALLBACK };

   // ---- install -----------------------------------------------------------------------------------------------------
   function skip(reason, state) {
      counters.install_state = state || 'skipped';
      jslog(TAG + ' SKIPPED (' + reason + ')');
      return false;
   }
   function sourceSignature(text) {
      var t = String(text).replace(/\r\n/g, '\n');
      return fnv1a(t) + '/' + t.length;
   }
   // Pins that need no network: jQuery's event path and the plugin's public surface.
   function precheck(jq) {
      if (!jq || typeof jq !== 'function' || !jq.fn) { return 'jQuery missing'; }
      if (jq.fn.jquery !== '2.1.4') { return 'jQuery ' + String(jq.fn.jquery) + ' is not the pinned 2.1.4'; }
      if (!jq.event || !matchesAny(JQ_PINS.add, jq.event.add)) { return 'jQuery.event.add differs: read ' + signatureOf(jq.event && jq.event.add); }
      if (!matchesAny(JQ_PINS.on, jq.fn.on)) { return 'jQuery.fn.on differs: read ' + signatureOf(jq.fn.on); }
      if (!matchesAny(JQ_PINS.mousedown, jq.fn.mousedown)) { return 'jQuery.fn.mousedown differs: read ' + signatureOf(jq.fn.mousedown); }
      if (!matchesAny(JQ_PINS.data, jq._data)) { return 'jQuery._data differs: read ' + signatureOf(jq._data); }
      for (var k in PLUGIN_PINS) {
         if (!hasOwn(PLUGIN_PINS, k)) { continue; }
         if (signatureOf(jq.fn[k]) !== PLUGIN_PINS[k]) { return '$.fn.' + k + ' differs: read ' + signatureOf(jq.fn[k]); }
      }
      return null;
   }
   // The registry observation, taken immediately before the assignment.
   function admission(jq) {
      if (jq.event.special && hasOwn(jq.event.special, 'mousedown')) { return 'a special-event hook for mousedown is present'; }
      var ev;
      try { ev = jq._data(document, 'events'); } catch (e) { return 'the document event registry is unreadable: ' + errText(e); }
      if (ev === undefined || ev === null) { return null; }
      if (typeof ev !== 'object') { return 'the document event registry is not an object'; }
      if (!hasOwn(ev, 'mousedown')) { return null; }
      var md = ev.mousedown;
      if (!md || typeof md.length !== 'number') { return 'the document mousedown registry is unreadable'; }
      for (var i = 0; i < md.length; i++) {
         var h = md[i] && md[i].handler;
         if (typeof h === 'function' && signatureOf(h) === PRIVATE_CALLBACK) {
            return 'an original jqTransform outside-click handler is already bound on this page (' + md.length + ' mousedown entries kept as they are)';
         }
      }
      return null;
   }
   function commit(jq) {
      var why = precheck(jq) || admission(jq);
      if (why) { return skip(why); }
      var d = Object.getOwnPropertyDescriptor(jq.fn, 'jqTransform');
      if (!d || !hasOwn(d, 'value') || d.writable !== true) { return skip('$.fn.jqTransform is not a plain writable value'); }
      var live = d.value;
      try {
         $ = jq;
         ORIGINAL = live;
         jq.fn.jqTransform = WRAP;
         if (jq.fn.jqTransform !== WRAP) { throw new Error('assignment did not land'); }
      } catch (e) {
         try { if (jq.fn.jqTransform === WRAP) { jq.fn.jqTransform = live; } } catch (e2) {}
         ORIGINAL = null;
         $ = null;
         return skip('install fault, plugin entry restored: ' + errText(e), 'rolled_back');
      }
      api.original = live;
      counters.installed = 1;
      counters.install_state = 'installed';
      jslog(TAG + ' INSTALLED (one page-wide jqTransform outside-click handler: entry replica ' + PLUGIN_PINS.jqTransform
         + ', source ' + SOURCE_PIN + ', jQuery 2.1.4 event path pinned, no original handler bound yet; default on, '
         + 'kill switch mods.aoc.v626_fix=false)');
      return true;
   }
   function install() {
      if (counters.install_state === 'installed' || counters.install_state === 'fetching') { return skip('already applied on this page', counters.install_state); }
      var jq = window.jQuery;
      var why = precheck(jq);
      if (why) { return skip(why); }
      counters.install_state = 'fetching';
      var settled = false;
      var xhr;
      function done(ok, text, status) {
         if (settled) { return; }
         settled = true;
         if (!ok) { skip('plugin source not readable from ' + SRC_URL + ' (' + status + ')'); return; }
         var sig = sourceSignature(text);
         if (sig !== SOURCE_PIN) { skip('plugin source differs: read ' + sig); return; }
         try { commit(jq); } catch (e) { skip('install fault: ' + errText(e)); }
      }
      try {
         xhr = new XMLHttpRequest();
         xhr.onreadystatechange = function () {
            if (xhr.readyState !== 4) { return; }
            var okStatus = (xhr.status === 200 || (xhr.status === 0 && typeof xhr.responseText === 'string' && xhr.responseText.length > 0));
            done(okStatus, xhr.responseText, xhr.status);
         };
         xhr.open('GET', SRC_URL, true);
         xhr.send();
      } catch (e) {
         done(false, null, 'request fault: ' + errText(e));
         return false;
      }
      setTimeout(function () { done(false, null, 'timeout'); }, 15000);
      return true;
   }
   api.install = install;   // the offline suite and the CEF cell read it; one install per page

   // ---- gate: master, then the fix flag (default on: only false skips), fail-closed on a missing reply -------------
   var attempts = 0;
   var bridgeWaits = 0;
   function query(key, cb) {
      var settled = false;
      (window._aocConfig || radiant).call('radiant:get_config', key)
         .done(function (o) { if (!settled) { settled = true; cb(true, o ? o[key] : undefined); } })
         .fail(function () { if (!settled) { settled = true; cb(false); } });
      setTimeout(function () { if (!settled) { settled = true; cb(false); } }, 8000);
   }
   function waitReady(tries) {
      var jq = window.jQuery;
      if (jq && jq.fn && typeof jq.fn.jqTransform === 'function' && typeof jq.fn.jqTransSelect === 'function') {
         try { install(); } catch (e) { skip('install fault: ' + errText(e)); }
         return;
      }
      if (tries >= 60) { skip('jqTransform plugin never became ready'); return; }
      setTimeout(function () { waitReady(tries + 1); }, 1000);
   }
   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call) {
         if (++bridgeWaits > 30) { skip('radiant bridge never became ready'); return; }
         setTimeout(gate, 1000);
         return;
      }
      attempts++;
      query('mods.aoc.patches_enabled', function (ok1, master) {
         if (!ok1) {
            if (attempts < 3) { setTimeout(gate, 1000); return; }
            skip('master gate unanswered -- fail-closed');
            return;
         }
         if (master === false) { skip('patches_enabled=false -- disabled via config'); return; }
         query('mods.aoc.v626_fix', function (ok2, val) {
            if (!ok2) {
               if (attempts < 3) { setTimeout(gate, 1000); return; }
               skip('config reply missing -- fail-closed');
               return;
            }
            if (val === false) { skip('kill switch mods.aoc.v626_fix=false'); return; }
            waitReady(0);
         });
      });
   }
   if (window.document && typeof window.jQuery === 'function') { window.jQuery(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file d35f3c0a */
