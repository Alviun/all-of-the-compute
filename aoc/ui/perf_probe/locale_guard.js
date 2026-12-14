(window._aocUiEntries = window._aocUiEntries || []).push('locale_guard');
// V-764 (Språk/resurser #1): the menus must not come up with raw translation keys because a language file was not
// loaded yet or its fetch failed. Two stock mechanisms (references/stonehearth/ui/root/js/app.js:189-237,
// libs/i18next-1.10.1.js:234-260 and 1125-1189):
//   A  App._loadLocales returns no deferreds while i18n is not initialized, so readiness can be released before the
//      mod namespaces are requested; the later App.tryLoadLocales holds nothing back.
//   B  a failed fetch stores {} for that language/namespace and calls back without the error; every later
//      loadNamespace sees the object and never fetches again (removeResourceBundle also leaves {}).
// Fix, on the shared page gate (ui_page_gate.js, kill switch mods.aoc.locale_guard=false): at the last readiness
// release, before any view renders, wait until i18n is initialized and the module list is known, then make sure every
// namespace the app loads (stonehearth plus each module with a default_locale) has a bundle for the current language:
// a namespace never requested is loaded the stock way; an empty bundle is fetched again from the same URL the library
// uses. 404 and an invalid file are permanent (no retry); a transport failure is retried at most twice; a file that
// loads but is empty is accepted. The page gate's hold deadline bounds the whole wait. A healthy start has every
// bundle in place and does nothing (no request, no delay). Repairs book one bounded `V764 DELIVERED #1`.
// Test-only: mods.aoc.locale_guard_test_fault=true empties the 'aoc' bundle at the boundary (stored-{} state of B)
// in either leg, so the fix and its control see the same broken store. ES5 for Chromium 55.
(function () {
   'use strict';
   var TAG = '[aoc] PATCH locale_guard';
   var POLL_MS = 100;
   var RETRIES = 2;
   var RETRY_GAP_MS = 400;
   var st = { phase: 'registered', lng: null, expected: 0, late: [], refetched: [], empty: [], missing: [], failed: [], delivered: 0 };
   var M = { state: st };
   window._aocLocaleGuard = M;

   function jslog(msg) {
      try { console.log(msg); } catch (e) { }
      try { radiant.call('radiant:browser_log', msg); } catch (e2) { }
   }

   // i18next 1.10.1 bodies this relies on (normalised as ui_page_gate.js normalises): _fetchOne stores {} on any
   // error; loadNamespaces skips any truthy bundle.
   var KNOWN = {
      fetchOne: "function(lng,ns,options,done){varurl=applyReplacement(options.resGetPath,{lng:lng,ns:ns});f.ajax({url:url,cache:options.cache,success:function(data,status,xhr){f.log('loaded: '+url);done(null,data);},error:function(xhr,status,error){if((status&&status==200)||(xhr&&xhr.status&&xhr.status==200)){f.error('There is a typo in: '+url);}elseif((status&&status==404)||(xhr&&xhr.status&&xhr.status==404)){f.log('Does not exist: '+url);}else{vartheStatus=status?status:((xhr&&xhr.status)?xhr.status:null);f.log(theStatus+' when loading '+url);}done(error,{});},dataType:\"json\",async:options.getAsync,timeout:options.ajaxTimeout});}",
      loadNamespaces: "functionloadNamespaces(namespaces,cb){varopts={dynamicLoad:o.dynamicLoad,resGetPath:o.resGetPath,getAsync:o.getAsync,customLoad:o.customLoad,ns:{namespaces:namespaces,defaultNs:''}/*newnamespacestoload*/};varlngsToLoad=f.toLanguages(o.lng);if(typeofo.preload==='string')o.preload=[o.preload];for(vari=0,l=o.preload.length;i<l;i++){varpres=f.toLanguages(o.preload[i]);for(vary=0,len=pres.length;y<len;y++){if(lngsToLoad.indexOf(pres[y])<0){lngsToLoad.push(pres[y]);}}}varlngNeedLoad=[];for(vara=0,lenA=lngsToLoad.length;a<lenA;a++){varneedLoad=false;varresSet=resStore[lngsToLoad[a]];if(resSet){for(varb=0,lenB=namespaces.length;b<lenB;b++){if(!resSet[namespaces[b]])needLoad=true;}}else{needLoad=true;}if(needLoad)lngNeedLoad.push(lngsToLoad[a]);}if(lngNeedLoad.length){i18n.sync._fetch(lngNeedLoad,opts,function(err,store){vartodo=namespaces.length*lngNeedLoad.length;f.each(namespaces,function(nsIndex,nsValue){if(o.ns.namespaces.indexOf(nsValue)<0){o.ns.namespaces.push(nsValue);}f.each(lngNeedLoad,function(lngIndex,lngValue){resStore[lngValue]=resStore[lngValue]||{};resStore[lngValue][nsValue]=store[lngValue][nsValue];todo--;if(todo===0&&cb){if(o.useLocalStorage)i18n.sync._storeLocal(resStore);cb();}});});});}else{if(cb)cb();}}"
   };
   M.KNOWN = KNOWN;

   function i18nApi() {
      var i = window.i18n;
      return i && typeof i.isInitialized === 'function' && typeof i.hasResourceBundle === 'function' &&
         typeof i.addResourceBundle === 'function' && typeof i.removeResourceBundle === 'function' &&
         typeof i.loadNamespace === 'function' && typeof i.loadNamespaces === 'function' && typeof i.lng === 'function' &&
         typeof i.applyReplacement === 'function' && i.sync && typeof i.sync._fetchOne === 'function' && i.options ? i : null;
   }

   function preflight() {
      var i = i18nApi();
      if (!i) { return 'i18next api missing'; }
      var norm = window._aocPageGate && window._aocPageGate.normalise;
      if (typeof norm !== 'function') { return 'page gate normaliser missing'; }
      if (norm(i.sync._fetchOne) !== KNOWN.fetchOne) { return 'i18next _fetchOne drifted'; }
      if (norm(i.loadNamespaces) !== KNOWN.loadNamespaces) { return 'i18next loadNamespaces drifted'; }
      if (!window.App || typeof App.getModuleData !== 'function') { return 'App.getModuleData missing'; }
      if (typeof $ !== 'function' || typeof $.ajax !== 'function') { return 'jQuery ajax missing'; }
      return true;
   }

   // the namespaces App.tryLoadLocales/_loadLocales load (app.js:198-223) plus stonehearth, loaded by i18n.init
   function expectedNamespaces(modules) {
      var out = ['stonehearth'];
      for (var name in modules) {
         if (Object.prototype.hasOwnProperty.call(modules, name) && name !== 'stonehearth' && modules[name] &&
             modules[name].default_locale != null) {
            out.push(name);
         }
      }
      return out;
   }

   function hasKeys(o) {
      if (!o || typeof o !== 'object') { return false; }
      for (var k in o) { if (Object.prototype.hasOwnProperty.call(o, k)) { return true; } }
      return false;
   }

   // Same URL as _fetchOne. Calls back with 'ok' (bundle published and read back), 'empty' (loaded, no keys),
   // 'missing' (404), 'invalid' (200 but not JSON), 'error' (anything else: retried) or 'closed' (the hold that asked
   // is over: nothing is written).
   function fetchInto(i, lng, ns, alive, cb) {
      var url = i.applyReplacement(i.options.resGetPath, { lng: lng, ns: ns });
      $.ajax({
         url: url, cache: i.options.cache, dataType: 'json', async: true, timeout: i.options.ajaxTimeout,
         success: function (data) {
            if (!alive()) { cb('closed'); return; }
            if (!hasKeys(data)) { cb('empty'); return; }
            try { i.addResourceBundle(lng, ns, data); } catch (e) { cb('error'); return; }
            cb(i.hasResourceBundle(lng, ns) ? 'ok' : 'error');
         },
         error: function (xhr, status) {
            if (!alive()) { cb('closed'); return; }
            var code = xhr && xhr.status;
            if (code === 404) { cb('missing'); } else if (code === 200 || status === 'parsererror') { cb('invalid'); } else { cb('error'); }
         }
      });
   }

   function repair(i, lng, ns, alive, next, stop) {
      var attempt = 0;
      function once() {
         if (!alive()) { stop(); return; }
         attempt++;
         fetchInto(i, lng, ns, alive, function (r) {
            if (r === 'closed') { stop(); return; }
            if (r === 'ok') { st.refetched.push(ns); next(); return; }
            if (r === 'error' && attempt <= RETRIES) { setTimeout(once, RETRY_GAP_MS); return; }
            (r === 'empty' ? st.empty : r === 'missing' ? st.missing : st.failed).push(ns + (r === 'invalid' ? ':invalid' : ''));
            next();
         });
      }
      once();
   }

   // One hold per page. It is alive while the page gate still holds readiness (isOpen) and the page has not unloaded;
   // every write, new request, retry and continuation checks that first, so a late answer after the deadline or
   // after F5 changes nothing (the stock loadNamespace callback still stores what the library fetched, as stock does).
   var pageGen = 1;
   try { window.addEventListener('unload', function () { pageGen++; }); } catch (e) { }
   function hold(done, isOpen) {
      var i = i18nApi();
      var open = typeof isOpen === 'function' ? isOpen : function () { return true; };
      var gen = pageGen;
      var stopped = false;
      function alive() { return !stopped && gen === pageGen && open(); }
      function stop() {
         if (stopped) { return; }
         stopped = true;
         st.phase = 'abandoned';
         done();
      }
      st.phase = 'holding';
      function waitReady() {
         if (!alive()) { stop(); return; }
         var modules = null;
         try { modules = App.getModuleData(); } catch (e) { modules = null; }
         if (!i.isInitialized() || !modules) { setTimeout(waitReady, POLL_MS); return; }
         check(modules);
      }
      function check(modules) {
         var lng = i.lng();
         st.lng = lng;
         var list = expectedNamespaces(modules);
         st.expected = list.length;
         var todo = [];
         for (var k = 0; k < list.length; k++) { if (!i.hasResourceBundle(lng, list[k])) { todo.push(list[k]); } }
         var n = 0;
         function next() {
            if (!alive()) { stop(); return; }
            if (n >= todo.length) { finish(); return; }
            var ns = todo[n++];
            var known = i.options.ns && i.options.ns.namespaces;
            if (known && known.indexOf(ns) < 0) {
               // A: never requested on this page; the stock request first
               i.loadNamespace(ns, function () {
                  if (!alive()) { stop(); return; }
                  if (i.hasResourceBundle(lng, ns)) { st.late.push(ns); next(); } else { repair(i, lng, ns, alive, next, stop); }
               });
            } else {
               repair(i, lng, ns, alive, next, stop);   // B: an empty bundle stored after a failed fetch
            }
         }
         next();
      }
      function finish() {
         stopped = true;
         st.phase = 'done';
         // reached only while the hold is alive: the repair landed before readiness
         if ((st.late.length || st.refetched.length) && !st.delivered) {
            st.delivered = 1;
            jslog('[aoc] V764 DELIVERED #1 language loaded before the menu (lng=' + st.lng + ' late=[' + st.late.join(',') +
               '] refetched=[' + st.refetched.join(',') + '])');
         }
         if (st.failed.length) {
            jslog(TAG + ' unrecovered after ' + RETRIES + ' retries: [' + st.failed.join(',') + '] (lng=' + st.lng + ')');
         }
         done();
      }
      waitReady();
   }
   if (!window._aocPageGate || typeof window._aocPageGate.register !== 'function') {
      jslog(TAG + ' SKIPPED (page gate unavailable; stock untouched)');
      return;
   }
   // test-only fault first: the gate installs in registration order, so the guard's hold sees the broken store
   window._aocPageGate.register({
      name: 'locale_fault', gate: 'mods.aoc.locale_guard_test_fault',
      preflight: function () { return i18nApi() ? true : 'i18next api missing'; },
      install: function () {
         var i = i18nApi();
         i.removeResourceBundle(i.lng(), 'aoc');
         jslog('[aoc] V764 TEST FAULT aoc bundle emptied (lng=' + i.lng() + ' has=' + (i.hasResourceBundle(i.lng(), 'aoc') ? 1 : 0) + ')');
      },
      uninstall: function () { }
   });
   var reg = window._aocPageGate.register({
      name: 'locale_guard', gate: 'mods.aoc.locale_guard', default_on: true,
      preflight: preflight,
      install: function () { st.phase = 'installed'; },
      uninstall: function () { st.phase = 'uninstalled'; },
      hold: hold,
      skipped: function (why) { st.phase = 'skipped'; jslog(TAG + ' SKIPPED (' + why + '; stock untouched)'); }
   });
   if (!reg.accepted) { jslog(TAG + ' SKIPPED (' + reg.why + '; stock untouched)'); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e5842e51 */
