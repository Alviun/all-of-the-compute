--[[
   V-488 (gate v488_fix, default ON since G-972's GO after the G-971 fixes; kill switch mods.aoc.v488_fix=false;
   client VM only): the all-hilight, resource-owned guard (G-967, G-970, G-971).

   The HQ pipeline (data/horde/pipelines/forward_postprocess.pipeline.xml :114-129) queues the Selected stage every
   frame: an RGBA clear, DrawSelected and two fullscreen passes. DrawSelected draws every node marked through the
   native hilight/selection flags -- the primary selection outline is itself a hilight request
   (selection_service.lua:268), and hover, heatmaps and ACE's renderers use the same native pair (batch281b: with the
   stage off, a live hover outline vanished). The stage may therefore be off only when nothing at all is marked and
   the pipeline and its resources are proven stock (see v488_guard_core.lua); the stage is enabled BEFORE any call
   that can mark a node (native select, native hilight), and re-evaluated after unmarking. Unknown shape, a failing
   wrap or any uncertainty leaves stock's always-on stage.
]]

local V488 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v488'))
local G = require 'patches.v488_guard_core'

local _installed = false
local _c = { enables = 0, disables = 0, set_calls = 0, api_fail = 0, disarmed = 0, err = 0, recovered = 0, recovery_fail = 0, published = 0 }
V488.counters = _c
V488._armed = false
V488._stage_on = true   -- last CONFIRMED stage state; the pipeline default until the first successful set
-- G-971: an enable that could not be confirmed stays owed after the disarm, until one succeeds (gating stays off)
V488._pending_enable = false
local _recovery = nil     -- owned realtime retry while an enable is owed
local _off_watch = nil    -- owned realtime check of config and MP while the stage is confirmed off

-- V-901 (kill switch mods.aoc.v901_fix=false, default on; Codex G-1241): the page reads the pinned files once per page,
-- so a later generation (ACE reapplies the Mountain Folk UI manifest on every player-service change) left the verdict
-- stale and the stage on for the rest of the page. The current generation is published in one owned client datastore
-- the page traces; the page reads again with a new token for every newer generation and the ordinary guard decides.
local _gen_ds = nil
V488._v901 = false
local function _publish_generation()
   if not (V488._v901 and _gen_ds) then return end
   local gen = G.generation()
   local cur = _gen_ds:get_data()
   if type(cur) ~= 'table' or cur.gen ~= gen then
      _gen_ds:set_data({ gen = gen })
      _c.published = _c.published + 1
   end
end
V488._publish_generation = _publish_generation

V488._deps = {
   set_stage = function(on) return _radiant.renderer.set_pipeline_stage_enabled('Selected', on) end,
}

local function pack(...) return { n = select('#', ...), ... } end

local function _stop_off_watch()
   if _off_watch then
      local w = _off_watch
      _off_watch = nil
      pcall(function() w:destroy() end)
   end
end

-- One attempt to settle an owed enable; true once it is confirmed.
local function _recover()
   if not V488._pending_enable then return true end
   local ok = pcall(V488._deps.set_stage, true)
   if not ok then
      _c.recovery_fail = _c.recovery_fail + 1
      return false
   end
   V488._pending_enable = false
   V488._stage_on = true
   _c.recovered = _c.recovered + 1
   if _recovery then
      local r = _recovery
      _recovery = nil
      pcall(function() r:destroy() end)
   end
   log:always('V488 stage enable confirmed after the disarm (attempt %d); gating stays off', _c.recovery_fail + 1)
   return true
end

local function _arm_recovery()
   if _recovery then return end
   local tries = 0
   local okt, h = pcall(radiant.set_realtime_interval, 'v488 enable recovery', 1000, function()
      tries = tries + 1
      if _recover() or tries < 120 then return end
      -- bounded owned timer; every later select/hilight/unhilight still settles the owed enable
      local r = _recovery
      _recovery = nil
      if r then pcall(function() r:destroy() end) end
      log:always('V488 enable recovery: 120 timed attempts failed; the enable stays owed to every later hook')
   end)
   if okt then _recovery = h end
end

local function _disarm(why)
   if not V488._armed then return end
   V488._armed = false
   _c.disarmed = _c.disarmed + 1
   _stop_off_watch()
   -- the forbidden direction is a missed enable: try now; if that fails too, the enable stays owed (G-971)
   local ok = pcall(V488._deps.set_stage, true)
   if ok then
      V488._stage_on = true
      V488._pending_enable = false
   else
      V488._pending_enable = true
      _arm_recovery()
   end
   log:always('V488 DISARMED: %s; stage enable %s', tostring(why), ok and 'confirmed' or 'NOT confirmed (owed until confirmed)')
