--[[
   V-1309 the lamp rebuild, phase 1: the option perf_lamp_particles ("Faster lamps", Alviun 2026-11-24: one Graphics
   option for particles and lights, on by default since CR-609; kill switch for the module v1309_fix). A lit lamp runs its light_effect (lamp_component.lua:110, ACE
   ace_lamp_component.lua:234-252), and every looping particle track of that effect is an engine emitter the client
   updates and draws one by one every frame. With the option on, a lit lamp whose effect is in the generated map
   (lib/lamp_particles_map.lua, tools/gen_lamp_particles.py) runs the map's variant of it, which is the same effect
   without the particle tracks AOC draws itself; every client draws those tracks for all swapped lamps as one mesh per
   particle file (patches/v1309_lampparts_client.lua). Nothing else of the lamp changes: is_lit, the model, its warmth,
   its events and its _sv stay the lamp's own. Inside radiant:save every swapped lamp gets its own effect back before the
   native serializer runs and is swapped again at the next poll, so a save holds exactly what stock would. A lamp turned
   off, destroyed, or whose own code replaced the variant (ACE's wind swap) is dropped and looked at again at the next
   poll. Multiplayer is included (Alviun 2026-11-24): the host's option rules, and the swapped lamps are published in a
   datastore that every client reads, so each client draws exactly the lamps the server swapped.
   Removed in 0.98.2 (Alviun 2026-11-25): with the camera moving at night the client rebuilt the light-volume mesh
   whenever the ranked set changed, 26 frames over 60 ms in 3 minutes against 1 with the option off (nightcam
   cells_fix_20261125_230900 / _231529); a player reported the jitter. The setting is gone from the Graphics page
   and the option is never on, also for players whose saved settings still hold it.
   Back in 0.98.3 as an option that is off by default (Alviun's rule for big render features, 2026-11-25): the client
   shows and hides one volume node per light instead of rebuilding a mesh (v1309_lampparts_client.lua).
   Still off by default in 0.98.7: the night camera of 2026-11-28 passed at light limit 50 but gave 13 frames over 60 ms
   against none at 250. On by default in 0.98.8 (Alviun 2026-11-29, after the 250 pair was run again): the night
   camera on the same bytes, Dark far lamps off, passed at light limit 250 twice on 2026-11-29 in both orders
   (benchmarks/logs/nightcam_20261129_140312_l250_lampdiag: 10.3 against 11.6 ms, 0 against 0 frames over 60 ms;
   nightcam_20261129_142448_l250_lamps_ba: 10.4 against 12.9 ms, 0 against 2) and at 50 on 2026-11-28 with the same
   lamp code (10.2 against 12.1 ms, 7 against 9).
   V-1310 (phase 2, the same option): a lamp whose effect has a second variant runs that one, also without its
   constant shadowless lights, and every client
   lights those lamps itself (a mesh of light volumes on AOC's HQ pipeline, else the lights alone as a client-only
   effect, so a client on another pipeline sees the engine's own light).
   2026-11-28: a lamp that lights while the option is on runs the variant inside its own light_on (a wrapper after the
   lamp's code, so the same server tick). Before, it ran its own effect until the next poll swapped it: at dusk every
   client started each lamp's engine particle emitters and stopped them a second later (cell lampdawn: 5 and 11 frames
   over 60 ms at dusk against 1 and 1 with the game's own lamps, cells_fix_20261128_095331 / cells_control_..._100217).
   mods.aoc.v1309_swap_at_light=false: the poll alone, as before.
]]
local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1309'))
V.POLL_MS = 1000
V._cell_active = false
local _installed = false
local _on = false
local _lamps = {}     -- id -> entity carrying stonehearth:lamp
local _swapped = {}   -- id -> { e, lamp, effect = the running variant, alias = the lamp's own effect alias, mode = 1 | 2 }
local _lights_on = false
local _store = nil
local _dirty = false
local _c = { lamps = 0, swapped = 0, swaps = 0, restores = 0, dropped = 0, saves = 0, polls = 0, faults = 0,
             unmapped = 0, unplaceable = 0, delivered = 0,
             drop_gone = 0, drop_unlit = 0, drop_replaced = 0, drop_alias = 0, publishes = 0, at_light = 0 }
-- the last drops (harness reading through V.state): 'alias reason'; replaced drops per alias
local _drops, _drop_i = {}, 0
local _rep_alias = {}
local function _note_drop(alias, why)
   _c['drop_' .. why] = (_c['drop_' .. why] or 0) + 1
   _drop_i = _drop_i % 8 + 1
   _drops[_drop_i] = tostring(alias) .. ' ' .. why
end
V.counters = _c
V._deps = {
   -- on by default since 0.98.8 (see the header): on unless the player turned it off
   option = function() return radiant.util.get_global_config('mods.aoc.perf_lamp_particles', true) ~= false end,
   lights = function() return V._deps.option() end,   -- one option for particles and lights (Alviun 2026-11-24)
   map = function()
      local M = require 'lib.lamp_particles_map'   -- not a tail call: env.lua resolves the mod from this frame
      return M
   end,
   all = function() return _radiant.sim.get_all_entities() end,
   interval = function(name, ms, fn) return radiant.set_realtime_interval(name, ms, fn) end,
   run_effect = function(e, alias) return radiant.effects.run_effect(e, alias) end,
   store = function() return radiant.create_datastore() end,
   load_json = function(uri) return radiant.resources.load_json(uri, true, false) end,
   -- the client places an aligned lamp only for the x flag (patches/v1309_lampparts_client.lua V.place)
   aligned_ok = function(e)
      local ok, flags = pcall(function() return e:get_component('mob'):get_align_to_grid_flags() end)
      return ok and (flags == nil or flags == 0 or flags == 1)
   end,
   lamp_class = function()
      local LC = radiant.mods.require('stonehearth.components.lamp.lamp_component')   -- not a tail call (env.lua)
      return LC
   end,
}

-- The installed effect and particle files must be the ones baked (a mod update or another mod's mixinto changes them):
-- the generator's signature is a 31-bit rolling hash of a canonical text, objects with sorted keys and numbers with four
-- decimals (tools/gen_lamp_particles.py canon/sig). A lamp whose effect does not match keeps the engine's path.
local function _canon(o)
   local ty = type(o)
   if ty == 'table' then
      local n = #o
      if n > 0 then
         local parts = {}
         for i = 1, n do parts[i] = _canon(o[i]) end
         return '[' .. table.concat(parts, ',') .. ']'
      end
      local keys = {}
      for k in pairs(o) do keys[#keys + 1] = tostring(k) end
      if #keys == 0 then return '{}' end
      table.sort(keys)
      local parts = {}
      for i, k in ipairs(keys) do parts[i] = k .. ':' .. _canon(o[k]) end
      return '{' .. table.concat(parts, ',') .. '}'
   elseif ty == 'number' then
      return string.format('%.4f', o)
   elseif ty == 'boolean' then
      return o and 'true' or 'false'
   end
   return tostring(o)
end
function V._sig(o)
   local s = _canon(o)
   local h = 0
   for i = 1, #s do h = (h * 31 + s:byte(i)) % 2147483647 end
   return h
end
local _usable = {}   -- alias .. mode -> true | false (checked once per session)
V.refused = {}       -- alias -> why, for the cells
local function _file_uri(file)
   if file:sub(1, 1) == '/' then return file end
   return '/stonehearth/data/horde/' .. file
end
function V._check(alias, entry, map, mode)
   local ok, why = pcall(function()
      local d = V._deps.load_json(alias)
      if type(d) ~= 'table' then return 'effect unreadable' end
      if V._sig(d) ~= entry.sig then return 'effect differs' end
      for _, tr in ipairs(entry.tracks) do
         local f = map.files[tr[1]]
         local pd = f and V._deps.load_json(_file_uri(tr[1]))
         if type(pd) ~= 'table' or V._sig(pd) ~= f.sig then return 'particle file differs: ' .. tostring(tr[1]) end
      end
      if mode == 2 then
         for file, s in pairs(entry.light_files or {}) do
            local ld = V._deps.load_json(_file_uri(file))
            if type(ld) ~= 'table' or V._sig(ld) ~= s then return 'light file differs: ' .. tostring(file) end
         end
      end
      return nil
   end)
   if not ok then why = 'check failed' end
   _usable[alias .. mode] = (why == nil)
   if why then V.refused[alias] = why end
   return why == nil
end

-- one shared function for the protected call (Codex G-1391: a closure per lamp and second is_valid each poll before)
local function _get_lamp(e) return e:get_component('stonehearth:lamp') end
local function _lamp_of_valid(e)
   local ok, lamp = pcall(_get_lamp, e)
   return ok and lamp or nil
end
local function _lamp_of(e)
   if not (e and e:is_valid()) then return nil end
   return _lamp_of_valid(e)
end

local function _consider(e)
   if _lamp_of(e) then
      local id = e:get_id()
      if not _lamps[id] then
         _lamps[id] = e
         _c.lamps = _c.lamps + 1
      end
   end
end

local function _receipt()
   if V._cell_active or _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function() log:always('V1309 DELIVERED #1 a lit lamp ran its effect without the particle tracks AOC draws') end)
end

-- the published set: { on, gen, lamps = { [id as text] = the lamp's own effect alias } }
local _gen = 0
local function _publish()
   if not _store or not _dirty then return end
   _dirty = false
   _gen = _gen + 1
   _c.publishes = _c.publishes + 1
   local lamps = {}
   for id, r in pairs(_swapped) do lamps[tostring(id)] = { a = r.alias, l = r.mode == 2 } end
   _store:set_data({ on = _on, lights = _lights_on, gen = _gen, lamps = lamps })
end

-- the lamp's own light_off and light_on for the effect alone (lamp_component.lua:110-125), with the map's variant
function V._swap(id, e, lamp, entry, alias, mode)
   local eff = lamp._running_effect
   if eff == nil then return end
   local target = (mode == 2) and entry.variant2 or entry.variant
   local ok, variant = pcall(function()
      eff:stop()
      return V._deps.run_effect(e, target)
   end)
   if not ok or variant == nil then
      _c.faults = _c.faults + 1
      -- the lamp must not stay dark: its own effect again
      local okr, own = pcall(V._deps.run_effect, e, alias)
      lamp._running_effect = okr and own or nil
      return
   end
   lamp._running_effect = variant
   _swapped[id] = { e = e, lamp = lamp, effect = variant, alias = alias, mode = mode }
   _c.swapped = _c.swapped + 1
   _c.swaps = _c.swaps + 1
   _dirty = true
   _receipt()
end

function V._restore(id)
   local r = _swapped[id]
   if not r then return end
   _swapped[id] = nil
   _c.swapped = _c.swapped - 1
   _dirty = true
   local e, lamp = r.e, r.lamp
   if not (e and e:is_valid()) or lamp._running_effect ~= r.effect then
      _c.dropped = _c.dropped + 1   -- gone, or its own code already replaced the variant
      return
   end
   local ok = pcall(function()
      r.effect:stop()
      lamp._running_effect = V._deps.run_effect(e, lamp._sv.light_effect or r.alias)
   end)
   if ok then _c.restores = _c.restores + 1 else _c.faults = _c.faults + 1 end
end

function V.restore_all()
   local ids = {}
   for id in pairs(_swapped) do ids[#ids + 1] = id end
   for _, id in ipairs(ids) do
      if not pcall(V._restore, id) then
         _c.faults = _c.faults + 1
         if _swapped[id] then _swapped[id] = nil; _c.swapped = _c.swapped - 1; _dirty = true end
      end
   end
end

-- every known lamp: drop the swaps that no longer hold, swap the lit lamps with a mapped effect
function V.judge()
   local map = V._deps.map()
   local effects = map and map.effects or {}
   for id, e in pairs(_lamps) do
      if not e:is_valid() then
         _lamps[id] = nil
         _c.lamps = _c.lamps - 1
         if _swapped[id] then
            _note_drop(_swapped[id].alias, 'gone')
            _swapped[id] = nil; _c.swapped = _c.swapped - 1; _c.dropped = _c.dropped + 1; _dirty = true
         end
      else
         local lamp = _lamp_of_valid(e)   -- e:is_valid() was just read
         local r = _swapped[id]
         if r and (not lamp or lamp._running_effect ~= r.effect or lamp:is_lit() ~= true
                   or (lamp._sv and lamp._sv.light_effect) ~= r.alias) then
            -- turned off, relit by its own code, or its effect changed (ACE's wind swap): the lamp's own code owns it
            local why = (not lamp or lamp:is_lit() ~= true) and 'unlit'
               or ((lamp._sv and lamp._sv.light_effect) ~= r.alias and 'alias' or 'replaced')
            if why == 'replaced' then
               -- what the lamp runs now against the variant this module started (harness reading of the churn)
               pcall(function()
                  local now = lamp._running_effect
                  local nm = type(now) == 'table' and rawget(now, '_name') or nil
                  local kind = now == nil and 'nil' or (nm == r.alias and 'own') or (nm == rawget(r.effect, '_name') and 'variant') or 'other'
                  _c['rep_' .. kind] = (_c['rep_' .. kind] or 0) + 1
                  local okf, fin = pcall(function() return r.effect:is_finished() end)
                  if okf and fin then _c.rep_ours_finished = (_c.rep_ours_finished or 0) + 1 end
                  _rep_alias[r.alias] = (_rep_alias[r.alias] or 0) + 1
               end)
            end
            _note_drop(r.alias, why)
            _swapped[id] = nil
            _c.swapped = _c.swapped - 1
            _c.dropped = _c.dropped + 1
            _dirty = true
            if lamp and lamp._running_effect == r.effect and lamp:is_lit() == true then pcall(V._restore_effect, e, lamp, r) end
            r = nil
         end
         if not r then V._try(id, e, lamp, effects, map) end
      end
   end
end

-- a lit lamp running its own effect gets the map's variant when its effect and particle files are the baked ones
function V._try(id, e, lamp, effects, map)
   if not (lamp and lamp._running_effect ~= nil and lamp:is_lit() == true) then return false end
   local alias = lamp._sv and lamp._sv.light_effect
   local entry = alias and effects[alias]
   local mode = (entry and _lights_on and entry.variant2) and 2 or ((entry and entry.variant) and 1 or nil)
   if mode and _usable[alias .. mode] == nil then V._check(alias, entry, map, mode) end
   if mode and _usable[alias .. mode] and not V._deps.aligned_ok(e) then
      _c.unplaceable = _c.unplaceable + 1   -- a grid alignment the client cannot place (only x is read)
   elseif mode and _usable[alias .. mode] then
      V._swap(id, e, lamp, entry, alias, mode)
      return true
   elseif alias and not mode then
      _c.unmapped = _c.unmapped + 1
   end
   return false
end

-- after the lamp's own light_on (the wrapper below): the variant in the same tick
function V.on_light_on(lamp)
   if not _on then return end
   local e = lamp and lamp._entity
   if not (e and e:is_valid()) then return end
   local id = e:get_id()
   if not _lamps[id] then
      _lamps[id] = e
      _c.lamps = _c.lamps + 1
   end
   if _swapped[id] then return end
   local map = V._deps.map()
   if V._try(id, e, lamp, map and map.effects or {}, map) then _c.at_light = _c.at_light + 1 end
end

function V._wrap_light_on()
   local LC = V._deps.lamp_class()
   assert(type(LC) == 'table' and type(LC.light_on) == 'function', 'LampComponent.light_on missing')
   assert(rawget(LC, '_aoc_v1309') == nil, 'light_on already wrapped')
   local old = LC.light_on
   local function after(self, ...)
      if _on and not pcall(V.on_light_on, self) then _c.faults = _c.faults + 1 end
      return ...
   end
   LC._aoc_v1309 = true
   LC.light_on = function(self, ...) return after(self, old(self, ...)) end
end

-- a swapped lamp whose effect alias changed while its variant still runs: put its own current effect back
function V._restore_effect(e, lamp, r)
   r.effect:stop()
   lamp._running_effect = V._deps.run_effect(e, lamp._sv.light_effect)
end

function V.set(on)
   on = on == true
   if on == _on then return end
   _on = on
   _dirty = true
   if on then
      for _, e in pairs(V._deps.all()) do pcall(_consider, e) end
      log:always('V1309 option perf_lamp_particles on: %d lamps known', _c.lamps)
   else
      V.restore_all()
   end
end

function V.poll()
   _c.polls = _c.polls + 1
   local opt = V._override   -- harness only (aoc/patches/v1960_cell.lua); nil in play
   if opt == nil then opt = V._deps.option() end
   local lights = V._override_lights
   if lights == nil then lights = V._deps.lights() end
   lights = lights == true and opt == true
   if lights ~= _lights_on then
      -- a change of mode: every lamp gets its own effect back and is swapped again below in the new mode
      _lights_on = lights
      V.restore_all()
      _dirty = true
   end
   V.set(opt)
   if _on then V.judge() end
   _publish()
end

-- inside radiant:save: every lamp has its own effect for the serializer; the next poll swaps them again
function V.on_save()
   if _c.swapped == 0 then return end
   _c.saves = _c.saves + 1
   V.restore_all()
   _publish()
end

function V.on_post_create(ev)
   if _on then pcall(_consider, ev and ev.entity) end
end

function V.on_game_loaded()
   if _on then
      for _, e in pairs(V._deps.all()) do pcall(_consider, e) end
   end
end

-- Whether this module draws the lamp (swapped now, or a lit lamp it would swap at its next poll). V-1303 (Faster far
-- lamps) leaves such lamps alone: it stopped their effect when they were far, this module dropped them, V-1303 ran
-- the lamp's own effect again when it came near and this module swapped it again, about ten lamps a second with the
-- camera moving, each a new published set and a rebuilt mesh on every client (night camera 2026-11-26, both options
-- on: 2 906 drops of a lit lamp whose effect V-1303 had stopped in 285 polls). This module's lamps are already cheap
-- far away: their particles are AOC's meshes and their lights are ranked by the client.
function V.claims(id, e, lamp)
   if not _on or not lamp then return false end
   if _swapped[id] then return true end
   local alias = lamp._sv and lamp._sv.light_effect
   local map = V._deps.map()
   local entry = alias and map and map.effects and map.effects[alias]
   if not entry then return false end
   local mode = (_lights_on and entry.variant2) and 2 or (entry.variant and 1 or nil)
   if not mode then return false end
   if _usable[alias .. mode] == nil then V._check(alias, entry, map, mode) end
   return _usable[alias .. mode] == true and V._deps.aligned_ok(e) == true
end

function V.store() return _store end

function V.state()
   return { on = _on and 1 or 0, lights = _lights_on and 1 or 0, lamps = _c.lamps, swapped = _c.swapped, swaps = _c.swaps, restores = _c.restores,
            dropped = _c.dropped, saves = _c.saves, polls = _c.polls, faults = _c.faults, unmapped = _c.unmapped,
            delivered = _c.delivered, gen = _gen, unplaceable = _c.unplaceable, refused = V.refused,
            drop_gone = _c.drop_gone, drop_unlit = _c.drop_unlit, drop_replaced = _c.drop_replaced, drop_alias = _c.drop_alias,
            publishes = _c.publishes, at_light = _c.at_light, last_drops = table.concat(_drops, ';'),
            rep_nil = _c.rep_nil or 0, rep_own = _c.rep_own or 0, rep_variant = _c.rep_variant or 0, rep_other = _c.rep_other or 0,
            rep_ours_finished = _c.rep_ours_finished or 0, rep_alias = (function()
               local t = {}
               for a, n in pairs(_rep_alias) do t[#t + 1] = { a, n } end
               table.sort(t, function(x, y) return x[2] > y[2] end)
               local s = {}
               for i = 1, math.min(6, #t) do s[i] = t[i][1] .. '=' .. t[i][2] end
               return table.concat(s, ';')
            end)() }
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1309_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1309_fix', true) == false then
      log:always('PATCH v1309_fix SKIPPED (kill switch mods.aoc.v1309_fix=false)')
      return
   end
   local okm, map = pcall(V._deps.map)
   if not okm or type(map) ~= 'table' or type(map.effects) ~= 'table' then
      log:always('PATCH v1309_fix SKIPPED (lamp particle map missing)')
      return
   end
   _installed = true
   _store = V._deps.store()
   _store:set_data({ on = false, gen = 0, lamps = {} })
   local sp = rawget(_G, 'aoc')
   if type(sp) == 'table' then sp._v1309_store = _store end   -- read by the call handler
   require('lib.post_create').add('v1309', function(ev) pcall(V.on_post_create, ev) end)
   radiant.events.listen(radiant, 'radiant:save', function() pcall(V.on_save) end)
   radiant.events.listen(radiant, 'radiant:game_loaded', function() pcall(V.on_game_loaded) end)
   V._deps.interval('aoc v1309 poll', V.POLL_MS, function()
      if not pcall(V.poll) then _c.faults = _c.faults + 1 end
   end)
   local at_light = 'off: mods.aoc.v1309_swap_at_light=false'
   if radiant.util.get_config('v1309_swap_at_light', true) ~= false then
      local okw, errw = pcall(V._wrap_light_on)
      at_light = okw and 'at light_on' or ('at the poll only: ' .. tostring(errw))
   end
   V._at_light = at_light
   log:always('PATCH v1309_fix INSTALLED (option perf_lamp_particles, on by default since 0.98.8: lit lamps with a mapped effect run it without the particle tracks and constant lights AOC draws; MP: the host\'s option; swap %s)', V._at_light)
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c157462a
