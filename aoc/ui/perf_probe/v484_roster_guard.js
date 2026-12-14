(window._aocUiEntries = window._aocUiEntries || []).push('v484_roster_guard');
// V-484 (P4): the embark roster screen has no shared intent/in-flight owner across its
// mutations. Two mechanisms were reproduced in the real bridge on 2026-09-12 (roster lane,
// read-only on the user's saved roster / the lane's own disposable rosters):
//   * H1 (14:08, in-page hook): a load request followed by one slot's reroll dice while the
//     load's generation reply is in flight makes the server execute the reroll AFTER
//     generate_citizens_for_reembark on the freshly loaded list, so that slot shows a random
//     citizen while the other four match the saved roster (the C-671 signature). (The 13:17
//     lane was a plain reroll AFTER a completed load -- no race -- and is not evidence.)
//   * G-935 (13:50): roster A selected, then B; A's read-only get_starting_rosters reply
//     arriving after B's dispatches the destructive generation of A: final rows A.
// Source, ACE select_roster.js (SHA C6A32430...):
//   * the load dialog's selectedCb (:208-238) disables nothing while its read-only reply and
//     the destructive generation are in flight, and a stale read-only reply still dispatches;
//   * regenerateCitizens (:133) tests #rerollCitizensText.disabled while _generate_citizens
//     (:322) disables #rerollCitizensButton, so reroll-all is never actually locked;
//   * the per-slot dice/appearance/gender actions (:434/:471/:498) own only their own dice
//     class; Accept (:43-48 -> _embark :353) never waits for anything.
// Fix (default ON since 2026-09-12, G-940 GO; kill switch mods.aoc.v484_fix=false; client-local shell page,
// no server body, no save mutation): ONE owner per roster view holding a whole-roster intent
// generation, a pending read-only count, an in-flight count for whole-roster generations and
// one for per-slot mutations.
//   * load/reembark selection takes the newest intent; every later destructive phase runs only
//     while it is still the newest intent (G-937 #1: the reembark's second phase too): a stale
//     phase neither dispatches nor restores an old crew/option; a final callback applies the
//     server's list unchanged and counts when a newer intent had already been taken;
//   * _generate_citizens (initial/reroll-all) owns its in-flight window the same way;
//   * reroll-all, per-slot reroll/appearance/gender refuse while a whole-roster mutation is
//     pending or in flight; the slot reroll/gender own their in-flight count;
//   * Accept (_embark) refuses while anything is in flight. A mutation that never settles keeps
//     it refused (G-937 #2: a timeout is not a settle); the refusal is reported once after
//     STALL_MS and the shipped Back-to-menu action stays available as the safe exit.
// The three buttons the shipped screen disables during a reroll-all are disabled during a load
// too; only the classes this module added are removed.
// Install: both classes are REOPENED (the idiomatic mixin form; pass-through actions reach the
// shipped body through this._super). The wrappers stay INERT (pure pass-through) until both
// reopens and both proto() applications succeeded (G-937 #4); an install fault leaves them
// inert and reported. Every replaced or wrapped body is pinned by its normalized FNV-1a body
// signature and length (G-937 #3), not by token presence; any drift keeps stock entirely.
// Bounded receipt: one `V484 DELIVERED #1` row the first time a stale discard or a refusal
// changed a real outcome. ES5 for the embedded browser.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH v484_fix';
   var STALL_MS = 15000;
   var counters = { installed: 0, install_state: 'none', intents: 0, stale_readonly_discarded: 0, stale_phase2_discarded: 0,
                    late_finals: 0, refused_slot: 0, refused_reroll_all: 0, refused_accept: 0,
                    inflight_faults: 0, stall_seen: 0, delivered: 0 };
   window._aocV484Guard = counters;
   // true only after both classes were reopened and applied; every wrapper is pass-through before that
   var armed = false;
   var orig = {};

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function receipt(kind, detail) {
      if (counters.delivered > 0) { return; }
      counters.delivered = 1;
      jslog('V484 DELIVERED #1 ' + kind + ' (' + detail + ')');
   }
   // The shipped body of a wrapped action: Ember's this._super inside the reopened method, else the
   // function captured at install (a non-Ember host).
   function viaSuper(self, args, fallback) {
      if (typeof self._super === 'function') { return self._super.apply(self, args); }
      return fallback.apply(self, args);
   }
   function dead(view) { return !view || view.isDestroying || view.isDestroyed; }

   // ---- body signatures (normalized source, FNV-1a 32) ----------------------------------
   // Whitespace runs collapse to one space; `function (`/`function name (` and `function(` are one form (the
   // embedded Chromium's Function.prototype.toString may render the keyword spacing differently from the source).
   function normText(s) {
      return String(s).replace(/\s+/g, ' ')
         .replace(/function\s*(\w*)\s*\(/g, function (m, name) { return name ? 'function ' + name + '(' : 'function('; })
         .replace(/^\s+|\s+$/g, '');
   }
   // Ember 1.8.1's superWrapper (ember-1.8.1.js:19243-19254): the ONLY outer wrapper form whose inner body may be
   // read through .wrappedFunction (G-939: a foreign wrapper exposing the genuine body as .wrappedFunction must not
   // be admitted -- unwrapping it would replace the foreign policy).
   var EMBER_SUPERWRAPPER = { fnv: 'ee49ae14', len: 308 };
   function isEmberSuperWrapper(fn) {
      var outer = normText(fn);
      return outer.length === EMBER_SUPERWRAPPER.len && fnv1a(outer) === EMBER_SUPERWRAPPER.fnv;
   }
   // The body to pin: the function itself, or -- only through a recognised Ember superWrapper -- its inner body.
   // Any other outer form with a wrappedFunction is unknown and is refused (null).
   function normBody(fn) {
      if (typeof fn !== 'function') { return null; }
      if (fn.wrappedFunction) {
         if (typeof fn.wrappedFunction !== 'function' || !isEmberSuperWrapper(fn)) { return null; }
         return normText(fn.wrappedFunction);
      }
      return normText(fn);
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
   // ACE select_roster.js C6A324303291ABCD6390BDCE0FFAA502EB5B7BEC281C7E107F30E8A20BD2CAF6
   // (normalized as above; the 15:03 lane read the live regenerateCitizens with the keyword spacing the source lacks)
   var SIGS = {
      showLoadRosterDialog: { fnv: '02185a0f', len: 972 },
      showReembarkDialog: { fnv: '28f5e022', len: 1398 },
      regenerateCitizens: { fnv: '921ef653', len: 154 },
      _generate_citizens: { fnv: '0221424e', len: 1018 },
      _embark: { fnv: 'b40cfd4e', len: 225 },
      regenerateCitizenStatsAndAppearance: { fnv: '5d6aca7e', len: 973 },
      setGender: { fnv: 'd9ab6cda', len: 574 },
      regenerateCitizenAppearance: { fnv: '93d22670', len: 727 }
   };
   function signatureMatches(name, fn) {
      var body = normBody(fn);
      if (!body) { return false; }
      var want = SIGS[name];
      return body.length === want.len && fnv1a(body) === want.fnv;
   }
   // what the live page actually read, for the SKIPPED row (signature, length, wrapper form, a short head)
   function describeBody(fn) {
      if (typeof fn !== 'function') { return 'unreadable'; }
      if (fn.wrappedFunction && !isEmberSuperWrapper(fn)) {
         var o = normText(fn);
         return 'UNKNOWN OUTER WRAPPER ' + fnv1a(o) + '/' + o.length + ' head="' + o.substring(0, 90) + '" (not Ember 1.8.1 superWrapper ' + EMBER_SUPERWRAPPER.fnv + '/' + EMBER_SUPERWRAPPER.len + '; refused before any mutation)';
      }
      var body = normBody(fn);
      if (!body) { return 'unreadable'; }
      return fnv1a(body) + '/' + body.length + (fn.wrappedFunction ? ' (ember-wrapped)' : ' (plain)') + ' head="' + body.substring(0, 90) + '"';
   }

   // ---- the owner ---------------------------------------------------------------------
   function stateOf(view) {
      if (!view._aocV484) {
         view._aocV484 = { gen: 0, pending: 0, inflight: 0, slot_inflight: 0, since: 0, held: [], stall_logged: false };
      }
      return view._aocV484;
   }
   function touch(st) { st.since = Date.now(); }
   function noteStall(st, what) {
      if (Date.now() - st.since > STALL_MS) {
         counters.stall_seen++;
         if (!st.stall_logged) {
            st.stall_logged = true;
            jslog(TAG + ' a roster mutation has not settled for ' + Math.round((Date.now() - st.since) / 1000) + ' s; ' + what + ' stays refused (a timeout is not a settle); Back to menu is the safe exit');
         }
      }
   }
   // A whole-roster mutation is pending (read-only reply awaited) or in flight.
   function busy(st) { return st.pending > 0 || st.inflight > 0; }
   function anyInflight(st) { return st.pending > 0 || st.inflight > 0 || st.slot_inflight > 0; }
   var BUTTONS = ['#rerollCitizensButton', '#loadCitizensButton', '#saveCitizensButton'];
   function holdButtons(view, st) {
      if (typeof view.$ !== 'function') { return; }
      for (var i = 0; i < BUTTONS.length; i++) {
         var el = null;
         try { el = view.$(BUTTONS[i]); } catch (e) { el = null; }
         if (!el || !el.length || el.hasClass('disabled')) { continue; }
         el.addClass('disabled');
         st.held.push(el);
      }
   }
   function releaseButtons(st) {
      var list = st.held;
      st.held = [];
      for (var i = 0; i < list.length; i++) {
         try { list[i].removeClass('disabled'); } catch (e) {}
      }
   }
   function enterInflight(view, st) {
      st.inflight++;
      touch(st);
      if (st.inflight === 1) { holdButtons(view, st); }
   }
   function leaveInflight(st) {
      if (st.inflight > 0) { st.inflight--; }
      if (st.inflight === 0) { releaseButtons(st); }
   }
   function unfreeze(self) {
      // shipped :218-224 / :159-165: reset existing frozen rows before a load/reembark
      var childViews = self.get('childViews');
      for (var i = 0; i < childViews.length; ++i) {
         var citizenView = childViews[i];
         if (citizenView.get('isFrozen')) {
            citizenView.setFrozen(false);
         }
      }
   }

   // ---- the two dialog callbacks (replicas of :208-238 and :149-192 with the owner) ----
   function loadSelectedCb(self, rosterID) {
      var st = stateOf(self);
      var myGen = ++st.gen;
      counters.intents++;
      st.pending++;
      touch(st);
      radiant.call('stonehearth_ace:get_starting_rosters_command')
         .done(function (e) {
            if (st.pending > 0) { st.pending--; }
            if (dead(self)) { return; }
            if (st.gen !== myGen) {
               counters.stale_readonly_discarded++;
               receipt('stale roster-list reply discarded before dispatch',
                       'the reply for an older Load selection arrived after a newer whole-roster intent; shipped would have generated the older roster over the newer one');
               return;
            }
            var spec = e.result[rosterID];
            if (spec) {
               unfreeze(self);
               enterInflight(self, st);
               radiant.call_obj('stonehearth.game_creation', 'generate_citizens_for_reembark_command', spec)
                  .done(function (e2) {
                     leaveInflight(st);
                     if (dead(self)) { return; }
                     if (st.gen !== myGen) { counters.late_finals++; }
                     var citizenMap = e2.citizens;
                     self._citizensArray = radiant.map_to_array(citizenMap);
                     self.set('citizensArray', self._citizensArray);
                     self._reembarkOptionSelected = false;
                  })
                  .fail(function () { leaveInflight(st); counters.inflight_faults++; });
            }
         })
         .fail(function () { if (st.pending > 0) { st.pending--; } counters.inflight_faults++; });
   }

   function reembarkSelectedCb(self, reembarkSpecId) {
      var st = stateOf(self);
      var myGen = ++st.gen;
      counters.intents++;
      st.pending++;
      touch(st);
      radiant.call('stonehearth:get_reembark_specs_command')
         .done(function (e) {
            if (st.pending > 0) { st.pending--; }
            if (dead(self)) { return; }
            if (st.gen !== myGen) {
               counters.stale_readonly_discarded++;
               receipt('stale reembark-spec reply discarded before dispatch',
                       'the reply for an older crew selection arrived after a newer whole-roster intent');
               return;
            }
            var spec = e.result[reembarkSpecId];
            self._options.reembark_spec = spec;
            unfreeze(self);
            enterInflight(self, st);
            radiant.call_obj('stonehearth.game_creation', 'generate_citizens_command', true)
               .done(function (e2) {
                  if (dead(self)) { leaveInflight(st); return; }
                  var stale = (st.gen !== myGen);
                  if (stale) { counters.late_finals++; }
                  // the server did generate: its list is shown as shipped does
                  self.set('citizensArray', radiant.map_to_array(e2.citizens));
                  if (stale) {
                     // G-937 #1: the second destructive phase runs only while this is still the newest intent;
                     // an old crew is neither dispatched nor restored over the newer roster
                     leaveInflight(st);
                     counters.stale_phase2_discarded++;
                     receipt('stale crew generation discarded before its second phase',
                             'a newer whole-roster intent superseded the crew selection between its two server phases; shipped would have re-applied the old crew over it');
                     return;
                  }
                  // Generate re-embarking ones if we have selected a crew.
                  if (reembarkSpecId) {
                     radiant.call_obj('stonehearth.game_creation', 'generate_citizens_for_reembark_command', spec)
                        .done(function (e3) {
                           leaveInflight(st);
                           if (dead(self)) { return; }
                           if (st.gen !== myGen) { counters.late_finals++; }
                           var citizenMap = e3.citizens;
                           self._citizensArray = radiant.map_to_array(citizenMap);
                           self.set('citizensArray', self._citizensArray);
                           for (var i = 0; i < e3.num_reembarked; ++i) {
                              self.get('childViews')[i].setFrozen(true);
                           }
                           self._reembarkOptionSelected = true;
                        })
                        .fail(function () { leaveInflight(st); counters.inflight_faults++; });
                  } else {
                     leaveInflight(st);
                  }
               })
               .fail(function () { leaveInflight(st); counters.inflight_faults++; });
         })
         .fail(function () { if (st.pending > 0) { st.pending--; } counters.inflight_faults++; });
   }

   function rosterState(entry) {
      var rv = entry && entry.rosterView;
      return rv ? stateOf(rv) : null;
   }
   function refuseSlot(st, what) {
      counters.refused_slot++;
      noteStall(st, what);
      receipt(what + ' refused during a whole-roster mutation',
              'pending=' + st.pending + ' inflight=' + st.inflight + '; shipped let the server apply it to the freshly loaded list (the C-671 one-slot signature)');
   }

   function tryInstall() {
      var RV = (typeof App !== 'undefined') && App.StonehearthSelectRosterView;
      var EV = (typeof App !== 'undefined') && App.StonehearthCitizenRosterEntryView;
      if (!RV || !EV || typeof RV.proto !== 'function' || typeof EV.proto !== 'function' || typeof RV.reopen !== 'function' || typeof EV.reopen !== 'function') { return false; }
      var P = RV.proto();
      var E = EV.proto();
      if (P._aocV484Guard) { return true; }
      var A = P._actions || P.actions;
      var EA = E._actions || E.actions;
      if (!A || !EA) { jslog(TAG + ' SKIPPED (roster action hashes unreadable -- stock kept)'); P._aocV484Guard = 'skipped'; counters.install_state = 'skipped'; return true; }
      if (typeof A.showLoadRosterDialog !== 'function') {
         jslog(TAG + ' SKIPPED (no Load-roster action: not the ACE roster view -- stock kept)');
         P._aocV484Guard = 'skipped';
         counters.install_state = 'skipped';
         return true;
      }
      var bodies = {
         showLoadRosterDialog: A.showLoadRosterDialog,
         showReembarkDialog: A.showReembarkDialog,
         regenerateCitizens: A.regenerateCitizens,
         _generate_citizens: P._generate_citizens,
         _embark: P._embark,
         regenerateCitizenStatsAndAppearance: EA.regenerateCitizenStatsAndAppearance,
         setGender: EA.setGender,
         regenerateCitizenAppearance: EA.regenerateCitizenAppearance
      };
      for (var name in SIGS) {
         if (!SIGS.hasOwnProperty(name)) { continue; }
         if (!signatureMatches(name, bodies[name])) {
            jslog(TAG + ' SKIPPED (' + name + ' body signature differs from the pinned ACE body: read ' + describeBody(bodies[name]) + ', pinned ' + SIGS[name].fnv + '/' + SIGS[name].len + ' -- stock kept, nothing wrapped)');
            P._aocV484Guard = 'skipped';
            counters.install_state = 'skipped';
            return true;
         }
      }
      orig = bodies;

      // -- roster view: whole-roster intents ------------------------------------------
      var rosterMixin = {
         _aocV484Guard: 'reopened',
         actions: {
            showLoadRosterDialog: function () {
               if (!armed) { return viaSuper(this, arguments, orig.showLoadRosterDialog); }
               var self = this;
               if (self._loadRosterView) {
                  self._loadRosterView.destroy();
               }
               self._loadRosterView = App.shellView.addView(App.StonehearthStartingRosterChoiceView, {
                  selectedCb: function (rosterID) { loadSelectedCb(self, rosterID); }
               });
            },
            showReembarkDialog: function () {
               if (!armed) { return viaSuper(this, arguments, orig.showReembarkDialog); }
               var self = this;
               if (self._reembarkChoiceView) {
                  self._reembarkChoiceView.destroy();
               }
               self._reembarkChoiceView = App.shellView.addView(App.StonehearthReembarkChoiceView, {
                  selectedCb: function (reembarkSpecId) { reembarkSelectedCb(self, reembarkSpecId); }
               });
            },
            regenerateCitizens: function () {
               if (!armed) { return viaSuper(this, arguments, orig.regenerateCitizens); }
               var st = stateOf(this);
               if (busy(st)) {
                  counters.refused_reroll_all++;
                  noteStall(st, 'reroll-all');
                  receipt('reroll-all refused during a whole-roster mutation',
                          'pending=' + st.pending + ' inflight=' + st.inflight + '; shipped tests #rerollCitizensText while the button is what gets disabled');
                  return;
               }
               return viaSuper(this, arguments, orig.regenerateCitizens);
            }
         },
         _generate_citizens: function (initialize) {
            if (!armed) { return viaSuper(this, arguments, orig._generate_citizens); }
            var self = this;
            var st = stateOf(self);
            if (!initialize) {
               radiant.call('radiant:play_sound', {'track' : 'stonehearth:sounds:ui:start_menu:reroll'} );
            }
            self.$('#rerollCitizensButton').addClass('disabled');
            self.$('#loadCitizensButton').addClass('disabled');
            self.$('#saveCitizensButton').addClass('disabled');
            var myGen = ++st.gen;
            counters.intents++;
            enterInflight(self, st);
            radiant.call_obj('stonehearth.game_creation', 'generate_citizens_command', initialize, self.citizenLockedOptions)
               .done(function (e) {
                  leaveInflight(st);
                  if (!self.$() || self.isDestroying || self.isDestroyed) {
                     return;
                  }
                  if (st.gen !== myGen) { counters.late_finals++; }
                  if (!initialize) {
                     self._incrementTotalRerolls();
                  }
                  var citizenMap = e.citizens;
                  self.$('#rerollCitizensButton').removeClass('disabled');
                  self.$('#loadCitizensButton').removeClass('disabled');
                  self.$('#saveCitizensButton').removeClass('disabled');
                  // a load/reembark still in flight keeps the buttons held
                  if (st.inflight > 0) { holdButtons(self, st); }
                  self._citizensArray = radiant.map_to_array(citizenMap);
                  self.set('citizensArray', self._citizensArray);
                  if (initialize) {
                     self._reembarkOptionSelected = false;
                  }
                  self._hideLoading();
               })
               .fail(function (e) {
                  leaveInflight(st);
                  counters.inflight_faults++;
                  console.error('generate_citizens failed:', e);
               });
         },
         _embark: function () {
            if (!armed) { return viaSuper(this, arguments, orig._embark); }
            var st = stateOf(this);
            if (anyInflight(st)) {
               counters.refused_accept++;
               noteStall(st, 'Accept');
               receipt('Accept refused while a roster mutation was in flight',
                       'pending=' + st.pending + ' inflight=' + st.inflight + ' slot=' + st.slot_inflight + '; shipped embarked with rows the server was still replacing');
               return;
            }
            return viaSuper(this, arguments, orig._embark);
         }
      };

      // -- entry view: per-slot mutations ----------------------------------------------
      var entryMixin = {
         actions: {
            regenerateCitizenStatsAndAppearance: function () {
               if (!armed) { return viaSuper(this, arguments, orig.regenerateCitizenStatsAndAppearance); }
               var self = this;
               if (self.get('isFrozen')) {
                  return;
               }
               if (self.$('.rerollCitizenDice').hasClass('disabled')) {
                  return;
               }
               var st = rosterState(self);
               if (st && busy(st)) { refuseSlot(st, 'slot reroll'); return; }
               radiant.call('radiant:play_sound', {'track' : 'stonehearth:sounds:ui:start_menu:reroll'} );
               self.$('.rerollCitizenDice').addClass('disabled');
               var lockedOptions = self._getLockedOptions();
               if (st) { st.slot_inflight++; touch(st); }
               var settled = false;
               function settle() { if (!settled) { settled = true; if (st && st.slot_inflight > 0) { st.slot_inflight--; } } }
               radiant.call_obj('stonehearth.game_creation', 'regenerate_citizen_stats_and_appearance_command', self._viewIndex, lockedOptions)
                  .done(function (e) {
                     settle();
                     if (self.isDestroying || self.isDestroyed) {
                        return;
                     }
                     self.set('uri', e.citizen);
                     // if same uri, select row and update view now, since we don't need to wait for model to be updated
                     if (self._citizenObjectId == e.citizen) {
                        self._selectRow();
                        self._updateCitizenView(e.citizen);
                     } else {
                        self.$().addClass('regenerated');
                     }
                     self.$('.rerollCitizenDice').removeClass('disabled');
                     self.rosterView.incrementIndividualRerolls();
                  })
                  .fail(function (e) {
                     settle();
                     counters.inflight_faults++;
                     console.error('regenerate citizen failed:', e);
                  });
            },
            setGender: function (targetGender) {
               if (!armed) { return viaSuper(this, arguments, orig.setGender); }
               var self = this;
               if (self.get('isFrozen')) {
                  return;
               }
               var currentGender = self._getCurrentGender();
               if (currentGender == targetGender) {
                  return;
               }
               var st = rosterState(self);
               if (st && busy(st)) { refuseSlot(st, 'gender change'); return; }
               radiant.call('radiant:play_sound', {'track' : 'stonehearth:sounds:ui:action_click' });
               if (st) { st.slot_inflight++; touch(st); }
               var settled = false;
               function settle() { if (!settled) { settled = true; if (st && st.slot_inflight > 0) { st.slot_inflight--; } } }
               radiant.call_obj('stonehearth.game_creation', 'change_gender_command', self._viewIndex, targetGender)
                  .done(function (e) {
                     settle();
                     self.set('uri', e.citizen);
                     self.$().addClass('regenerated');
                  })
                  .fail(function (e) {
                     settle();
                     counters.inflight_faults++;
                     console.error('change genders command failed:', e);
                  });
               this.notifyPropertyChange('hiddenCustomizations');
            },
            regenerateCitizenAppearance: function () {
               if (!armed) { return viaSuper(this, arguments, orig.regenerateCitizenAppearance); }
               var st = rosterState(this);
               if (st && busy(st)) { refuseSlot(st, 'appearance reroll'); return; }
               return viaSuper(this, arguments, orig.regenerateCitizenAppearance);
            }
         }
      };

      // G-937 #4: both reopens and both applications must succeed before anything is armed; the wrappers are
      // pass-through until then, so a fault half-way leaves the shipped behaviour and is reported once.
      try {
         RV.reopen(rosterMixin);
         EV.reopen(entryMixin);
         RV.proto();
         EV.proto();
      } catch (e) {
         // the prototype marker may be re-set to 'reopened' by a later mixin application; the module state is the truth
         P._aocV484Guard = 'failed';
         counters.install_state = 'failed';
         jslog(TAG + ' SKIPPED (install fault: ' + e + ' -- wrappers left inert, shipped behaviour kept)');
         return true;
      }
      armed = true;
      counters.installed = 1;
      counters.install_state = 'installed';
      jslog(TAG + ' INSTALLED (one intent/in-flight owner per roster view: stale roster/crew replies discarded before every destructive phase; reroll-all, slot reroll/appearance/gender and Accept refuse during a whole-roster mutation; body signatures pinned; kill switch mods.aoc.v484_fix=false)');
      return true;
   }

   $(document).ready(function () {
      function arm() {
         // the roster classes are defined by the shell's own scripts; poll until they exist
         try { if (tryInstall()) { return; } } catch (e0) { jslog(TAG + ' install error: ' + e0); return; }
         var polls = 0;
         var t = setInterval(function () {
            polls++;
            var done = false;
            try { done = tryInstall(); } catch (e) { jslog(TAG + ' install error: ' + e); done = true; }
            if (done || polls >= 90) { clearInterval(t); }
         }, 2000);
      }
      var attempts = 0;
      function query(key, cb) {
         var settled = false;
         (window._aocConfig || radiant).call('radiant:get_config', key)
            .done(function (o) { if (!settled) { settled = true; cb(true, o[key]); } })
            .fail(function () { if (!settled) { settled = true; cb(false); } });
         setTimeout(function () { if (!settled) { settled = true; cb(false); } }, 8000);
      }
      function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) {
            setTimeout(gate, 2000);
            return;
         }
         attempts++;
         query('mods.aoc.patches_enabled', function (ok1, master) {
            if (!ok1) {
               if (attempts < 3) { setTimeout(gate, 1000); return; }
               jslog(TAG + ' SKIPPED (master gate unanswered -- fail-closed)');
               return;
            }
            if (master === false) { jslog(TAG + ' SKIPPED (patches_enabled=false)'); return; }
            query('mods.aoc.v484_fix', function (ok2, val) {
               if (!ok2) {
                  if (attempts < 3) { setTimeout(gate, 1000); return; }
                  jslog(TAG + ' SKIPPED (config reply missing -- fail-closed)');
                  return;
               }
               // default ON since 2026-09-12 (G-940: blue P4, default-GO after the 144-arm suite and the two clean
               // real CEF legs); the kill switch mods.aoc.v484_fix=false keeps stock.
               if (val === false) { jslog(TAG + ' SKIPPED (kill switch mods.aoc.v484_fix=false)'); return; }
               arm();
            });
         });
      }
      gate();
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b6afc6d0 */