end

local function _set_stage(on)
   _c.set_calls = _c.set_calls + 1
   local ok, err = pcall(V488._deps.set_stage, on)
   if ok then
      V488._stage_on = on
      if on then _c.enables = _c.enables + 1 else _c.disables = _c.disables + 1 end
      return true
   end
   _c.api_fail = _c.api_fail + 1
   _disarm('stage write failed: ' .. tostring(err))
   return false
end

-- Before anything can be marked: the stage is on (an owed enable is settled first).
local function _enable_now()
   if V488._pending_enable then _recover(); return end
   if V488._armed and not V488._stage_on then _set_stage(true) end
end
V488._enable_now = _enable_now

-- After something was unmarked, or when certification changes: off only when the guard proves the stage empty.
local _reevaluate

-- While the stage is confirmed off, config and MP are re-read every second: a change turns it on even with no hover.
local function _start_off_watch()
   if _off_watch then return end
   local okt, h = pcall(radiant.set_realtime_interval, 'v488 off-state watch', 1000, function()
      if V488._stage_on or not V488._armed then _stop_off_watch(); return end
      _reevaluate()
   end)
   if okt then _off_watch = h else _disarm('off-state watch unavailable') end
end

_reevaluate = function()
   if V488._pending_enable then _recover() end
   if not V488._armed then return end
   local ok, may = pcall(G.may_disable)
   if not ok then
      _c.err = _c.err + 1
      _disarm('guard fault: ' .. tostring(may))
      return
   end
   if may then
      if V488._stage_on and _set_stage(false) then
         _start_off_watch()
         if _c.disables == 1 and not V488._in_cell then
            log:always('V488 DELIVERED #1 HQ Selected stage off with nothing marked and the stock pipeline certified')
         end
      end
   elseif not V488._stage_on then
      if _set_stage(true) then _stop_off_watch() end
   end
   pcall(_publish_generation)
end
V488._reevaluate = _reevaluate

-- aoc:v488_page_token (client): the page asks BEFORE it reads; aoc:v488_page_verdict brings the reading back with it.
function V488.page_token()
   local token, gen = G.new_request()
   return { token = token, gen = gen }
end

function V488.page_verdict(v)
   v = type(v) == 'table' and v or {}
   G.set_page_verdict(v.files, v.token, tonumber(v.gen))
   _reevaluate()
end

-- aoc:v488_page_generation (client, V-901): the datastore the page traces for newer generations
function V488.page_generation()
   if not V488._v901 then return { tracker = false } end
   if not _gen_ds then
      _gen_ds = _radiant.client.create_datastore()
      _gen_ds:set_data({ gen = G.generation() })
   end
   return { tracker = _gen_ds, gen = G.generation() }
end

