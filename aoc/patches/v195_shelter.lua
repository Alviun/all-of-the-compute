
local MPGate = require 'lib.mp_gate'

local V195 = {}

local _installed = false
local _k990 = { strings_saved = 0 }   -- V-990: shelter lookups answered without building a position string
V195.v990 = _k990
local _v990 = false                   -- armed at install

V195._dep_get_loc = function(entity) return radiant.entities.get_world_grid_location(entity) end
V195._dep_is_sheltered = function(location) return stonehearth.terrain:is_sheltered(location) end
V195._dep_has_buff = function(entity, buff) return radiant.entities.has_buff(entity, buff) end
V195._dep_add_buff = function(entity, buff) return radiant.entities.add_buff(entity, buff) end
V195._dep_is_daytime = function() return stonehearth.calendar:is_daytime() end
V195._dep_now = function() return stonehearth.calendar:get_time_and_date() end

local function _first_party(uri)
   return type(uri) == 'string'
      and (uri:find('stonehearth:', 1, true) == 1 or uri:find('stonehearth_ace:', 1, true) == 1)
end

-- The three optional debuff lists are checked slot by slot: an absent category (nil) must not hide a later list
-- (V-768: ipairs over the outer table stopped at the first nil and admitted later foreign lists to the cache).
local SLOTS = 3
local function _all_first_party(lists)
   for i = 1, SLOTS do
      local debuffs = lists[i]
      if debuffs then
         for _, debuff in ipairs(debuffs) do
            local uri = type(debuff) == 'string' and debuff or debuff.debuff
            if not _first_party(uri) then
               return false
            end
         end
      end
   end
   return true
end
V195._all_first_party = _all_first_party

-- V-990 (mods.aoc.v990_fix, default on; kill switch false -> the position string below, exactly as before). The cache
-- key was the text "x,y,z", built for every target and debuff, also on a hit. A grid location is three whole numbers,
-- so the entry keeps the numbers ({ sheltered, x, y, z }) and a hit is three comparisons. The two forms decide alike
-- only where equal numbers and equal text are the same thing: non-zero whole numbers below 1e14 (%.14g prints them
-- exactly; 0 and -0 are equal numbers with different text). Any other coordinate, and an entry made from one, takes
-- the text as before ({ sheltered, AS_TEXT, lk = text }), so every lookup hits or misses exactly as it did.
local AS_TEXT = {}
local function _whole(v)
   return type(v) == 'number' and v % 1 == 0 and v ~= 0 and v > -1e14 and v < 1e14
end

local function _shelter_miss(cache, ck, e, location, x, y, z)
   if (e == nil or e[2] ~= AS_TEXT) and _whole(x) and _whole(y) and _whole(z) then
      -- no entry, or one of whole numbers that differ: the texts would differ too
      local sheltered = V195._dep_is_sheltered(location)
      cache[ck] = { sheltered, x, y, z }
      _k990.strings_saved = _k990.strings_saved + 1
      return sheltered
   end
   local lk = x .. ',' .. y .. ',' .. z
   if e and (e.lk or (e[2] .. ',' .. e[3] .. ',' .. e[4])) == lk then
      return e[1]
   end
   local sheltered = V195._dep_is_sheltered(location)
   cache[ck] = { sheltered, AS_TEXT, lk = lk }
   return sheltered
end

