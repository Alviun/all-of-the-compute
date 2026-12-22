--[[
   Error review batch 5 (the 30-day review 2026-12-20): three game errors from the voluntary diagnostics, each ended by a
   narrow guard outside a pinned body with its own kill switch (default on). Each guard passes every other call to the
   body unchanged; a pin that does not match leaves that body alone (SKIPPED with the reason). Server guards take
   MPGate.latched() first; the client guard is client-local. ACE replaces none of these three bodies.

   V-1640 v1640_fix  conversation/conversation_manager.lua:319-332 _pick_animation: a partner whose conversation script
          has no talk animation for the stage (a summoned wolf, ACE's merchant Thoto at the subject stage) stops the
          conversation at the assert on :320 (4d742757, bf7f3dc9); the solo conversation group then starts thinking on a
          finished frame (execution_frame.cpp:879, 8eb32cd2). Without animations the body's own result for the empty
          animation is returned (nil, nil: _trigger_talk skips the talk and the conversation goes on, :283-290),
          without its rng draw.
   V-1643 v1643_fix  building/building_service.lua:422-425 load_building_from_data_command: a multiplayer guest places a
          template read from its own files; one without a header made an empty building first and then failed in
          ACE's/the game's load_template_from_data at template.header (template_utils.lua:642, 76b8f37e). Such a
          template is refused with a readable reason before any building is made.
   V-1644 v1644_fix  client combat_commands/combat_commands_service.lua:369-378 cancel_marker_order: the cancel command
          on a banner that is no longer an entity (gone by the time the command arrives) calls get_player_id on a value
          without that method (client_entities.lua:159, 35aeda09). It does nothing, as the body does for a banner the
          player does not own (:372-374).
]]

local MPGate = require 'lib.mp_gate'

local G = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1640'))

local _installed = {}
local _c = { no_animation = 0, no_header = 0, banner_gone = 0, mp = 0, faults = 0,
             delivered_1640 = 0, delivered_1643 = 0, delivered_1644 = 0 }
G.counters = _c
G._cell_active = false

G.PIN = {
   v1640 = { 'stonehearth/services/server/conversation/conversation_manager.lua', 319, 332, '56e5fe46:845' },
   v1643 = { 'stonehearth/services/server/building/building_service.lua', 422, 425, 'c0738d00:434' },
   v1644 = { 'stonehearth/services/client/combat_commands/combat_commands_service.lua', 369, 378, '3c18f01f:513' },
}

G._deps = {
   body_hash = function(fn) return require('patches.thought_icon_guard').body_hash(fn) end,
   is_entity = function(v) return radiant.util.is_a(v, _radiant.om.Entity) and v:is_valid() end,
}

local function _pinned(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = G._deps.body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end
G._pinned = _pinned

-- one bounded row per fix and session; none while a cell drives the guard
local function _delivered(n, text, ...)
   if G._cell_active or _c['delivered_' .. n] ~= 0 then return end
   _c['delivered_' .. n] = 1
   local args = { ... }
   pcall(function() log:always('V' .. n .. ' DELIVERED #1 ' .. text, unpack(args)) end)
end

local function _mp()
   if MPGate.latched() then
      _c.mp = _c.mp + 1
      return true
   end
   return false
end

local function _slot(C, name, pin)
   assert(type(C) == 'table', 'class missing')
   local fn = rawget(C, name)
   local ok, why = _pinned(fn, pin)
   assert(ok, name .. ' is not the pinned body (' .. tostring(why) .. ')')
   return fn
end

local function _mark(C, key)
   assert(type(C) == 'table', 'class missing')
   assert(rawget(C, key) == nil, 'already patched')
   rawset(C, key, true)
end

local function _uri(e)
   local ok, u = pcall(function() return e:get_uri() end)
   return ok and tostring(u) or '?'
end

------------------------------------------------------------------------------------------------------------ V-1640
function G.wrap_pick_animation(orig)
   return function(self, entity, animations, ...)
      if (animations == nil or (type(animations) == 'table' and #animations == 0)) and not _mp() then
         _c.no_animation = _c.no_animation + 1
         _delivered(1640, '%s had no talk animation for the stage %s; it skipped its talk and the conversation went on instead of an error',
            _uri(entity), tostring(self._current_stage_name))
         return nil, nil   -- the body's result for the empty animation (:324-326)
      end
      return orig(self, entity, animations, ...)
   end
end

function G.install_conversation(C)
   _mark(C, '_aoc_v1640')
   C._pick_animation = G.wrap_pick_animation(_slot(C, '_pick_animation', G.PIN.v1640))
end

------------------------------------------------------------------------------------------------------------ V-1643
G.NO_HEADER = 'the building template has no header'

function G.wrap_load_from_data(orig)
   return function(self, session, response, template_id, offset, rot_point, rotation, template, ...)
      if (type(template) ~= 'table' or type(template.header) ~= 'table') and not _mp() then
         _c.no_header = _c.no_header + 1
         pcall(function() log:warning('template %s from %s refused: %s', tostring(template_id), tostring(session and session.player_id), G.NO_HEADER) end)
         _delivered(1643, 'a building template without a header was refused before a building was made, instead of an error after it')
         response:reject({ error = G.NO_HEADER })
         return
      end
      return orig(self, session, response, template_id, offset, rot_point, rotation, template, ...)
   end
end

function G.install_building_service(C)
   _mark(C, '_aoc_v1643')
   C.load_building_from_data_command = G.wrap_load_from_data(_slot(C, 'load_building_from_data_command', G.PIN.v1643))
end

------------------------------------------------------------------------------------------------------------ V-1644
function G.wrap_cancel_marker(orig)
   return function(self, session, response, banner, ...)
      local ok, live = pcall(G._deps.is_entity, banner)
      if not ok then
         _c.faults = _c.faults + 1
      elseif not live then
         _c.banner_gone = _c.banner_gone + 1
         _delivered(1644, 'cancelling the order of a banner that is no longer an entity (a %s) did nothing instead of an error', type(banner))
         return   -- the body's answer for a banner the player does not own (:372-374)
      end
      return orig(self, session, response, banner, ...)
   end
end

function G.install_combat_commands(C)
   _mark(C, '_aoc_v1644')
   C.cancel_marker_order = G.wrap_cancel_marker(_slot(C, 'cancel_marker_order', G.PIN.v1644))
end

---------------------------------------------------------------------------------------------------------- install
local SERVER_KEYS = { 'v1640_fix', 'v1643_fix' }
local CLIENT_KEYS = { 'v1644_fix' }

local function _one(key, what, fn)
   if radiant.util.get_config(key, true) == false then
      log:always('PATCH %s SKIPPED (kill switch mods.aoc.%s=false)', key, key)
      return
   end
   local ok, err = pcall(fn)
   if ok then
      log:always('PATCH %s INSTALLED (%s)', key, what)
   else
      log:always('PATCH %s SKIPPED err=%s', key, tostring(err))
   end
end

local function _req(path) return radiant.mods.require(path) end

function G.state()
   local s = {}
   for k, v in pairs(_c) do s[k] = v end
   return s
end

function G._reset()
   _installed = {}
   for k in pairs(_c) do _c[k] = 0 end
end

function G.install(ctx)
   if _installed[ctx] or (ctx ~= 'server' and ctx ~= 'client') then return end
   _installed[ctx] = true
   if radiant.util.get_config('patches_enabled', true) == false then
      for _, key in ipairs(ctx == 'server' and SERVER_KEYS or CLIENT_KEYS) do
         log:always('PATCH %s SKIPPED (patches disabled -- baseline mode)', key)
      end
      return
   end
   if ctx == 'client' then
      _one('v1644_fix', 'cancelling the order of a banner that is no longer an entity does nothing instead of an error', function()
         G.install_combat_commands(_req('stonehearth.services.client.combat_commands.combat_commands_service'))
      end)
      return
   end
   _one('v1640_fix', 'a conversation partner without a talk animation for the stage skips its talk instead of an error', function()
      G.install_conversation(_req('stonehearth.services.server.conversation.conversation_manager'))
   end)
   _one('v1643_fix', 'a building template without a header is refused before a building is made', function()
      G.install_building_service(_req('stonehearth.services.server.building.building_service'))
   end)
   pcall(function() require('lib.perf_counters').register('v1640', _c) end)
end

return G
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3bb154b2
