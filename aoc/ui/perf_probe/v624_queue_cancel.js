(window._aocUiEntries = window._aocUiEntries || []).push('v624_queue_cancel');
// V-624 (kill switch mods.aoc.v624_fix; default ON since 2026-09-11 after the batch138 fix/control
// cells and the G-907 default-GO; P3, build/test GO G-904):
// Backburner's Queue.cancel in ember-1.8.1 (:951-998) removes only the METHOD from a GUID
// target's [method, index] pair list (:961-964) and splices four fields out of the main queue
// (:975) without moving the remaining GUID indices. A later scheduleOnce for another target
// then "replaces arguments" at a stale index and writes them into a different job's slot
// (renderer scheduleInsert/remove use scheduleOnce + cancel for pending render insertion).
//
// Fix: the Queue prototype is reached through a live queue inside one Ember.run that is started
// only while no other run loop is active, so the run's DeferredActionQueues is a fresh, empty
// epoch and no live queue can carry indices already corrupted by a shipped cancel (nothing is
// repaired in place; earlier instances have been flushed). Before anything is touched, the
// COMPLETE normalised bodies of cancel and of every contract the fix relies on (pushUnique,
// pushUniqueWithGuid, targetQueue, flush) must equal the known body of the min or the debug
// build (whitespace and line comments dropped outside string literals, string content kept).
// cancel is then replaced by a replica that removes the whole method/index pair and re-bases
// every GUID index past the spliced job by four; the flush-time branch still nullifies the
// method in place. Unknown shape or an active run loop: nothing touched (retry for the loop).
// One bounded `V624 DELIVERED #1` receipt the first time a natural cancel actually re-bases a
// GUID index (the case the shipped body left stale).
(function () {
   var TAG = 'PATCH v624_queue_cancel';
   // console.log too: the fix-status tap (fix_status_tap.js) reads the rows and receipts there, for the settings page
   // and the voluntary diagnostics
   function jslog(s) {
      var msg = '[aoc] ' + s;
      try { console.log(msg); } catch (e0) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e) {}
   }
   var state = { installed: false, epoch_retries: 0, cancels: 0, pairs_removed: 0, rebased: 0, cell_rebased: 0, delivered: 0, skipped: null };
   window._aocV624 = { state: state, cell_active: false };

   // Whitespace and // comments dropped outside string literals; string content is preserved.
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

   // Known bodies (function text as toString() renders it, normalised) of ember-1.8.1.min.js
   // (index 0) and ember-1.8.1.js (index 1) for every Queue.prototype method the fix touches
   // or relies on. Any other text is a drift and stops the install.
   var KNOWN = {
      targetQueue: [
         'function(e,t,r,n,i){for(vara=this._queue,s=0,o=e.length;o>s;s+=4){varu=e[s],l=e[s+1];if(u===r)returna[l+2]=n,void(a[l+3]=i)}e.push(r,a.push(t,r,n,i)-4)}',
         'function(targetQueue,target,method,args,stack){varqueue=this._queue;for(vari=0,l=targetQueue.length;i<l;i+=4){varcurrentMethod=targetQueue[i];varcurrentIndex=targetQueue[i+1];if(currentMethod===method){queue[currentIndex+2]=args;queue[currentIndex+3]=stack;return;}}targetQueue.push(method,queue.push(target,method,args,stack)-4);}'
      ],
      pushUniqueWithGuid: [
         'function(e,t,r,n,i){vara=this.targetQueues[e];returna?this.targetQueue(a,t,r,n,i):this.targetQueues[e]=[r,this._queue.push(t,r,n,i)-4],{queue:this,target:t,method:r}}',
         'function(guid,target,method,args,stack){varhasLocalQueue=this.targetQueues[guid];if(hasLocalQueue){this.targetQueue(hasLocalQueue,target,method,args,stack);}else{this.targetQueues[guid]=[method,this._queue.push(target,method,args,stack)-4];}return{queue:this,target:target,method:method};}'
      ],
      pushUnique: [
         'function(e,t,r,n){vari=(this._queue,this.globalOptions.GUID_KEY);if(e&&i){vara=e[i];if(a)returnthis.pushUniqueWithGuid(a,e,t,r,n)}returnthis.pushUniqueWithoutGuid(e,t,r,n),{queue:this,target:e,method:t}}',
         'function(target,method,args,stack){varqueue=this._queue,currentTarget,currentMethod,i,l;varKEY=this.globalOptions.GUID_KEY;if(target&&KEY){varguid=target[KEY];if(guid){returnthis.pushUniqueWithGuid(guid,target,method,args,stack);}}this.pushUniqueWithoutGuid(target,method,args,stack);return{queue:this,target:target,method:method};}'
      ],
      flush: [
         'function(){vare,t,r,n,i,a=this._queue,s=this.globalOptions,o=this.options,u=o&&o.before,l=o&&o.after,c=s.onError||s.onErrorTarget&&s.onErrorTarget[s.onErrorMethod],h=a.length;for(this.targetQueues=Object.create(null),h&&u&&u(),i=0;h>i;i+=4)if(e=a[i],t=a[i+1],r=a[i+2],n=a[i+3],r&&r.length>0)if(c)try{t.apply(e,r)}catch(p){c(p)}elset.apply(e,r);elseif(c)try{t.call(e)}catch(p){c(p)}elset.call(e);h&&l&&l(),a.length>h?(this._queue=a.slice(h),this.flush()):this._queue.length=0}',
         'function(){varqueue=this._queue;varglobalOptions=this.globalOptions;varoptions=this.options;varbefore=options&&options.before;varafter=options&&options.after;varonError=globalOptions.onError||(globalOptions.onErrorTarget&&globalOptions.onErrorTarget[globalOptions.onErrorMethod]);vartarget,method,args,stack,i,l=queue.length;this.targetQueues=Object.create(null);if(l&&before){before();}for(i=0;i<l;i+=4){target=queue[i];method=queue[i+1];args=queue[i+2];stack=queue[i+3];if(args&&args.length>0){if(onError){try{method.apply(target,args);}catch(e){onError(e);}}else{method.apply(target,args);}}else{if(onError){try{method.call(target);}catch(e){onError(e);}}else{method.call(target);}}}if(l&&after){after();}if(queue.length>l){this._queue=queue.slice(l);this.flush();}else{this._queue.length=0;}}'
      ],
      cancel: [
         'function(e){vart,r,n,i,a=this._queue,s=e.target,o=e.method,u=this.globalOptions.GUID_KEY;if(u&&this.targetQueues&&s){varl=this.targetQueues[s[u]];if(l)for(n=0,i=l.length;i>n;n++)l[n]===o&&l.splice(n,1)}for(n=0,i=a.length;i>n;n+=4)if(t=a[n],r=a[n+1],t===s&&r===o)returna.splice(n,4),!0;if(a=this._queueBeingFlushed)for(n=0,i=a.length;i>n;n+=4)if(t=a[n],r=a[n+1],t===s&&r===o)returna[n+1]=null,!0}',
         'function(actionToCancel){varqueue=this._queue,currentTarget,currentMethod,i,l;vartarget=actionToCancel.target;varmethod=actionToCancel.method;varGUID_KEY=this.globalOptions.GUID_KEY;if(GUID_KEY&&this.targetQueues&&target){vartargetQueue=this.targetQueues[target[GUID_KEY]];if(targetQueue){for(i=0,l=targetQueue.length;i<l;i++){if(targetQueue[i]===method){targetQueue.splice(i,1);}}}}for(i=0,l=queue.length;i<l;i+=4){currentTarget=queue[i];currentMethod=queue[i+1];if(currentTarget===target&&currentMethod===method){queue.splice(i,4);returntrue;}}queue=this._queueBeingFlushed;if(!queue){return;}for(i=0,l=queue.length;i<l;i+=4){currentTarget=queue[i];currentMethod=queue[i+1];if(currentTarget===target&&currentMethod===method){queue[i+1]=null;returntrue;}}}'
      ]
   };
   // Which build a normalised body matches (0 min, 1 debug) or -1.
   function match(name, src) {
      var n = normalise(src);
      for (var i = 0; i < KNOWN[name].length; i++) { if (KNOWN[name][i] === n) { return i; } }
      return -1;
   }
   // Certifies every relied-upon body on a prototype; returns { build } or { drift: name }.
   function certify(proto) {
      var build = null;
      for (var name in KNOWN) {
         if (!KNOWN.hasOwnProperty(name)) { continue; }
         var fn = proto && proto[name];
         if (typeof fn !== 'function') { return { drift: name + ' missing' }; }
         var b = match(name, fn.toString());
         if (b < 0) { return { drift: name }; }
         if (build === null) { build = b; } else if (build !== b) { return { drift: name + ' (mixed builds)' }; }
      }
      return { build: build };
   }
   window._aocV624.normalise = normalise;
   window._aocV624.certify = certify;
   window._aocV624.KNOWN = KNOWN;

   // Replica of Queue.prototype.cancel with the two V-624 changes marked.
   function cancelFixed(actionToCancel) {
      var queue = this._queue, currentTarget, currentMethod, i, l;
      var target = actionToCancel.target;
      var method = actionToCancel.method;
      var GUID_KEY = this.globalOptions.GUID_KEY;
      state.cancels++;

      if (GUID_KEY && this.targetQueues && target) {
         var targetQueue = this.targetQueues[target[GUID_KEY]];

         if (targetQueue) {
            for (i = 0, l = targetQueue.length; i < l; i += 2) {
               if (targetQueue[i] === method) {
                  targetQueue.splice(i, 2);   // V-624: the whole method/index pair (shipped: splice(i, 1))
                  state.pairs_removed++;
                  break;
               }
            }
            if (targetQueue.length === 0) { delete this.targetQueues[target[GUID_KEY]]; }
         }
      }

      for (i = 0, l = queue.length; i < l; i += 4) {
         currentTarget = queue[i];
         currentMethod = queue[i + 1];

         if (currentTarget === target &&
             currentMethod === method) {
            queue.splice(i, 4);
            // V-624: every GUID index that pointed past the removed job moves up by four.
            if (GUID_KEY && this.targetQueues) {
               var moved = 0;
               for (var guid in this.targetQueues) {
                  var tq = this.targetQueues[guid];
                  for (var j = 1; j < tq.length; j += 2) {
                     if (tq[j] > i) { tq[j] -= 4; moved++; }
                  }
               }
               if (moved > 0) {
                  if (window._aocV624.cell_active) {
                     state.cell_rebased += moved;
                  } else {
                     state.rebased += moved;
                     if (state.delivered === 0) {
                        state.delivered = 1;
                        jslog('V624 DELIVERED #1 (' + moved + ' GUID queue index(es) re-based after a cancel; the shipped body left them stale)');
                     }
                  }
               }
            }
            return true;
         }
      }

      // if not found in current queue
      // could be in the queue that is being flushed
      queue = this._queueBeingFlushed;
      if (!queue) {
         return;
      }
      for (i = 0, l = queue.length; i < l; i += 4) {
         currentTarget = queue[i];
         currentMethod = queue[i + 1];

         if (currentTarget === target &&
             currentMethod === method) {
            // don't mess with array during flush
            // just nullify the method
            queue[i + 1] = null;
            return true;
         }
      }
   }

   // Returns null when installed, 'retry' while a run loop is active, or the reason it stopped.
   function install() {
      if (typeof Ember === 'undefined' || !Ember.run || !Ember.run.backburner) { return 'Ember.run.backburner missing'; }
      // Clean epoch: only when no run loop is active does Ember.run create a fresh instance
      // whose queues are empty; a live outer loop could still carry shipped-cancel indices.
      if (Ember.run.currentRunLoop) { return 'retry'; }
      var proto = null;
      Ember.run(function () {
         var inst = Ember.run.backburner.currentInstance;
         var names = Ember.run.queues || (inst && inst.queueNames);
         var q = inst && inst.queues && names && inst.queues[names[0]];
         if (q && q._queue && q._queue.length === 0) { proto = Object.getPrototypeOf(q); }
      });
      if (!proto || typeof proto.cancel !== 'function') { return 'fresh empty Queue instance not reachable'; }
      if (proto._aoc_v624) { return 'already patched'; }
      var c = certify(proto);
      if (c.drift) { return 'body drifted: ' + c.drift; }
      proto._aoc_v624_original = proto.cancel;
      proto.cancel = cancelFixed;
      proto._aoc_v624 = true;
      window._aocV624.proto = proto;
      window._aocV624.build = c.build === 0 ? 'min' : 'debug';
      return null;
   }

   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call) { setTimeout(gate, 2000); return; }
      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.patches_enabled').done(function (o) {
         if (o['mods.aoc.patches_enabled'] === false) { jslog(TAG + ' SKIPPED (patches disabled -- baseline mode)'); return; }
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v624_fix').done(function (c) {
            if (c['mods.aoc.v624_fix'] === false) { jslog(TAG + ' SKIPPED (kill switch mods.aoc.v624_fix=false)'); return; }
            var tries = 0;
            function tick() {
               tries++;
               if (typeof Ember === 'undefined' || !Ember.run || !Ember.run.backburner) {
                  if (tries < 60) { setTimeout(tick, 1000); return; }
                  jslog(TAG + ' SKIPPED (Ember never became ready)');
                  return;
               }
               var why = null;
               try { why = install(); } catch (e) { why = 'install threw: ' + e; }
               if (why === 'retry') {
                  state.epoch_retries++;
                  if (tries < 120) { setTimeout(tick, 250); return; }
                  why = 'a run loop stayed active for 120 ticks';
               }
               if (why) { state.skipped = why; jslog(TAG + ' SKIPPED (' + why + ')'); return; }
               state.installed = true;
               jslog(TAG + ' INSTALLED (Backburner Queue.cancel removes the whole GUID pair and re-bases later indices; ' + window._aocV624.build + ' build certified whole; fresh queue epoch; client-local)');
            }
            tick();
         }).fail(function () { jslog(TAG + ' SKIPPED (config request failed -- fail-closed)'); });
      }).fail(function () { jslog(TAG + ' SKIPPED (config request failed -- fail-closed)'); });
   }
   gate();
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1e06593f */
