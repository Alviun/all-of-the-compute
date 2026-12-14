--[[
   V-737 (gate v737_fix, default on; kill switch mods.aoc.v737_fix=false; SP only via lib.mp_gate; blue CR-132 from
   Codex G-1219). ACE's FabricateChunk:start_thinking (ai/actions/fabrication/fabricate_chunk_action.lua:14-35)
   registers its chunk filter once per work player key ('fabricate_chunk for <player>') through
   AiService:filter_from_key, which keeps the FIRST closure for a key forever. That closure reads self._work_player_id
   (:31), so the service holds the first builder's action (and through it its last chunk) for the session, and if that
   action's owner changes, the old key's filter starts testing the new owner for every builder of the old player.

   Fix: start_thinking (pinned span and body hash) is replaced by a replica of :15-34 whose filter closure captures the
   work player id as a local value instead of reading it from self. The key, namespace, predicate, the fields set on
   self and the item finder start are stock's; filters already cached before the install are not replaced.
]]

local MPGate = require 'lib.mp_gate'

local V737 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v737'))
local _installed = false
local _c = { thinks = 0, mp = 0 }
V737.counters = _c

local MODULE = 'stonehearth.ai.actions.fabrication.fabricate_chunk_action'
local SRC = 'ai/actions/fabrication/fabricate_chunk_action.lua'
-- ACE 0.9.6.22 fabricate_chunk_action.lua: span and string.dump body hash (V-630's body_hash form)
local PIN = { 14, 35, 'abdd7483:1238' }

function V737._wrap(orig)
   return function(self, ai, entity, args)
      if MPGate.latched_for('v737_fix') then
         _c.mp = _c.mp + 1
         return orig(self, ai, entity, args)
      end
      _c.thinks = _c.thinks + 1
      -- stock :15-34; the filter captures the player id, not self
      self._revoked = false

      if not self._rejecting then
         self._found_chunks = {}
      end
      self._rejecting = false
      self._chunk = nil
      self._location = ai.CURRENT.location

      local work_player_id = radiant.entities.get_work_player_id(entity)
      self._work_player_id = work_player_id
      local key = string.format('fabricate_chunk for %s', work_player_id)
      self._filter_fn = stonehearth.ai:filter_from_key('stonehearth:fabricate_chunk', key, function(item)
            if item:get_uri() ~= 'stonehearth:build2:entities:chunk' then
               return false
            end

            return radiant.entities.get_player_id(item) == work_player_id
         end)

      self:_start_item_finder(ai, entity, args)
   end
end

local function _install()
   local factory = radiant.mods.require(MODULE)
   assert(type(factory) == 'table', 'FabricateChunk missing')
   local A = rawget(factory, '_base_action') or factory
   assert(type(A) == 'table' and rawget(A, '_aoc_v737') == nil, 'already patched')
   local orig = rawget(A, 'start_thinking')
   assert(type(orig) == 'function', 'start_thinking missing')
   local d = debug.getinfo(orig, 'S')
   local src = tostring(d.source):gsub('\\', '/')
   assert(src:sub(-#SRC) == SRC and d.linedefined == PIN[1] and d.lastlinedefined == PIN[2],
      'start_thinking drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = require('patches.v630_legacylist').body_hash(orig)
   assert(h == PIN[3], 'start_thinking body differs: read ' .. tostring(h or why) .. ' pinned ' .. PIN[3])
   rawset(A, '_aoc_v737', true)
   rawset(A, 'start_thinking', V737._wrap(orig))
end

function V737.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v737_fix', true) == false then
      log:always('PATCH v737_fix SKIPPED (kill switch mods.aoc.v737_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v737_fix SKIPPED (fault: %s)', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v737', _c) end)
   log:always('PATCH v737_fix INSTALLED (the chunk filter keeps only its player id, not the first builder action; MP keeps stock)')
end

return V737
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ea5fdc4f
