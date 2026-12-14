--[[
   V-140 A remote player's box selection and placement ghost are not rebuilt when the presence data they draw did not
   change (kill switch v140_fix, default on; client, multiplayer; live switch). MP-only by nature: the renderer draws
   other players.
   The presence datastore is marked for every change of any player's camera, cursor, region or ghost (every 500 ms per
   client in ACE's default Limited mode), and PresenceRenderer:_update runs, for every remote player, the cursor, box
   and ghost updates (stock presence_renderer.lua:87-101). The box update (:189-233) destroys the player's selection node
   and builds a new one from region, region_type, tool_type and player_color (and, for the build tool, the UI mode),
   also when none of them changed; the ghost update (:235-265) moves and turns the ghost to the same position and
   rotation again. This wrapper keeps the node when the box's inputs are the ones its last build drew and the node it
   left is still the player's, and leaves out the move/turn when the ghost's uri, entity, position and rotation are
   the ones it last applied. Anything else (first build, a changed field, a missing node, very_limited, where ACE's
   wrapper destroys instead) runs the methods as they are. The cursor (camera-dependent billboarding) is untouched.
]]
local LiveSwitch = require 'lib.live_switch'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v140presence'))
local _installed = false
local _c = { box_calls = 0, box_kept = 0, ghost_calls = 0, ghost_kept = 0, odd = 0, live_off = 0 }
V.counters = _c
local _box = setmetatable({}, { __mode = 'k' })     -- renderer -> player_id -> { sig, node }
local _ghost = setmetatable({}, { __mode = 'k' })   -- renderer -> player_id -> { uri, entity, pos, rot }

-- plain data as text (numbers exact, keys sorted); nil for anything else
local function _dump(v, depth)
   depth = depth or 0
   if depth > 12 then error('deep') end
   local t = type(v)
   if t == 'nil' then return '-' end
   if t == 'number' then return string.format('%.17g', v) end
   if t == 'string' then return 's' .. #v .. ':' .. v end
   if t == 'boolean' then return tostring(v) end
   if t == 'userdata' then
      -- a csg point (the server stores player_color as a Point3): its x, y, z are all the stock draw reads of it
      local x, y, z = v.x, v.y, v.z
      if type(x) ~= 'number' or type(y) ~= 'number' or type(z) ~= 'number' then error('not data') end
      return string.format('P(%.17g,%.17g,%.17g)', x, y, z)
   end
   if t ~= 'table' then error('not data') end
   local keys = {}
   for k in pairs(v) do
      if type(k) ~= 'string' and type(k) ~= 'number' then error('key') end
      keys[#keys + 1] = k
   end
   table.sort(keys, function(a, b)
      if type(a) == type(b) then return a < b end
      return type(a) == 'number'
   end)
   local parts = {}
   for _, k in ipairs(keys) do parts[#parts + 1] = tostring(k) .. '=' .. _dump(v[k], depth + 1) end
   return '{' .. table.concat(parts, ',') .. '}'
end
V._dump = _dump

local function _limit(self)
   local ok, data = pcall(function() return self._datastore:get_data() end)
   return ok and type(data) == 'table' and data.limit_data or nil
end

-- what the stock box update builds from, as text; nil when it cannot be read as plain data
function V._box_sig(self, presence_data)
   local ok, sig = pcall(function()
      local ui = ''
      if presence_data.tool_type == 'build' then ui = tostring(stonehearth.renderer:get_ui_mode()) end
      return table.concat({ _dump(presence_data.region_type), _dump(presence_data.tool_type), _dump(presence_data.player_color),
                            _dump(presence_data.region), ui }, '\n')
   end)
   return ok and sig or nil
end

function V._wrap_box(orig)
   return function(self, player_id, presence_data, ...)
      if not LiveSwitch.on('v140_fix') then
         _c.live_off = _c.live_off + 1
         if _box[self] then _box[self][player_id] = nil end
         return orig(self, player_id, presence_data, ...)
      end
      _c.box_calls = _c.box_calls + 1
      local limit = _limit(self)
      local sig = (limit ~= 'very_limited' and type(presence_data) == 'table') and V._box_sig(self, presence_data) or nil
      local mine = _box[self]
      local last = mine and mine[player_id]
      local pd = self._players and self._players[player_id]
      if sig and last and last.sig == sig and last.node ~= nil and pd and rawequal(pd.box_selection_node, last.node) then
         _c.box_kept = _c.box_kept + 1
         if _c.box_kept == 1 then
            pcall(function() log:always('V140 DELIVERED #1 a remote player\'s unchanged box selection was kept') end)
         end
         return
      end
      if not sig then _c.odd = _c.odd + 1 end
      local r = orig(self, player_id, presence_data, ...)
      pd = self._players and self._players[player_id]
      if not mine then mine = {}; _box[self] = mine end
      mine[player_id] = (sig and pd and pd.box_selection_node) and { sig = sig, node = pd.box_selection_node } or nil
      return r
   end
end

function V._wrap_ghost(orig)
   return function(self, player_id, presence_data, ...)
      if not LiveSwitch.on('v140_fix') then
         _c.live_off = _c.live_off + 1
         if _ghost[self] then _ghost[self][player_id] = nil end
         return orig(self, player_id, presence_data, ...)
      end
      _c.ghost_calls = _c.ghost_calls + 1
      local limit = _limit(self)
      local mine = _ghost[self]
      local last = mine and mine[player_id]
      local pd = self._players and self._players[player_id]
      local ok, key = pcall(function()
         return _dump(presence_data.ghost_uri) .. '|' .. _dump(presence_data.ghost_variant) .. '|' .. _dump(presence_data.ghost_position) .. '|' .. _dump(presence_data.ghost_rotation)
      end)
      if limit ~= 'very_limited' and ok and last and last.key == key and pd and pd.ghost_entity ~= nil
            and rawequal(pd.ghost_entity, last.entity) and pd.ghost_uri == presence_data.ghost_uri and pd.ghost_entity:is_valid() then
         _c.ghost_kept = _c.ghost_kept + 1
         return
      end
      local r = orig(self, player_id, presence_data, ...)
      pd = self._players and self._players[player_id]
      if not mine then mine = {}; _ghost[self] = mine end
      mine[player_id] = (ok and limit ~= 'very_limited' and pd and pd.ghost_entity) and { key = key, entity = pd.ghost_entity } or nil
      return r
   end
end

function V._install(C)
   assert(type(C) == 'table', 'PresenceRenderer missing')
   assert(rawget(C, '_aoc_v140_installed') == nil, 'already patched')
   assert(type(C._update_box_selection_for_player) == 'function' and type(C._update_placement_ghost_for_player) == 'function', 'methods missing')
   rawset(C, '_aoc_v140_installed', true)
   C._update_box_selection_for_player = V._wrap_box(C._update_box_selection_for_player)
   C._update_placement_ghost_for_player = V._wrap_ghost(C._update_placement_ghost_for_player)
end

function V.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('v140_fix', true) == false then
      log:always('PATCH v140_fix SKIPPED (kill switch mods.aoc.v140_fix=false)')
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.require('stonehearth.renderers.presence.presence_renderer')) end)
   if ok then
      pcall(function() require('lib.perf_counters').register('v140', _c) end)
      LiveSwitch.register('v140_fix', true)
   end
   log:always('PATCH v140_fix %s', ok and 'INSTALLED (a remote player\'s unchanged box selection and ghost are not rebuilt)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7ab79cda
