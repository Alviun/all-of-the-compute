--[[
   V-862 the opt-in option quiet_flies (Alviun 2026-10-28: "en option i våra settings att stänga av ljud effekten av
   flugor"; kill switch for the module v862_fix, the option itself default off; SP only, MP keeps stock via lib.mp_gate).
   Rotten food and ACE's shepherd composter carry the effect stonehearth:effects:rotten_food as their default effect: a
   fly-swarm cubemitter and a looping sound track (stonehearth:sounds:flies). The native render_effect_list reads the
   sound track straight from the effect JSON, so there is no runtime mute for one sound. With the option on, the server
   swaps that effect in each such entity's effect_list for aoc:effects:rotten_food_quiet, the same swarm without the
   sound track, and swaps it back when the option is turned off.
   A save never holds AOC's effect: the native save routine fires radiant:save synchronously before it serializes
   (simulation 0x18077F200; stock's build undo manager clears its stack there too), so every swapped entity is put back
   to the stock effect inside that event and swapped again on the next game loop. A save made with the option on thus
   loads unchanged without AOC.
   Entities: one pass over _radiant.sim.get_all_entities() when the option turns on (also at load with it on), and
   radiant:entity:post_create afterwards (checked again on the next loop, in case the default effect lands after the
   event). The option is read from the global config every POLL_MS (the settings dialog writes it there; the server
   gets no client_config_changed event).
   V-924 (kill switch v924_fix): in play (Alviun 2026-10-31) a loaded save kept buzzing after the install-time pass
   reported a swap, until the option was turned off and on again. The save/load cells (2026-11-01) found only the quiet
   copy on the server right after a load, so what keeps buzzing is on the client and Lua cannot see it. After a load the
   module therefore does the toggle itself, once, when the client is up: at the first poll after radiant:game_loaded it
   puts the stock effect back on every swapped carrier and FLUSH_DELAY_MS later quiets everything again (the passes at
   game_loaded and the next POST_LOAD_SCANS polls stay). A swap adds the target effect only when the entity has none,
   so repeated passes never stack swarms.
   V-924 follow-up (the hitch review 2026-12-10): a pass over every entity took 155 ms in one server update on Ottoman
   (20 480 entities, 6 of 9 samples in get_all_entities itself), and three such passes came after the loading screen.
   The game_loaded pass keeps the entities that have an effect_list; the toggle's second half and the polls after it
   walk those (and the ones post_create sees since) instead of every entity. A carrier's fly effect comes with its
   effect_list from its JSON, so an entity without one at game_loaded cannot become a carrier without post_create.
   Control bit v924_full_rescan=true walks every entity as before.
]]

local MPGate = require 'lib.mp_gate'

local V862 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v862'))

V862.STOCK = 'stonehearth:effects:rotten_food'
V862.QUIET = 'aoc:effects:rotten_food_quiet'
V862.POLL_MS = 10000
V862.POST_LOAD_SCANS = 2
V862.FLUSH_DELAY_MS = 1000

local _installed = false
local _on = false
local _post_load = 0  -- passes still owed by the polls after radiant:game_loaded
local _flush_due = false   -- the one off/on toggle owed after radiant:game_loaded
local _swapped = {}   -- id -> entity currently carrying the quiet effect
local _kept = nil     -- id -> entity with an effect_list at the game_loaded pass, walked by the passes after it
local _c = { scans = 0, scanned = 0, to_quiet = 0, to_stock = 0, saves = 0, polls = 0, faults = 0, delivered = 0,
             post_load_scans = 0, flushes = 0 }
V862.counters = _c

V862._deps = {
   option = function() return radiant.util.get_global_config('mods.aoc.quiet_flies', false) == true end,
   all = function() return _radiant.sim.get_all_entities() end,
   next_loop = function(name, fn) return radiant.on_game_loop_once(name, fn) end,
   interval = function(name, ms, fn) return radiant.set_realtime_interval(name, ms, fn) end,
   timer = function(name, ms, fn) return radiant.set_realtime_timer(name, ms, fn) end,
   now = function() return radiant.gamestate.now() end,
}

-- effect names come back as given to add_effect or as the JSON default; both the alias and a file path are matched
local function _is_stock(name)
   name = tostring(name)
   if name == V862.STOCK then return true end
   return name:find('effects/rotten_food', 1, true) ~= nil and not name:find('quiet', 1, true)
end
local function _is_quiet(name)
   name = tostring(name)
   return name == V862.QUIET or name:find('rotten_food_quiet', 1, true) ~= nil
end
V862._is_stock, V862._is_quiet = _is_stock, _is_quiet

-- replaces every effect of the entity that `match` accepts with one `to` (none added when an effect `is_to` accepts is
-- already there); returns how many were replaced. The native add_effect takes (path or alias, start time) like
-- effect_tracks.lua:20; the new effect goes on before the old ones come off, so a failed add never leaves the entity
-- without its swarm.
local function _replace(e, match, to, is_to, el)
   if not (e and e:is_valid()) then return 0 end
   el = el or e:get_component('effect_list')
   if not el then return 0 end
   local found, has_to = {}, false
   for _, eff in el:each_effect() do
      local name = eff:get_name()
      if match(name) then found[#found + 1] = eff elseif is_to(name) then has_to = true end
   end
   if #found == 0 then return 0 end
   if not has_to then el:add_effect(to, V862._deps.now()) end
   for _, eff in ipairs(found) do el:remove_effect(eff) end
   return #found
end

local function _quiet(e, el)
   local n = _replace(e, _is_stock, V862.QUIET, _is_quiet, el)
   if n > 0 then
      _swapped[e:get_id()] = e
      _c.to_quiet = _c.to_quiet + n
      if _c.delivered == 0 then
         _c.delivered = 1
         pcall(function() log:always('V862 DELIVERED #1 a rotten-food fly swarm lost its buzz') end)
      end
   end
end

local function _unquiet_all()
   for id, e in pairs(_swapped) do
      local ok, n = pcall(_replace, e, _is_quiet, V862.STOCK, _is_stock)
      if ok then _c.to_stock = _c.to_stock + n else _c.faults = _c.faults + 1 end
      _swapped[id] = nil
   end
end

local function _pass(list)
   _c.scans = _c.scans + 1
   for _, e in pairs(list) do
      _c.scanned = _c.scanned + 1
      local ok = pcall(_quiet, e)
      if not ok then _c.faults = _c.faults + 1 end
   end
end

local function _scan()
   _pass(V862._deps.all())
end

local function _keep_quiet(e, kept)
   local el = e:get_component('effect_list')
   if not el then return end
   kept[e:get_id()] = e
   _quiet(e, el)
end

-- the game_loaded pass: every entity once, keeping the ones with an effect_list for the passes after it
local function _scan_keep()
   _c.scans = _c.scans + 1
   local kept = {}
   for _, e in pairs(V862._deps.all()) do
      _c.scanned = _c.scanned + 1
      local ok = pcall(_keep_quiet, e, kept)
      if not ok then _c.faults = _c.faults + 1 end
   end
   _kept = kept
end

local function _rescan()
   if _kept and not V862._full_rescan then _pass(_kept) else _scan() end
end

function V862.set(on)
   on = on == true
   if on == _on then return end
   _on = on
   if on then _scan() else _kept = nil; _unquiet_all() end
end

-- MP first: a latched session keeps (or goes back to) the stock effect; MPGate.subscribe also turns it off at the latch
function V862.poll()
   _c.polls = _c.polls + 1
   if MPGate.latched() then V862.set(false); return end
   local ok, want = pcall(V862._deps.option)
   V862.set(ok and want)
   if _on and _flush_due then
      -- the player's off/on toggle, once, with the client up: stock back on every swapped carrier, quiet again shortly
      _flush_due = false
      _c.flushes = _c.flushes + 1
      _unquiet_all()
      V862._deps.timer('aoc v862 flush', V862.FLUSH_DELAY_MS, function()
         if _on and not MPGate.latched() then pcall(_rescan) end
      end)
   elseif _on and _post_load > 0 then
      _post_load = _post_load - 1
      _c.post_load_scans = _c.post_load_scans + 1
      _rescan()
      if _post_load == 0 then _kept = nil end
   end
end

-- radiant:game_loaded with the option on: one more pass now, the off/on toggle at the next poll, and passes on the
-- polls after it
function V862.on_game_loaded()
   if MPGate.latched() or not _on or not V862._post_load_on then return end
   _post_load = V862.POST_LOAD_SCANS
   _flush_due = true
   _c.post_load_scans = _c.post_load_scans + 1
   _scan_keep()
end

-- inside radiant:save: back to stock before the native serializer runs, quiet again on the next loop
function V862.on_save()
   if not _on then return end
   _c.saves = _c.saves + 1
   local back = {}
   for id, e in pairs(_swapped) do back[id] = e end
   _unquiet_all()
   V862._deps.next_loop('aoc v862 after save', function()
      if not _on then return end
      for _, e in pairs(back) do pcall(_quiet, e) end
   end)
end

function V862.on_post_create(ev)
   if not _on then return end
   local e = ev and ev.entity
   if not (e and e:is_valid() and e:get_component('effect_list')) then return end
   if _kept then _kept[e:get_id()] = e end
   pcall(_quiet, e)
   if not _swapped[e:get_id()] then
      V862._deps.next_loop('aoc v862 post create', function()
         if _on then pcall(_quiet, e) end
      end)
   end
end

function V862._reset() _on, _swapped, _post_load, _flush_due, _kept = false, {}, 0, false, nil end
function V862._kept_n() local n = 0; for _ in pairs(_kept or {}) do n = n + 1 end; return n end

function V862.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v862_fix', true) == false then
      log:always('PATCH v862_fix SKIPPED (kill switch mods.aoc.v862_fix=false)')
      return
   end
   pcall(function() MPGate.subscribe('v862', function() pcall(V862.set, false) end) end)
   require('lib.post_create').add('v862', function(ev) pcall(V862.on_post_create, ev) end)
   radiant.events.listen(radiant, 'radiant:save', function() pcall(V862.on_save) end)
   -- V-924's post-load passes have their own kill switch (v924_fix) so a control leg keeps the 0.94/0.95 behaviour
   V862._post_load_on = radiant.util.get_config('v924_fix', true) ~= false
   V862._full_rescan = radiant.util.get_config('v924_full_rescan', false) == true
   if V862._post_load_on then
      log:always('PATCH v924_fix INSTALLED (quiet_flies passes again at radiant:game_loaded and the next %d polls)', V862.POST_LOAD_SCANS)
   else
      log:always('PATCH v924_fix SKIPPED (kill switch mods.aoc.v924_fix=false)')
   end
   radiant.events.listen(radiant, 'radiant:game_loaded', function() pcall(V862.on_game_loaded) end)
   V862._deps.interval('aoc v862 option', V862.POLL_MS, function() pcall(V862.poll) end)
   pcall(V862.poll)
   pcall(function() require('lib.perf_counters').register('v862', _c) end)
   log:always('PATCH v862_fix INSTALLED (option quiet_flies=%s: rotten food and composters keep their flies without the buzz)', tostring(_on))
end

return V862
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file bd3d2f4e
