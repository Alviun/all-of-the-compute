--[[
   V-460 host cell (throwaway worlds only; RPC aoc:drive_v460, gated by
   mods.aoc.drive_rpc). Vanilla-only receipt for v460_growth_fix: plants n
   real stock crops (stonehearth:crops:turnip_crop, 12 stages, no growth
   checker), drives each to its terminal stage through the stock _grow body,
   then fires the exact seam the fix guards (_set_growth_timer on a finished
   plant) and destroys the crop.

   Oracle per crop after the terminal _grow:
     timer_nil_at_finish  fix: stock _grow's final _set_growth_timer was refused
                          (no rearm); control: stock rearmed a persistent timer
     rearmed_at_seam      a direct _set_growth_timer on the finished plant
                          created a timer (control) or was refused (fix)
     attempts_stable      the seam never touches growth_attempts (both legs)
   Fix leg PASS: timer_nil_at_finish == n, rearmed == 0, finished == n,
   destroyed == n, err == 0. Control leg PASS (positive control): finished == n,
   timer_nil_at_finish == 0, rearmed == n, destroyed == n, err == 0.
   Row: V460CELL PASS|FAIL leg=<fix|control> n=.. finished=.. timer_nil=..
   rearmed=.. attempts_stable=.. destroyed=.. err=.. skips=.. delegated=..
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v460cell'))

local CROP = 'stonehearth:crops:turnip_crop'
local MAX_GROWS = 40

local function _P3(x, y, z) return _radiant.csg.Point3(x, y, z) end

local function _anchor(player_id)
   local Cube3 = _radiant.csg.Cube3
   local cube = Cube3(_P3(-256, -64, -256), _P3(256, 128, 256))
   for _, e in pairs(radiant.terrain.get_entities_in_cube(cube)) do
      if e and e:is_valid() and radiant.entities.get_player_id(e) == player_id and e:get_component('stonehearth:job') then
         return radiant.entities.get_world_grid_location(e)
      end
   end
   return nil
end

-- Drives one crop; returns a result table, never throws.
local function _drive_one(e)
   local r = { finished = false, timer_nil_at_finish = false, rearmed = false, attempts_stable = false, destroyed = false, grows = 0, err = '' }
   local ok, err = pcall(function()
      local gc = e:get_component('stonehearth:growing')
      assert(gc, 'no growing component')
      assert(type(gc._grow) == 'function' and type(gc._set_growth_timer) == 'function', 'growing seams missing')
      while not gc:is_finished() and r.grows < MAX_GROWS do
         gc:_grow()
         r.grows = r.grows + 1
      end
      r.finished = gc:is_finished()
      assert(r.finished, 'crop never finished after ' .. r.grows .. ' grows')
      r.timer_nil_at_finish = (gc._sv.growth_timer == nil)
      -- the exact seam: a later fire on a finished plant reaches the setter
      local attempts = gc._sv.growth_attempts
      if gc._sv.growth_timer then gc._sv.growth_timer:destroy(); gc._sv.growth_timer = nil end
      gc:_set_growth_timer()
      r.rearmed = (gc._sv.growth_timer ~= nil)
      r.attempts_stable = (gc._sv.growth_attempts == attempts)
   end)
   if not ok then r.err = tostring(err) end
   local okD = pcall(function() radiant.entities.destroy_entity(e) end)
   r.destroyed = okD and (not e:is_valid())
   return r
end

-- Remaining legs (G-781/G-787 readback): pause/speed, checker stall, a
-- foreign wrapper on top of the fix, the save half of save/load and the
-- load-side attach. Each plants real turnips through the same stock path as
-- the growth arms and fires the exact seam (_set_growth_timer) once.

local function _plant(anchor, i)
   local e = radiant.entities.create_entity(CROP, { owner = 'player_1' })
   local p = radiant.terrain.get_point_on_terrain(_P3(anchor.x - 4 - (i % 12), anchor.y, anchor.z - 4 - math.floor(i / 12)))
   radiant.terrain.place_entity(e, p)
   return e, e:get_component('stonehearth:growing')
end

local function _finish(gc)
   local grows = 0
   while not gc:is_finished() and grows < MAX_GROWS do
      gc:_grow()
      grows = grows + 1
   end
   return gc:is_finished(), grows
end

-- One direct fire of the guarded setter on a plant; true when a timer exists afterwards.
local function _seam(gc)
   if gc._sv.growth_timer then gc._sv.growth_timer:destroy(); gc._sv.growth_timer = nil end
   gc:_set_growth_timer()
   return gc._sv.growth_timer ~= nil
end

local function _kv(out, keys)
   local parts = {}
   for _, k in ipairs(keys) do parts[#parts + 1] = k .. '=' .. tostring(out[k]) end
   return table.concat(parts, ' ')
end

-- Game speed 0 (paused), 1 and 3: the finished gate must not depend on speed.
function CELL.pause(leg)
   local out = { arm = 'pause', leg = leg, finished = false, refused = 0, rearmed = 0, speeds = '', restored = false, err = '' }
   local gs = stonehearth.game_speed
   local orig = gs:get_game_speed()
   local ok, err = pcall(function()
      local anchor = assert(_anchor('player_1'), 'no citizen anchor')
      local e, gc = _plant(anchor, 1)
      out.finished = _finish(gc)
      local tried = {}
      for _, sp in ipairs({ 0, 1, 3 }) do
         gs:set_game_speed(sp, false)
         local rearmed = _seam(gc)
         if rearmed then out.rearmed = out.rearmed + 1 else out.refused = out.refused + 1 end
         tried[#tried + 1] = sp .. ':' .. (rearmed and 'rearm' or 'nil')
      end
      out.speeds = table.concat(tried, ',')
      if gc._sv.growth_timer then gc._sv.growth_timer:destroy(); gc._sv.growth_timer = nil end
      radiant.entities.destroy_entity(e)
   end)
   pcall(function() gs:set_game_speed(orig, false) end)
   out.restored = (gs:get_game_speed() == orig)
   if not ok then out.err = tostring(err) end
   if leg == 'fix' then
      out.pass = out.finished and out.err == '' and out.restored and out.refused == 3 and out.rearmed == 0
   else
      out.pass = out.finished and out.err == '' and out.restored and out.rearmed == 3
   end
   log:always('V460CELL PAUSE %s %s', out.pass and 'PASS' or 'FAIL', _kv(out, { 'leg', 'finished', 'refused', 'rearmed', 'speeds', 'restored', 'err' }))
   return out
end

-- A growth checker that stalls: an unfinished stall must still rearm (stock,
-- both legs); a stall at the terminal stage reaches the setter but must not
-- rearm a finished plant (fix).
function CELL.checker(leg)
   local out = { arm = 'checker', leg = leg, stage_stable = false, stall_attempts = 0, stall_rearmed = false, finished = false,
                 terminal_rearmed = false, err = '' }
   local ok, err = pcall(function()
      local anchor = assert(_anchor('player_1'), 'no citizen anchor')
      local e, gc = _plant(anchor, 2)
      local stage0, att0 = gc._sv.current_growth_stage, gc._sv.growth_attempts
      gc._growth_check_script = { growth_check = function() return gc._sv.current_growth_stage end }
      gc:_grow()
      out.stage_stable = (gc._sv.current_growth_stage == stage0)
      out.stall_attempts = gc._sv.growth_attempts - att0
      out.stall_rearmed = (gc._sv.growth_timer ~= nil)
      gc._growth_check_script = nil
      out.finished = _finish(gc)
      gc._growth_check_script = { growth_check = function() return #gc._growth_stages end }
      if gc._sv.growth_timer then gc._sv.growth_timer:destroy(); gc._sv.growth_timer = nil end
      gc:_grow()
      out.terminal_rearmed = (gc._sv.growth_timer ~= nil)
      if gc._sv.growth_timer then gc._sv.growth_timer:destroy(); gc._sv.growth_timer = nil end
      radiant.entities.destroy_entity(e)
   end)
   if not ok then out.err = tostring(err) end
   local common = out.err == '' and out.stage_stable and out.stall_attempts == 1 and out.stall_rearmed and out.finished
   out.pass = common and ((leg == 'fix' and not out.terminal_rearmed) or (leg ~= 'fix' and out.terminal_rearmed))
   log:always('V460CELL CHECKER %s %s', out.pass and 'PASS' or 'FAIL', _kv(out, { 'leg', 'stage_stable', 'stall_attempts', 'stall_rearmed', 'finished', 'terminal_rearmed', 'err' }))
   return out
end

-- A foreign wrapper installed on top of the live setter after the fix: the
-- finished gate underneath still holds and the slot is restored exactly.
function CELL.foreign(leg)
   local out = { arm = 'foreign', leg = leg, finished = false, foreign_calls = 0, rearmed = false, restored = false, err = '' }
   local GC = radiant.mods.require('stonehearth.components.growing.growing_component')
   local live = GC._set_growth_timer
   local ok, err = pcall(function()
      GC._set_growth_timer = function(self, ...)
         out.foreign_calls = out.foreign_calls + 1
         return live(self, ...)
      end
      local anchor = assert(_anchor('player_1'), 'no citizen anchor')
      local e, gc = _plant(anchor, 3)
      out.finished = _finish(gc)
      out.rearmed = _seam(gc)
      if gc._sv.growth_timer then gc._sv.growth_timer:destroy(); gc._sv.growth_timer = nil end
      radiant.entities.destroy_entity(e)
   end)
   GC._set_growth_timer = live
   out.restored = (GC._set_growth_timer == live)
   if not ok then out.err = tostring(err) end
   local common = out.err == '' and out.finished and out.foreign_calls >= 1 and out.restored
   out.pass = common and ((leg == 'fix' and not out.rearmed) or (leg ~= 'fix' and out.rearmed))
   log:always('V460CELL FOREIGN %s %s', out.pass and 'PASS' or 'FAIL', _kv(out, { 'leg', 'finished', 'foreign_calls', 'rearmed', 'restored', 'err' }))
   return out
end

-- Save half: two finished turnips left alive for the client save; the load
-- half (attach) judges what restore did with them.
function CELL.save(leg)
   local out = { arm = 'save', leg = leg, planted = 0, finished = 0, timer_nil = 0, ids = '', err = '' }
   local ids = {}
   local ok, err = pcall(function()
      local anchor = assert(_anchor('player_1'), 'no citizen anchor')
      for i = 1, 2 do
         local e, gc = _plant(anchor, 10 + i)
         out.planted = out.planted + 1
         if _finish(gc) then out.finished = out.finished + 1 end
         if gc._sv.growth_timer == nil then out.timer_nil = out.timer_nil + 1 end
         ids[#ids + 1] = tostring(e:get_id())
      end
   end)
   out.ids = table.concat(ids, ',')
   if not ok then out.err = tostring(err) end
   out.pass = out.err == '' and out.planted == 2 and out.finished == 2 and ((leg == 'fix' and out.timer_nil == 2) or (leg ~= 'fix' and out.timer_nil == 0))
   log:always('V460CELL SAVEPREP %s %s', out.pass and 'PASS' or 'FAIL', _kv(out, { 'leg', 'planted', 'finished', 'timer_nil', 'ids', 'err' }))
   return out
end

-- Load half: every finished turnip in the loaded world. Fix: restore's _start
-- reached the guarded setter and left no timer; the seam stays refused.
-- Control: the persisted timer survived the load and the seam rearms.
function CELL.attach(leg)
   local out = { arm = 'attach', leg = leg, crops = 0, finished = 0, timer_nil = 0, seam_rearmed = 0, ids = '', err = '' }
   local ids = {}
   local ok, err = pcall(function()
      local cube = _radiant.csg.Cube3(_P3(-256, -64, -256), _P3(256, 128, 256))
      for _, e in pairs(radiant.terrain.get_entities_in_cube(cube)) do
         if e and e:is_valid() and e:get_uri() == CROP then
            local gc = e:get_component('stonehearth:growing')
            if gc and gc:is_finished() then
               out.crops = out.crops + 1
               out.finished = out.finished + 1
               if gc._sv.growth_timer == nil then out.timer_nil = out.timer_nil + 1 end
               if _seam(gc) then out.seam_rearmed = out.seam_rearmed + 1 end
               if gc._sv.growth_timer then gc._sv.growth_timer:destroy(); gc._sv.growth_timer = nil end
               ids[#ids + 1] = tostring(e:get_id())
            end
         end
      end
   end)
   out.ids = table.concat(ids, ',')
   if not ok then out.err = tostring(err) end
   if leg == 'fix' then
      out.pass = out.err == '' and out.crops >= 2 and out.timer_nil == out.crops and out.seam_rearmed == 0
   else
      out.pass = out.err == '' and out.crops >= 2 and out.timer_nil == 0 and out.seam_rearmed == out.crops
   end
   log:always('V460CELL LOAD %s %s', out.pass and 'PASS' or 'FAIL', _kv(out, { 'leg', 'crops', 'finished', 'timer_nil', 'seam_rearmed', 'ids', 'err' }))
   return out
end

-- Natural-growth half (G-805 residual on the G-803 path): plants stock crops
-- and lets ONLY their own growth timers run. stonehearth:crops:tester_crop is a
-- stock alias with two stages of 10 game minutes and no season preference, so
-- it reaches its terminal stage inside a short window; its terminal _grow then
-- reaches the guarded setter through the real calendar-timer path (no manual
-- _grow here). A turnip is planted beside them for the record only (12 stages
-- of 5.5 h, out of season x2: it cannot finish in the window).
local NAT_CROP = 'stonehearth:crops:tester_crop'
local NATURAL = { crops = {}, turnip = nil }

function CELL.natural(leg)
   local out = { arm = 'natural', leg = leg, planted = 0, ids = '', turnip = '', err = '' }
   local ids = {}
   local ok, err = pcall(function()
      local anchor = assert(_anchor('player_1'), 'no citizen anchor')
      for i = 1, 3 do
         local e = radiant.entities.create_entity(NAT_CROP, { owner = 'player_1' })
         local p = radiant.terrain.get_point_on_terrain(_P3(anchor.x - 4 - i, anchor.y, anchor.z + 6))
         radiant.terrain.place_entity(e, p)
         NATURAL.crops[#NATURAL.crops + 1] = e
         ids[#ids + 1] = tostring(e:get_id())
         out.planted = out.planted + 1
      end
      local t = _plant(anchor, 30)
      NATURAL.turnip = t
      out.turnip = tostring(t:get_id())
   end)
   out.ids = table.concat(ids, ',')
   if not ok then out.err = tostring(err) end
   out.pass = out.err == '' and out.planted == 3
   log:always('V460CELL NATURAL %s %s', out.pass and 'PASS' or 'FAIL', _kv(out, { 'leg', 'planted', 'ids', 'turnip', 'err' }))
   return out
end

-- Read-only status of the naturally growing crops (polled by the driver):
-- stages, attempts, live timers, and the module counters.
function CELL.natural_status(leg)
   local out = { arm = 'natural_status', leg = leg, crops = 0, finished = 0, timer_live = 0, attempts = '', stages = '', turnip_stage = '', skips = 0, delegated = 0, err = '' }
   local ok, err = pcall(function()
      local at, st = {}, {}
      for _, e in ipairs(NATURAL.crops) do
         if e:is_valid() then
            local gc = e:get_component('stonehearth:growing')
            out.crops = out.crops + 1
            if gc:is_finished() then out.finished = out.finished + 1 end
            if gc._sv.growth_timer then out.timer_live = out.timer_live + 1 end
            at[#at + 1] = tostring(gc._sv.growth_attempts)
            st[#st + 1] = tostring(gc._sv.current_growth_stage)
         end
      end
      out.attempts = table.concat(at, '/')
      out.stages = table.concat(st, '/')
      local t = NATURAL.turnip
      if t and t:is_valid() then
         local g = t:get_component('stonehearth:growing')
         out.turnip_stage = tostring(g._sv.current_growth_stage) .. (g:is_finished() and 'F' or '')
      end
      local c = require('patches.v460_growth_fix').counters or {}
      out.skips = c.v460_finished_skips or 0
      out.delegated = c.v460_delegated or 0
   end)
   if not ok then out.err = tostring(err) end
   out.pass = out.err == ''
   return out
end

local ARMS = { pause = CELL.pause, checker = CELL.checker, foreign = CELL.foreign, save = CELL.save, attach = CELL.attach,
               natural = CELL.natural, natural_status = CELL.natural_status }

function CELL.drive(leg, n)
   leg = tostring(leg or 'fix')
   if type(n) == 'string' and ARMS[n] then
      return ARMS[n](leg)
   end
   n = tonumber(n) or 23
   -- `count`, never `n`: a response table with an `n` key is serialized as an
   -- array and reaches the driver without its named fields (batch19 parse loss).
   local out = { leg = leg, count = n, finished = 0, timer_nil = 0, rearmed = 0, attempts_stable = 0, destroyed = 0, err = 0, first_err = '' }
   local anchor = _anchor('player_1')
   assert(anchor, 'no citizen anchor')
   for i = 1, n do
      local e = radiant.entities.create_entity(CROP, { owner = 'player_1' })
      local p = radiant.terrain.get_point_on_terrain(_P3(anchor.x + 4 + (i % 12), anchor.y, anchor.z + 4 + math.floor(i / 12)))
      radiant.terrain.place_entity(e, p)
      local r = _drive_one(e)
      if r.finished then out.finished = out.finished + 1 end
      if r.timer_nil_at_finish then out.timer_nil = out.timer_nil + 1 end
      if r.rearmed then out.rearmed = out.rearmed + 1 end
      if r.attempts_stable then out.attempts_stable = out.attempts_stable + 1 end
      if r.destroyed then out.destroyed = out.destroyed + 1 end
      if r.err ~= '' then out.err = out.err + 1; if out.first_err == '' then out.first_err = r.err end end
   end
   local V460 = require 'patches.v460_growth_fix'
   local c = V460.counters
   out.skips = c.v460_finished_skips
   out.delegated = c.v460_delegated
   local pass
   if leg == 'fix' then
      pass = out.finished == n and out.timer_nil == n and out.rearmed == 0 and out.attempts_stable == n and out.destroyed == n and out.err == 0 and out.skips >= n
   else
      pass = out.finished == n and out.timer_nil == 0 and out.rearmed == n and out.attempts_stable == n and out.destroyed == n and out.err == 0 and out.skips == 0
   end
   out.pass = pass
   log:always('V460CELL %s leg=%s n=%d finished=%d timer_nil=%d rearmed=%d attempts_stable=%d destroyed=%d err=%d skips=%d delegated=%d%s',
      pass and 'PASS' or 'FAIL', leg, n, out.finished, out.timer_nil, out.rearmed, out.attempts_stable, out.destroyed, out.err, out.skips, out.delegated,
      out.first_err ~= '' and (' first_err=' .. out.first_err) or '')
   return out
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 384fea56
