--[[
   Four game errors from the voluntary diagnostics (2026-11-13..16), each ended by a narrow guard with its own kill
   switch (default on):

   V-1186 v1186_fix  stonehearth/services/server/hydrology/hydrology_service.lua:626 "assertion failed!" under
          merge_water_bodies: a growing water body asks to merge with a body at exactly its own water level
          (ace_water_component.lua:693-699), and _pre_merge_fixup then has to level their top layers. It only knows how
          to lower the higher body by one layer (:606-621). That fails for a body whose top layer is its bottom layer
          (can_lower_layer, water_component.lua:115-118) and for ACE's water at the world's edge, which takes no
          removals (ace_water_component.lua:268-270); the assert at :626 then ends the hydrology tick, at every tick
          while the water keeps arriving. Equal levels with uneven top layers means the lower body is full to the top
          of its layer and the higher one has an empty layer one block up. The game's own step for a full body is to
          raise its layer (WaterComponent:_normalize, :544-553, which _merge_regions runs for uneven layers right
          after this check). Guard outside the pinned stock body: for that shape alone the lower body is normalized
          first, so the fixup finds level layers and the merge goes on; every other shape reaches the stock body
          unchanged, its assert included. Not seen in a test world by itself: a full body left alone is normalized by
          the game within seconds, so the shape lives inside one hydrology tick (probe cells_fix_20261116_181301).
   V-1187 v1187_fix  radiant/modules/entities.lua:30 "Attempting to create an entity without a uri" under
          ace_job_component.lua:454 (_drop_talisman): the talisman to hand back at a job change is an empty text. ACE
          takes `_sv.current_talisman_uri or old_job_json.talisman_uri` (:446) and Lua counts '' as a value, so the
          body spawns an item with no uri. The error ends promote_to after the old job's equipment and perks are gone
          and before the new job is set. Guard outside the pinned ACE body (or stock's, :580-597, where a job that
          names '' as its talisman does the same): a remembered '' is cleared (the job's own talisman is then used, as
          in stock), and a job whose own talisman is '' has none to drop.
   V-1188 v1188_fix  stonehearth_ace/monkey_patches/ace_player_service.lua:49 "attempt to call method 'get_component'
          (a nil value)": the promotion tree asks for the job index of a citizen and the value that arrives is not a
          living entity (get_job_index, :48-52, calls entity:get_component on whatever came). Guard outside the pinned
          ACE body: a third argument that is not a valid entity is passed on as none, which answers with the player's
          own job index, as the stock command (player_service.lua:191-193) always does.
   V-1189 v1189_fix  stonehearth_ace/monkey_patches/ace_loot_table.lua:174 "bad argument #1 to 'pairs' (table expected,
          got nil)": a loot table has an entry without an `items` table (a mod's partial override of an entry that is
          no longer there). The loader (ACE :141-215, stock :104-168) reads every entry's items unchecked, so the kill
          handler dies and the creature drops nothing at all. Guard outside the pinned body: the body gets a copy of the
          table without the entries it cannot read (the caller's table may be the game's cached JSON and is left as it
          is); one log row per session names the first such entry.
]]

local MPGate = require 'lib.mp_gate'

local G = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1186'))

local _installed = false
local _c = { water_shapes = 0, water_levelled = 0, water_left = 0, talisman_cleared = 0, talisman_none = 0, jobindex_guards = 0,
             loot_tables = 0, loot_entries = 0, faults = 0,
             delivered_water = 0, delivered_talisman = 0, delivered_jobindex = 0, delivered_loot = 0 }
G.counters = _c
G._cell_active = false

G.PIN_FIXUP = { 'stonehearth/services/server/hydrology/hydrology_service.lua', 593, 628, '805c5db8:1320' }
G.PIN_NORMALIZE = { 'stonehearth/components/water/water_component.lua', 544, 553, '5f732dce:407' }
G.PIN_TALISMAN_ACE = { 'stonehearth_ace/monkey_patches/ace_job_component.lua', 444, 463, '4d749094:1216' }; G.PIN_TALISMAN_ACE_23B = { 'stonehearth_ace/monkey_patches/ace_job_component.lua', 445, 464, '4ca1e66d:1242' }  -- 0.9.6.23b skips '' but not a remembered '' over the job's own
G.PIN_TALISMAN_STOCK = { 'stonehearth/components/job/job_component.lua', 580, 597, 'ffb4a38b:1103' }
G.PIN_JOBINDEX = { 'stonehearth_ace/monkey_patches/ace_player_service.lua', 48, 52, '515935c2:465' }
G.PIN_LOOT_ACE = { 'stonehearth_ace/monkey_patches/ace_loot_table.lua', 141, 215, '951b01f1:2336' }
G.PIN_LOOT_STOCK = { 'stonehearth/lib/loot_table/loot_table.lua', 104, 168, '34fac2c3:1733' }

