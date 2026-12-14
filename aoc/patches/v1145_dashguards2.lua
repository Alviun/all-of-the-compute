--[[
   Three game errors from the voluntary diagnostics and a player's log (2026-11-15, 0.96.9 players), each ended by a
   narrow guard with its own kill switch (default on). The fourth, V-1146 (a post-harvest stage given by model name
   raised in ACE's set_growth_stage), is retired: ACE 0.9.6.22 resolves the name itself (ace_growing_component.lua:59-66).

   V-1145 v1145_fix  ace_game_creation_service.lua:126 (:92 up to ACE 0.9.6.21b) "bad argument #1 to 'next' (table
          expected, got nil)": the camp is asked for when the player's roster is gone. create_camp_command drops the
          roster midway (:150), and the client offers the banner again after any failed call (create_camp.js:53-56),
          so a second call for the same player can never pass :126 and the player stays at the banner for good. Seen
          for a joining player in a two-player game.
          Guard outside the pinned ACE body (or stock's): a camp that is already placed answers with
          the town's name and places nothing twice; a camp whose first call died after the banner was set and the
          citizens were placed is finished (ACE body only: hearth if missing, the host's session options, fog of war,
          camp marked placed, game master started; nothing the first call may already have done is done again); a
          player without citizens gets an empty roster table, which sends the body into the game's own quick-start
          branch (:126-129), after the banner of an earlier call that placed nobody is removed (the body sets the
          banner at :87-95, before it reads the roster). Not behind MPGate: multiplayer is its case.
   V-1147 v1147_fix  trait.lua:114 "attempt to index field '_json' (a nil value)" and "'<mod>' has no alias named
          'traits:...'" under ace_game_creation_service.lua:447: a re-embarking hearthling carries a trait whose mod
          is gone or changed, and the error ends generate_citizens_for_reembark_command before it answers. Guard
          outside the pinned stock TraitsComponent:add_trait (:7-17) or another AOC wrapper on it: a trait the entity
          does not have yet and whose file does not load (checked the quiet way Trait:restore does, remembered per
          uri) is not created; one log row per uri. The caller gets nil.
   V-1148 v1148_fix  stonehearth_ace/ai/actions/collect_ingredient.lua:59 "attempt to index a nil value": the handler
          that ends a crafter's too-long search for an ingredient asks the crafter's conversation component for its
          target without checking that the component is there. The error leaves the order unmarked, so the crafter
          keeps looking. Guard outside the pinned ACE body (:54-68): an entity without the component is talking to
          nobody, so the body's own three statements run for it (stuck order reported, missing-ingredient timer
          stopped, think output cleared) under the body's other condition (the entity stands in the world).
]]

local MPGate = require 'lib.mp_gate'

local G = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1145'))
local _installed = false
local _c = { camp_repeats = 0, camp_finished = 0, camp_rosters = 0, camp_stale_banners = 0,
             trait_skips = 0, trait_uris = 0, collect_guards = 0, collect_reported = 0, faults = 0,
             delivered_camp = 0, delivered_collect = 0 }
G.counters = _c
G._cell_active = false

G.PIN_CAMP_ACE = { 'stonehearth_ace/monkey_patches/ace_game_creation_service.lua', 60, 339, '0d24db19:9890' }
G.PIN_CAMP_STOCK = { 'stonehearth/services/server/game_creation/game_creation_service.lua', 567, 745, '0070c18c:8126' }
G.PIN_TRAIT = { 'stonehearth/components/traits/traits_component.lua', 7, 17, 'c2036fc6:454' }
G.PIN_COLLECT = { 'stonehearth_ace/ai/actions/collect_ingredient.lua', 54, 68, '1a7b3cc6:804' }

