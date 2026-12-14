(window._aocUiEntries = window._aocUiEntries || []).push('v677_route_teardown');
// V-677 (P11, blue contract 2026-09-11): Ember 1.8.1's Route#render (ember-1.8.1.min.js as loaded, AMD module
// ember-routing/system/route, helper E) prepends a NEW generateOutletTeardown(parent, outlet) closure to
// route.teardownOutletViews before every connectOutlet into a parent view. disconnectOutlet never retires it; only
// teardownViews (route exit/destroy) runs the list and deletes it. Stock app.js:364-394 keeps one long-lived
// App.ApplicationRoute whose openInOutlet/openModal render every save popup, confirm and settings modal into
// 'application', so each opened modal leaves one more closure for the life of the page.
//
// Fix (gate mods.aoc.v677_fix, default on since its fix/control cells (C720), kill switch mods.aoc.v677_fix=false;
// client-local, no server body, no save state):
//   * App.ApplicationRoute's prototype gets a literal replica of the stock render and the module's own helpers
//     (normalizeOptions x, setupView C, appendView E, teardown generators O/P), bound to the exported core/error/
//     get/set/replace/isNone helpers. The one change is E's registration statement: the parent returned by the
//     original _lookupActiveView call gets ONE route-owned callback per exact parent identity + outlet. A repeated
//     pair prepends that same callback again and then removes its older occurrence, so A,B,A tears down A,B as
//     stock's first occurrences do. connectOutlet runs every time. Unknown callbacks and pre-install debt keep
//     their place and order; nothing is pruned.
//   * Admitted: exactly App.ApplicationRoute (or the container's injected factory of it) with routeName
//     'application', effective render/teardownViews/disconnectOutlet/willDestroy = this module's/stock's,
//     render(name, options) with a plain data-only options object {into: 'application', outlet: <string>,
//     controller?, model?}, a plain own teardownOutletViews array (or none) and no teardown in progress. Anything
//     else runs the captured stock render before any lookup or mutation. A parent whose connectOutlet or
//     disconnectOutlet is not Ember.View's, or a list that changed shape mid-render, gets the literal stock
//     registration.
//   * teardownViews wrapper: marks the teardown active (a reentrant render takes stock), never catches, and retires
//     the route's metadata only after stock actually deleted the list; a throwing callback leaves list and owner
//     for the retry.
// Pins (normalized FNV-1a 32 + length): the whole route module and ember-routing/ext/view module text, Route
// render/teardownViews/disconnectOutlet/willDestroy (willDestroy inside Ember 1.8.1's superWrapper, both builds),
// Ember.View connectOutlet/disconnectOutlet and the four stock ApplicationRoute actions. Drift: SKIPPED, stock kept.
// Bounded receipt: one `V677 DELIVERED #1` row the first time a real (non-cell) render reuses an owned callback where
// stock would have added another one, after connectOutlet returned. Cell traffic (window._aocV677.cell_active) is
// booked as cell_prevented and never emits it. ES5.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH v677_fix';
   var SLOT = '_aocV677';
   var TOKEN = {};
   var MAX_FAULT_ROWS = 3;
   var counters = { install_state: 'none', installed: 0, renders: 0, admitted: 0, stock_disarmed: 0, stock_args: 0,
                    stock_route: 0, stock_tearing: 0, stock_list: 0, stock_slot: 0, foreign_parent: 0, foreign_list: 0,
                    epochs: 0, owned_new: 0, reattached: 0, remove_faults: 0, prevented: 0, cell_prevented: 0,
                    teardowns: 0, teardown_throws: 0, retired: 0, delivered: 0 };
   var api = window._aocV677 = { counters: counters, cell_active: false, pins: null, install: null, inspect: null };
   var armed = false;
   var faultRows = 0;
   var CLS = null;
   var AP = null;
   var REPLICA = null;
   var REPLACE = null;
   var ARRAY_REPLACE = null;
   var STOCK_RENDER = null;
   var STOCK_TEARDOWN = null;
   var STOCK_DISCONNECT = null;
   var STOCK_WILLDESTROY = null;
   var VIEW_CONNECT = null;
   var VIEW_DISCONNECT = null;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }
   function hasOwn(o, k) { return Object.prototype.hasOwnProperty.call(o, k); }
   function fault(msg) {
      if (faultRows < MAX_FAULT_ROWS) { faultRows++; jslog(TAG + ' ' + msg); }
   }

   // ---- full-body guard (the v684 form: normalized text, FNV-1a 32 + length) ------------------------------------------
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
   // Ember 1.8.1's superWrapper in both shipped forms (ember-1.8.1.min.js as loaded: 67af46d8/196; ember-1.8.1.js:
   // ee49ae14/308). A wrappedFunction marker alone is never admission.
   var EMBER_SUPERWRAPPERS = [
      { fnv: '67af46d8', len: 196 },
      { fnv: 'ee49ae14', len: 308 }
   ];
   function isEmberSuperWrapper(fn) {
      var outer = normText(fn);
      for (var i = 0; i < EMBER_SUPERWRAPPERS.length; i++) {
         var w = EMBER_SUPERWRAPPERS[i];
         if (outer.length === w.len && fnv1a(outer) === w.fnv) { return true; }
      }
      return false;
   }
   function normBody(fn) {
      if (typeof fn !== 'function') { return null; }
      if (fn.wrappedFunction) {
         if (typeof fn.wrappedFunction !== 'function' || !isEmberSuperWrapper(fn)) { return null; }
         return normText(fn.wrappedFunction);
      }
      return normText(fn);
   }
   function matches(pin, fn) {
      var body = normBody(fn);
      return body !== null && body.length === pin.len && fnv1a(body) === pin.fnv;
   }
   function describeBody(fn) {
      if (typeof fn !== 'function') { return 'unreadable'; }
      if (fn.wrappedFunction && !isEmberSuperWrapper(fn)) {
         var o = normText(fn);
         return 'UNKNOWN OUTER WRAPPER ' + fnv1a(o) + '/' + o.length + ' head="' + o.substring(0, 80) + '"';
      }
      var body = normBody(fn);
      if (body === null) { return 'unreadable'; }
      return fnv1a(body) + '/' + body.length + (fn.wrappedFunction ? ' (ember-wrapped)' : ' (plain)') + ' head="' + body.substring(0, 80) + '"';
   }
   function moduleCallback(entry) {
      return (entry && typeof entry === 'object' && typeof entry.callback === 'function') ? entry.callback : null;
   }

   // ember-1.8.1.min.js C6944C7FA66DDDBC0890A6FD0FD819435A8228233CA03D577AD96AFB14B147FF (387802 bytes) and stock
   // app.js; tools/tests/v677_route_teardown.test.js recomputes every pin from the live objects of that build.
   var PINS = {
      routeModule: { fnv: 'a4654752', len: 10693 },      // AMD ember-routing/system/route, whole factory text
      viewExtModule: { fnv: '0586432f', len: 967 },      // AMD ember-routing/ext/view (connect/disconnect coalescing)
      render: { fnv: '8fb2bd4d', len: 767 },
      teardownViews: { fnv: '7c75d4dc', len: 221 },
      disconnectOutlet: { fnv: '5def9686', len: 237 },
      willDestroy: { fnv: '4aa62497', len: 32 },          // inside the superWrapper
      viewConnectOutlet: { fnv: '22dc1300', len: 276 },
      viewDisconnectOutlet: { fnv: '279fe357', len: 145 },
      openInOutlet: { fnv: '792cff6f', len: 169 },        // app.js:366-372
      closeOutlet: { fnv: '42e9932b', len: 122 },         // app.js:373-378
      openModal: { fnv: 'e4e792cd', len: 118 },           // app.js:380-386
      closeModal: { fnv: '573069e4', len: 92 }            // app.js:387-392
   };
   var ROUTE_METHODS = ['render', 'teardownViews', 'disconnectOutlet', 'willDestroy'];
   var ACTIONS = ['openInOutlet', 'closeOutlet', 'openModal', 'closeModal'];

   // ---- the replica: ember-routing/system/route verbatim, except the registration statement inside E -------------------
   // Stock E: `i=P(n,r.outlet);e.teardownOutletViews||(e.teardownOutletViews=[]),R(e.teardownOutletViews,0,0,[i]),
   // n.connectOutlet(r.outlet,t)`; here `i=Q(e,n,r.outlet);n.connectOutlet(r.outlet,t),Z(e,i)`.
   function makeReplica(S, k, V, I, R, M, Q, Z) {
      /*V677:HELPERS:BEGIN*/function y(e){var t=_(e,e.router.router.state.handlerInfos,-1);return t&&t.handler}function _(e,t,r){if(t)for(var n,i=r||0,a=0,s=t.length;s>a;a++)if(n=t[a].handler,n===e)return t[a+i]}function w(e){var t,r=y(e);if(r)return(t=r.lastRenderedTemplate)?t:w(r)}function x(e,t,r,n){n=n||{},n.into=n.into?n.into.replace(/\//g,"."):w(e),n.outlet=n.outlet||"main",n.name=t,n.template=r,n.LOG_VIEW_LOOKUPS=V(e.router,"namespace.LOG_VIEW_LOOKUPS"),S.assert("An outlet ("+n.outlet+") was specified but was not found.","main"===n.outlet||n.into);var i=n.controller,a=n.model;if(i=n.controller?n.controller:n.namePassed?e.container.lookup("controller:"+t)||e.controllerName||e.routeName:e.controllerName||e.container.lookup("controller:"+t),"string"==typeof i){var s=i;if(i=e.container.lookup("controller:"+s),!i)throw new k("You passed `controller: '"+s+"'` into the `render` method, but no such controller could be found.")}return a&&i.set("model",a),n.controller=i,n}function C(e,t,r){if(e)r.LOG_VIEW_LOOKUPS&&S.Logger.info("Rendering "+r.name+" with "+e,{fullName:"view:"+r.name});else{var n=r.into?"view:default":"view:toplevel";e=t.lookup(n),r.LOG_VIEW_LOOKUPS&&S.Logger.info("Rendering "+r.name+" with default view "+e,{fullName:"view:"+r.name})}return V(e,"templateName")||(I(e,"template",r.template),I(e,"_debugTemplateName",r.name)),I(e,"renderedName",r.name),I(e,"controller",r.controller),e}function E(e,t,r){if(r.into){var n=e.router._lookupActiveView(r.into),i=Q(e,n,r.outlet);n.connectOutlet(r.outlet,t),Z(e,i)}else{var a=V(e,"router.namespace.rootElement");e.teardownTopLevelView&&e.teardownTopLevelView(),e.router._connectActiveView(r.name,t),e.teardownTopLevelView=O(t),t.appendTo(a)}}function O(e){return function(){e.destroy()}}function P(e,t){return function(){e.disconnectOutlet(t)}}/*V677:HELPERS:END*/
      var render = /*V677:RENDER:BEGIN*/function(e,t){S.assert("The name in the given arguments is undefined",arguments.length>0?!M(arguments[0]):!0);var r="string"==typeof e&&!!e;"object"!=typeof e||t||(t=e,e=this.routeName),t=t||{},t.namePassed=r;var n;e?(e=e.replace(/\//g,"."),n=e):(e=this.routeName,n=this.templateName||e);var i=t.view||r&&e||this.viewName||e,a=this.container,s=a.lookup("view:"+i),o=s?s.get("template"):null;return o||(o=a.lookup("template:"+n)),s||o?(t=x(this,e,o,t),s=C(s,a,t),"main"===t.outlet&&(this.lastRenderedTemplate=e),void E(this,s,t)):(S.assert('Could not find "'+e+'" template or view.',S.isEmpty(arguments[0])),void(V(this.router,"namespace.LOG_VIEW_LOOKUPS")&&S.Logger.info('Could not find "'+e+'" template or view. Nothing will be rendered',{fullName:"template:"+e})))}/*V677:RENDER:END*/;
      return { render: render, P: P };
   }

   // ---- route-private metadata: an own non-enumerable slot holding { token, list, rows, tearing, epoch } -----------
   function ownSlot(r) {
      if (!r || typeof r !== 'object') { return null; }
      var d = Object.getOwnPropertyDescriptor(r, SLOT);
      return (d && hasOwn(d, 'value') && d.value && d.value.token === TOKEN) ? d.value : null;
   }
   function foreignSlot(r) { return hasOwn(r, SLOT) && !ownSlot(r); }
   function createSlot(r) {
      var st = { token: TOKEN, list: null, rows: [], tearing: 0, epoch: 0 };
      Object.defineProperty(r, SLOT, { value: st, writable: false, enumerable: false, configurable: true });
      return ownSlot(r);
   }

   // ---- admission (no getter, lookup or mutation before the replica runs) --------------------------------------------
   var OPTION_KEYS = { controller: true, into: true, outlet: true, model: true };
   var READ_KEYS = ['view', 'namePassed', 'into', 'outlet', 'controller', 'model', 'name', 'template', 'LOG_VIEW_LOOKUPS'];
   function dataValue(o, k) {
      var d = Object.getOwnPropertyDescriptor(o, k);
      return (d && hasOwn(d, 'value')) ? { value: d.value } : null;
   }
   function plainOptions(t) {
      if (!t || typeof t !== 'object' || Object.getPrototypeOf(t) !== Object.prototype || !Object.isExtensible(t)) { return false; }
      var keys = Object.getOwnPropertyNames(t);
      for (var i = 0; i < keys.length; i++) {
         if (!hasOwn(OPTION_KEYS, keys[i])) { return false; }
         var d = Object.getOwnPropertyDescriptor(t, keys[i]);
         if (!d || !hasOwn(d, 'value') || d.writable !== true) { return false; }
      }
      for (var j = 0; j < READ_KEYS.length; j++) { if (READ_KEYS[j] in Object.prototype) { return false; } }
      var into = dataValue(t, 'into'), outlet = dataValue(t, 'outlet');
      return !!into && into.value === 'application' && !!outlet && typeof outlet.value === 'string' && outlet.value !== '';
   }
   // the class itself, or the container's one-level injected factory of it (router/container/_bucketCache only)
   function exactRoute(r) {
      if (!r || typeof r !== 'object') { return false; }
      var p = Object.getPrototypeOf(r);
      if (p !== AP) {
         if (!p || Object.getPrototypeOf(p) !== AP || !hasOwn(p, 'constructor') || !p.constructor || p.constructor.superclass !== CLS) { return false; }
         for (var i = 0; i < ROUTE_METHODS.length; i++) { if (hasOwn(p, ROUTE_METHODS[i])) { return false; } }
         if (hasOwn(p, '_actions')) { return false; }
      }
      for (var j = 0; j < ROUTE_METHODS.length; j++) { if (hasOwn(r, ROUTE_METHODS[j])) { return false; } }
      var rn = dataValue(r, 'routeName');
      return !!rn && rn.value === 'application' && r.render === RENDER && r.teardownViews === TEARDOWN &&
             r.disconnectOutlet === STOCK_DISCONNECT && r.willDestroy === STOCK_WILLDESTROY;
   }
   // 'none' (stock creates a new list), 'plain' or 'foreign'
   function listShape(r) {
      if (!('teardownOutletViews' in r)) { return 'none'; }
      var d = Object.getOwnPropertyDescriptor(r, 'teardownOutletViews');
      if (!d || !hasOwn(d, 'value') || d.writable !== true) { return 'foreign'; }
      var l = d.value;
      if (!l) { return 'none'; }
      if (!Array.isArray(l) || Object.getPrototypeOf(l) !== Array.prototype || hasOwn(l, 'replace') ||
          l.replace !== ARRAY_REPLACE || !Object.isExtensible(l)) { return 'foreign'; }
      return 'plain';
   }
   function admit(r, args) {
      if (args.length !== 2 || typeof args[0] !== 'string' || args[0] === '' || !plainOptions(args[1])) { return 'args'; }
      if (!exactRoute(r)) { return 'route'; }
      if (foreignSlot(r)) { return 'slot'; }
      var st = ownSlot(r);
      if (st && st.tearing > 0) { return 'tearing'; }
      if (listShape(r) === 'foreign') { return 'list'; }
      if (!st) {
         if (!Object.isExtensible(r)) { return 'slot'; }
         try { if (!createSlot(r)) { return 'slot'; } } catch (e) { return 'slot'; }
      }
      return null;
   }
   function ownableParent(n) {
      return !!n && typeof n === 'object' && n.connectOutlet === VIEW_CONNECT && n.disconnectOutlet === VIEW_DISCONNECT &&
             !hasOwn(n, 'connectOutlet') && !hasOwn(n, 'disconnectOutlet');
   }

   // ---- Q: the registration (replaces stock's three statements); Z: after connectOutlet returned ----------------------
   function stockRegistration(e, n, o) {
      var i = REPLICA.P(n, o);
      e.teardownOutletViews || (e.teardownOutletViews = []);
      REPLACE(e.teardownOutletViews, 0, 0, [i]);
      return null;
   }
   function register(e, n, o) {
      var st = ownSlot(e);
      if (!st) { return stockRegistration(e, n, o); }
      if (!ownableParent(n)) { counters.foreign_parent++; return stockRegistration(e, n, o); }
      if (listShape(e) === 'foreign') { counters.foreign_list++; return stockRegistration(e, n, o); }
      var list = e.teardownOutletViews || (e.teardownOutletViews = []);
      if (st.list !== list) { st.list = list; st.rows = []; st.epoch++; counters.epochs++; }
      var row = null;
      for (var i = 0; i < st.rows.length; i++) {
         if (st.rows[i].parent === n && st.rows[i].outlet === o) { row = st.rows[i]; break; }
      }
      if (!row) {
         // the owner is recorded before the prepend: a failing prepend leaves it retryable, never a second owner
         row = { parent: n, outlet: o, fn: REPLICA.P(n, o) };
         st.rows.push(row);
         REPLACE(list, 0, 0, [row.fn]);
         counters.owned_new++;
         return null;
      }
      var hit = { row: row, list: list, st: st };
      if (list[0] === row.fn) { return hit; }   // already the most recent registration: nothing to move
      // prepend first, then remove the older occurrence: an unexpected array failure keeps every reference
      REPLACE(list, 0, 0, [row.fn]);
      var at = -1;
      for (var j = 1; j < list.length; j++) { if (list[j] === row.fn) { at = j; break; } }
      if (at < 0) { counters.reattached++; return null; }
      try { REPLACE(list, at, 1, []); }
      catch (err) {
         counters.remove_faults++;
         fault('older owned callback kept after a failed removal (stock-equivalent growth): ' + errText(err));
         return null;
      }
      return hit;
   }
   function connected(e, hit) {
      if (!hit) { return; }
      if (api.cell_active === true) { counters.cell_prevented++; return; }
      counters.prevented++;
      if (counters.delivered > 0) { return; }
      counters.delivered = 1;
      try {
         var n = hit.list.length;
         jslog('[aoc] V677 DELIVERED #1 duplicate route teardown prevented (outlet ' + hit.row.outlet + ' into application: '
            + 'the shipped render would have added teardown callback #' + (n + 1) + ', the list stays at ' + n + '; '
            + hit.st.rows.length + ' owned pair(s), epoch ' + hit.st.epoch + ')');
      } catch (e2) {}
   }

   // ---- the two prototype slots --------------------------------------------------------------------------------------
   var RENDER = function (name, options) {   // stock's arity (2); the body forwards arguments, as stock reads them
      counters.renders++;
      var why = armed ? admit(this, arguments) : 'disarmed';
      if (why !== null) {
         counters['stock_' + why]++;
         return STOCK_RENDER.apply(this, arguments);
      }
      counters.admitted++;
      return REPLICA.render.apply(this, arguments);
   };
   var TEARDOWN = function () {
      var st = armed ? ownSlot(this) : null;
      if (!st) { return STOCK_TEARDOWN.apply(this, arguments); }
      st.tearing++;
      var done = false;
      try {
         var out = STOCK_TEARDOWN.apply(this, arguments);
         done = true;
         return out;
      } finally {
         st.tearing--;
         if (done) {
            counters.teardowns++;
            if (!hasOwn(this, 'teardownOutletViews')) { st.list = null; st.rows = []; counters.retired++; }
         } else {
            counters.teardown_throws++;
         }
      }
   };

   api.render = RENDER;
   api.teardown = TEARDOWN;
   api.pins = {};
   for (var pk in PINS) { if (hasOwn(PINS, pk)) { api.pins[pk] = PINS[pk].fnv + '/' + PINS[pk].len; } }
   // read-only view of one route's metadata for the offline suite and the CEF cell
   api.inspect = function (r) {
      var st = ownSlot(r);
      var l = (r && hasOwn(r, 'teardownOutletViews')) ? r.teardownOutletViews : null;
      var out = { list: Array.isArray(l) ? l.length : -1, owned: st ? st.rows.length : 0, owned_in_list: 0,
                  epoch: st ? st.epoch : 0, tearing: st ? st.tearing : 0, slot: st ? 1 : 0 };
      if (st && Array.isArray(l)) {
         for (var i = 0; i < st.rows.length; i++) { if (l.indexOf(st.rows[i].fn) >= 0) { out.owned_in_list++; } }
      }
      return out;
   };

   // ---- install -----------------------------------------------------------------------------------------------------
   function skip(reason, state) {
      counters.install_state = state || 'skipped';
      jslog(TAG + ' SKIPPED (' + reason + ')');
      return false;
   }
   function install() {
      if (counters.install_state === 'installed') { return skip('already applied on this page', 'installed'); }
      var Em = window.Ember, A = window.App;
      if (!Em || !Em.__loader || !Em.__loader.registry || typeof Em.__loader.require !== 'function') { return skip('Ember.__loader is missing'); }
      if (!A || typeof A.ApplicationRoute !== 'function' || typeof A.ApplicationRoute.proto !== 'function') { return skip('App.ApplicationRoute is not an Ember class'); }
      if (typeof Em.Route !== 'function' || typeof Em.Route.proto !== 'function' || typeof Em.View !== 'function' || typeof Em.View.proto !== 'function') {
         return skip('Ember.Route / Ember.View missing');
      }
      if (A.ApplicationRoute.superclass !== Em.Route) { return skip('App.ApplicationRoute is not a direct Ember.Route subclass'); }
      var reg = Em.__loader.registry;
      var rm = moduleCallback(reg['ember-routing/system/route']);
      if (!matches(PINS.routeModule, rm)) { return skip('route module text differs (the private helpers are unproven): read ' + describeBody(rm)); }
      var vx = moduleCallback(reg['ember-routing/ext/view']);
      if (!matches(PINS.viewExtModule, vx)) { return skip('ember-routing/ext/view module text differs: read ' + describeBody(vx)); }
      var RP = Em.Route.proto(), P = A.ApplicationRoute.proto(), VP = Em.View.proto();
      if (P.render === RENDER) { return skip('already applied (the prototype carries this render)', 'installed'); }
      for (var i = 0; i < ROUTE_METHODS.length; i++) {
         var m = ROUTE_METHODS[i];
         if (hasOwn(P, m)) { return skip('App.ApplicationRoute overrides ' + m + ': read ' + describeBody(P[m])); }
         if (P[m] !== RP[m]) { return skip('App.ApplicationRoute.' + m + ' is not Ember.Route\'s'); }
         if (!matches(PINS[m], RP[m])) { return skip('Ember.Route.' + m + ' body signature differs: read ' + describeBody(RP[m])); }
      }
      var acts = P._actions;
      if (!acts || typeof acts !== 'object') { return skip('App.ApplicationRoute has no actions table'); }
      for (var a = 0; a < ACTIONS.length; a++) {
         if (!matches(PINS[ACTIONS[a]], acts[ACTIONS[a]])) { return skip('ApplicationRoute action ' + ACTIONS[a] + ' body signature differs: read ' + describeBody(acts[ACTIONS[a]])); }
      }
      if (!matches(PINS.viewConnectOutlet, VP.connectOutlet)) { return skip('Ember.View.connectOutlet body signature differs: read ' + describeBody(VP.connectOutlet)); }
      if (!matches(PINS.viewDisconnectOutlet, VP.disconnectOutlet)) { return skip('Ember.View.disconnectOutlet body signature differs: read ' + describeBody(VP.disconnectOutlet)); }
      var deps;
      try {
         var req = Em.__loader.require;
         deps = { S: req('ember-metal/core')['default'], k: req('ember-metal/error')['default'], V: req('ember-metal/property_get').get,
                  I: req('ember-metal/property_set').set, R: req('ember-metal/enumerable_utils').replace, M: req('ember-metal/is_none').isNone };
      } catch (e) { return skip('framework helpers unreadable: ' + errText(e)); }
      if (deps.S !== Em || typeof deps.k !== 'function' || typeof deps.V !== 'function' || typeof deps.I !== 'function' ||
          typeof deps.R !== 'function' || typeof deps.M !== 'function') { return skip('framework helpers are not the exported functions'); }
      if (!Object.isExtensible(P)) { return skip('the ApplicationRoute prototype is not extensible'); }
      CLS = A.ApplicationRoute; AP = P;
      STOCK_RENDER = RP.render; STOCK_TEARDOWN = RP.teardownViews; STOCK_DISCONNECT = RP.disconnectOutlet; STOCK_WILLDESTROY = RP.willDestroy;
      VIEW_CONNECT = VP.connectOutlet; VIEW_DISCONNECT = VP.disconnectOutlet;
      ARRAY_REPLACE = Array.prototype.replace;
      REPLACE = deps.R;
      REPLICA = makeReplica(deps.S, deps.k, deps.V, deps.I, deps.R, deps.M, register, connected);
      try {
         P.render = RENDER;
         P.teardownViews = TEARDOWN;
         var landed = A.ApplicationRoute.proto();
         if (landed.render !== RENDER || landed.teardownViews !== TEARDOWN) { throw new Error('assignment did not land'); }
      } catch (e2) {
         try { if (hasOwn(P, 'render') && P.render === RENDER) { delete P.render; } } catch (e3) {}
         try { if (hasOwn(P, 'teardownViews') && P.teardownViews === TEARDOWN) { delete P.teardownViews; } } catch (e4) {}
         CLS = AP = REPLICA = null;
         return skip('install fault, prototype restored: ' + errText(e2), 'rolled_back');
      }
      armed = true;
      counters.installed = 1;
      counters.install_state = 'installed';
      jslog(TAG + ' INSTALLED (App.ApplicationRoute render: literal replica of ember-routing/system/route '
         + PINS.routeModule.fnv + '/' + PINS.routeModule.len + ' with one owned outlet teardown per exact parent+outlet, '
         + 'repeat moved to the front, connectOutlet every time, unknown callbacks untouched; teardownViews tracked, '
         + 'never caught; render ' + PINS.render.fnv + '/' + PINS.render.len + ', ext/view ' + PINS.viewExtModule.fnv + '/'
         + PINS.viewExtModule.len + ', four app.js actions pinned; default on since its fix/control cells (C720); '
         + 'kill switch mods.aoc.v677_fix=false)');
      return true;
   }
   api.install = install;   // the offline suite and the CEF cell read it; one install per page

   // ---- gate: master, then the fix flag (default on: only false skips), fail-closed on a missing reply --------------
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
      if (window.Ember && window.App && App.ApplicationRoute) {
         try { install(); } catch (e) { skip('install fault: ' + errText(e)); }
         return;
      }
      if (tries >= 60) { skip('App.ApplicationRoute never became ready'); return; }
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
         query('mods.aoc.v677_fix', function (ok2, val) {
            if (!ok2) {
               if (attempts < 3) { setTimeout(gate, 1000); return; }
               skip('config reply missing -- fail-closed');
               return;
            }
            if (val === false) { skip('kill switch mods.aoc.v677_fix=false'); return; }
            waitReady(0);
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 83089ab9 */
