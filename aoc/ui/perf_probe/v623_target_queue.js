(window._aocUiEntries = window._aocUiEntries || []).push('v623_target_queue');
// V-623 (P6; G-913 source pre-GO; kill switch mods.aoc.v623_fix, default ON): Backburner's
// Queue.targetQueue in ember-1.8.1 (min :8418; debug :839-857) walks a GUID target's
// [method, index] PAIR list with a stride of four, so only every second pending method is
// compared. A scheduleOnce for a target's second (fourth, ...) pending method misses its job and
// queues the callback again instead of replacing the latest arguments; ACE's workshop
// _contentChanged (show_team_workshop.js:1398-1401) schedules _build_workshop_ui and then
// _applySearchFilter, so every further 'recipes' notice in one run loop re-queues the filter.
//
// Fix: the same body with a pair stride of two. Job layout (four fields), append order, latest
// args/stack replacement, method identity, the GUID route and the non-GUID path are unchanged;
// cancel, flush and DeferredActionQueues are not touched.
// Install order: after V-624 (its cancel keeps the pair list aligned, and it certifies the OLD
// targetQueue body at its own install), between run loops, on Ember.__loader's Queue prototype,
// which must be V-624's prototype. Every relied-upon min body is certified whole through the
// captured Function.prototype.toString; drift, a missing or skipped V-624, an accessor or
// read-only property or a foreign replacement leaves the original in place. Switches take effect
// on restart. One bounded `V623 DELIVERED #1` the first time a natural scheduleOnce replaces a
// pending job at a pair the shipped stride skipped (a callback that would have run twice).
(function () {
   'use strict';
   var TAG = 'PATCH v623_target_queue';
   var fnToString = Function.prototype.toString;
   // console.log too: the fix-status tap (fix_status_tap.js) reads the rows and receipts there, for the settings page
   // and the voluntary diagnostics
   function jslog(s) {
      var msg = '[aoc] ' + s;
      try { console.log(msg); } catch (e0) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e) {}
   }
   var state = { installed: false, waits: 0, replaced: 0, skipped_pairs: 0, cell_skipped_pairs: 0, delivered: 0, skipped: null };
   var api = { state: state, cell_active: false };
   window._aocV623 = api;

   // Same normaliser as V-624: whitespace and // comments dropped outside string literals.
   function normalise(src) {
      src = String(src);
      var out = '', inStr = null;
      for (var i = 0; i < src.length; i++) {
         var c = src.charAt(i);
         if (inStr) {
            out += c;
            if (c === '\\') { i++; out += src.charAt(i); continue; }
            if (c === inStr) { inStr = null; }
            continue;
         }
         if (c === '"' || c === "'") { inStr = c; out += c; continue; }
         if (c === '/' && src.charAt(i + 1) === '/') { while (i < src.length && src.charAt(i) !== '\n') { i++; } continue; }
         if (/\s/.test(c)) { continue; }
         out += c;
      }
      return out;
   }
   function body(fn) { return normalise(fnToString.call(fn)); }

   // Known normalised bodies of the shipped ember-1.8.1.min.js (the build index.html loads).
   var KNOWN_QUEUE = {
      push: 'function(e,t,r,n){vari=this._queue;returni.push(e,t,r,n),{queue:this,target:e,method:t}}',
      pushUniqueWithoutGuid: 'function(e,t,r,n){for(vari=this._queue,a=0,s=i.length;s>a;a+=4){varo=i[a],u=i[a+1];if(o===e&&u===t)returni[a+2]=r,void(i[a+3]=n)}i.push(e,t,r,n)}',
      targetQueue: 'function(e,t,r,n,i){for(vara=this._queue,s=0,o=e.length;o>s;s+=4){varu=e[s],l=e[s+1];if(u===r)returna[l+2]=n,void(a[l+3]=i)}e.push(r,a.push(t,r,n,i)-4)}',
      pushUniqueWithGuid: 'function(e,t,r,n,i){vara=this.targetQueues[e];returna?this.targetQueue(a,t,r,n,i):this.targetQueues[e]=[r,this._queue.push(t,r,n,i)-4],{queue:this,target:t,method:r}}',
      pushUnique: 'function(e,t,r,n){vari=(this._queue,this.globalOptions.GUID_KEY);if(e&&i){vara=e[i];if(a)returnthis.pushUniqueWithGuid(a,e,t,r,n)}returnthis.pushUniqueWithoutGuid(e,t,r,n),{queue:this,target:e,method:t}}',
      flush: 'function(){vare,t,r,n,i,a=this._queue,s=this.globalOptions,o=this.options,u=o&&o.before,l=o&&o.after,c=s.onError||s.onErrorTarget&&s.onErrorTarget[s.onErrorMethod],h=a.length;for(this.targetQueues=Object.create(null),h&&u&&u(),i=0;h>i;i+=4)if(e=a[i],t=a[i+1],r=a[i+2],n=a[i+3],r&&r.length>0)if(c)try{t.apply(e,r)}catch(p){c(p)}elset.apply(e,r);elseif(c)try{t.call(e)}catch(p){c(p)}elset.call(e);h&&l&&l(),a.length>h?(this._queue=a.slice(h),this.flush()):this._queue.length=0}'
   };
   // The module's Queue constructor (G-1002: a changed constructor sharing the same prototype must not pass).
   var KNOWN_QUEUE_CTOR = 'functiont(e,t,r){this.name=e,this.globalOptions=r||{},this.options=t,this._queue=[],this.targetQueues=Object.create(null),this._queueBeingFlushed=void0}';
   var KNOWN_CANCEL_SHIPPED ='function(e){vart,r,n,i,a=this._queue,s=e.target,o=e.method,u=this.globalOptions.GUID_KEY;if(u&&this.targetQueues&&s){varl=this.targetQueues[s[u]];if(l)for(n=0,i=l.length;i>n;n++)l[n]===o&&l.splice(n,1)}for(n=0,i=a.length;i>n;n+=4)if(t=a[n],r=a[n+1],t===s&&r===o)returna.splice(n,4),!0;if(a=this._queueBeingFlushed)for(n=0,i=a.length;i>n;n+=4)if(t=a[n],r=a[n+1],t===s&&r===o)returna[n+1]=null,!0}';
   // V-624's current cancel replica (v624_queue_cancel.js cancelFixed), whole body.
   var KNOWN_V624_CANCEL = "functioncancelFixed(actionToCancel){varqueue=this._queue,currentTarget,currentMethod,i,l;vartarget=actionToCancel.target;varmethod=actionToCancel.method;varGUID_KEY=this.globalOptions.GUID_KEY;state.cancels++;if(GUID_KEY&&this.targetQueues&&target){vartargetQueue=this.targetQueues[target[GUID_KEY]];if(targetQueue){for(i=0,l=targetQueue.length;i<l;i+=2){if(targetQueue[i]===method){targetQueue.splice(i,2);state.pairs_removed++;break;}}if(targetQueue.length===0){deletethis.targetQueues[target[GUID_KEY]];}}}for(i=0,l=queue.length;i<l;i+=4){currentTarget=queue[i];currentMethod=queue[i+1];if(currentTarget===target&&currentMethod===method){queue.splice(i,4);if(GUID_KEY&&this.targetQueues){varmoved=0;for(varguidinthis.targetQueues){vartq=this.targetQueues[guid];for(varj=1;j<tq.length;j+=2){if(tq[j]>i){tq[j]-=4;moved++;}}}if(moved>0){if(window._aocV624.cell_active){state.cell_rebased+=moved;}else{state.rebased+=moved;if(state.delivered===0){state.delivered=1;jslog('V624 DELIVERED #1 ('+moved+' GUID queue index(es) re-based after a cancel; the shipped body left them stale)');}}}}returntrue;}}queue=this._queueBeingFlushed;if(!queue){return;}for(i=0,l=queue.length;i<l;i+=4){currentTarget=queue[i];currentMethod=queue[i+1];if(currentTarget===target&&currentMethod===method){queue[i+1]=null;returntrue;}}}";
   var KNOWN_DAQ = {
      schedule: 'function(e,t,r,n,a,s){varo=this.queues,u=o[e];returnu||i(e),a?u.pushUnique(t,r,n,s):u.push(t,r,n,s)}',
      flush: 'function(){for(vare,t,r,n,i=this.queues,s=this.queueNames,u=0,l=s.length,c=this.options,h=c.onError||c.onErrorTarget&&c.onErrorTarget[c.onErrorMethod],p=h?this.invokeWithOnError:this.invoke;l>u;){e=s[u],t=i[e],r=t._queueBeingFlushed=t._queue.slice(),t._queue=[],t.targetQueues=Object.create(null);varm,d,f,v,b=t.options,g=b&&b.before,y=b&&b.after,_=0,w=r.length;for(w&&g&&g();w>_;)m=r[_],d=r[_+1],f=r[_+2],v=r[_+3],o(d)&&(d=m[d]),d&&p(m,d,f,h,v),_+=4;t._queueBeingFlushed=null,w&&y&&y(),-1!==(n=a(this,u))?u=n:u++}}'
   };
   var KNOWN_DEFER_ONCE = 'function(e,t,r){r||(r=t,t=null),d(r)&&(r=t[r]);varn,i=this.DEBUG?newError:void0,a=arguments.length;if(a>3){n=newArray(a-3);for(vars=3;a>s;s++)n[s-3]=arguments[s]}elsen=void0;returnthis.currentInstance||o(this),this.currentInstance.schedule(e,t,r,n,!0,i)}';

   function notePair() {
      if (api.cell_active) { state.cell_skipped_pairs++; return; }
      state.skipped_pairs++;
      if (state.delivered === 0) {
         state.delivered = 1;
         jslog('V623 DELIVERED #1 (a scheduleOnce replaced the pending job of a target\'s second pending method; the shipped stride queued the callback again)');
      }
   }

   // Queue.prototype.targetQueue with the pair stride corrected (the only change).
   function targetQueueFixed(targetQueue, target, method, args, stack) {
      var queue = this._queue;
      for (var i = 0, l = targetQueue.length; i < l; i += 2) {   // V-623: pair stride (shipped: 4)
         var currentMethod = targetQueue[i];
         var currentIndex = targetQueue[i + 1];
         if (currentMethod === method) {
            if (i % 4 === 2) { notePair(); }   // a pair the shipped stride never compared
            state.replaced++;
            queue[currentIndex + 2] = args;
            queue[currentIndex + 3] = stack;
            return;
         }
      }
      targetQueue.push(method, queue.push(target, method, args, stack) - 4);
   }
   api.fixed = targetQueueFixed;

   function loaderDefault(name) {
      var m = Ember.__loader.require(name);
      return m && m['default'];
   }
   // Every precondition, read immediately before the single assignment. Returns the reason
   // the original stays, or null with ctx.proto/ctx.desc set.
   function preflight(ctx) {
      if (typeof Ember === 'undefined' || !Ember.run || !Ember.run.backburner || !Ember.__loader || typeof Ember.__loader.require !== 'function') { return 'Ember loader/backburner missing'; }
      var Queue = loaderDefault('backburner/queue');
      var DAQ = loaderDefault('backburner/deferred-action-queues');
      var proto = Queue && Queue.prototype;
      if (!proto || !DAQ || !DAQ.prototype) { return 'backburner modules missing'; }
      if (body(Queue) !== KNOWN_QUEUE_CTOR) { return 'body drifted: Queue constructor'; }
      var v624 = window._aocV624;
      if (!v624 || !v624.state || v624.state.installed !== true || v624.proto !== proto) { return 'V-624 not installed on this prototype'; }
      if (proto._aoc_v623) { return 'already patched'; }
      for (var name in KNOWN_QUEUE) {
         if (!KNOWN_QUEUE.hasOwnProperty(name)) { continue; }
         if (typeof proto[name] !== 'function' || body(proto[name]) !== KNOWN_QUEUE[name]) { return 'body drifted: Queue.' + name; }
      }
      if (proto._aoc_v624 !== true || typeof proto._aoc_v624_original !== 'function' || body(proto._aoc_v624_original) !== KNOWN_CANCEL_SHIPPED) { return 'body drifted: V-624 original cancel'; }
      if (typeof proto.cancel !== 'function' || body(proto.cancel) !== KNOWN_V624_CANCEL) { return 'body drifted: V-624 cancel replica'; }
      if (typeof DAQ.prototype.schedule !== 'function' || body(DAQ.prototype.schedule) !== KNOWN_DAQ.schedule) { return 'body drifted: DeferredActionQueues.schedule'; }
      if (typeof DAQ.prototype.flush !== 'function' || body(DAQ.prototype.flush) !== KNOWN_DAQ.flush) { return 'body drifted: DeferredActionQueues.flush'; }
      var bb = Ember.run.backburner;
      if (typeof bb.deferOnce !== 'function' || body(bb.deferOnce) !== KNOWN_DEFER_ONCE) { return 'body drifted: Backburner.deferOnce'; }
      var desc = Object.getOwnPropertyDescriptor(proto, 'targetQueue');
      if (!desc || !('value' in desc) || desc.writable !== true || desc.value !== proto.targetQueue) { return 'targetQueue is not a plain writable own data property'; }
      ctx.proto = proto;
      ctx.desc = desc;
      return null;
   }
   function idle() {
      var bb = Ember.run.backburner;
      return !Ember.run.currentRunLoop && bb.currentInstance == null && (!bb.instanceStack || bb.instanceStack.length === 0) && !bb._autorun;
   }
   // Returns null when installed, 'wait' while V-624 or a run loop is still pending, or the reason.
   function install() {
      var v624 = window._aocV624;
      if (v624 && v624.state && v624.state.skipped) { return 'dependency V-624 skipped (' + v624.state.skipped + ')'; }
      if (!v624 || !v624.state || v624.state.installed !== true) { return 'wait'; }
      if (!idle()) { return 'wait'; }
      var ctx = {};
      var why = preflight(ctx);
      if (why) { return why; }
      Object.defineProperty(ctx.proto, 'targetQueue', { value: targetQueueFixed, writable: ctx.desc.writable, enumerable: ctx.desc.enumerable, configurable: ctx.desc.configurable });
      ctx.proto._aoc_v623 = true;
      api.proto = ctx.proto;
      return null;
   }

   // ---------------------------------------------------------------------
   // V623CELL (gate mods.aoc.v623_cell), both legs: owned Ember.run loops on the live Backburner
   // (fresh instance each, no outer loop), counting callbacks per arm; then ACE's actual workshop
   // _contentChanged called three times inside one owned run on an existing workshop view with
   // counting instance methods. fix expects one run of every deduplicated callback, control
   // (kill switch) the shipped double run. Cell traffic never consumes the product receipt.
   // Serialized recipe/category visibility of a workshop view: count, visible count and a string hash of
   // recipe_key:shown per item plus category:shown, in DOM order.
   function domDigest(ws) {
      try {
         var $v = ws.$ && ws.$();
         if (!$v || !$v.length) { return 'no-element'; }
         var parts = [], items = 0, shown = 0;
         $v.find('.itemContainer').each(function () { items++; var on = this.style.display !== 'none'; if (on) { shown++; } parts.push((this.getAttribute('recipe_key') || '?') + ':' + (on ? 1 : 0)); });
         $v.find('.category').each(function () { parts.push('c:' + (this.style.display !== 'none' ? 1 : 0)); });
         var s = parts.join('|'), h = 0;
         for (var i = 0; i < s.length; i++) { h = (h * 31 + s.charCodeAt(i)) | 0; }
         return 'items=' + items + ' shown=' + shown + ' h=' + (h >>> 0).toString(16);
      } catch (e) { return 'err:' + (e && e.message || e); }
   }

   function runCell(leg) {
      var fails = [], rows = [];
      function arm(name, ok, detail) { rows.push(name + '=' + (ok ? 'ok' : 'FAIL') + (detail ? '(' + detail + ')' : '')); if (!ok) { fails.push(name); } }
      var fix = (leg === 'fix');
      var real0 = state.skipped_pairs + '/' + state.delivered;
      // arm5's cancel runs through V-624's replica: mark its traffic as cell traffic too.
      var v624 = window._aocV624;
      var v624Cell0 = v624 ? v624.cell_active : false;
      var v624Real0 = v624 && v624.state ? v624.state.rebased + '/' + v624.state.delivered : '-';
      api.cell_active = true;
      if (v624) { v624.cell_active = true; }
      try {
         // 1 two methods on one GUID target: m2 scheduled twice after m1
         var T1 = {}; Ember.guidFor(T1);
         var c1 = { m1: 0, m2: [] };
         var m1 = function () { c1.m1++; }, m2 = function (a) { c1.m2.push(a); };
         Ember.run(function () { Ember.run.scheduleOnce('actions', T1, m1); Ember.run.scheduleOnce('actions', T1, m2, 'b1'); Ember.run.scheduleOnce('actions', T1, m2, 'b2'); });
         arm('arm1_guid_second_method', c1.m1 === 1 && (fix ? (c1.m2.length === 1 && c1.m2[0] === 'b2') : (c1.m2.length === 2 && c1.m2[0] === 'b1' && c1.m2[1] === 'b2')), 'm1=' + c1.m1 + ' m2=' + c1.m2.join(','));
         // 2 three methods: the third is compared by both strides, the second only by the fix
         var T2 = {}; Ember.guidFor(T2);
         var c2 = { a: 0, b: 0, c: 0 };
         var fa = function () { c2.a++; }, fb = function () { c2.b++; }, fc = function () { c2.c++; };
         Ember.run(function () { var s = Ember.run.scheduleOnce; s('actions', T2, fa); s('actions', T2, fb); s('actions', T2, fc); s('actions', T2, fc); s('actions', T2, fb); s('actions', T2, fa); });
         arm('arm2_guid_three_methods', c2.a === 1 && c2.c === 1 && c2.b === (fix ? 1 : 2), 'a=' + c2.a + ' b=' + c2.b + ' c=' + c2.c);
         // 3 non-GUID target: pushUniqueWithoutGuid dedupes in both legs
         var N = { plain: true };
         var c3 = 0, g1 = function () {}, g2 = function () { c3++; };
         Ember.run(function () { Ember.run.scheduleOnce('actions', N, g1); Ember.run.scheduleOnce('actions', N, g2); Ember.run.scheduleOnce('actions', N, g2); });
         arm('arm3_nonguid_control', c3 === 1 && !Object.prototype.hasOwnProperty.call(N, Ember.GUID_KEY), 'g2=' + c3);
         // 4 plain schedule (not once): two runs in both legs
         var T4 = {}; Ember.guidFor(T4);
         var c4 = 0, h1 = function () {}, h2 = function () { c4++; };
         Ember.run(function () { Ember.run.scheduleOnce('actions', T4, h1); Ember.run.schedule('actions', T4, h2); Ember.run.schedule('actions', T4, h2); });
         arm('arm4_non_once_control', c4 === 2, 'h2=' + c4);
         // 5 V-624 composition: cancel the first method, then re-schedule the second
         var T5 = {}; Ember.guidFor(T5);
         var c5 = { k1: 0, k2: [] };
         var k1 = function () { c5.k1++; }, k2 = function (a) { c5.k2.push(a); };
         Ember.run(function () { var t = Ember.run.scheduleOnce('actions', T5, k1); Ember.run.scheduleOnce('actions', T5, k2, 'x'); Ember.run.cancel(t); Ember.run.scheduleOnce('actions', T5, k2, 'y'); });
         arm('arm5_cancel_then_reschedule', c5.k1 === 0 && c5.k2.length === 1 && c5.k2[0] === 'y', 'k1=' + c5.k1 + ' k2=' + c5.k2.join(','));
         // 6 ACE workshop consumer: _contentChanged x3 inside one owned run
         var ws = null, wsKey = '';
         var mgr = App.workshopManager && App.workshopManager.workshops;
         if (mgr) { for (var k in mgr) { if (mgr.hasOwnProperty(k) && mgr[k] && !mgr[k].isDestroyed && typeof mgr[k]._contentChanged === 'function') { ws = mgr[k]; wsKey = k; break; } } }
         if (!ws) {
            arm('arm6_workshop_content_changed', false, 'no workshop view');
         } else {
            // A never-shown workshop has no recipe DOM to compare: show it with the start menu's own call first
            // (toggleWorkshop, start_menu.js:107) and hide it again after the arm.
            var shownByCell = false;
            if (/^(no-element|items=0 )/.test(domDigest(ws)) && !ws.isVisible) {
               Ember.run(function () { App.workshopManager.toggleWorkshop(wsKey, true); });
               shownByCell = true;
            }
            var hadB = Object.prototype.hasOwnProperty.call(ws, '_build_workshop_ui'), hadF = Object.prototype.hasOwnProperty.call(ws, '_applySearchFilter');
            var ownB = ws._build_workshop_ui, ownF = ws._applySearchFilter;
            var c6 = { b: 0, f: 0 };
            ws._build_workshop_ui = function () { c6.b++; return ownB.apply(this, arguments); };
            ws._applySearchFilter = function () { c6.f++; return ownF.apply(this, arguments); };
            var err6 = '';
            var dom0 = domDigest(ws);
            try {
               Ember.run(function () { ws._contentChanged(); ws._contentChanged(); ws._contentChanged(); });
            } catch (e6) { err6 = String(e6 && e6.message || e6); }
            finally {
               if (hadB) { ws._build_workshop_ui = ownB; } else { delete ws._build_workshop_ui; }
               if (hadF) { ws._applySearchFilter = ownF; } else { delete ws._applySearchFilter; }
            }
            var dom1 = domDigest(ws);
            // The recipe/category visibility the filter leaves is the same after the run as before it (the extra stock
            // filter run changes nothing on screen); the digest is compared across the two legs from these rows.
            if (shownByCell) { try { Ember.run(function () { if (ws.isVisible) { App.workshopManager.toggleWorkshop(wsKey); } }); } catch (eh) { err6 = err6 || ('hide: ' + (eh && eh.message || eh)); } }
            arm('arm6_workshop_content_changed', !err6 && c6.b === 1 && c6.f === (fix ? 1 : 2) && dom0 === dom1 && /^items=[1-9]/.test(dom1),
               'view=' + wsKey + ' shown_by_cell=' + shownByCell + ' build=' + c6.b + ' filter=' + c6.f + ' dom_before=' + dom0 + ' dom_after=' + dom1 + (err6 ? ' err=' + err6 : ''));
         }
         // 7 installed shape and receipt provenance
         var Q = Ember.__loader.require('backburner/queue')['default'].prototype;
         var shapeOk = fix ? (Q.targetQueue === targetQueueFixed && Q._aoc_v623 === true && state.installed === true)
                           : (body(Q.targetQueue) === KNOWN_QUEUE.targetQueue && !Q._aoc_v623);
         var v624Real1 = v624 && v624.state ? v624.state.rebased + '/' + v624.state.delivered : '-';
         arm('arm7_shape_and_provenance', shapeOk && (state.skipped_pairs + '/' + state.delivered) === real0 && v624Real1 === v624Real0 && (!fix || state.cell_skipped_pairs > 0),
            'installed=' + state.installed + ' real=' + real0 + ' cell_pairs=' + state.cell_skipped_pairs + ' v624_real=' + v624Real0 + '->' + v624Real1);
      } catch (e) {
         fails.push('kast: ' + (e && e.message || e));
      }
      api.cell_active = false;
      if (v624) { v624.cell_active = v624Cell0; }
      jslog('V623CELL ' + (fails.length === 0 ? 'PASS' : 'FAIL') + ' leg=' + leg + ' arms=7 ' + rows.join(' ') + (fails.length ? ' fails=[' + fails.join('; ') + ']' : ''));
   }
   function armCell(leg) {
      var tries = 0;
      (function wait() {
         tries++;
         var ready = typeof Ember !== 'undefined' && Ember.run && Ember.run.backburner && idle()
            && App.workshopManager && App.workshopManager.workshops && Object.keys(App.workshopManager.workshops).length > 0;
         if (!ready && tries < 240) { setTimeout(wait, 500); return; }
         try { runCell(leg); } catch (e) { api.cell_active = false; if (window._aocV624) { window._aocV624.cell_active = false; } jslog('V623CELL FAIL leg=' + leg + ' arms=7 fails=[kast: ' + e + ']'); }
      })();
   }

   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call) { setTimeout(gate, 2000); return; }
      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc').done(function (o) {
         var cfg = (o && o['mods.aoc']) || {};
         if (cfg.patches_enabled === false) { jslog(TAG + ' SKIPPED (patches disabled -- baseline mode)'); return; }
         if (cfg.v623_fix === false) {
            jslog(TAG + ' SKIPPED (kill switch mods.aoc.v623_fix=false)');
            if (cfg.v623_cell === true) { armCell('control'); }
            return;
         }
         // V-624's kill switch leaves no skip reason in its state: read the dependency's switch here.
         if (cfg.v624_fix === false) { state.skipped = 'dependency V-624 disabled'; jslog(TAG + ' SKIPPED (dependency V-624 disabled: mods.aoc.v624_fix=false)'); return; }
         var tries = 0;
         (function tick() {
            tries++;
            var why = null;
            try { why = install(); } catch (e) { why = 'install threw: ' + e; }
            if (why === 'wait') {
               state.waits++;
               if (tries < 240) { setTimeout(tick, 250); return; }
               why = 'V-624 or a run loop stayed pending for 240 ticks';
            }
            if (why) { state.skipped = why; jslog(TAG + ' SKIPPED (' + why + ')'); return; }
            state.installed = true;
            jslog(TAG + ' INSTALLED (Backburner Queue.targetQueue walks the GUID method/index pairs with stride 2; min build certified whole; after V-624; client-local)');
            if (cfg.v623_cell === true) { armCell('fix'); }
         })();
      }).fail(function () { jslog(TAG + ' SKIPPED (config request failed -- fail-closed)'); });
   }
   gate();
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file eec50d95 */