local function _install()
   assert(type(_radiant) == 'table' and type(_radiant.renderer) == 'table'
      and type(_radiant.renderer.set_pipeline_stage_enabled) == 'function', 'renderer stage API missing')
   local SS = radiant.mods.require('stonehearth.services.client.selection.selection_service')
   assert(type(SS) == 'table', 'SelectionService missing')
   assert(rawget(SS, '_aoc_v488') == nil, 'already patched')
   assert(type(rawget(SS, 'select_entity')) == 'function', 'select_entity missing')
   local function is_base(fn)
      local d = debug.getinfo(fn, 'S')
      return d.short_src:find('selection_service', 1, true) ~= nil and d.linedefined == 252 and d.lastlinedefined == 280
   end
   -- the stock body in the slot, or under a listed wrapper (core_dani, which calls it first and then tells its server
   -- about the change) in that wrapper's backup field
   local RS = require 'lib.reseat'
   local slot, old, via = RS.resolve(SS, 'select_entity', is_base)
   if not slot then
      local d = debug.getinfo(rawget(SS, 'select_entity'), 'S')
      error('select_entity is not the stock body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-'
         .. tostring(d.lastlinedefined) .. ' (' .. tostring(old) .. ')', 0)
   end
   V488.where = RS.where(slot, via)
   -- the native hilight pair is the second marking channel; a failed wrap refuses the whole install
   G.wrap_native(_enable_now, _reevaluate)
   -- the one native marker outside the ledger: MP presence cursors (presence_renderer.lua :109-152, node:set_selected at
   -- :139, not overridden by ACE's presence patch). The stage goes on BEFORE the node exists and stays on for the session.
   local PR = radiant.mods.require('stonehearth.renderers.presence.presence_renderer')
   assert(type(PR) == 'table' and type(rawget(PR, '_add_cursor_for_player')) == 'function', 'presence cursor marker missing')
   local add_cursor = rawget(PR, '_add_cursor_for_player')
   PR._add_cursor_for_player = function(self, ...)
      pcall(G.note_presence_mark)
      pcall(_enable_now)
      return add_cursor(self, ...)
   end
   V488._PR, V488._PR_old = PR, add_cursor
   -- a manifest applied at runtime changes the resolved resources: a new generation, stage on, re-certify
   local res = _radiant.res
   if type(res) == 'table' and type(res.apply_manifest) == 'function' then
      local apply = res.apply_manifest
      res.apply_manifest = function(...)
         G.bump_generation('apply_manifest')
         _enable_now()
         local r = pack(apply(...))
         pcall(G.certify)
         pcall(_publish_generation)
         return unpack(r, 1, r.n)
      end
   end
   SS._aoc_v488 = true
   SS._aoc_v488_old = old
   V488._armed = true

   SS[slot] = function(self, entity, ...)
      if not V488._armed then
         if V488._pending_enable then _recover() end
         return old(self, entity, ...)
      end
      local will_select = entity ~= nil
      if will_select then
         -- :253-254 normalizes terrain to nil
         local okt, terrain = pcall(function() return entity:get_component('terrain') ~= nil end)
         if okt and terrain then will_select = false end
      end
      if will_select then
         G.set_selected(true)
         _enable_now()
      end
      local r = pack(old(self, entity, ...))
      local ok, err = pcall(function()
         G.set_selected(self._selected ~= nil)
         _reevaluate()
      end)
      if not ok then
         _c.err = _c.err + 1
         _disarm('post-select fault: ' .. tostring(err))
      end
      return unpack(r, 1, r.n)
   end

   RS.note('v488_fix', SS, 'select_entity', rawget(SS, slot))

   -- certification once the world's renderer is up; the page's pipeline verdict completes it
   radiant.events.listen_once(radiant, 'radiant:client:terrain_ready', function()
      pcall(function()
         G.set_selected(stonehearth.selection and stonehearth.selection:get_selected() ~= nil)
         local okc, why = G.certify()
         log:always('V488 certification: %s (%s)', okc and 'resources stock' or 'NOT certified', tostring(why))
         _reevaluate()
      end)
   end)
end

function V488.row(tag)
   return string.format('V488 %s armed=%s stage_on=%s pending_enable=%s live=%d enables=%d disables=%d set_calls=%d api_fail=%d disarmed=%d recovered=%d err=%d hilights=%d unhilights=%d stale=%d uncertain=%d stale_verdicts=%d config_changes=%d presence_marks=%d off_watch=%s',
      tag, tostring(V488._armed), tostring(V488._stage_on), tostring(V488._pending_enable), G.live_count(), _c.enables, _c.disables, _c.set_calls, _c.api_fail,
      _c.disarmed, _c.recovered, _c.err, G.counters.hilights, G.counters.unhilights, G.counters.stale_unhilights, G.counters.uncertain,
      G.counters.stale_verdicts, G.counters.config_changes, G.counters.presence_marks, tostring(_off_watch ~= nil))
end

function V488.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true
   -- default ON (G-972 GO after the G-971 fixes); mods.aoc.v488_fix=false is the kill switch
   if radiant.util.get_config('v488_fix', true) == false then
      log:always('PATCH v488_fix SKIPPED (kill switch mods.aoc.v488_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v488_fix SKIPPED err=%s', tostring(err))
      return
   end
   log:always('PATCH v488_fix INSTALLED (all-hilight guard: HQ Selected stage off only with nothing marked and certified stock resources; G-971: owed enable, token-bound verdict, explicit single player, presence marker owned, config re-read%s)', tostring(V488.where or ''))
   pcall(function() require('lib.perf_counters').register('v488', _c) end)
   if radiant.util.get_config('v901_fix', true) == false then
      log:always('PATCH v901_fix SKIPPED (kill switch mods.aoc.v901_fix=false)')
   else
      V488._v901 = true
      log:always('PATCH v901_fix INSTALLED (a newer guard generation is published to the page, which reads the pinned files again with a new token)')
   end
end

return V488
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f9abc74b
