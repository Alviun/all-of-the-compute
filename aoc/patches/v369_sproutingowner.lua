--[[
   V-369 (gate v369_fix, default ON, SP-only via lib.mp_gate; kill switch mods.aoc.v369_fix=false;
   composition replaced 2026-09-11 per Alviun's decision and Codex G-918/G-920/G-921: ONE 3x bonus
   per player, no stacking, owned per buff instance, takeover bound to the stock data AND script).

   Day of Sprouting (data/buffs/deity_town_bonus/jungle_day/jungle_day_buff.lua:3-13) divides the
   current WeatherState's SAVED `plant_growth_time_multiplier` by three in on_buff_added and
   triggers 'stonehearth:growth_rate_may_have_changed'. Nothing owns that effect: restore rebuilds
   the script and divides the already-divided saved value again (3x -> 9x -> 27x per load), a
   weather switch drops it, and expiry never restores it.

   Form: the weather base is never touched. The bonus lives in the growth getter:
     - Buff._create_script_controller (stock :303-312; V-510's saved original is the pin when that
       module is on) takes a buff over ONLY when its parent is the stock Day of Sprouting buff
       (`_sv.uri` == stonehearth:buffs:deity_town_bonus:jungle_day) AND the script class the game
       loads for the alias carries the stock on_buff_added (jungle_day_buff.lua:3-13). Then the
       controller is constructed once WITHOUT running on_buff_added and a token is registered for
       that buff instance under its player (fresh and restored alike: the buff's own saved lifetime
       is the authority, restore rebuilds the count). Any other variant -- another parent buff
       reusing the alias, or a foreign/modified callback under it -- runs the captured chain once
       (stock semantics, no token, no bonus, no second construction: the class is loaded, not
       constructed, for the check);
     - Buff._destroy_script_controller (:314-321) retires the token; the first token of a player
       and the last one leaving trigger the growth-rate invalidation the script used to send;
     - AceTownService.calculate_growth_period (:8-29) keeps its weather/biome/town-bonus base and
       divides the result by three exactly once while the player's token count is > 0;
     - a current weather state still carrying the old module's `_aoc_v369_divided` mark (a legacy
       save) is left alone -- the getter does NOT add its bonus on top while that state lives, the
       residual is counted and stated once, and the next real weather switch (a fresh state) ends it;
     - a late MP latch retires every token and invalidates growth once; the getter returns stock.
   Other scripts, weather JSON multipliers, town-bonus order and the weather service are untouched;
   unknown shapes run stock.

   One bounded `V369 DELIVERED #1` receipt the first time the getter applies the single bonus for a
   player whose Day of Sprouting was RESTORED (the shipped path would have divided the weather
   again on that load); cell provenance (V369._cell_active or a buff marked _aoc_v369_cell) goes to
   cell_applied.
]]

local MPGate = require 'lib.mp_gate'

local V369 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v369'))
local _installed = false
local _c = { adds = 0, restores = 0, removals = 0, first_tokens = 0, last_tokens = 0, applied = 0, cell_applied = 0,
             skipped_no_token = 0, legacy_skips = 0, legacy_rows = 0, retired_mp = 0, delegated_mp = 0, delivered = 0,
             other_parent = 0, foreign_callback = 0 }
V369.counters = _c
V369._cell_active = false

local JUNGLE = 'stonehearth:buff_scripts:deity_town_bonus:jungle_day'
local JUNGLE_PARENT = 'stonehearth:buffs:deity_town_bonus:jungle_day'
-- The stock callback body the takeover replaces: file basename and its defined line span.
local JUNGLE_SRC, JUNGLE_LO, JUNGLE_HI = 'jungle_day_buff', 3, 13
local EV_GROWTH = 'stonehearth:growth_rate_may_have_changed'
V369.JUNGLE, V369.JUNGLE_PARENT = JUNGLE, JUNGLE_PARENT

