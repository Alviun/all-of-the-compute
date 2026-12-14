--[[
   V-843 fish aggro cell (route aoc:drive_v843 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only, disposable worlds). A small watertight pit is dug into flat terrain away from the village and filled
   through the hydrology service (the V-732 cell's recipe), a real ACE fish (stonehearth_ace:fish:dark, player
   aquatic_animals by its mixin) is placed in the water, and a real monster from the world's own npc player (an undead
   zombie, or a goblin when the world has no undead population) is placed on the bank, leashed there. The monster's
   real aggro observer sees the fish through its sight sensor; the oracle is its real aggro target table.
     natural   every npc citizen's aggro table and primary target: entries whose player is aquatic_animals
     setup     dig the pit; returns its centre
     fill      add water; returns the water id
     place     the fish in the water and the monster on the bank
     state     the fish in the monster's aggro table (and its value), the monster's primary target, V-843's counters
     cleanup   the fish and the monster are destroyed; the pit and its water stay (disposable world)
]]

local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3
local Region3 = _radiant.csg.Region3

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v843_cell'))
local HALF, DEPTH = 2, 5   -- deep enough that the fish keeps two blocks of water over it (ACE minimum_depth 2)
local FISH_URI = 'stonehearth_ace:fish:dark'
local AQUATIC = 'aquatic_animals'
local MONSTERS = { { player = 'undead', uri = 'stonehearth:monsters:undead:zombie' },
                   { player = 'goblins', uri = 'stonehearth:monsters:goblins:goblin' } }
local fx = {}

local function terrain_y(x, z)
   local ok, p = pcall(function() return radiant.terrain.get_point_on_terrain(Point3(x, 0, z)) end)
   return (ok and p) and p.y or nil
end
local function flat_at(cx, cz)
   local y0 = terrain_y(cx, cz)
   if not y0 then return nil end
   for x = cx - HALF - 4, cx + HALF + 4 do
      for z = cz - HALF - 4, cz + HALF + 4 do
         if terrain_y(x, z) ~= y0 then return nil end
      end
   end
   for _, e in pairs(radiant.terrain.get_entities_at_point(Point3(cx, y0, cz)) or {}) do
      if e:get_component('stonehearth:water') then return nil end
   end
   return y0
end
local function V()
   local m = require 'patches.v843_fishaggro'   -- not a tail call: env.lua resolves the mod from this frame
   return m
end
local function aquatic(e) return e ~= nil and e:is_valid() and e:get_player_id() == AQUATIC end

function CELL.natural()
   local out = { ok_n = 1, monsters = 0, aquatic_entries = 0, aquatic_primary = 0, examples = '' }
   local ex = {}
   for pid, pop in pairs(stonehearth.population:get_all_populations()) do
      if pop:is_npc() and pid ~= AQUATIC then
         for _, c in pop:get_citizens():each() do
            if c and c:is_valid() then
               local tt = radiant.entities.get_target_table(c, 'aggro')
               if tt then
                  out.monsters = out.monsters + 1
                  for _, entry in pairs(tt:get_entries() or {}) do
                     if aquatic(entry.entity) then
                        out.aquatic_entries = out.aquatic_entries + 1
                        if #ex < 4 then ex[#ex + 1] = string.format('%s#%d->%s#%d', c:get_uri(), c:get_id(), entry.entity:get_uri(), entry.entity:get_id()) end
                     end
                  end
                  local ok, pt = pcall(function() return stonehearth.combat:get_primary_target(c) end)
                  if ok and aquatic(pt) then out.aquatic_primary = out.aquatic_primary + 1 end
               end
            end
         end
      end
   end
   out.examples = table.concat(ex, ',')
   return out
end

function CELL.setup()
   assert(fx.p == nil, 'already set up')
   local o = stonehearth.town:get_town('player_1'):get_landing_location()
   assert(o, 'no landing location')
   for _, off in ipairs({ { -40, 40 }, { 40, 40 }, { -40, -40 }, { 40, -40 }, { 0, 50 }, { 0, -50 }, { 50, 0 }, { -50, 0 },
                          { -30, 30 }, { 30, 30 }, { -30, -30 }, { 30, -30 } }) do
      local x, z = o.x + off[1], o.z + off[2]
      local y = flat_at(x, z)
      if y then fx.p = { x = x, y = y, z = z }; break end
   end
   assert(fx.p, 'no flat footprint around the village')
   local p = fx.p
   radiant.terrain.subtract_region(Region3(Cube3(Point3(p.x - HALF, p.y - DEPTH, p.z - HALF), Point3(p.x + HALF + 1, p.y, p.z + HALF + 1))))
   log:always('V843CELL setup pit=%d,%d,%d', p.x, p.y, p.z)
   return { ok_n = 1, pit = string.format('%d,%d,%d', p.x, p.y, p.z) }
end