local function _install()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
   local info = radiant.resources.load_json('/stonehearth_ace/version.json')
   assert(info and require('lib.ace_version').known(info.version, 'v195_shelter'), require('lib.ace_version').why('v195_shelter'))

   local WS = radiant.mods.require('stonehearth.services.server.weather.weather_state')
   assert(type(WS) == 'table', 'WeatherState saknas')
   assert(rawget(WS, '_sperf_v195') == nil, 'already patched')
   local d = debug.getinfo(WS._apply_buffs, 'S')
   assert(d.short_src:find('ace_weather_state', 1, true)
      and d.linedefined == 136 and d.lastlinedefined == 208,
      '_apply_buffs moved/wrapped: ' .. tostring(d.short_src)
      .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local ds = debug.getinfo(stonehearth.terrain.is_sheltered, 'S')
   assert(ds.short_src:find('ace_terrain_service', 1, true) and ds.linedefined == 58,
      'is_sheltered moved/wrapped: ' .. tostring(ds.short_src)
      .. '@' .. tostring(ds.linedefined))
   WS._sperf_v195 = true

   WS._apply_buffs = function(self)
      local use_cache = _all_first_party({
         self._sv.unsheltered_debuff,
         self._sv.unsheltered_animal_debuff,
         self._sv.unsheltered_npc_debuff,
      })
      local shelter_cache = {}   -- [entity_id] = { lk, sheltered }; with V-990 { sheltered, x, y, z }
      local use_num = _v990 and not MPGate.latched()

      local add_buff = function(entity, buff)
         local location = V195._dep_get_loc(entity)
         if not location then
            return
         end
         local sheltered
         if use_cache and use_num then
            local ck = entity:get_id()
            local x, y, z = location.x, location.y, location.z
            local e = shelter_cache[ck]
            if e and e[2] == x and e[3] == y and e[4] == z then
               sheltered = e[1]
               _k990.strings_saved = _k990.strings_saved + 1
            else
               sheltered = _shelter_miss(shelter_cache, ck, e, location, x, y, z)
            end
         elseif use_cache then
            local ck = entity:get_id()
            local lk = location.x .. ',' .. location.y .. ',' .. location.z
            local e = shelter_cache[ck]
            if e and e.lk == lk then
               sheltered = e.sheltered
            else
               sheltered = V195._dep_is_sheltered(location)
               shelter_cache[ck] = { lk = lk, sheltered = sheltered }
            end
         else
            sheltered = V195._dep_is_sheltered(location)
         end
         if sheltered then
            return
         end
         if self._sv.unsheltered_resistance_buff and V195._dep_has_buff(entity, self._sv.unsheltered_resistance_buff) then
            return
         end

         V195._dep_add_buff(entity, buff)
      end

      local try_apply_buffs = function(debuffs, fn_apply)
         if debuffs then
            for _, debuff in ipairs(debuffs) do
               if type(debuff) == 'string' then
                  fn_apply(debuff)
               else
                  if debuff.time == 'day' and V195._dep_is_daytime() then
                     fn_apply(debuff.debuff)
                  elseif debuff.time == 'night' and not V195._dep_is_daytime() then
                     fn_apply(debuff.debuff)
                  else
                     if type(debuff.time) == 'number' and debuff.end_time and type(debuff.end_time) == 'number' then
                        local now = V195._dep_now()
                        if debuff.time < now.hour and now.hour < debuff.end_time then
                           fn_apply(debuff.debuff)
                        end
                     end
                  end
               end
            end
         end
      end

      -- Town debuff (always gets added to Citizens regardless of shelter status)
      try_apply_buffs(self._sv.town_debuff,
         function(debuff)
            self:_for_each_player_character(function(citizen)
               V195._dep_add_buff(citizen, debuff)
            end)
         end)

      -- Citizen debuff
      try_apply_buffs(self._sv.unsheltered_debuff,
         function(debuff)
            self:_for_each_player_character(function(citizen)
               add_buff(citizen, debuff)
            end)
         end)

      -- Pasture animal debuff
      try_apply_buffs(self._sv.unsheltered_animal_debuff,
         function(debuff)
            for player_id, _ in pairs(stonehearth.player:get_non_npc_players()) do
               for _, animal in pairs(stonehearth.town:get_town(player_id):get_pasture_animals()) do
                  add_buff(animal, debuff)
               end
            end
         end)

      -- NPC debuff
      try_apply_buffs(self._sv.unsheltered_npc_debuff,
         function(debuff)
            self:_for_common_npc_character(function(npc)
               add_buff(npc, debuff)
            end)
         end)
   end
end

-- ==== Cell ================================================================
local function _run_cell(k)
   local WS = radiant.mods.require('stonehearth.services.server.weather.weather_state')
   assert(rawget(WS, '_sperf_v195') == true, 'v195_fix ej installerad')

   local saved = {
      get_loc = V195._dep_get_loc, shel = V195._dep_is_sheltered,
      has = V195._dep_has_buff, add = V195._dep_add_buff,
      day = V195._dep_is_daytime, now = V195._dep_now,
   }
   local trans = {}
   local shelter_calls = 0
   local world = {}   -- [entity] = { loc = {x,y,z}, sheltered = bool }

   local function mk_ent(id, x, sheltered)
      local e = { get_id = function() return id end }
      world[e] = { loc = { x = x, y = 0, z = 0 }, sheltered = sheltered }
      return e
   end

   local okAll, errAll = pcall(function()
      V195._dep_get_loc = function(e) return world[e] and world[e].loc end
      V195._dep_is_sheltered = function(loc)
         shelter_calls = shelter_calls + 1
         trans[#trans + 1] = 'shel:' .. loc.x
         for e, w in pairs(world) do
            if rawequal(w.loc, loc) then return w.sheltered end
         end
         return false
      end
      V195._dep_has_buff = function() trans[#trans + 1] = 'res' return false end
      V195._dep_add_buff = function(e, buff) trans[#trans + 1] = 'add:' .. e:get_id() .. ':' .. buff end
      V195._dep_is_daytime = function() return true end
      V195._dep_now = function() return { hour = 12 } end

      local c1 = mk_ent('c1', 1, false)
      local c2 = mk_ent('c2', 2, true)
      local function mk_state(debuffs, extra)
         local s = setmetatable({
            _sv = { unsheltered_debuff = debuffs,
                    unsheltered_animal_debuff = nil,
                    unsheltered_npc_debuff = nil,
                    town_debuff = nil,
                    unsheltered_resistance_buff = extra and extra.resistance or nil },
            _for_each_player_character = function(_, fn) fn(c1); fn(c2) end,
            _for_common_npc_character = function(_, fn) end,
         }, { __index = WS })
         return s
      end

      local s1 = mk_state({ 'stonehearth_ace:buffs:weather:a',
                            'stonehearth_ace:buffs:weather:b',
                            'stonehearth:buffs:weather:c' })
      trans = {}; shelter_calls = 0
      WS._apply_buffs(s1)
      local want = 'shel:1,add:c1:stonehearth_ace:buffs:weather:a,shel:2,'
         .. 'add:c1:stonehearth_ace:buffs:weather:b,add:c1:stonehearth:buffs:weather:c'
      k.shared_shelter = (shelter_calls == 2 and table.concat(trans, ',') == want) and 1 or 0

      local s2 = mk_state({ 'stonehearth:buffs:weather:a', 'stonehearth:buffs:weather:b' })
      local moved = false
      local base_get = V195._dep_get_loc
      V195._dep_get_loc = function(e)
         if e == c1 and moved then return { x = 9, y = 0, z = 0 } end
         return base_get(e)
      end
      local base_add = V195._dep_add_buff
      V195._dep_add_buff = function(e, buff)
         base_add(e, buff)
         moved = true
      end
      trans = {}; shelter_calls = 0
      WS._apply_buffs(s2)
      -- c1: moving after the first add creates a new shelter key.
      k.move_recheck = (shelter_calls >= 3
         and table.concat(trans, ','):find('shel:9', 1, true) ~= nil) and 1 or 0
      V195._dep_get_loc = base_get
      V195._dep_add_buff = base_add

      local s3 = mk_state({ 'stonehearth:buffs:weather:a', 'grimdark:buffs:acid_rain' })
      trans = {}; shelter_calls = 0
      WS._apply_buffs(s3)
      k.unknown_stock = (shelter_calls == 4) and 1 or 0

      local s4 = mk_state({ 'stonehearth:buffs:weather:a' }, { resistance = 'stonehearth:buffs:warmth' })
      trans = {}; shelter_calls = 0
      WS._apply_buffs(s4)
      k.resistance_order = (table.concat(trans, ',')
         == 'shel:1,res,add:c1:stonehearth:buffs:weather:a,shel:2') and 1 or 0

      -- LEG 5: the day/night filter skips night debuffs during daytime.
      local s5 = mk_state({ { time = 'night', debuff = 'stonehearth:buffs:weather:n' },
                            { time = 'day', debuff = 'stonehearth:buffs:weather:d' } })
      trans = {}; shelter_calls = 0
      WS._apply_buffs(s5)
      k.day_filter = (table.concat(trans, ','):find(':n', 1, true) == nil
         and table.concat(trans, ','):find('add:c1:stonehearth:buffs:weather:d', 1, true) ~= nil) and 1 or 0

      local s6 = mk_state({ 'stonehearth:buffs:weather:a' })
      trans = {}; shelter_calls = 0
      WS._apply_buffs(s6)
      WS._apply_buffs(s6)
      k.pulse_scoped = (shelter_calls == 4) and 1 or 0

      local s7 = mk_state(nil)
      s7._sv.town_debuff = { 'stonehearth:buffs:weather:town' }
      trans = {}; shelter_calls = 0
      WS._apply_buffs(s7)
      k.town_unconditional = (shelter_calls == 0
         and table.concat(trans, ',') == 'add:c1:stonehearth:buffs:weather:town,add:c2:stonehearth:buffs:weather:town') and 1 or 0
   end)

   V195._dep_get_loc = saved.get_loc
   V195._dep_is_sheltered = saved.shel
   V195._dep_has_buff = saved.has
   V195._dep_add_buff = saved.add
   V195._dep_is_daytime = saved.day
   V195._dep_now = saved.now
   if not okAll then
      error(errAll, 0)
   end
end

-- V-990 is part of the shelter cache: it is armed only when the cache is installed.
function V195._arm_key(cache_installed, log)
   if radiant.util.get_config('v990_fix', true) == false then
      log:always('PATCH v990_fix SKIPPED (kill switch mods.aoc.v990_fix=false)')
      return
   end
   if not cache_installed then
      log:always('PATCH v990_fix SKIPPED (it sits in the v195_fix shelter cache, which is not installed)')
      return
   end
   _v990 = true
   pcall(function() require('lib.perf_counters').register('v990', _k990) end)
   log:always('PATCH v990_fix INSTALLED (the weather pulse compares a target\'s grid position as numbers instead of building a position text per target and debuff; in the v195_fix shelter cache; a latched multiplayer session keeps the text)')
end

function V195.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v195'))
   if radiant.util.get_config('v195_fix', true) ~= true then
      log:always('PATCH v195_fix SKIPPED (kill switch)')
      V195._arm_key(false, log)
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v195_fix %s%s',
      ok and 'INSTALLED (pulse-local shelter cache)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   V195._arm_key(ok, log)
   if not ok then
      return
   end

   if radiant.util.get_config('v195_cell', false) == true then
      local nonce = tostring(radiant.util.get_config('v195_nonce', 'none'))
      radiant.set_realtime_timer('v195 cell start', 25000, function()
         local k = { shared_shelter = -1, move_recheck = -1, unknown_stock = -1,
                     resistance_order = -1, day_filter = -1, pulse_scoped = -1,
                     town_unconditional = -1, err = 0 }
         local okc, errc = pcall(_run_cell, k)
         if not okc then
            k.err = k.err + 1
            log:always('V195CELL korfel: %s', tostring(errc))
         end
         log:always('V195CELL RESULT nonce=%s schema=1 shared_shelter=%d move_recheck=%d unknown_stock=%d resistance_order=%d day_filter=%d pulse_scoped=%d town_unconditional=%d err=%d',
            nonce, k.shared_shelter, k.move_recheck, k.unknown_stock,
            k.resistance_order, k.day_filter, k.pulse_scoped,
            k.town_unconditional, k.err)
      end)
   end
end

return V195
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 4b7a10d9