G._deps = {
   body_hash = function(fn) return require('patches.thought_icon_guard').body_hash(fn) end,
   is_entity = function(e) return radiant.entities.is_entity(e) end,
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

local function _row(...)
   local args = { ... }
   pcall(function() log:always(unpack(args)) end)
end

------------------------------------------------------------------------------------------------------------ V-1186
-- True when the two bodies' top layers were made level here. Only the shape the stock fixup cannot handle is touched:
-- uneven top layers at one water level, a higher body the fixup cannot lower, a lower body full to the top of its layer.
function G._level_full_body(entity1, entity2)
   local w1 = entity1:get_component('stonehearth:water')
   local w2 = entity2:get_component('stonehearth:water')
   if not w1 or not w2 then return false end
   local e1, e2 = w1:get_top_layer_elevation(), w2:get_top_layer_elevation()
   if e1 == e2 then return false end
   local high, low = w1, w2
   if e2 > e1 then high, low = w2, w1 end
   if high:can_lower_layer() and not high._is_infinite then return false end   -- the stock fixup's own case
   _c.water_shapes = _c.water_shapes + 1
   local sv = low._sv
   local level = low:get_water_level()
   if type(sv) ~= 'table' or level ~= high:get_water_level() or level ~= low:get_top_layer_elevation() + 1 then
      _c.water_left = _c.water_left + 1
      return false
   end
   -- the level says full; the stored height can be one rounding step short of it (the case _normalize's own comment
   -- names), and _normalize compares the height
   sv.height = sv._top_layer_index + 1
   low:_normalize()
   if high:get_top_layer_elevation() ~= low:get_top_layer_elevation() then
      _c.water_left = _c.water_left + 1
      return false
   end
   _c.water_levelled = _c.water_levelled + 1
   if not G._cell_active and _c.delivered_water == 0 then
      _c.delivered_water = 1
      _row('V1186 DELIVERED #1 a full water body had its layer raised before a merge with water one block up, instead of the assert at hydrology_service.lua:626')
   end
   return true
end

function G.wrap_fixup(orig)
   return function(self, entity1, entity2, allow_uneven_top_layers)
      if not MPGate.latched() and not allow_uneven_top_layers then
         if not pcall(G._level_full_body, entity1, entity2) then _c.faults = _c.faults + 1 end
      end
      return orig(self, entity1, entity2, allow_uneven_top_layers)
   end
end

-- H: the hydrology service class; W: the water component class (its _normalize is what the guard calls)
function G.install_fixup(H, W)
   assert(type(H) == 'table' and rawget(H, '_aoc_v1186') == nil, 'class missing or already patched')
   local orig = H._pre_merge_fixup
   local ok, why = _pinned(orig, G.PIN_FIXUP)
   assert(ok, '_pre_merge_fixup is not the pinned stock body: ' .. tostring(why))
   local okn, whyn = _pinned(type(W) == 'table' and W._normalize or nil, G.PIN_NORMALIZE)
   assert(okn, 'WaterComponent._normalize is not the pinned stock body: ' .. tostring(whyn))
   rawset(H, '_aoc_v1186', true)
   H._pre_merge_fixup = G.wrap_fixup(orig)
end

------------------------------------------------------------------------------------------------------------ V-1187
function G.wrap_talisman(orig)
   return function(self, old_job_json)
      if not MPGate.latched() then
         local sv = self._sv
         if type(sv) == 'table' and sv.current_talisman_uri == '' then
            sv.current_talisman_uri = nil   -- '' is no talisman; the body then reads the job's own
            _c.talisman_cleared = _c.talisman_cleared + 1
         end
         if type(old_job_json) == 'table' and old_job_json.talisman_uri == '' and (type(sv) ~= 'table' or sv.current_talisman_uri == nil) then
            _c.talisman_none = _c.talisman_none + 1
            if not G._cell_active and _c.delivered_talisman == 0 then
               _c.delivered_talisman = 1
               _row('V1187 DELIVERED #1 a job change went through for a job whose talisman is an empty text, instead of an error that left the hearthling between two jobs')
            end
            return
         end
      end
      return orig(self, old_job_json)
   end
end

function G.install_talisman(C)
   assert(type(C) == 'table' and rawget(C, '_aoc_v1187') == nil, 'class missing or already patched')
   local orig = C._drop_talisman
   local which = 'ace'
   local ok, why = _pinned(orig, G.PIN_TALISMAN_ACE); if not ok then ok = _pinned(orig, G.PIN_TALISMAN_ACE_23B) or false end
   if not ok then
      which = 'stock'
      ok = _pinned(orig, G.PIN_TALISMAN_STOCK)
   end
   assert(ok, '_drop_talisman is neither the pinned ACE body nor the pinned stock body: ' .. tostring(why))
   rawset(C, '_aoc_v1187', true)
   C._drop_talisman = G.wrap_talisman(orig)
   return which
end

------------------------------------------------------------------------------------------------------------ V-1188
function G._live_entity(e)
   local ok, r = pcall(function() return G._deps.is_entity(e) and e:is_valid() end)
   return ok and r == true
end

function G.wrap_job_index(orig)
   return function(self, session, response, entity, ...)
      if entity ~= nil and not MPGate.latched() and not G._live_entity(entity) then
         _c.jobindex_guards = _c.jobindex_guards + 1
         if not G._cell_active and _c.delivered_jobindex == 0 then
            _c.delivered_jobindex = 1
            _row('V1188 DELIVERED #1 the promotion tree asked for the job index of something that is not a living entity and got the player\'s own, instead of an error')
         end
         entity = nil
      end
      return orig(self, session, response, entity, ...)
   end
end

function G.install_job_index(C)
   assert(type(C) == 'table' and rawget(C, '_aoc_v1188') == nil, 'class missing or already patched')
   local orig = C.get_job_index
   local ok, why = _pinned(orig, G.PIN_JOBINDEX)
   assert(ok, 'get_job_index is not the pinned ACE body: ' .. tostring(why))
   rawset(C, '_aoc_v1188', true)
   C.get_job_index = G.wrap_job_index(orig)
end

------------------------------------------------------------------------------------------------------------ V-1189
-- nil when the loader can read every entry; otherwise a copy of the table without the entries it cannot read, how many
-- were left out and the name of the first.
function G._readable_copy(json)
   if type(json) ~= 'table' or type(json.entries) ~= 'table' then return nil end
   local bad, first
   for name, data in pairs(json.entries) do
      if type(data) ~= 'table' or type(data.items) ~= 'table' then
         bad = (bad or 0) + 1
         if first == nil or tostring(name) < first then first = tostring(name) end
      end
   end
   if not bad then return nil end
   local copy, entries = {}, {}
   for k, v in pairs(json) do copy[k] = v end
   for name, data in pairs(json.entries) do
      if type(data) == 'table' and type(data.items) == 'table' then entries[name] = data end
   end
   copy.entries = entries
   return copy, bad, first
end

function G.wrap_loot(orig)
   return function(self, json, ...)
      if not MPGate.latched() then
         local ok, copy, bad, first = pcall(G._readable_copy, json)
         if not ok then
            _c.faults = _c.faults + 1
         elseif copy ~= nil then
            _c.loot_tables = _c.loot_tables + 1
            _c.loot_entries = _c.loot_entries + bad
            if not G._cell_active and _c.delivered_loot == 0 then
               _c.delivered_loot = 1
               _row('V1189 DELIVERED #1 a loot table with %d entr%s without an items table (first: "%s") was rolled from its other entries, instead of an error and no loot', bad, bad == 1 and 'y' or 'ies', tostring(first))
            end
            return orig(self, copy, ...)
         end
      end
      return orig(self, json, ...)
   end
end

function G.install_loot(C)
   assert(type(C) == 'table' and rawget(C, '_aoc_v1189') == nil, 'class missing or already patched')
   local orig = C._load_from_json
   local which = 'ace'
   local ok, why = _pinned(orig, G.PIN_LOOT_ACE)
   if not ok then
      which = 'stock'
      ok = _pinned(orig, G.PIN_LOOT_STOCK)
   end
   assert(ok, '_load_from_json is neither the pinned ACE body nor the pinned stock body: ' .. tostring(why))
   rawset(C, '_aoc_v1189', true)
   C._load_from_json = G.wrap_loot(orig)
   return which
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
   for k in pairs(_c) do _c[k] = 0 end
end

function G.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      for _, key in ipairs({ 'v1186_fix', 'v1187_fix', 'v1188_fix', 'v1189_fix' }) do
         log:always('PATCH %s SKIPPED (patches disabled -- baseline mode)', key)
      end
      return
   end
   _one('v1186_fix', 'a full water body is levelled with water one block up before they merge, instead of the assert at hydrology_service.lua:626', function()
      G.install_fixup(radiant.mods.require('stonehearth.services.server.hydrology.hydrology_service'),
                      radiant.mods.require('stonehearth.components.water.water_component'))
   end)
   _one('v1187_fix', 'a job change with an empty talisman text goes through instead of an error halfway', function()
      return G.install_talisman(radiant.mods.require('stonehearth.components.job.job_component'))
   end)
   if radiant.util.get_config('v1188_fix', true) ~= false and rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v1188_fix SKIPPED (ACE not present)')   -- the stock command takes no entity
   else
      _one('v1188_fix', 'the job index asked for something that is not a living entity answers with the player\'s own instead of an error', function()
         G.install_job_index(radiant.mods.require('stonehearth.services.server.player.player_service'))
      end)
   end
   _one('v1189_fix', 'a loot table entry without an items table is left out instead of an error that drops no loot at all', function()
      return G.install_loot(radiant.mods.require('stonehearth.lib.loot_table.loot_table'))
   end)
   pcall(function() require('lib.perf_counters').register('v1186', _c) end)
end

return G
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7c7ed302