G._deps = {
   body_hash = function(fn) return require('patches.thought_icon_guard').body_hash(fn) end,
   population = function(player_id) return stonehearth.population:get_population(player_id) end,
   town = function(player_id) return stonehearth.town:get_town(player_id) end,
   inventory = function(player_id) return stonehearth.inventory:get_inventory(player_id) end,
   location = function(e) return radiant.entities.get_world_grid_location(e) end,
   exists = function(e) return e ~= nil and radiant.entities.exists(e) end,
   destroy = function(e) radiant.entities.destroy_entity(e) end,
   citizen_count = function(pop)
      local n = 0
      for _ in pop:get_citizens():each() do n = n + 1 end
      return n
   end,
   is_host = function(session) return radiant.validator.is_host_player(session) end,
   session_server = function() return stonehearth.session_server end,
   game_speed = function() return stonehearth.game_speed end,
   fow = function(player_id) stonehearth.terrain:set_fow_enabled(player_id, true) end,
   start_gm = function(player_id) stonehearth.game_master:get_game_master(player_id):start() end,
   camp_event = function(player_id) radiant.events.trigger(radiant, 'stonehearth_ace:player_camp_placed', player_id) end,
   load_quiet = function(uri) return radiant.resources.load_json(uri, true, false) end,
   parent = function(e) return radiant.entities.get_parent(e) end,
   root = function() return radiant.entities.get_root_entity() end,
   trigger_async = function(e, name, args) radiant.events.trigger_async(e, name, args) end,
}

local function _src(fn)
   local d = debug.getinfo(fn, 'S')
   return tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower(), d
end

local function _pinned(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local src, d = _src(fn)
   local h = G._deps.body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

local function _aoc_owned(fn)
   return type(fn) == 'function' and _src(fn):find('aoc/patches/', 1, true) ~= nil
end

local function _row(...)
   local args = { ... }
   pcall(function() log:always(unpack(args)) end)
end

------------------------------------------------------------------------------------------------------------ V-1145
-- What a camp call meets: 'stock' (a roster exists, or the state cannot be read), 'placed', 'half' (the banner of a
-- first call that died stands) or 'none' (neither roster nor banner).
function G._camp_state(session)
   -- the engine's session is userdata, not a table (V-1534's two-player cell, cells_fix_20261207_082712): its player_id
   -- is read whatever its type (the first form read only a table's, so in a real game every call took the 'stock' path)
   local ok, player_id = pcall(function() return session.player_id end)
   if not ok then player_id = nil end
   if player_id == nil then return 'stock' end
   local pop = G._deps.population(player_id)
   if not pop or pop:get_generated_citizens() ~= nil then return 'stock' end
   local town = G._deps.town(player_id)
   if pop:is_camp_placed() then return 'placed', pop, town end
   local banner = town and town:get_banner()
   if banner ~= nil and G._deps.exists(banner) then
      -- A banner alone does not show that the citizens were placed: the body sets it (:87-95) before it reads the
      -- roster (:126), so a call that died there leaves a banner and nobody.
      if G._deps.citizen_count(pop) > 0 then return 'half', pop, town, banner end
      return 'empty', pop, town, banner
   end
   return 'none', pop, town
end

-- The rest of ACE's body for a camp whose citizens and banner are placed (ace_game_creation_service.lua:152-182 and
-- :319-332 without the starting items, gold, pets and re-embark goods, which the first call may already have made).
function G._finish_camp(service, session, pop, town, banner)
   local player_id = session.player_id
   local loc = G._deps.location(banner)
   pcall(function() town:check_for_combat_job_presence() end)
   local hearth = town:get_hearth()
   if (hearth == nil or not G._deps.exists(hearth)) and loc ~= nil then
      local uri = pop:get_hearth() or 'stonehearth:decoration:firepit_hearth'
      hearth = service:_place_item(pop, uri, loc.x, loc.z + 5, { facing = 180, force_iconic = false, min_y = loc.y - 7 })
      G._deps.inventory(player_id):add_item(hearth)
      town:set_hearth(hearth)
   end
   if G._deps.is_host(session) then
      local options = pop:get_game_options() or {}
      if options.remote_connections_enabled then G._deps.session_server():set_remote_connections_enabled(true) end
      if options.max_players then G._deps.session_server():set_max_players(options.max_players) end
      if options.game_speed_anarchy_enabled then G._deps.game_speed():set_anarchy_enabled(options.game_speed_anarchy_enabled) end
   end
   G._deps.fow(player_id)
   pop:place_camp()
   G._deps.start_gm(player_id)
   G._deps.camp_event(player_id)
