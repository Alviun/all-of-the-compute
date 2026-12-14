--[[
   Load fuss census (gate mods.aoc.loadfuss_census, default OFF; server; read-only). Alviun 2026-11-27: on a loaded save
   the hearthlings "freak out" for the first seconds (a farmer picks fertilizer up and puts it down on a field several
   times). It arms itself at radiant:game_loaded, independent of mods.aoc.patches_enabled, so the same census runs with
   AOC's patches on and off.
   For WINDOW_S seconds of real time after the load, every citizen of every non-NPC population: each carrying change
   (the stock carry_block's own async event) with what is carried after it, and every change of the AI status text key
   (sampled every TICK_MS). LOADFUSS SEC rows per second, LOADFUSS WHO rows for the busiest citizens with their status
   sequence, one LOADFUSS FINAL row. Nothing is written to any entity; the listeners are destroyed at FINAL.
]]

local LF = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('loadfuss'))
local TICK_MS, WINDOW_S, TOP = 250, 20, 8
local _armed, _done = false, false
local _ticks, _interval = 0, nil
local _who = {}          -- id -> { name, job, carry, status, last_key, last_carry, seq }
local _sec = {}          -- second -> { carry, status }
local _listeners = {}

local function _short(s)
   s = tostring(s or '')
   return (s:gsub('^stonehearth_ace:ai%.actions%.status_text%.', ''):gsub('^stonehearth:ai%.actions%.status_text%.', ''):gsub('^stonehearth:jobs:', ''):gsub('^stonehearth_ace:jobs:', ''))
end
local function _sec_of() return math.floor(_ticks * TICK_MS / 1000) end
local function _bucket(s)
   local b = _sec[s]
   if not b then b = { carry = 0, status = 0 }; _sec[s] = b end
   return b
end
local function _carried(e)
   local cb = e:get_component('stonehearth:carry_block')
   local it = cb and cb.get_carrying and cb:get_carrying()
   return it and it:is_valid() and _short(it:get_uri()) or '-'
end

local function _each_citizen(fn)
   for player_id, pop in pairs(stonehearth.population:get_all_populations()) do
      if not (pop.is_npc and pop:is_npc()) then
         local cits = pop.get_citizens and pop:get_citizens()
         if cits then
            for id, e in cits:each() do
               if e and e:is_valid() then fn(id, e) end
            end
         end
      end
   end
end

local function _final()
   if _done then return end
   _done = true
   if _interval then _interval:destroy(); _interval = nil end
   for _, l in ipairs(_listeners) do pcall(function() l:destroy() end) end
   _listeners = {}
   local tc, ts = 0, 0
   for s = 0, WINDOW_S - 1 do
      local b = _sec[s] or { carry = 0, status = 0 }
      tc, ts = tc + b.carry, ts + b.status
      log:always('LOADFUSS SEC s=%d carry_changes=%d status_changes=%d', s, b.carry, b.status)
   end
   local list = {}
   for _, w in pairs(_who) do list[#list + 1] = w end
   table.sort(list, function(a, b) return (a.carry * 3 + a.status) > (b.carry * 3 + b.status) end)
   for i = 1, math.min(TOP, #list) do
      local w = list[i]
      log:always('LOADFUSS WHO %s job=%s carry_changes=%d status_changes=%d seq=%s', w.name, w.job, w.carry, w.status, table.concat(w.seq, ' > '))
   end
   log:always('LOADFUSS FINAL citizens=%d carry_changes=%d status_changes=%d window_s=%d patches_enabled=%s', #list, tc, ts, WINDOW_S,
      tostring(radiant.util.get_config('patches_enabled', true)))
end

local function _tick()
   if _done then return end
   _ticks = _ticks + 1
   local s = _sec_of()
   if s >= WINDOW_S then _final() return end
   _each_citizen(function(id, e)
      local w = _who[id]
      if not w then return end
      local ai = e:get_component('stonehearth:ai')
      local key = _short(ai and ai._sv and ai._sv.status_text_key or nil)
      if key ~= w.last_key then
         w.last_key = key
         w.status = w.status + 1
         _bucket(s).status = _bucket(s).status + 1
         if #w.seq < 24 then w.seq[#w.seq + 1] = string.format('%.1f:%s', _ticks * TICK_MS / 1000, key ~= '' and key or '(none)') end
      end
   end)
end

function LF.arm()
   if _armed then return end
   _armed = true
   if radiant.util.get_config('loadfuss_census', false) ~= true then return end
   _each_citizen(function(id, e)
      local jc = e:get_component('stonehearth:job')
      local ai = e:get_component('stonehearth:ai')
      local w = { name = tostring(radiant.entities.get_custom_name and radiant.entities.get_custom_name(e) or id):gsub('%s', '_'),
                  job = _short(jc and jc.get_job_uri and jc:get_job_uri() or ''), carry = 0, status = 0,
                  last_key = _short(ai and ai._sv and ai._sv.status_text_key or nil), last_carry = _carried(e), seq = {} }
      w.seq[1] = '0.0:' .. (w.last_key ~= '' and w.last_key or '(none)') .. '/' .. w.last_carry
      _who[id] = w
      _listeners[#_listeners + 1] = radiant.events.listen(e, 'stonehearth:carry_block:carrying_changed', function()
         if _done then return end
         local now = _carried(e)
         w.carry = w.carry + 1
         _bucket(_sec_of()).carry = _bucket(_sec_of()).carry + 1
         if #w.seq < 24 then w.seq[#w.seq + 1] = string.format('%.1f:carry=%s', _ticks * TICK_MS / 1000, now) end
         w.last_carry = now
      end)
   end)
   log:always('LOADFUSS ARMED (read-only; %d citizens; %d s from the load; tick %d ms; patches_enabled=%s)', (function() local n = 0; for _ in pairs(_who) do n = n + 1 end; return n end)(),
      WINDOW_S, TICK_MS, tostring(radiant.util.get_config('patches_enabled', true)))
   _interval = radiant.set_realtime_interval('aoc load fuss census', TICK_MS, function()
      local ok, err = pcall(_tick)
      if not ok then log:always('LOADFUSS error: %s', tostring(err)); _final() end
   end)
end

function LF.install(ctx) end

if radiant.is_server then
   radiant.events.listen_once(radiant, 'radiant:game_loaded', function() LF.arm() end)
end

return LF
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b71d18a8
