(window._aocUiEntries = window._aocUiEntries || []).push('wave_census');
// Diagnostic counters for two UI loading paths:
//   The building template list binds every preview before kingdom and tier
//   filtering (template_list.js:20-69,90-140).
//   setSelectedCitizen creates a cache-busted /r/get_portrait URL on every
//   call, triggering a new native staged render (ace citizens.js:227-249).
// Gated on the same diagnostics flag as the subprofiler; a zero stays a
// documented carrier answer, never silence.
(function () {
   'use strict';

   var TAG = '[aoc] WAVECENSUS';
   var C = { v150_lists: 0, v150_hidden: 0, v150_imgs: 0, v150_templates: 0,
             v151_portraits: 0, v151_hidden: 0 };

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   function summary(tag) {
      jslog(TAG + ' ' + tag + ' ' + JSON.stringify(C));
   }

   function install() {
      var ok150 = false;
      try {
         var TL = App.StonehearthBuildingTemplateListView;
         if (TL && TL.reopen) {
            TL.reopen({
               didInsertElement: function () {
                  var self = this;
                  var r = this._super.apply(this, arguments);
                  try {
                     C.v150_lists++;
                     var el = self.$();
                     if (!el || !el.is(':visible')) { C.v150_hidden++; }
                     setTimeout(function () {
                        try {
                           if (self.isDestroyed || self.isDestroying || !self.$()) { return; }
                           C.v150_imgs = Math.max(C.v150_imgs, self.$('img').length);
                           var t = self.get('templates');
                           if (t) {
                              var n = 0;
                              for (var k in t) { if (t.hasOwnProperty(k)) { n++; } }
                              C.v150_templates = Math.max(C.v150_templates, n);
                           }
                           summary('V150');
                        } catch (e4) {}
                     }, 5000);
                  } catch (e) {}
                  return r;
               }
            });
            ok150 = true;
         }
      } catch (e) {}

      var ok151 = false;
      try {
         var CV = App.StonehearthCitizensView;
         if (CV && CV.reopen && typeof protoHas(CV, 'setSelectedCitizen') === 'boolean'
               ? protoHas(CV, 'setSelectedCitizen') : true) {
            CV.reopen({
               setSelectedCitizen: function () {
                  try {
                     C.v151_portraits++;
                     var el = this.$();
                     if (!el || !el.is(':visible')) { C.v151_hidden++; }
                  } catch (e) {}
                  return this._super.apply(this, arguments);
               }
            });
            ok151 = true;
         }
      } catch (e) {}

      jslog(TAG + ' INSTALLED v150=' + ok150 + ' v151=' + ok151);
      setInterval(function () { summary('SUMMARY'); }, 60000);
   }

   function protoHas(View, name) {
      try {
         var p = typeof View.proto === 'function' ? View.proto() : View.prototype;
         return typeof p[name] === 'function';
      } catch (e) { return true; }
   }

   var tries = 0;
   function arm() {
      var ready = typeof App !== 'undefined'
         && (App.StonehearthBuildingTemplateListView || App.StonehearthCitizensView);
      if (!ready) {
         tries++;
         if (tries < 60) { setTimeout(arm, 1000); }
         return;
      }
      install();
   }

   $(document).ready(function () {
      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.lua_subprofiler')
         .done(function (o) {
            if (!o || o['mods.aoc.lua_subprofiler'] !== true) { return; }
            arm();
         });
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 4790f0af */