function CELL.fill()
   assert(fx.p, 'no pit')
   local p = fx.p
   local layer = (2 * HALF + 1) * (2 * HALF + 1)
   local fill_pt = Point3(p.x, p.y - DEPTH, p.z)
   stonehearth.hydrology:add_water(layer * 4.6, fill_pt)
   local w = stonehearth.hydrology:get_water_body_at(fill_pt)
   assert(w, 'no water body in the pit')
   fx.water = w
   return { ok_n = 1, water = w:get_id() }
end

function CELL.place()
   assert(fx.water and fx.water:is_valid(), 'no water')
   local p = fx.p
   local fish = radiant.entities.create_entity(FISH_URI, { owner = AQUATIC })
   radiant.terrain.place_entity_at_exact_location(fish, Point3(p.x, p.y - DEPTH, p.z))
   fx.fish = fish
   fx.placed_rt = radiant.get_realtime()
   -- the first form's fish was gone within a real minute (the harness clock runs ~440x); book when and why
   fx.fish_kill = radiant.events.listen(fish, 'stonehearth:kill_event', function(e)
      pcall(function()
         local wc = fx.water and fx.water:is_valid() and fx.water:get_component('stonehearth:water')
         log:always('V843CELL fish killed %.1f real s after placement source=%s water_level=%s suffocating=%s',
            radiant.get_realtime() - fx.placed_rt, tostring(e and e.source_id), tostring(wc and wc:get_water_level()),
            tostring(radiant.entities.has_buff(fish, 'stonehearth_ace:buffs:suffocating')))
      end)
      return radiant.events.UNLISTEN
   end)
   local pick
   for _, m in ipairs(MONSTERS) do
      if stonehearth.population:get_population(m.player) then pick = m; break end
   end
   assert(pick, 'the world has neither an undead nor a goblin population')
   local mon = radiant.entities.create_entity(pick.uri, { owner = pick.player })
   local bank = radiant.terrain.get_point_on_terrain(Point3(p.x + HALF + 3, p.y, p.z))
   radiant.terrain.place_entity_at_exact_location(mon, bank)
   pcall(function()
      radiant.entities.set_attribute(mon, 'max_health', 5000)
      radiant.entities.set_health(mon, 5000)
   end)
   pcall(function()
      stonehearth.combat:set_leash(mon, bank, 6)
      mon:add_component('stonehearth:leash'):create_leash(bank, 6, 6)
   end)
   fx.mon, fx.mon_player = mon, pick.player
   log:always('V843CELL place fish=%d monster=%s#%d player=%s bank=%s', fish:get_id(), pick.uri, mon:get_id(), pick.player, tostring(bank))
   return { ok_n = 1, fish = fish:get_id(), monster = mon:get_id(), monster_uri = pick.uri, monster_player = pick.player,
            fish_player = fish:get_player_id(), fish_health = radiant.entities.get_health(fish) or -1,
            hostile_n = stonehearth.player:are_entities_hostile(fish, mon) and 1 or 0 }
end

function CELL.state()
   local out = { ok_n = 1, fish_valid_n = 0, mon_valid_n = 0, in_table_n = 0, value = -1, primary_fish_n = 0, entries = 0 }
   local fish, mon = fx.fish, fx.mon
   out.fish_valid_n = (fish and fish:is_valid()) and 1 or 0
   out.mon_valid_n = (mon and mon:is_valid()) and 1 or 0
   if out.mon_valid_n == 1 then
      local tt = radiant.entities.get_target_table(mon, 'aggro')
      for _, entry in pairs((tt and tt:get_entries()) or {}) do
         out.entries = out.entries + 1
         if out.fish_valid_n == 1 and entry.entity == fish then
            out.in_table_n = 1
            out.value = entry.value or -1
         end
      end
      local ok, pt = pcall(function() return stonehearth.combat:get_primary_target(mon) end)
      out.primary_fish_n = (ok and pt ~= nil and pt == fish) and 1 or 0
      if out.fish_valid_n == 1 then
         local m, f = radiant.entities.get_world_grid_location(mon), radiant.entities.get_world_grid_location(fish)
         out.dist = (m and f) and math.max(math.abs(m.x - f.x), math.abs(m.z - f.z)) or -1
      end
   end
   local okv, c = pcall(function() return V().counters end)
   out.v843_skipped = (okv and c) and c.skipped or -1
   out.v843_removed = (okv and c) and c.removed or -1
   out.since_place = fx.placed_rt and (radiant.get_realtime() - fx.placed_rt) or -1
   pcall(function()
      local wc = fx.water and fx.water:is_valid() and fx.water:get_component('stonehearth:water')
      out.water_level = wc and wc:get_water_level() or -1
      out.suffocating_n = (out.fish_valid_n == 1 and radiant.entities.has_buff(fish, 'stonehearth_ace:buffs:suffocating')) and 1 or 0
   end)
   return out
end

function CELL.cleanup()
   local n = 0
   if fx.fish_kill then fx.fish_kill:destroy() end
   for _, k in ipairs({ 'mon', 'fish' }) do
      local e = fx[k]
      if e and e:is_valid() then pcall(radiant.entities.destroy_entity, e); n = n + 1 end
   end
   fx = {}
   return { ok_n = 1, destroyed = n }
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v843_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 37deaaa1