-- Tokens: buff instance -> { player, restored } (weak keys); counts per player.
local _tokens = setmetatable({}, { __mode = 'k' })
local _count = {}
local _restored = {}
V369._tokens = _tokens
V369._count = _count

-- Seams for the cell/offline test: current weather, growth trigger, player of a buff.
V369._deps = {
   weather = function() return stonehearth.weather:get_current_weather() end,
   trigger = function() radiant.events.trigger(radiant, EV_GROWTH) end,
   player_of = function(buff)
      local e = buff._sv and buff._sv._entity
      local ok, pid = pcall(function() return radiant.entities.get_player_id(e) end)
      return (ok and pid) or 'player_1'
   end,
}

function V369.count(player_id)
   return _count[player_id] or 0
end

local function _register(buff, restored)
   local player = V369._deps.player_of(buff)
   _tokens[buff] = { player = player, restored = restored }
   local n = (_count[player] or 0) + 1
   _count[player] = n
   if restored then _restored[player] = (_restored[player] or 0) + 1 end
   if n == 1 then
      _c.first_tokens = _c.first_tokens + 1
      V369._deps.trigger()
   end
end

local function _retire(buff)
   local tok = _tokens[buff]
   if tok == nil then return false end
   _tokens[buff] = nil
   local n = (_count[tok.player] or 1) - 1
   if n <= 0 then
      _count[tok.player] = nil
      _c.last_tokens = _c.last_tokens + 1
      V369._deps.trigger()
   else
      _count[tok.player] = n
   end
   if tok.restored then
      local r = (_restored[tok.player] or 1) - 1
      if r <= 0 then _restored[tok.player] = nil else _restored[tok.player] = r end
   end
   return true
end

-- A weather state divided by the old composition (its mark) keeps its division until it is
-- replaced; the getter adds nothing on top of it.
local function _legacy(weather)
   return weather ~= nil and weather._sv ~= nil and weather._sv._aoc_v369_divided == true
end

local function _basename(short_src)
   local s = tostring(short_src):gsub('\\', '/')
   return s:match('([^/]+)%.lua$') or s
end

