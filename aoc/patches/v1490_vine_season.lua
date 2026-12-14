--[[
   V-1490 A new seasonal vine shows the outgoing season's models until it switches (gate v1490_fix, default on; kill
   switch mods.aoc.v1490_fix=false; server, ACE; MPGate first).

   ACE's VineComponent (components/vine/vine_component.lua) picks a model per face and season at create (:83-116) but
   writes a face's live `model` only in _update_models (:256-263), which _update_season (:265-290) calls only once the
   vine switches: when its own switch point in the transition is not reached yet (it then only remembers `from`), or in
   daytime before the transition ends, post_activate (:142-149) leaves every face without a model and the renderer draws
   nothing until a later transition event switches it (Highland Vine planted during a season change: Codex G-1394/G-1401,
   research/open_evidence_20261201_world.md).

   Fix: after ACE's post_activate, a vine with the seasonal switcher whose every face still has no model gets the models
   it already chose at create for the transition's `from` season, resolved through the same biome map with the wildcard
   fallback as _update_season. The switch point, the remembered season, the listener and every timer stay as they are, so
   the vine switches to the new season exactly when ACE would. Nothing is done when any face has a model, when a season,
   biome entry or a face's model for that season is missing, or for a shape that is not ACE's (pins below). The write is
   the one _update_models makes (render_options.faces[*].model and mark_changed); its readers are the vine renderer and
   AOC's V-1347 client cache, the same as at every season switch. Old saves with blank vines are mended the same way.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1490'))
local _installed = false
local _c = { checked = 0, mended = 0, populated = 0, unresolved = 0, mp = 0, faults = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

local VINE = 'stonehearth_ace/components/vine/vine_component.lua'
V.PINS = {   -- ACE 0.9.6.21b, 22b and 22c (the same bodies)
   post_activate = { VINE, 142, 149, '76aa83a4:589' },
   _update_models = { VINE, 256, 263, 'b40ad7ee:580' },
   _update_season = { VINE, 265, 290, '166c205e:922' },
}

local function _matches(fn, p)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   if src:sub(-#p[1]) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3] and h == p[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

-- the models ACE chose at create for the transition's `from` season, or nil (and why)
function V.from_models(sv, transition, biome_uri)
   local ro = type(sv) == 'table' and sv.render_options
   local switcher = type(ro) == 'table' and ro.seasonal_model_switcher
   local faces = type(ro) == 'table' and ro.faces
   local chosen = type(sv) == 'table' and sv._render_models
   if type(switcher) ~= 'table' or type(faces) ~= 'table' or type(chosen) ~= 'table' then return nil, 'shape' end
   local any = false
   for position in pairs(chosen) do
      local f = faces[position]
      if type(f) ~= 'table' then return nil, 'shape' end
      if f.model ~= nil then return nil, 'populated' end
      any = true
   end
   if not any then return nil, 'shape' end
   if type(transition) ~= 'table' or transition.from == nil then return nil, 'unresolved' end
   local seasons = switcher[biome_uri] or switcher['*']
   local variant = type(seasons) == 'table' and seasons[transition.from]
   if type(variant) ~= 'string' then return nil, 'unresolved' end
   local out = {}
   for position, per in pairs(chosen) do
      local m = type(per) == 'table' and per[variant]
      if m == nil or m == '' then return nil, 'unresolved' end   -- ACE's entries are {model = ...} tables
      out[position] = m
   end
   return out, variant
end

local function _mend(self)
   _c.checked = _c.checked + 1
   local models, why = V.from_models(self._sv, stonehearth.seasons:get_current_transition(),
      stonehearth.world_generation:get_biome_alias())
   if not models then
      if why == 'populated' then _c.populated = _c.populated + 1 else _c.unresolved = _c.unresolved + 1 end
      return
   end
   local faces = self._sv.render_options.faces
   for position, m in pairs(models) do faces[position].model = m end
   self.__saved_variables:mark_changed()
   _c.mended = _c.mended + 1
   if _c.delivered == 0 and not V._cell_active then
      _c.delivered = 1
      pcall(function() log:always('V1490 DELIVERED #1 a seasonal vine without models shows its %s models until it switches (%s)', tostring(why), tostring(self._entity)) end)
   end
end

function V._install(VC)
   assert(type(VC) == 'table', 'VineComponent missing')
   assert(rawget(VC, '_aoc_v1490_installed') == nil, 'already patched')
   for name, p in pairs(V.PINS) do
      local ok, why = _matches(rawget(VC, name), p)
      assert(ok, name .. ' is not the pinned body: ' .. tostring(why))
   end
   local orig = VC.post_activate
   V._original = orig
   rawset(VC, '_aoc_v1490_installed', true)
   VC.post_activate = function(self, ...)
      local r = { orig(self, ...) }
      if MPGate.latched() then
         _c.mp = _c.mp + 1
      elseif not pcall(_mend, self) then
         _c.faults = _c.faults + 1
      end
      return unpack(r)
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1490_fix', true) == false then
      log:always('PATCH v1490_fix SKIPPED (kill switch mods.aoc.v1490_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V._install(radiant.mods.require('stonehearth_ace.components.vine.vine_component'))
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1490', _c) end) end
   log:always('PATCH v1490_fix %s', ok and 'INSTALLED (a seasonal vine left without models shows the outgoing season\'s until it switches)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 925dda58