end

local function _camp_receipt(what)
   if G._cell_active or _c.delivered_camp > 0 then return end
   _c.delivered_camp = 1
   _row('V1145 DELIVERED #1 %s', what)
end

function G.wrap_camp(orig, owner)
   return function(self, session, response, pt)
      local ok, state, pop, town, banner = pcall(G._camp_state, session)
      if not ok then
         _c.faults = _c.faults + 1
      elseif state == 'placed' then
         _c.camp_repeats = _c.camp_repeats + 1
         _camp_receipt('a camp that was already placed was asked for again: answered, nothing placed twice')
         return { random_town_name = town and town:get_town_name() or nil }
      elseif state == 'half' and owner == 'ace' then
         local done, err = pcall(G._finish_camp, self, session, pop, town, banner)
         if done then
            _c.camp_finished = _c.camp_finished + 1
            _camp_receipt('a camp whose first call died after the banner was set was finished instead of an error')
            return { random_town_name = town:get_town_name() }
         end
         _c.faults = _c.faults + 1
         _row('V1145 a half-made camp could not be finished: %s', tostring(err))
      elseif state == 'none' or state == 'empty' then
         if state == 'empty' then
            -- the banner of a call that placed nobody: the body sets a new one
            _c.camp_stale_banners = _c.camp_stale_banners + 1
            pcall(G._deps.destroy, banner)
         end
         -- an empty roster makes the body generate one itself (its quick-start branch)
         if pcall(pop.reset_generated_citizens, pop) then
            _c.camp_rosters = _c.camp_rosters + 1
            _camp_receipt('a camp was asked for without a roster: the game made one instead of an error')
         else
            _c.faults = _c.faults + 1
         end
      end
      return orig(self, session, response, pt)
   end
end

function G.install_camp(C)
   assert(type(C) == 'table' and rawget(C, '_aoc_v1145') == nil, 'class missing or already patched')
   local orig = C.create_camp_command
   local owner = nil
   local ok_ace, why_ace = _pinned(orig, G.PIN_CAMP_ACE)
   if ok_ace then
      owner = 'ace'
   elseif _pinned(orig, G.PIN_CAMP_STOCK) then
      owner = 'stock'
   end
   assert(owner, 'create_camp_command is neither the pinned ACE body nor the pinned stock body: ' .. tostring(why_ace))
   rawset(C, '_aoc_v1145', true)
   C.create_camp_command = G.wrap_camp(orig, owner)
   return owner
end

------------------------------------------------------------------------------------------------------------ V-1147
local _trait_missing = {}

function G._missing_trait(uri)
   local known = _trait_missing[uri]
   if known ~= nil then return known end
   local ok, json = pcall(G._deps.load_quiet, uri)
   -- a loader that throws cannot make the trait either: stock's create runs the same load (trait.lua:31)
   known = (not ok) or json == nil
   _trait_missing[uri] = known
   if known then
      _c.trait_uris = _c.trait_uris + 1
      _row('V1147 a trait whose file does not load is not added: %s', tostring(uri))
   end
   return known
end

function G.wrap_trait(orig)
   return function(self, uri, args)
      if type(uri) == 'string' and not MPGate.latched() then
         local ok, has = pcall(function() return self._sv.traits[uri] ~= nil end)
         if ok and not has and G._missing_trait(uri) then
            _c.trait_skips = _c.trait_skips + 1
            return nil
         end
      end
      return orig(self, uri, args)
   end
end

