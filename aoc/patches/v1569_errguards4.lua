--[[
   Three more game and ACE errors from the voluntary diagnostics (error review 2026-12-11, batch 4), each ended by a
   narrow guard outside a pinned body with its own kill switch (default on); server, MPGate first. Every other call
   reaches the body unchanged; a pin that does not match leaves that body alone (SKIPPED with the reason).

   V-1569 v1569_fix  The game master's debug path (game_master.lua:244-310 debug_trigger_campaign_encounter, used by
          mods to call a merchant: swamp_goblins jobs/baby/baby.lua:187 asks for 'firefly_shop_' .. city_tier) takes the
          node's uri out of the arc's node list and creates the Encounter itself. A name the list does not have gives
          no uri (the assert at :294 asserts its own message and never fires), a uri whose file is gone loads nothing
          (node.lua:357-363), and Encounter:create (encounter.lua:16-36) indexes the missing info in _get_script_info
          (:153-155; e8c5050f). The ordinary election skips such a node (arc.lua:357-360). Such an encounter is now
          created as the body creates a node of type 'none' (:21-23): no script, and an info that says so, because the
          arc reads the type again when it starts the node (arc.lua:392); it starts nothing and the arc destroys it at
          once (encounter.lua:113-119). The merchant still does not come; the error is gone.
   V-1570 v1570_fix  components/ownership/ownable_object_component.lua:14-25 activate reads the component's own data
          from the entity's JSON (radiant.entities.get_json, entities.lua:609-621) and indexes it. A saved entity whose
          JSON no longer has the component (a mod's item changed or removed after the save) has none (4329666f), and
          the rest of activate never ran: no change-owner command, no listener for 'stonehearth:undeployed'. Such an
          entity now gets the body's own remaining steps with no ownership type.
   V-1571 v1571_fix  ACE's seasons service (services/server/seasons/seasons_service.lua:285-298 _get_season_data) takes
          a season's terrain palette as the biome's generation data gives it; :274-279 then fills in the missing block
          colours by indexing it, and the client turns every colour into a Color3 (seasons_render_service.lua:27-31).
          A biome whose palette entry is text (lorki_biome; 92405dd0 on the client before ACE filled the colours in)
          stops the service at :276 on the server now, and the ground never follows the seasons. A text palette is now
          read as the path or alias of a palette file when it loads as one; otherwise the season starts from an empty
          palette, which ACE fills with the default block colours.
]]

local MPGate = require 'lib.mp_gate'

local G = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1569'))

local _installed = false
local _c = { encounter_no_info = 0, encounter_packed = 0, ownable_no_json = 0, palette_text = 0, palette_file = 0, mp = 0,
             faults = 0, delivered_1569 = 0, delivered_1570 = 0, delivered_1571 = 0 }
G.counters = _c
G._cell_active = false

local CHANGE_OWNER_COMMAND_URI = 'stonehearth:commands:change_owner'

G.PIN = {
   v1569_create = { 'stonehearth/services/server/game_master/controllers/encounter.lua', 16, 36, '2e7864f4:1056' },
   v1569_node_create = { 'stonehearth/services/server/game_master/controllers/node.lua', 20, 23, '1268a946:204' },
   v1569_node_create_ace = { 'stonehearth_ace/services/server/game_master/controllers/node.lua', 20, 23, '1268a946:204' },
   v1570 = { 'stonehearth/components/ownership/ownable_object_component.lua', 14, 25, '266d6b6e:725' },
   v1571 = { 'stonehearth_ace/services/server/seasons/seasons_service.lua', 285, 298, 'c5ffc2d3:692' },
}

