--[[
   V-554 (gate v554_fix, default on; kill switch mods.aoc.v554_fix=false; SP only via lib.mp_gate; Alviun 2026-10-29
   approved the gameplay change). The Opinionated trait (stonehearth/data/traits/opinionated/opinionated_trait.lua) is
   meant to keep a citizen's opinions extreme: a strong like or dislike stays, anything else becomes one. post_activate
   (:12-17) registers the colon method `self._get_extreme_sentiment` (:26-37) with SubjectMatter, which calls it with one
   argument (subject_matter_component.lua:341-347): `self` receives the sentiment and `sentiment` is nil, so every
   opinion is redrawn at random, a loved item can become hated, and set_sentiment_transform_fn (:138-146) redraws the
   existing ones each time the trait activates.

   Fix: the class's _get_extreme_sentiment becomes an adapter (pinned span and body hash). Called with one argument (the
   callback form) it runs the original as original(nil, sentiment), so an extreme opinion stays and only a neutral one
   is drawn; called as a method (a table first) it runs the original unchanged. The original never reads self.
   post_activate, destroy and SubjectMatter are untouched.
]]

local MPGate = require 'lib.mp_gate'

local V554 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v554'))
local _installed = false
local _c = { calls = 0, kept = 0, drawn = 0, method = 0, mp = 0, delivered = 0 }
V554.counters = _c
V554._cell_active = false

local CLASS = 'stonehearth.data.traits.opinionated.opinionated_trait'
local SRC = 'data/traits/opinionated/opinionated_trait.lua'
-- stonehearth release-949 opinionated_trait.lua: span and string.dump body hash (V-630's body_hash form)
local PINS = {
   post_activate = { 12, 17, '02bcfd12:343' },          -- registers self._get_extreme_sentiment, looked up on the class
   _get_extreme_sentiment = { 26, 37, 'd81515ff:442' },
}

function V554._wrap(orig, sentiment_const)
   return function(a, b)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(a, b)
      end
      if type(a) == 'table' then
         _c.method = _c.method + 1
         return orig(a, b)
      end
      _c.calls = _c.calls + 1
      local extreme = sentiment_const and (a == sentiment_const.MAX or a == sentiment_const.MIN)
      if extreme then
         _c.kept = _c.kept + 1
         if _c.delivered == 0 and not V554._cell_active then
            _c.delivered = 1
            pcall(function() log:always('V554 DELIVERED #1 an Opinionated citizen kept an extreme opinion instead of redrawing it') end)
         end
      else
         _c.drawn = _c.drawn + 1
      end
      return orig(nil, a)
   end
end

local function _pin(fn, name)
   local p = PINS[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('\\', '/')
   assert(src:sub(-#SRC) == SRC and d.linedefined == p[1] and d.lastlinedefined == p[2],
      name .. ' drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = require('patches.v630_legacylist').body_hash(fn)
   assert(h == p[3], name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. p[3])
end

local function _install()
   local C = radiant.mods.require(CLASS)
   assert(type(C) == 'table', 'OpinionatedTrait missing')
   assert(rawget(C, '_aoc_v554') == nil, 'already patched')
   _pin(rawget(C, 'post_activate'), 'post_activate')
   local orig = rawget(C, '_get_extreme_sentiment')
   _pin(orig, '_get_extreme_sentiment')
   -- the trait's `require 'constants'` is the global stonehearth.constants (data/constants.json: MAX 1, MIN -1)
   local sentiment = stonehearth.constants and stonehearth.constants.sentiment
   assert(type(sentiment) == 'table' and sentiment.MAX ~= nil and sentiment.MIN ~= nil, 'sentiment constants missing')
   rawset(C, '_aoc_v554', true)
   rawset(C, '_get_extreme_sentiment', V554._wrap(orig, sentiment))
end

function V554.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v554_fix', true) == false then
      log:always('PATCH v554_fix SKIPPED (kill switch mods.aoc.v554_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v554_fix SKIPPED (fault: %s)', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v554', _c) end)
   log:always('PATCH v554_fix INSTALLED (Opinionated keeps extreme opinions and draws only neutral ones; MP keeps stock)')
end

return V554
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e89ed869