function G.install_trait(C)
   assert(type(C) == 'table' and rawget(C, '_aoc_v1147') == nil, 'class missing or already patched')
   local orig = C.add_trait
   local ok, why = _pinned(orig, G.PIN_TRAIT)
   assert(ok or _aoc_owned(orig), 'add_trait is neither the pinned stock body nor an AOC wrapper: ' .. tostring(why))
   rawset(C, '_aoc_v1147', true)
   C.add_trait = G.wrap_trait(orig)
end

------------------------------------------------------------------------------------------------------------ V-1148
function G.wrap_collect(orig)
   return function(self, ingredient)
      if not MPGate.latched() then
         local entity = self._entity
         local ok, conv = pcall(function() return entity:get_component('stonehearth:conversation') end)
         if ok and conv == nil then
            -- no conversation component: the body's conv_target is nil for this entity
            _c.collect_guards = _c.collect_guards + 1
            if G._deps.parent(entity) == G._deps.root() then
               G._deps.trigger_async(entity, 'stonehearth:entity:stopped_looking_for_ingredients', { ingredient = ingredient })
               G._deps.trigger_async(entity, 'stonehearth:stop_missing_ingredient_timer', { ingredient = ingredient })
               self._ai:clear_think_output()
               _c.collect_reported = _c.collect_reported + 1
            end
            if not G._cell_active and _c.delivered_collect == 0 then
               _c.delivered_collect = 1
               _row('V1148 DELIVERED #1 a crafter without a conversation component ended its ingredient search instead of an error')
            end
            return
         end
      end
      return orig(self, ingredient)
   end
end

-- C is the compound action's base class (rawget(<module>, '_base_action'))
function G.install_collect(C)
   assert(type(C) == 'table' and rawget(C, '_aoc_v1148') == nil, 'class missing or already patched')
   local orig = C._stop_searching
   local ok, why = _pinned(orig, G.PIN_COLLECT)
   assert(ok, '_stop_searching is not the pinned ACE body: ' .. tostring(why))
   rawset(C, '_aoc_v1148', true)
   C._stop_searching = G.wrap_collect(orig)
end

---------------------------------------------------------------------------------------------------------- install
local function _one(key, what, fn)
   if radiant.util.get_config(key, true) == false then
      log:always('PATCH %s SKIPPED (kill switch mods.aoc.%s=false)', key, key)
      return
   end
   local ok, err = pcall(fn)
   if ok then
      log:always('PATCH %s INSTALLED (%s%s)', key, what, err and ('; body: ' .. tostring(err)) or '')
   else
      log:always('PATCH %s SKIPPED err=%s', key, tostring(err))
   end
end

function G.state()
   local s = {}
   for k, v in pairs(_c) do s[k] = v end
   return s
end

function G._reset()
   _installed = false
   _trait_missing = {}
   for k in pairs(_c) do _c[k] = 0 end
end

function G.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      for _, key in ipairs({ 'v1145_fix', 'v1147_fix', 'v1148_fix' }) do
         log:always('PATCH %s SKIPPED (patches disabled -- baseline mode)', key)
      end
      return
   end
   _one('v1145_fix', 'a camp asked for a second time is answered or finished instead of leaving the player at the banner', function()
      return G.install_camp(radiant.mods.require('stonehearth.services.server.game_creation.game_creation_service'))
   end)
   _one('v1147_fix', 'a trait whose file does not load is not added instead of an error that ends the re-embark', function()
      G.install_trait(radiant.mods.require('stonehearth.components.traits.traits_component'))
   end)
   if radiant.util.get_config('v1148_fix', true) ~= false and rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v1148_fix SKIPPED (ACE not present)')   -- the action is ACE's own
   else
      _one('v1148_fix', 'a crafter without a conversation component ends a too-long ingredient search instead of an error', function()
         local CA = radiant.mods.require('stonehearth_ace.ai.actions.collect_ingredient')
         G.install_collect(type(CA) == 'table' and rawget(CA, '_base_action') or nil)
      end)
   end
   pcall(function() require('lib.perf_counters').register('v1145', _c) end)
end

return G
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 95108f7f
