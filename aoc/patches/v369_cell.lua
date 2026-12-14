--[[
   V-369 real save/load cell (route aoc:drive_v369 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only). Codex G-922: the synthetic 12-arm cell is model evidence; the remaining
   leg is a REAL Hearth/buff lifetime over save/load. The cell gives one real citizen the real Day of
   Sprouting buff (stonehearth:buffs:deity_town_bonus:jungle_day, persistent 24h) through the real buffs
   component; the driver saves the world; the load legs read the restored state.
     setup   the buff on a real citizen; token count, the getter's ratio to its stock base, the live
             weather multiplier before/after (the fix leaves it; stock divides it)
     state   the same facts right before the save
     verify  after a load: citizen and buff still there, token count rebuilt (fix), weather multiplier
             equal to the saved one (fix) or divided again (stock), ratio 1/3 (fix, one bonus) or 1/9
             (stock: the saved division plus the restore's), the module's restore/adds counters
   Provenance: the buff is added by the cell, but the load path is the product's (a restored buff
   instance); the module's own `V369 DELIVERED #1` (restored token) is the product receipt in the fix
   load leg and is counted by the driver from the log, not consumed here.
]]

local CELL = {}
local BUFF = 'stonehearth:buffs:deity_town_bonus:jungle_day'
local PID = 'player_1'

local fx = {}

local function _first_citizen()
   local pop = stonehearth.population:get_population(PID)
   for _, c in pop:get_citizens():each() do
      if c and c:is_valid() then return c end
   end
   return nil
end

local function _weather_mult()
   local ok, m = pcall(function()
      local w = stonehearth.weather:get_current_weather()
      return w and w._sv and w._sv.plant_growth_time_multiplier
   end)
   if ok and m ~= nil then return m end
   return -1
end

local function _growth(out, prefix)
   local TS = radiant.mods.require('stonehearth.services.server.town.town_service')
   local town = stonehearth.town
   local ok, err = pcall(function()
      out[prefix .. '_growth'] = town:calculate_growth_period(PID, 300)
      local old = rawget(TS, '_aoc_v369_old_growth')
      out[prefix .. '_base'] = old and old(town, PID, 300) or town:calculate_growth_period(PID, 300)
      out[prefix .. '_ratio_x100'] = math.floor(out[prefix .. '_growth'] / out[prefix .. '_base'] * 100 + 0.5)
   end)
   if not ok then out[prefix .. '_growth_err'] = tostring(err) end
end

local function _module(out)
   pcall(function()
      local V = require 'patches.v369_sproutingowner'
      out.count = V.count(PID)
      local c = V.counters
      out.c_adds, out.c_restores, out.c_removals, out.c_applied, out.c_delivered, out.c_legacy_skips = c.adds, c.restores, c.removals, c.applied, c.delivered, c.legacy_skips
      out.c_other_parent, out.c_foreign_callback = c.other_parent, c.foreign_callback
   end)
   pcall(function()
      local Buff = radiant.mods.require('stonehearth.components.buffs.buff')
      out.fix_installed_n = rawget(Buff, '_aoc_v369') == true and 1 or 0
   end)
end

local function _buff_facts(out, prefix, citizen)
   out[prefix .. '_citizen_valid_n'] = (citizen and citizen:is_valid()) and 1 or 0
   out[prefix .. '_has_buff_n'] = (citizen and citizen:is_valid() and radiant.entities.has_buff(citizen, BUFF)) and 1 or 0
   out[prefix .. '_weather_mult'] = _weather_mult()
end

function CELL.setup(arg)
   local ok, r = pcall(function()
      local out = {}
      local who = _first_citizen()
      assert(who, 'no citizen')
      fx.who = who
      out.citizen_id = who:get_id()
      _module(out)
      out.count_before = out.count
      out.mult_before = _weather_mult()
      _growth(out, 'before')
      radiant.entities.add_buff(who, BUFF)
      _buff_facts(out, 'after', who)
      _module(out)
      _growth(out, 'after')
      return out
   end)
   if not ok then return { ok = false, ok_n = 0, err = tostring(r) } end
   r.ok = true; r.ok_n = 1
   return r
end

function CELL.state(arg)
   local out = {}
   local who = fx.who or (arg and arg.citizen_id and radiant.entities.get_entity(tonumber(arg.citizen_id)))
   _buff_facts(out, 'now', who)
   _module(out)
   _growth(out, 'now')
   out.ok = true; out.ok_n = 1
   return out
end

function CELL.verify(arg)
   local out = {}
   local ok, err = pcall(function()
      local who = radiant.entities.get_entity(tonumber(arg and arg.citizen_id) or -1)
      _buff_facts(out, 'loaded', who)
      _module(out)
      _growth(out, 'loaded')
      -- the saved multiplier travels in the sidecar; the driver compares. A weather state without the field
      -- reads -1 here (nil in the game): the shipped script then writes (nil or 1) / 3, so "divided again" means
      -- 1/3 from nil and saved/3 otherwise; "equal" includes both still unset.
      local saved = tonumber(arg and arg.weather_mult) or -1
      local loaded = out.loaded_weather_mult
      out.saved_weather_mult = saved
      out.mult_equal_n = ((loaded == -1 and saved == -1) or (loaded ~= -1 and saved ~= -1 and math.abs(loaded - saved) < 1e-9)) and 1 or 0
      local expected_divided = (saved == -1) and (1 / 3) or (saved / 3)
      out.mult_divided_n = (loaded ~= -1 and math.abs(loaded - expected_divided) < 1e-9) and 1 or 0
   end)
   if not ok then out.err = tostring(err) end
   out.ok = true; out.ok_n = 1
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v369_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7be3fb34