local _jsonpack = nil   -- patches.v1125_jsonpack, looked up once
G._deps = {
   body_hash = function(fn) return require('patches.thought_icon_guard').body_hash(fn) end,
   load_json = function(path) return radiant.resources.load_json(path, true, false) end,
   -- whether V-1125's json pack holds the node file (P.has_node)
   packed = function(path)
      local J = _jsonpack
      if J == nil then
         J = require('patches.v1125_jsonpack')
         _jsonpack = J
      end
      return J.has_node(path) == true
   end,
   get_json = function(component) return radiant.entities.get_json(component) end,
   listen = function(entity, event, obj, fn) return radiant.events.listen(entity, event, obj, fn) end,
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

------------------------------------------------------------------------------------------------------------ V-1569
function G.wrap_encounter_create(orig)
   return function(self, json_path, game_master, ...)
      if not _mp() then
         local missing = json_path == nil
         if not missing then
            -- a node file V-1125's pack holds exists (Node:load_json is served from that entry): no read of its own,
            -- which went through every path check of the engine's reader once more at each load (K1)
            local okp, packed = pcall(G._deps.packed, json_path)
            if okp and packed == true then
               _c.encounter_packed = _c.encounter_packed + 1
            else
               local ok, info = pcall(G._deps.load_json, json_path)
               missing = ok and info == nil
            end
         end
         if missing then
            _c.encounter_no_info = _c.encounter_no_info + 1
            _delivered(1569, 'an encounter whose node has no file (%s) was created empty instead of the error at encounter.lua:155', tostring(json_path))
            -- Node.create (node.lua:20-23)
            self._sv.json_path = json_path
            self._sv.game_master = game_master
            -- the body's branch for a node of type 'none' (encounter.lua:21-23); the arc reads the type from the info
            self._sv._info = { encounter_type = 'none' }
            self._sv.script = {}
            return
         end
      end
      return orig(self, json_path, game_master, ...)
   end
end

function G.install_encounter(E, N)
   assert(type(E) == 'table' and rawget(E, '_aoc_v1569') == nil, 'Encounter missing or already patched')
   local ok, why = _pinned(rawget(E, 'create'), G.PIN.v1569_create)
   assert(ok, 'Encounter.create is not the pinned body: ' .. tostring(why))
   -- ACE carries its own copy of the node file with the same two lines
   local node_create = type(N) == 'table' and rawget(N, 'create') or nil
   ok, why = _pinned(node_create, G.PIN.v1569_node_create_ace)
   if not ok then ok, why = _pinned(node_create, G.PIN.v1569_node_create) end
   assert(ok, 'Node.create is not the pinned body: ' .. tostring(why))
   rawset(E, '_aoc_v1569', true)
   E.create = G.wrap_encounter_create(rawget(E, 'create'))
end

------------------------------------------------------------------------------------------------------------ V-1570
function G.wrap_ownable_activate(orig)
   return function(self, ...)
      if not _mp() then
         local ok, json = pcall(G._deps.get_json, self)
         if ok and json == nil then
            _c.ownable_no_json = _c.ownable_no_json + 1
            _delivered(1570, 'an ownable object whose data no longer has the component (%s) was activated without an ownership type instead of the error at ownable_object_component.lua:16',
               tostring(self._entity))
            -- the body's own steps (ownable_object_component.lua:16-24) with nothing to read the type from
            self._sv.ownership_type = nil
            if not self._sv._added_command then
               local commands_component = self._entity:add_component('stonehearth:commands')
               commands_component:add_command(CHANGE_OWNER_COMMAND_URI)
               self._sv._added_command = CHANGE_OWNER_COMMAND_URI
            end
            self._undeployed_listener = G._deps.listen(self._entity, 'stonehearth:undeployed', self, self._on_undeployed)
            return
         end
      end
      return orig(self, ...)
   end
end

function G.install_ownable(O)
   assert(type(O) == 'table' and rawget(O, '_aoc_v1570') == nil, 'OwnableObject missing or already patched')
   local ok, why = _pinned(rawget(O, 'activate'), G.PIN.v1570)
   assert(ok, 'activate is not the pinned body: ' .. tostring(why))
   rawset(O, '_aoc_v1570', true)
   O.activate = G.wrap_ownable_activate(rawget(O, 'activate'))
end

------------------------------------------------------------------------------------------------------------ V-1571
function G.wrap_season_data(orig)
   return function(self, biome_uri, palette, ...)
      if type(palette) == 'string' and not _mp() then
         _c.palette_text = _c.palette_text + 1
         local text = palette
         local ok, file = pcall(G._deps.load_json, text)
         if ok and type(file) == 'table' then
            _c.palette_file = _c.palette_file + 1
            -- a copy: ACE writes the missing block colours into the season's palette
            palette = {}
            for block, color in pairs(file) do palette[block] = color end
         else
            palette = {}
         end
         _delivered(1571, 'a season palette given as text (%s) in %s was read %s instead of the error at seasons_service.lua:276', text,
            tostring(biome_uri), next(palette) ~= nil and 'as a palette file' or 'as an empty palette')
      end
      return orig(self, biome_uri, palette, ...)
   end
end

function G.install_seasons(S)
   assert(type(S) == 'table' and rawget(S, '_aoc_v1571') == nil, 'SeasonsService missing or already patched')
   local ok, why = _pinned(rawget(S, '_get_season_data'), G.PIN.v1571)
   assert(ok, '_get_season_data is not the pinned body: ' .. tostring(why))
   rawset(S, '_aoc_v1571', true)
   S._get_season_data = G.wrap_season_data(rawget(S, '_get_season_data'))
end

---------------------------------------------------------------------------------------------------------- install
local KEYS = { 'v1569_fix', 'v1570_fix', 'v1571_fix' }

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
   _installed = false
   for k in pairs(_c) do _c[k] = 0 end
end

function G.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      for _, key in ipairs(KEYS) do log:always('PATCH %s SKIPPED (patches disabled -- baseline mode)', key) end
      return
   end
   _one('v1569_fix', 'an encounter whose node has no file is created empty instead of an error', function()
      G.install_encounter(_req('stonehearth.services.server.game_master.controllers.encounter'),
                          _req('stonehearth.services.server.game_master.controllers.node'))
   end)
   _one('v1570_fix', 'an ownable object whose data lost the component activates without an error', function()
      G.install_ownable(_req('stonehearth.components.ownership.ownable_object_component'))
   end)
   if radiant.util.get_config('v1571_fix', true) ~= false and rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v1571_fix SKIPPED (ACE not present)')   -- the game's own service does not index the palette
   else
      _one('v1571_fix', 'a season palette given as text is read as a palette file or starts empty instead of an error', function()
         G.install_seasons(_req('stonehearth.services.server.seasons.seasons_service'))
      end)
   end
   pcall(function() require('lib.perf_counters').register('v1569', _c) end)
end

return G
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e2550aab