local function _pin(fn, name, src, lo, hi)
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(_basename(d.short_src) == src and d.linedefined == lo and d.lastlinedefined == hi,
      name .. ' drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   return fn
end

-- Non-asserting form of the pin for the loaded callback: a foreign body is a verdict, not an error.
local function _pinned(fn, src, lo, hi)
   if type(fn) ~= 'function' then return false end
   local ok, d = pcall(debug.getinfo, fn, 'S')
   return ok and type(d) == 'table' and _basename(d.short_src) == src and d.linedefined == lo and d.lastlinedefined == hi
end

-- The takeover decision for a buff whose script alias is the jungle one: the parent buff must be
-- the stock Day of Sprouting and the class the game loads for the alias must carry the stock
-- callback. Returns the loaded class (not yet constructed) or nil plus the reason counter name.
-- The class load is the same cached lookup stock performs; nothing is constructed here.
local function _owned_class(self)
   local sv = self._sv
   if not (type(sv) == 'table' and sv.uri == JUNGLE_PARENT) then return nil, 'other_parent' end
   local cls = radiant.mods.load_script(JUNGLE)
   if type(cls) ~= 'table' or not _pinned(cls.on_buff_added, JUNGLE_SRC, JUNGLE_LO, JUNGLE_HI) then
      return nil, 'foreign_callback'
   end
   return cls
end

-- Wraps the three seams on the live classes; exposed for the offline test. `Buff` is the live
-- buff class (V-510 may already own the script seam), `TS` the live town service class.
function V369._wrap(Buff, TS)
   assert(type(Buff) == 'table', 'Buff missing')
   assert(type(TS) == 'table', 'TownService missing')
   assert(rawget(Buff, '_aoc_v369') == nil and rawget(TS, '_aoc_v369') == nil, 'already patched')
   local stock_create, inner_create
   if rawget(Buff, '_aoc_v510') == true then
      stock_create = rawget(Buff, '_aoc_v510_old')
      inner_create = Buff._create_script_controller
   else
      stock_create = Buff._create_script_controller
      inner_create = stock_create
   end
   _pin(stock_create, '_create_script_controller', 'buff', 303, 312)
   local old_destroy_sc = _pin(Buff._destroy_script_controller, '_destroy_script_controller', 'buff', 314, 321)
   local old_growth = _pin(TS.calculate_growth_period, 'calculate_growth_period', 'ace_town_service', 8, 29)
   Buff._aoc_v369 = true
   TS._aoc_v369 = true
   Buff._aoc_v369_old = { create = inner_create, destroy_sc = old_destroy_sc }
   TS._aoc_v369_old_growth = old_growth

   -- Only the stock Day of Sprouting (parent data AND loaded callback) is owned here; every other
   -- script, and every other variant under the jungle alias, goes down the captured chain once.
   Buff._create_script_controller = function(self)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return inner_create(self)
      end
      if self._json == nil or self._json.script ~= JUNGLE then return inner_create(self) end
      local cls, why = _owned_class(self)
      if cls == nil then
         _c[why] = _c[why] + 1
         return inner_create(self)   -- unknown variant: stock semantics, no token, constructed once by the chain
      end
      -- Replica of stock :303-312 without the weather-dividing on_buff_added: the controller
      -- exists as shipped (other callers may read it), the bonus is owned by the token.
      self._script_controller = cls()
      if self._is_restore then _c.restores = _c.restores + 1 else _c.adds = _c.adds + 1 end
      _register(self, self._is_restore == true)
   end

   Buff._destroy_script_controller = function(self)
      if MPGate.latched() then
         _retire(self)   -- a token bound before a late latch is still ours
         return old_destroy_sc(self)
      end
      if _retire(self) then _c.removals = _c.removals + 1 end
      return old_destroy_sc(self)
   end

   -- The single bonus, applied once per call while the player has a live token.
   TS.calculate_growth_period = function(self, player_id, original_growth_period)
      local period = old_growth(self, player_id, original_growth_period)
      if MPGate.latched() then return period end
      if (_count[player_id] or 0) <= 0 then
         _c.skipped_no_token = _c.skipped_no_token + 1
         return period
      end
      if _legacy(V369._deps.weather()) then
         _c.legacy_skips = _c.legacy_skips + 1
         if _c.legacy_rows == 0 then
            _c.legacy_rows = 1
            log:always('V369 legacy weather state still carries the old division mark; no extra bonus is applied until the next weather switch replaces it')
         end
         return period
      end
      _c.applied = _c.applied + 1
      local cell = V369._cell_active
      if not cell then
         for buff in pairs(_tokens) do
            if buff._aoc_v369_cell == true and _tokens[buff].player == player_id then cell = true; break end
         end
      end
      if cell then
         _c.cell_applied = _c.cell_applied + 1
      elseif _c.delivered == 0 and (_restored[player_id] or 0) > 0 then
         _c.delivered = 1
         log:always('V369 DELIVERED #1 Day of Sprouting restored from a save: growth keeps exactly one 3x bonus for %s (the shipped script would have divided the saved weather multiplier again on this load)', tostring(player_id))
      end
      return period / 3
   end

   MPGate.subscribe('v369', function()
      local n = 0
      for buff in pairs(_tokens) do _tokens[buff] = nil; n = n + 1 end
      for k in pairs(_count) do _count[k] = nil end
      for k in pairs(_restored) do _restored[k] = nil end
      _c.retired_mp = _c.retired_mp + n
      if n > 0 then V369._deps.trigger() end
   end)
end

-- V369CELL (gate v369_cell): synthetic jungle buffs on the REAL Buff class through the installed
-- seam, the REAL script class the game loads for the alias and the REAL getter of the live town
-- service, against a fake weather seam. Arms: no token -> base; one token -> /3 once and the
-- stock callback did NOT run (the live weather state is untouched); a second token -> still /3
-- (no stacking); a restored token counts; other scripts pass the chain; removing one keeps the
-- bonus, removing the last ends it with an invalidation; a legacy-marked weather adds nothing;
-- clean; a foreign callback under the jungle alias runs the chain once without a token; another
-- parent buff with the stock script runs the chain once without a token (the live weather it
-- divides is restored afterwards).
local function _run_cell()
   local Buff = radiant.mods.require('stonehearth.components.buffs.buff')
   assert(rawget(Buff, '_aoc_v369') == true, 'cell requires the fix installed')
   local fails = {}
   local function check(cond, name) if not cond then fails[#fails + 1] = name end end
   local saved = V369._deps
   local triggers = 0
   local weather = { _sv = { plant_growth_time_multiplier = 1 } }
   local PID = 'aoc_v369_cell_player'
   V369._deps = { weather = function() return weather end, trigger = function() triggers = triggers + 1 end, player_of = function() return PID end }
   local saved_load = radiant.mods.load_script
   local town = stonehearth.town
   local function growth() return town:calculate_growth_period(PID, 300) end
   -- the live weather state: the stock callback divides it, the owned path must leave it alone
   local live = stonehearth.weather:get_current_weather()
   local live_m0 = live and live._sv and live._sv.plant_growth_time_multiplier
   local function live_m() return live and live._sv and live._sv.plant_growth_time_multiplier end
   local c0 = { other_parent = _c.other_parent, foreign_callback = _c.foreign_callback }
   V369._cell_active = true
   local ok, err = pcall(function()
      local function mk(restore, uri, script)
         return setmetatable({ _json = { script = script or JUNGLE }, _is_restore = restore, _sv = { _entity = {}, uri = uri or JUNGLE_PARENT }, _aoc_v369_cell = true }, { __index = Buff })
      end
      local base = growth()
      check(V369.count(PID) == 0, 'arm0: inga tokens')
      local a = mk(false); a:_create_script_controller()
      check(V369.count(PID) == 1 and triggers == 1 and a._script_controller ~= nil and live_m() == live_m0, 'arm1: forsta token -> invalidering, stockcallbacken kors inte')
      local g1 = growth()
      check(math.abs(g1 - base / 3) < 1e-6, 'arm2: en token -> /3 (' .. tostring(g1) .. ' vs ' .. tostring(base) .. ')')
      local b = mk(false); b:_create_script_controller()
      check(V369.count(PID) == 2 and triggers == 1 and math.abs(growth() - base / 3) < 1e-6, 'arm3: andra token staplar inte')
      local r = mk(true); r:_create_script_controller()
      check(V369.count(PID) == 3 and math.abs(growth() - base / 3) < 1e-6, 'arm4: restore-token raknas, fortfarande /3')
      local other = mk(false, nil, 'stonehearth:buff_scripts:other')
      radiant.mods.load_script = function() return function() return {} end end
      other:_create_script_controller()
      radiant.mods.load_script = saved_load
      check(other._script_controller ~= nil and V369.count(PID) == 3, 'arm5: andra skript passerar kedjan')
      a:_destroy_script_controller(); r:_destroy_script_controller()
      check(V369.count(PID) == 1 and triggers == 1 and math.abs(growth() - base / 3) < 1e-6, 'arm6: inte sista token -> bonus kvar')
      b:_destroy_script_controller()
      check(V369.count(PID) == 0 and triggers == 2 and math.abs(growth() - base) < 1e-6, 'arm7: sista token -> invalidering, basen tillbaka')
      local l = mk(false); l:_create_script_controller()
      weather._sv._aoc_v369_divided = true
      check(math.abs(growth() - base) < 1e-6 and _c.legacy_skips >= 1, 'arm8: legacy-markerat vader -> ingen extra bonus')
      weather._sv._aoc_v369_divided = nil
      l:_destroy_script_controller()
      check(V369.count(PID) == 0, 'arm9: rent efter cellen')
      -- arm10: the jungle alias with a foreign callback -> the captured chain runs it once, no token
      local foreign_added = 0
      radiant.mods.load_script = function(script)
         if script == JUNGLE then
            return setmetatable({ on_buff_added = function() foreign_added = foreign_added + 1 end }, { __call = function(t) return t end })
         end
         return saved_load(script)
      end
      local f = mk(false)
      local okf, errf = pcall(function() f:_create_script_controller() end)
      radiant.mods.load_script = saved_load
      check(okf and foreign_added == 1 and V369.count(PID) == 0 and _c.foreign_callback == c0.foreign_callback + 1 and f._script_controller ~= nil,
         'arm10: frammande callback under jungle-aliaset -> kedjan en gang, ingen token (' .. tostring(errf) .. ')')
      f:_destroy_script_controller()
      -- arm11: another parent buff with the stock script -> the captured chain runs the stock callback once
      -- (it divides the live weather state), no token; the live value is restored below
      local o = mk(false, 'aoc:v369:cell:other_parent'); o:_create_script_controller()
      local divided = live_m0 == nil or (live_m() ~= nil and math.abs(live_m() - live_m0 / 3) < 1e-9)
      check(divided and V369.count(PID) == 0 and _c.other_parent == c0.other_parent + 1 and o._script_controller ~= nil,
         'arm11: annan parent-uri med stockskriptet -> stockkedjan en gang, ingen token (live ' .. tostring(live_m0) .. '->' .. tostring(live_m()) .. ')')
      o:_destroy_script_controller()
   end)
   if live and live._sv and live_m0 ~= nil then
      live._sv.plant_growth_time_multiplier = live_m0
      if live.__saved_variables and live.__saved_variables.mark_changed then live.__saved_variables:mark_changed() end
      radiant.events.trigger(radiant, EV_GROWTH)
   end
   V369._cell_active = false
   radiant.mods.load_script = saved_load
   V369._deps = saved
   if not ok then fails[#fails + 1] = 'kast: ' .. tostring(err) end
   log:always('V369CELL %s arms=12%s', #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

local function _install()
   local Buff = radiant.mods.require('stonehearth.components.buffs.buff')
   local TS = radiant.mods.require('stonehearth.services.server.town.town_service')
   V369._wrap(Buff, TS)
   -- A legacy save: the running weather state still carries the old division mark.
   if _legacy(V369._deps.weather()) then
      _c.legacy_rows = 1
      log:always('V369 legacy weather state still carries the old division mark; no extra bonus is applied until the next weather switch replaces it')
   end
end

function V369.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v369_fix', true) ~= true then
      log:always('PATCH v369_fix SKIPPED (kill switch mods.aoc.v369_fix=false)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v369_fix SKIPPED (ACE not present; the growth getter seam is ACE-owned -- vanilla form not built)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v369_fix %s', ok and 'INSTALLED (Day of Sprouting owned per buff instance: one 3x growth bonus per player in the town growth getter, no stacking, restore rebuilds the count, legacy divided weather left alone; takeover only for the stock parent buff with the stock callback, other variants run stock; MP runs stock)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v369', _c) end)
      if radiant.util.get_config('v369_cell', false) == true then
         -- A fresh benchmark world never fires radiant:game_loaded: arm on whichever world event
         -- comes first (as the V-510 cell does) and run one loop later, when the weather exists.
         local fired = false
         local function arm()
            if fired then return end
            fired = true
            radiant.on_game_loop_once('v369 cell', function()
               local okc, errc = pcall(_run_cell)
               if not okc then log:always('V369CELL FAIL arms=12 fails=[kast: %s]', tostring(errc)) end
            end)
         end
         radiant.events.listen_once(radiant, 'aoc:benchmark:world_ready', arm)
         radiant.events.listen_once(radiant, 'radiant:new_game', arm)
         radiant.events.listen_once(radiant, 'radiant:game_loaded', arm)
      end
   end
end

return V369
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file d061e15b
