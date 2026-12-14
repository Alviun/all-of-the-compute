(window._aocUiEntries = window._aocUiEntries || []).push('mercantile_guard');
// Mercantile view guard v3, V-538 (P5; blue contract G-914 2026-09-11; gate mods.aoc.mercantile_guard,
// master mods.aoc.patches_enabled). ACE fills stonehearth_ace._mercantile_data from an asynchronous
// RPC (stonehearth_ace.js:403-407); the mercantile view reads it synchronously in didInsertElement
// (_setupCategories/_setupExclusives, :175-176) and in every merchant trace callback (:397-409),
// where an undefined merchant definition or category throws and stops that merchant's update.
//
// Installation (G-914 shared boundary): this script registers with the page-generation
// coordinator (ui_page_gate.js, first in the manifest). At the held last readiness release --
// before any root/game/shell view and therefore before any mercantile view can exist -- the
// coordinator asks the config, runs this preflight without mutation (the complete normalised
// bodies of every ACE/stock method the wrappers rely on must equal the known text; string
// literals are compared verbatim) and installs the package synchronously. A live view, a drifted
// body, a foreign wrapper or a missed boundary keeps stock untouched (SKIP row). Every view this
// page creates afterwards is owned from birth: nothing is retrofitted onto private callbacks.
//
// Per view (owner state, transient): an epoch; category/exclusive dirty flags that clear only
// after the shipped setup body actually completed; a response cache and stand-in set per merchant
// id; a record token per merchant created BEFORE the trace callback is attached (a removed,
// replaced or dead record makes its callback inert); trace debt for retired traces whose nodes
// did not confirm death. The merchant callback is the shipped :386-419 replica with the metadata
// read bound in one generation (loaded object, merchant id, own-key presence): not ready ->
// stand-in cached for replay; unknown id with loaded data -> terminal placeholder (stock
// throws); known merchant with a missing category -> view-local placeholder. The owned metadata
// fetch arms its deadline BEFORE the RPC, one attempt per token, exactly one terminal per attempt,
// and one budget (MAX_ATTEMPTS) shared by invalid success, reject, throw and silence; after the
// budget the placeholders stay, one row is logged and no DELIVERED is emitted; a later valid
// metadata (ACE's own arrival included) replays without a new budget. Replay repeats BOTH setups
// and the cached merchant responses; a setup throw keeps the view pending under a bounded owned
// retry without refetching valid metadata; the view leaves pending only when all three parts
// succeeded. Trace retirement keeps the view/row record and the exact node graph before the
// public destroy, checks each node's confirmed death (R295 `_dead`) and keeps unconfirmed nodes
// as owned debt with a bounded retry and one logged failure -- never a false release.
// One `DELIVERED #1` row only when a real outcome changed. ES5 for Chromium 55.
(function () {
   'use strict';
   var TAG = '[aoc] PATCH mercantile_guard';
   var PLACEHOLDER = '__aoc_unknown';
   var MAX_ATTEMPTS = 10;
   var RETRY_MS = 2000;
   var FETCH_DEADLINE_MS = 10000;
   var SETUP_RETRY_MS = 1500;
   var MAX_SETUP_RETRIES = 6;
   var MAX_TRACE_RETRIES = 3;
   var KNOWN = {"merc.init":"function(){varself=this;this._super();varself=this;self._activeMerchants={};if(_playerMercantileControllerUri){self.set(\u0027uri\u0027,_playerMercantileControllerUri);}else{self.set(\u0027numMerchants\u0027,\u0027\u0027);radiant.call_obj(\u0027stonehearth_ace.mercantile\u0027,\u0027get_player_controller_command\u0027).done(function(response){_playerMercantileControllerUri=response.controller;self.set(\u0027uri\u0027,_playerMercantileControllerUri);});}}","merc.destroy":"function(){this._destroyMerchantTraces();this._super();}","merc._destroyMerchantTraces":"function(exceptTheseMerchants){varkeptTraces={};vartracesRemoved=false;if(this._merchantTraces){radiant.each(this._merchantTraces,function(id,trace){if(exceptTheseMerchants\u0026\u0026exceptTheseMerchants[id]!=null){keptTraces[id]=trace;}else{trace.destroy();tracesRemoved=true;}});}this._merchantTraces=keptTraces;returntracesRemoved;}","merc.didInsertElement":"function(){varself=this;this._super();this.$().draggable({handle:\u0027.title\u0027});this.$(\u0027#activeTab\u0027).show();vartooltip=$(App.tooltipHelper.createTooltip(i18n.t(\u0027stonehearth_ace:ui.game.mercantile.active.info.num_merchants_title\u0027),i18n.t(\u0027stonehearth_ace:ui.game.mercantile.active.info.num_merchants_description\u0027)));self.$(\u0027#numMerchants\u0027).tooltipster({delay:1000,content:tooltip});self.$(\u0027#merchants\u0027).on(\u0027click\u0027,\u0027.shop\u0027,function(){varmerchantDiv=$(this).parent();if(merchantDiv){varid=merchantDiv.attr(\u0027merchant-id\u0027);varmerchant=id\u0026\u0026self._activeMerchants[id];if(merchant){$(top).trigger(\u0027stonehearth_ace_show_shop\u0027,{entity:merchant.entity});}}});self.$(\u0027#merchants\u0027).on(\u0027click\u0027,\u0027.stallPortrait\u0027,function(){varmerchantDiv=$(this).parent();if(merchantDiv){varid=merchantDiv.attr(\u0027merchant-id\u0027);varmerchant=id\u0026\u0026self._activeMerchants[id];if(merchant){radiant.call(\u0027stonehearth:select_entity\u0027,merchant.stall_entity);radiant.call(\u0027stonehearth:camera_look_at_entity\u0027,merchant.stall_entity);}}});self.$(\u0027#merchants\u0027).on(\u0027click\u0027,\u0027.merchantPortrait\u0027,function(){varmerchantDiv=$(this).parent();if(merchantDiv){varid=merchantDiv.attr(\u0027merchant-id\u0027);varmerchant=id\u0026\u0026self._activeMerchants[id];if(merchant){radiant.call(\u0027stonehearth:select_entity\u0027,merchant.entity);radiant.call(\u0027stonehearth:camera_look_at_entity\u0027,merchant.entity);}}});tooltip=$(App.tooltipHelper.createTooltip(i18n.t(\u0027stonehearth_ace:ui.game.mercantile.preferences.enables_disables_title\u0027),i18n.t(\u0027stonehearth_ace:ui.game.mercantile.preferences.enables_disables_description\u0027)));self.$(\u0027#numPreferences\u0027).tooltipster({delay:1000,content:tooltip});tooltip=$(App.tooltipHelper.createTooltip(i18n.t(\u0027stonehearth_ace:ui.game.mercantile.preferences.category_list_titles.encourage\u0027),i18n.t(\u0027stonehearth_ace:ui.game.mercantile.preferences.category_list_titles.encourage_description\u0027)));self.$(\u0027#encourageListTitle\u0027).tooltipster({content:tooltip});tooltip=$(App.tooltipHelper.createTooltip(i18n.t(\u0027stonehearth_ace:ui.game.mercantile.preferences.category_list_titles.disable\u0027),i18n.t(\u0027stonehearth_ace:ui.game.mercantile.preferences.category_list_titles.disable_description\u0027)));self.$(\u0027#disableListTitle\u0027).tooltipster({content:tooltip});self.$(\u0027#categoriesTable\u0027).on(\u0027click\u0027,\u0027.setting\u0027,function(){varsettingDiv=$(this);varcategoryDiv=settingDiv.parent();if(categoryDiv){varcategory=categoryDiv.attr(\u0027category\u0027);if(settingDiv.find(\u0027:enabled\u0027).length\u003e0){vartype=settingDiv.attr(\u0027setting-type\u0027).toUpperCase();radiant.call_obj(_playerMercantileControllerUri,\u0027set_category_preference_command\u0027,category,App.constants.mercantile.category_preferences[type]);}}});self.$(\u0027#exclusivePreferences\u0027).on(\u0027click\u0027,\u0027.exclusiveStall\u0027,function(){varstallDiv=$(this);if(stallDiv){varid=stallDiv.attr(\u0027stall-id\u0027);varstall=id\u0026\u0026self._exclusiveStalls[id];if(stall){varpreferences=self.get(\u0027model.exclusive_preferences\u0027);radiant.call_obj(_playerMercantileControllerUri,\u0027set_exclusive_preference_command\u0027,id,!(preferences[id]!=false));}}});self._setupCategories();self._setupExclusives();if(self.hideOnCreate){self.hide();}}","merc.willDestroyElement":"function(){varself=this;this.$(\u0027#merchants\u0027).off(\u0027click\u0027,\u0027.shop\u0027);this.$(\u0027#merchants\u0027).off(\u0027click\u0027,\u0027.stall\u0027);this.$(\u0027#merchants\u0027).off(\u0027click\u0027,\u0027.portrait\u0027);this.$(\u0027#mercantile\u0027).find(\u0027.tooltipstered\u0027).tooltipster(\u0027destroy\u0027);this.$(\u0027#exclusivePreferences\u0027).off(\u0027click\u0027,\u0027.exclusiveStall\u0027);App.tooltipHelper.removeDynamicTooltip(self.$(\u0027#merchants.name\u0027));App.tooltipHelper.removeDynamicTooltip(self.$(\u0027#merchants.stall\u0027));App.tooltipHelper.removeDynamicTooltip(self.$(\u0027#merchants.shop\u0027));App.tooltipHelper.removeDynamicTooltip(self.$(\u0027#exclusivePreferences.exclusiveStall\u0027));this._super();}","merc._updateActiveMerchants":"function(){varself=this;App.tooltipHelper.removeDynamicTooltip(self.$(\u0027#merchants.name\u0027));App.tooltipHelper.removeDynamicTooltip(self.$(\u0027#merchants.stall\u0027));varactive_merchants=self.get(\u0027model.active_merchants\u0027);varmerchants=self._activeMerchants;if(!merchants){merchants={};self._activeMerchants=merchants;}vareMerchants=self.get(\u0027merchants\u0027);if(!eMerchants){self.set(\u0027merchants\u0027,radiant.map_to_array(self._activeMerchants));eMerchants=self.get(\u0027merchants\u0027);}self._destroyMerchantTraces(active_merchants);if(active_merchants){varcomponents={\u0027stall\u0027:{\u0027stonehearth:unit_info\u0027:{},\u0027stonehearth_ace:market_stall\u0027:{},}};varremovedMerchants={};radiant.each(merchants,function(id,merchant){removedMerchants[id]=true;});radiant.each(active_merchants,function(id,merchant){deleteremovedMerchants[id];if(self._merchantTraces[id]!=null){}else{varunit_info=merchant[\u0027stonehearth:unit_info\u0027];vardisplay_name=self._getDisplayName(merchant);vardescription=unit_info\u0026\u0026unit_info.description;if(!description){varcatalogData=merchant.uri\u0026\u0026App.catalog.getCatalogData(merchant.uri);description=catalogData\u0026\u0026catalogData.description;}varthisMerchant={id:id,entity:merchant.__self,display_name:display_name,description:i18n.t(description,{self:merchant}),};merchants[id]=thisMerchant;eMerchants.pushObject(thisMerchant);self._updatePortrait(thisMerchant);self._merchantTraces[id]=newStonehearthDataTrace(merchant[\u0027stonehearth_ace:merchant\u0027],components).progress(function(response){if(self.isDestroyed||self.isDestroying){return;}varm=self._activeMerchants[id];if(m){varmerchant_data=response;varstallData=self._getStallData(merchant_data)||{};varchangedStall=stallData.stall_entity!=m.stall_entity;varmerchantData=stonehearth_ace.getMerchantData(merchant_data.merchant);varcategory=self._categoryLookup[merchantData.category];Ember.set(m,\u0027stall_entity\u0027,stallData.stall_entity);Ember.set(m,\u0027stall_uri\u0027,stallData.stall_uri);Ember.set(m,\u0027stall_name\u0027,stallData.stall_name);Ember.set(m,\u0027stall_icon\u0027,stallData.stall_icon);Ember.set(m,\u0027stall_tier\u0027,stallData.stall_tier);Ember.set(m,\u0027has_stall\u0027,stallData.has_stall);Ember.set(m,\u0027is_exclusive\u0027,merchantData.is_exclusive);Ember.set(m,\u0027category\u0027,merchantData.category);Ember.set(m,\u0027category_icon\u0027,category.icon||CATEGORY_PLACEHOLDER_ICON);Ember.set(m,\u0027tier\u0027,merchantData.min_city_tier);if(changedStall){if(stallData.stall_entity){self._updateStallPortrait(m);}self._updateAvailableStalls();}}});}});radiant.each(removedMerchants,function(id,_){eMerchants.removeObject(merchants[id]);deletemerchants[id];});}}","merc._getStallData":"function(merchant_data){varstall=merchant_data\u0026\u0026merchant_data.stall;varstall_name=this._getDisplayName(stall);varstall_uri=stall\u0026\u0026stall.uri;varstallCatalogData=stall_uri\u0026\u0026App.catalog.getCatalogData(stall_uri);varstall_icon=stallCatalogData\u0026\u0026stallCatalogData.icon;varstallData=stall\u0026\u0026stall[\u0027stonehearth_ace:market_stall\u0027];return{stall_entity:stall\u0026\u0026stall.__self,stall_uri:stall_uri,stall_name:stall_name,stall_icon:stall_icon,stall_tier:stallData\u0026\u0026stallData.tier,has_stall:stall_icon!=null,}}","merc._getDisplayName":"function(entity){if(entity){varunit_info=entity[\u0027stonehearth:unit_info\u0027];vardisplay_name=unit_info\u0026\u0026unit_info.display_name;if(!display_name){varcatalogData=entity.uri\u0026\u0026App.catalog.getCatalogData(entity.uri);display_name=catalogData\u0026\u0026catalogData.display_name;}returndisplay_name\u0026\u0026i18n.t(display_name,{self:entity});}}","merc._updatePortrait":"function(merchantData){varself=this;Ember.run.scheduleOnce(\u0027afterRender\u0027,function(){if(!self.$()){return;}varel=self.$(\u0027#merchants\u0027).find(`[merchant-id=\u0027${merchantData.id}\u0027]`);if(el){varportrait=el.find(\u0027.merchantPortrait\u0027);varimg_url=`url(/r/get_portrait/?type=headshot\u0026animation=idle_breathe.json\u0026entity=${merchantData.entity}\u0026cache_buster=${Math.random()})`;portrait.css(\u0027background-image\u0027,img_url);App.tooltipHelper.createDynamicTooltip(portrait,function(){vartitle=merchantData.display_name+`\u003cdiv class=\"tier\"\u003e${i18n.t(\u0027stonehearth_ace:ui.game.mercantile.active.tier\u0027, {tier: merchantData.tier})}\u003c/div\u003e`;vardescription=merchantData.description;return$(App.tooltipHelper.createTooltip(title,description));});varcategoryIcon=el.find(\u0027.categoryIcon\u0027);if(categoryIcon){App.tooltipHelper.createDynamicTooltip(categoryIcon,function(){varcategory=self._categoryLookup[merchantData.category];return$(App.tooltipHelper.createTooltip(null,\u0027\u003cdiv class=\"bold\"\u003e\u0027+i18n.t(category.display_name)+\u0027\u003c/div\u003e\u0027));});}App.tooltipHelper.createDynamicTooltip(el.find(\u0027.shop\u0027),function(){return$(App.tooltipHelper.createTooltip(null,i18n.t(\u0027stonehearth_ace:ui.game.mercantile.active.shop\u0027)));},{delay:500,position:\u0027bottom\u0027});}});}","merc._updateStallPortrait":"function(merchantData){varself=this;Ember.run.scheduleOnce(\u0027afterRender\u0027,function(){if(!self.$()){return;}varel=self.$(\u0027#merchants\u0027).find(`[merchant-id=\u0027${merchantData.id}\u0027]`);if(el){portrait=el.find(\u0027.stallPortrait\u0027);img_url=`url(/r/get_portrait/?type=headshot\u0026animation=idle.json\u0026size=256\u0026entity=${merchantData.stall_entity}\u0026cache_buster=${Math.random()})`;portrait.css(\u0027background-image\u0027,img_url);App.tooltipHelper.createDynamicTooltip(portrait,function(){vartitle=merchantData.display_name+`\u003cdiv class=\"tier\"\u003e${i18n.t(\u0027stonehearth_ace:ui.game.mercantile.active.tier\u0027, {tier: merchantData.tier})}\u003c/div\u003e`;return$(App.tooltipHelper.createTooltip(title,i18n.t(\u0027stonehearth_ace:ui.game.mercantile.active.merchant.working_at_stall\u0027,merchantData)));});}});}","merc._setupCategories":"function(){varself=this;varcategories=[];varcategoryLookup={};radiant.each(stonehearth_ace.getMerchantCategories(),function(category,data){varcopiedData=radiant.shallow_copy(data);copiedData.icon=copiedData.icon||CATEGORY_PLACEHOLDER_ICON;copiedData.display_name=i18n.t(copiedData.display_name);categoryLookup[category]=copiedData;if(!data.hidden){copiedData.description=i18n.t(copiedData.description);copiedData.selling=copiedData.selling\u0026\u0026i18n.t(copiedData.selling);copiedData.buying=copiedData.buying\u0026\u0026i18n.t(copiedData.buying);copiedData.encourageId=copiedData.category+\u0027|encourage\u0027;copiedData.enableId=copiedData.category+\u0027|enable\u0027;copiedData.disableId=copiedData.category+\u0027|disable\u0027;categories.push(copiedData);}});categories.sort(function(a,b){if(a.ordinal!=null\u0026\u0026b.ordinal!=null){returna.ordinal-b.ordinal;}elseif(a.ordinal==null){return1;}elseif(b.ordinal==null){return-1;}});self._categoryLookup=categoryLookup;self.set(\u0027categories\u0027,categories);self._updateCategoryPreferences();self._updateCategoryTooltips();}","merc._setupExclusives":"function(){varself=this;varmerchants=stonehearth_ace.getMerchants();varexclusiveStalls={};radiant.each(merchants,function(id,merchant){if(merchant.is_exclusive){varstallUri=merchant.required_stall;varcatalogData=App.catalog.getCatalogData(stallUri);if(catalogData){varstall=exclusiveStalls[stallUri];if(!stall){stall={merchants:[],display_name:i18n.t(catalogData.display_name),description:i18n.t(catalogData.description),};exclusiveStalls[stallUri]=stall;}stall.merchants.push(merchant);}}});self._exclusiveStalls=exclusiveStalls;}","dt.init":"function(uri,components){if(uri){this._uri=uri;}if(components){this._components=components;}this._radiantTrace=newRadiantTrace();this._deferred=this._radiantTrace.traceUri(this._uri,this._components);}","dt.progress":"function(fn){this._deferred.progress(fn);returnthis;}","dt.destroy":"function(){if(this._radiantTrace){this._radiantTrace.destroy();this._radiantTrace=null;}returnthis;}","rt.destroy":"function(){this._destroyed=true;this._destroyAllTraces();}","rt._destroyAllTraces":"function(){$.each(this._traces,function(i,trace){trace.destroy();});this._top_deferred=null;this._traces={};}","ace.getMerchantCategories":"function(){returnstonehearth_ace._mercantile_data\u0026\u0026stonehearth_ace._mercantile_data.categories;}","ace.getMerchants":"function(){returnstonehearth_ace._mercantile_data\u0026\u0026stonehearth_ace._mercantile_data.merchants;}","ace.getMerchantData":"function(merchantId){returnstonehearth_ace._mercantile_data\u0026\u0026stonehearth_ace._mercantile_data.merchants[merchantId];}"};
   var counters = {
      installed: 0, deferred_categories: 0, deferred_exclusives: 0, setup_faults: 0, setup_retries: 0, standins: 0,
      unknown_ids: 0, missing_categories: 0, attempts: 0, invalid_responses: 0, fetch_failures: 0, fetch_timeouts: 0,
      data_handed: 0, reconciled_views: 0, reconciled_merchants: 0, stale_callbacks: 0, dropped_destroyed: 0,
      gave_up: 0, traces_retired: 0, trace_debt: 0, trace_debt_cleared: 0, trace_debt_rows: 0, delivered: 0, skipped: null, drift: null
   };
   window._aocMercantileGuard = counters;
   var pending = [];        // live views still waiting for any of their three parts
   var attempt = null;      // the one in-flight metadata attempt { token, timer }
   var retryTimer = null;   // the single owned fetch retry handle
   var unknownLogged = {};
   var proto = null;
   var originals = null;

   function jslog(msg) {
      try { console.log(msg); } catch (e) { }
      try { radiant.call('radiant:browser_log', msg); } catch (e2) { }
   }
   // Whitespace and // comments dropped outside string literals; string content preserved.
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
         if (c === '"' || c === "'" || c === '`') { inStr = c; out += c; continue; }
         if (c === '/' && src.charAt(i + 1) === '/') { while (i < src.length && src.charAt(i) !== '\n') { i++; } continue; }
         if (/\s/.test(c)) { continue; }
         out += c;
      }
      return out;
   }
   function bodyOf(fn) { return normalise(fn && (fn.wrappedFunction || fn)); }
   function certify(owner, name, key) {
      var fn = owner && owner[name];
      if (typeof fn !== 'function') { return name + ' missing'; }
      if (bodyOf(fn) !== KNOWN[key]) { return name + ' body drifted'; }
      return null;
   }
   function validResponse(r) {
      return !!(r && typeof r === 'object' && r.merchants && typeof r.merchants === 'object'
         && r.categories && typeof r.categories === 'object');
   }
   function metadata() {
      var d = window.stonehearth_ace && stonehearth_ace._mercantile_data;
      return validResponse(d) ? d : null;
   }
   function hasData() { return metadata() !== null; }
   function isDead(view) { return !view || view.isDestroyed || view.isDestroying; }
   function stateOf(view) {
      if (!view._aocMerc) {
         view._aocMerc = { epoch: 1, responses: {}, standins: {}, records: {}, deferredCategories: false, deferredExclusives: false,
            categoriesReady: false, exclusivesReady: false, setupRetries: 0, setupTimer: null, traceDebt: {}, traceRetries: 0 };
      }
      return view._aocMerc;
   }
   function placeholderIcon() {
      return (typeof window.CATEGORY_PLACEHOLDER_ICON === 'string' && window.CATEGORY_PLACEHOLDER_ICON)
         || '/stonehearth_ace/ui/game/mercantile/images/categoryPlaceholder.png';
   }
   function placeholderEntry(view, key, displayName) {
      var lookup = view._categoryLookup;
      if (!lookup) { lookup = {}; view._categoryLookup = lookup; }
      if (!Object.prototype.hasOwnProperty.call(lookup, key) || !lookup[key]) {
         lookup[key] = { category: key, icon: placeholderIcon(), display_name: displayName || '', description: '', hidden: true };
      }
      return lookup[key];
   }
   function restorePlaceholders(view) {
      var merchants = view._activeMerchants;
      if (!merchants || !view._categoryLookup) { return; }
      radiant.each(merchants, function (id, m) {
         var cat = m && m.category;
         if (cat !== undefined && cat !== null && !Object.prototype.hasOwnProperty.call(view._categoryLookup, cat)) {
            placeholderEntry(view, cat, cat === PLACEHOLDER ? '' : String(cat));
         }
      });
   }
   // One read binds the loaded metadata object, the merchant id and own-key presence.
   function lookupMerchant(merchantId) {
      var d = metadata();
      if (!d) { return { data: null, reason: 'not_ready' }; }
      if (merchantId !== undefined && merchantId !== null && Object.prototype.hasOwnProperty.call(d.merchants, merchantId)) {
         var md = d.merchants[merchantId];
         if (md && typeof md === 'object') { return { data: md, reason: 'ok' }; }
      }
      return { data: null, reason: 'unknown_id' };
   }
   function receipt(kind, detail) {
      if (counters.delivered > 0) { return; }
      counters.delivered = 1;
      jslog(TAG + ' DELIVERED #1 (' + kind + ': ' + detail + ')');
   }
   function inPending(view) { for (var i = 0; i < pending.length; i++) { if (pending[i] === view) { return true; } } return false; }
   function enqueue(view) {
      if (isDead(view)) { return; }
      if (!inPending(view)) { pending.push(view); }
   }
   function queue(view) { enqueue(view); fetchData(); }
   function unqueue(view) {
      for (var i = pending.length - 1; i >= 0; i--) { if (pending[i] === view) { pending.splice(i, 1); } }
      if (pending.length === 0 && retryTimer !== null) { clearTimeout(retryTimer); retryTimer = null; }
   }
   function settled(st) {
      return !st.deferredCategories && !st.deferredExclusives && Object.keys(st.standins).length === 0;
   }

   // ---- setups with dirty flags and a bounded owned retry -----------------------------------------
   function runSetup(view, which) {
      var st = stateOf(view);
      var dirtyKey = which === 'categories' ? 'deferredCategories' : 'deferredExclusives';
      var readyKey = which === 'categories' ? 'categoriesReady' : 'exclusivesReady';
      if (!hasData()) {
         counters[which === 'categories' ? 'deferred_categories' : 'deferred_exclusives']++;
         st[dirtyKey] = true;
         queue(view);
         return undefined;
      }
      st[dirtyKey] = true;   // dirty until the shipped body completed
      var r;
      try {
         r = originals[which === 'categories' ? '_setupCategories' : '_setupExclusives'].call(view);
      } catch (e) {
         counters.setup_faults++;
         jslog(TAG + ' ' + which + ' setup threw (' + e + '); the view stays pending under a bounded retry');
         // never replay synchronously from the throw path: with the metadata present, queue() would
         // re-enter this setup at once and a persistent throw would recurse without bound
         enqueue(view);
         scheduleSetupRetry(view);
         return undefined;
      }
      st[dirtyKey] = false;
      st[readyKey] = true;
      if (which === 'categories') { restorePlaceholders(view); }
      return r;
   }
   function scheduleSetupRetry(view) {
      var st = stateOf(view);
      if (st.setupTimer !== null || isDead(view)) { return; }
      if (st.setupRetries >= MAX_SETUP_RETRIES) { return; }
      st.setupRetries++;
      counters.setup_retries++;
      var epoch = st.epoch;
      st.setupTimer = setTimeout(function () {
         st.setupTimer = null;
         if (isDead(view) || st.epoch !== epoch) { return; }
         replayView(view);
      }, SETUP_RETRY_MS);
   }

   // ---- the merchant trace callback (shipped :386-419 replica, one metadata generation) ----------
   function merchantProgress(self, id, rec, response) {
      if (isDead(self)) { return; }
      var st = stateOf(self);
      if (rec && st.records[id] !== rec) { counters.stale_callbacks++; return; }   // removed, replaced or dead record
      var m = self._activeMerchants && self._activeMerchants[id];
      if (!m) { return; }
      var merchant_data = response;
      var stallData = self._getStallData(merchant_data) || {};
      var changedStall = stallData.stall_entity != m.stall_entity;

      var merchantId = merchant_data && merchant_data.merchant;
      var found = lookupMerchant(merchantId);
      var merchantData = found.data;
      if (!merchantData) {
         counters.standins++;
         merchantData = { category: PLACEHOLDER, is_exclusive: false, min_city_tier: 0 };
         if (found.reason === 'not_ready') {
            st.responses[id] = response;
            st.standins[id] = true;
            queue(self);
         } else {
            delete st.responses[id];
            delete st.standins[id];
            if (!unknownLogged[merchantId]) {
               unknownLogged[merchantId] = true;
               counters.unknown_ids++;
               if (counters.unknown_ids <= 20) {
                  jslog(TAG + ' unknown merchant id ' + merchantId + ' with loaded metadata (placeholder kept; stock throws)');
               }
            }
            receipt('unknown merchant', 'id ' + merchantId + ' rendered with a placeholder category');
         }
      } else if (st.standins[id]) {
         delete st.responses[id];
         delete st.standins[id];
         counters.reconciled_merchants++;
         receipt('reconciled merchant', 'id ' + merchantId + ' category=' + merchantData.category + ' after a placeholder');
      }
      var lookup = self._categoryLookup;
      var cat = merchantData.category;
      var category = (lookup && cat !== undefined && cat !== null && Object.prototype.hasOwnProperty.call(lookup, cat)) ? lookup[cat] : null;
      if (!category) {
         if (found.data && st.categoriesReady) {
            counters.missing_categories++;
            category = placeholderEntry(self, cat, String(cat));
         } else {
            category = placeholderEntry(self, found.data ? cat : PLACEHOLDER, found.data ? String(cat) : '');
         }
      }

      Ember.set(m, 'stall_entity', stallData.stall_entity);
      Ember.set(m, 'stall_uri', stallData.stall_uri);
      Ember.set(m, 'stall_name', stallData.stall_name);
      Ember.set(m, 'stall_icon', stallData.stall_icon);
      Ember.set(m, 'stall_tier', stallData.stall_tier);
      Ember.set(m, 'has_stall', stallData.has_stall);
      Ember.set(m, 'is_exclusive', merchantData.is_exclusive);
      Ember.set(m, 'category', merchantData.category);
      Ember.set(m, 'category_icon', category.icon || placeholderIcon());
      Ember.set(m, 'tier', merchantData.min_city_tier);

      if (changedStall) {
         if (stallData.stall_entity) {
            // don't bother if it was changed to null, since handlebars will remove the element
            self._updateStallPortrait(m);
         }
         self._updateAvailableStalls();
      }
   }

   // ---- trace retirement with confirmed death and owned debt -------------------------------------
   function nodesOf(trace) {
      var rt = trace && trace._radiantTrace;
      var list = [];
      if (rt && rt._traces) { for (var k in rt._traces) { if (Object.prototype.hasOwnProperty.call(rt._traces, k)) { list.push(rt._traces[k]); } } }
      return { rt: rt, nodes: list };
   }
   function nodeDead(node) {
      // R295 nodes carry a confirmed `_dead`; a raw native handle has no such flag and counts as
      // confirmed only when its destroy did not throw (recorded by the caller).
      if (node && typeof node === 'object' && Object.prototype.hasOwnProperty.call(node, '_dead')) { return node._dead === true; }
      return null;
   }
   function retireTrace(view, id, trace) {
      var st = stateOf(view);
      var graph = nodesOf(trace);
      var threw = false;
      try { trace.destroy(); } catch (e) { threw = true; }
      var debt = [];
      for (var i = 0; i < graph.nodes.length; i++) {
         var dead = nodeDead(graph.nodes[i]);
         if (dead === false || (dead === null && threw)) { debt.push(graph.nodes[i]); }
      }
      if (debt.length === 0 && !threw) {
         counters.traces_retired++;
         delete st.traceDebt[id];
         return true;
      }
      counters.trace_debt++;
      st.traceDebt[id] = { trace: trace, rt: graph.rt, nodes: debt, threw: threw };
      if (counters.trace_debt_rows < 5) {
         counters.trace_debt_rows++;
         jslog(TAG + ' trace retirement of merchant ' + id + ' left ' + debt.length + ' unconfirmed node(s)' + (threw ? ' after a throwing destroy' : '') + '; kept as owned debt (bounded retry)');
      }
      return false;
   }
   function retryTraceDebt(view) {
      var st = stateOf(view);
      var ids = Object.keys(st.traceDebt);
      if (ids.length === 0 || st.traceRetries >= MAX_TRACE_RETRIES) { return; }
      st.traceRetries++;
      for (var i = 0; i < ids.length; i++) {
         var d = st.traceDebt[ids[i]];
         var left = [];
         for (var n = 0; n < d.nodes.length; n++) {
            var node = d.nodes[n];
            var ok = true;
            try { if (typeof node.destroy === 'function') { node.destroy(); } } catch (e) { ok = false; }
            var dead = nodeDead(node);
            if (dead === false || (dead === null && !ok)) { left.push(node); }
         }
         if (left.length === 0) { delete st.traceDebt[ids[i]]; counters.trace_debt_cleared++; } else { d.nodes = left; }
      }
   }
   // Replica of _destroyMerchantTraces (:49-65) with owned retirement.
   function destroyMerchantTraces(self, exceptTheseMerchants) {
      var keptTraces = {};
      var tracesRemoved = false;
      if (self._merchantTraces) {
         radiant.each(self._merchantTraces, function (id, trace) {
            if (exceptTheseMerchants && exceptTheseMerchants[id] != null) {
               keptTraces[id] = trace;
            } else {
               retireTrace(self, id, trace);
               tracesRemoved = true;
            }
         });
      }
      self._merchantTraces = keptTraces;
      retryTraceDebt(self);
      return tracesRemoved;
   }

   // Replica of ACE _updateActiveMerchants (:327-429): record tokens before the callback attaches.
   function updateActiveMerchants(self) {
      App.tooltipHelper.removeDynamicTooltip(self.$('#merchants.name'));
      App.tooltipHelper.removeDynamicTooltip(self.$('#merchants.stall'));

      var active_merchants = self.get('model.active_merchants');
      var merchants = self._activeMerchants;
      if (!merchants) {
         merchants = {};
         self._activeMerchants = merchants;
      }
      var eMerchants = self.get('merchants');
      if (!eMerchants) {
         self.set('merchants', radiant.map_to_array(self._activeMerchants));
         eMerchants = self.get('merchants');
      }
      var st = stateOf(self);

      destroyMerchantTraces(self, active_merchants);

      if (active_merchants) {
         var components = {
            'stall': {
               'stonehearth:unit_info': {},
               'stonehearth_ace:market_stall': {}
            }
         };

         var removedMerchants = {};
         radiant.each(merchants, function (id, merchant) {
            removedMerchants[id] = true;
         });
         radiant.each(active_merchants, function (id, merchant) {
            delete removedMerchants[id];
            // the individual merchants need to be traced to track their stall usage
            if (self._merchantTraces[id] != null) {
               return;
            }
            // name information
            var unit_info = merchant['stonehearth:unit_info'];
            var display_name = self._getDisplayName(merchant);
            var description = unit_info && unit_info.description;
            if (!description) {
               var catalogData = merchant.uri && App.catalog.getCatalogData(merchant.uri);
               description = catalogData && catalogData.description;
            }

            var thisMerchant = {
               id: id,
               entity: merchant.__self,
               display_name: display_name,
               description: i18n.t(description, { self: merchant })
            };
            merchants[id] = thisMerchant;
            eMerchants.pushObject(thisMerchant);
            self._updatePortrait(thisMerchant);

            var rec = { id: id, epoch: st.epoch };   // the record exists before the callback can fire
            st.records[id] = rec;
            self._merchantTraces[id] = new StonehearthDataTrace(merchant['stonehearth_ace:merchant'], components)
               .progress(function (response) {
                  merchantProgress(self, id, rec, response);
               });
         });

         // removed merchants must be removed from the list
         radiant.each(removedMerchants, function (id, _) {
            eMerchants.removeObject(merchants[id]);
            delete merchants[id];
            delete st.records[id];
            delete st.responses[id];
            delete st.standins[id];
         });
      }
   }

   // ---- replay: both setups and the cached merchant responses; pending leaves only when settled ----
   function replayView(v) {
      if (isDead(v)) { counters.dropped_destroyed++; unqueue(v); return; }
      var st = stateOf(v);
      if (!hasData()) { return; }
      var changed = 0;
      if (st.deferredCategories) { runSetup(v, 'categories'); if (!st.deferredCategories) { changed++; } }
      if (st.deferredExclusives) { runSetup(v, 'exclusives'); if (!st.deferredExclusives) { changed++; } }
      var ids = Object.keys(st.responses);
      for (var k = 0; k < ids.length; k++) {
         var id = ids[k];
         if (!st.standins[id] || !v._activeMerchants || !v._activeMerchants[id]) {
            delete st.responses[id];
            delete st.standins[id];
            continue;
         }
         try { merchantProgress(v, id, st.records[id], st.responses[id]); } catch (e) { jslog(TAG + ' merchant replay ' + id + ' threw: ' + e); }
         if (!st.standins[id]) { changed++; }
      }
      if (changed > 0) {
         counters.reconciled_views++;
         receipt('reconciled view', changed + ' deferred parts replayed with the loaded metadata');
      }
      if (settled(st)) { unqueue(v); }
   }
   function replay() {
      if (!hasData() || pending.length === 0) { return; }
      var views = pending.slice();
      for (var i = 0; i < views.length; i++) { replayView(views[i]); }
   }

   // ---- the owned metadata fetch: deadline before the RPC, one token, one terminal, one budget -----
   function scheduleRetry(why) {
      if (counters.attempts >= MAX_ATTEMPTS) {
         if (!counters.gave_up) {
            counters.gave_up = 1;
            jslog(TAG + ' gave up after ' + counters.attempts + ' metadata attempts (' + why + '); placeholders are kept, later valid metadata still replays');
         }
         return;
      }
      if (retryTimer !== null || pending.length === 0) { return; }
      retryTimer = setTimeout(function () { retryTimer = null; fetchData(); }, RETRY_MS);
   }
   function fetchData() {
      if (hasData()) { replay(); return; }
      if (attempt !== null || counters.gave_up) { return; }
      if (counters.attempts >= MAX_ATTEMPTS) { scheduleRetry('limit'); return; }
      counters.attempts++;
      var token = { n: counters.attempts, terminal: false, timer: null };
      attempt = token;
      function terminal(kind, why) {
         if (token.terminal) { return; }
         token.terminal = true;
         if (token.timer !== null) { clearTimeout(token.timer); token.timer = null; }
         if (attempt === token) { attempt = null; }
         if (kind === 'ok') { replay(); return; }
         if (kind === 'invalid') { counters.invalid_responses++; if (counters.invalid_responses === 1) { jslog(TAG + ' mercantile data response without merchants/categories (bounded retry)'); } }
         else if (kind === 'timeout') { counters.fetch_timeouts++; }
         else { counters.fetch_failures++; }
         scheduleRetry(why);
      }
      // the deadline is armed BEFORE the bridge call, so a synchronous completion can cancel it
      token.timer = setTimeout(function () { token.timer = null; terminal('timeout', 'no answer within ' + FETCH_DEADLINE_MS + ' ms'); }, FETCH_DEADLINE_MS);
      var d;
      try {
         d = radiant.call_obj('stonehearth_ace.mercantile', 'get_all_mercantile_data_command');
      } catch (e) {
         terminal('throw', 'fetch ' + token.n + ' failed to start: ' + e);
         return;
      }
      if (!d || typeof d.done !== 'function') { terminal('throw', 'no deferred'); return; }
      d.done(function (response) {
         if (token.terminal) { return; }
         if (!hasData()) {
            if (!validResponse(response)) { terminal('invalid', 'invalid response'); return; }
            stonehearth_ace._mercantile_data = response;
            counters.data_handed++;
         }
         terminal('ok');
      }).fail(function () { terminal('fail', 'fetch failed'); });
   }

   // ---- preflight / install / uninstall for the coordinator -----------------------------------------
   function preflight() {
      var App = window.App;
      var cls = App && App.StonehearthAceMerchantileView;
      if (!cls || !cls.proto || !window.stonehearth_ace) { return 'mercantile view class or stonehearth_ace missing'; }
      // the game view exists only after readiness; App.stonehearthClient is created at script load
      if (App.gameView) { return 'live game view at the boundary'; }
      if (window.StonehearthDataTrace == null || window.RadiantTrace == null) { return 'trace classes missing'; }
      if (counters.installed > 0) { return 'already installed'; }
      var p = cls.proto();
      var checks = [
         certify(p, 'init', 'merc.init'), certify(p, 'destroy', 'merc.destroy'), certify(p, '_destroyMerchantTraces', 'merc._destroyMerchantTraces'),
         certify(p, 'didInsertElement', 'merc.didInsertElement'), certify(p, 'willDestroyElement', 'merc.willDestroyElement'),
         certify(p, '_updateActiveMerchants', 'merc._updateActiveMerchants'), certify(p, '_getStallData', 'merc._getStallData'),
         certify(p, '_getDisplayName', 'merc._getDisplayName'), certify(p, '_updatePortrait', 'merc._updatePortrait'),
         certify(p, '_updateStallPortrait', 'merc._updateStallPortrait'), certify(p, '_setupCategories', 'merc._setupCategories'),
         certify(p, '_setupExclusives', 'merc._setupExclusives'),
         certify(stonehearth_ace, 'getMerchantCategories', 'ace.getMerchantCategories'), certify(stonehearth_ace, 'getMerchants', 'ace.getMerchants'),
         certify(stonehearth_ace, 'getMerchantData', 'ace.getMerchantData'),
         certify(StonehearthDataTrace.prototype, 'init', 'dt.init'), certify(StonehearthDataTrace.prototype, 'progress', 'dt.progress'), certify(StonehearthDataTrace.prototype, 'destroy', 'dt.destroy'),
         certify(RadiantTrace.prototype, 'destroy', 'rt.destroy'), certify(RadiantTrace.prototype, '_destroyAllTraces', 'rt._destroyAllTraces')
      ];
      var bad = [];
      for (var i = 0; i < checks.length; i++) { if (checks[i]) { bad.push(checks[i]); } }
      if (bad.length) { counters.skipped = 'body_drift'; counters.drift = bad; return 'drift: ' + bad.join('; '); }
      return true;
   }
   function install() {
      var cls = window.App.StonehearthAceMerchantileView;
      proto = cls.proto();
      originals = { _setupCategories: proto._setupCategories, _setupExclusives: proto._setupExclusives, _updateActiveMerchants: proto._updateActiveMerchants, _destroyMerchantTraces: proto._destroyMerchantTraces, destroy: proto.destroy };
      cls.reopen({
         _setupCategories: function () { return runSetup(this, 'categories'); },
         _setupExclusives: function () { return runSetup(this, 'exclusives'); },
         _destroyMerchantTraces: function (exceptTheseMerchants) { return destroyMerchantTraces(this, exceptTheseMerchants); },
         _updateActiveMerchants: function () {
            if (pending.length > 0 && hasData()) { replay(); }
            return updateActiveMerchants(this);
         }.observes('model.active_merchants'),
         destroy: function () {
            var st = stateOf(this);
            st.epoch++;
            if (st.setupTimer !== null) { clearTimeout(st.setupTimer); st.setupTimer = null; }
            unqueue(this);
            return this._super();
         }
      });
      cls.proto();
      counters.installed = 1;
      // No fetch at the boundary: ACE's own DOM-ready fetch (stonehearth_ace.js:404) is the normal
      // path and the client-init window is the V-446 crash window; the owned fetch starts only when a
      // view actually needs the metadata (a deferred setup or a merchant callback before the data).
      jslog(TAG + ' INSTALLED (fresh-page owner: record tokens, dirty setups with bounded retry, deadline-armed metadata fetch on first need with one budget, confirmed trace retirement; complete bodies certified)');
   }
   function uninstall() {
      // The old owner goes inert first (G-922): the in-flight attempt is retired so its late answer
      // publishes nothing, the deadline and retry timers are cleared, pending views and their setup
      // timers are dropped; only then does the prototype come back.
      if (attempt !== null) {
         attempt.terminal = true;
         if (attempt.timer !== null) { clearTimeout(attempt.timer); attempt.timer = null; }
         attempt = null;
      }
      if (retryTimer !== null) { clearTimeout(retryTimer); retryTimer = null; }
      for (var i = 0; i < pending.length; i++) {
         var st = pending[i] && pending[i]._aocMerc;
         if (st && st.setupTimer !== null) { clearTimeout(st.setupTimer); st.setupTimer = null; }
      }
      pending = [];
      if (!proto || !originals) { return; }
      for (var k in originals) { if (Object.prototype.hasOwnProperty.call(originals, k)) { proto[k] = originals[k]; } }
      counters.installed = 0;
      counters.skipped = 'rolled_back';
   }

   var gate = window._aocPageGate;
   if (!gate || typeof gate.register !== 'function') {
      counters.skipped = 'no_page_gate';
      jslog(TAG + ' SKIPPED (page-generation coordinator missing; stock mercantile view)');
      return;
   }
   // The coordinator's verdict for this fix when it does not install: one PATCH row in the module's own words.
   function skipped(why) {
      if (counters.installed > 0 && why !== 'rolled_back') { return; }
      counters.skipped = why;
      var text = why === 'gate_off' ? 'gate off; mods.aoc.mercantile_guard=true enables' : why;
      jslog(TAG + ' SKIPPED (' + text + '; stock mercantile view for this page)');
   }
   // default ON (delivered since batch121c): an unset key installs, mods.aoc.mercantile_guard=false is the kill switch
   var reg = gate.register({ name: 'mercantile_guard', gate: 'mods.aoc.mercantile_guard', default_on: true, preflight: preflight, install: install, uninstall: uninstall, skipped: skipped });
   if (!reg.accepted) {
      counters.skipped = 'gate_refused:' + reg.why;
      jslog(TAG + ' SKIPPED (' + reg.why + '; stock mercantile view for this page)');
   }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 660ec99d */
