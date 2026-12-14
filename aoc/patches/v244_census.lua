--[[
   V-244 census probe (gate v244_census, default OFF). ACE FoodDecay
   re-applies the matched decay stage's description AND render_info
   model variant EVERY game hour for every decaying food item, with no
   memo of the currently applied stage
   (food_decay_service.lua:156-178). This probe shadow-computes the
   exact stock stage selection per increment and counts redundant
   re-applications vs real stage changes. No behavior change: the stock
   body runs untouched; the shadow only reads.
]]

local V244 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v244'))
local _installed = false
local _c = { increments = 0, staged = 0, redundant = 0, changes = 0, err = 0,
             -- V-354 sub-census (same hourly sweep, separate cost;
             -- must never be double-claimed against V-244): the
             -- per-item lookups in _get_decay_rate (:241-274) split
             -- ground/storage, plus material-loop iterations and wall
             -- time.
             v354_calls = 0, v354_storage = 0, v354_ground = 0,
             v354_material_iters = 0, v354_wall_us = 0 }
V244.counters = _c

-- G-407 harness contract: the probe must write NOTHING into fdd,
-- the entity or _sv (fdd lives in _sv._decaying_food and is saved
-- game state). Stage history is probe-owned, keyed weakly by the fdd
-- table identity so entries release when the food is destroyed.
local _stage_memo = setmetatable({}, { __mode = 'k' })

local function _stage_for(decay, initial_decay, tuning)
   -- Exact stock selection loop (:159-170).
   local new_stage = nil
   local lowest = initial_decay + 1
   for _, s in pairs(tuning.decay_stages) do
      if decay <= s.trigger_decay_value and s.trigger_decay_value < lowest then
         lowest = s.trigger_decay_value
         new_stage = s
      end
   end
   return new_stage
end

local function _install()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
   -- INSTANCE-level wrap (v353 lesson): the live service instance is
   -- what gets called; a class wrap is bypassed if any earlier module
   -- captured the method. The vgul v244 entry is retired so exactly
   -- one wrapper owns this seam.
   local FDS = (rawget(_G, 'stonehearth_ace') and stonehearth_ace.food_decay)
      or (rawget(_G, 'stonehearth') and stonehearth.food_decay)
   assert(type(FDS) == 'table', 'food_decay-tjansten saknas (ingen global instans)')
   assert(rawget(FDS, '_sperf_v244') == nil, 'already installed')
   local old = FDS.increment_decay
   assert(type(old) == 'function', 'increment_decay saknas')
   local d = debug.getinfo(old, 'S')
   assert(d.short_src:find('food_decay_service', 1, true)
      or d.short_src:find('aoc/patches/', 1, true),
      'increment_decay okand agare: ' .. tostring(d.short_src))
   FDS._sperf_v244 = true

   FDS.increment_decay = function(self, fdd, ...)
      local pre = fdd and fdd.decay
      local r = old(self, fdd, ...)
      local okS = pcall(function()
         _c.increments = _c.increments + 1
         local tuning = fdd and fdd.decay_tuning
         if tuning and tuning.decay_stages and type(pre) == 'number'
            and type(fdd.decay) == 'number' and fdd.decay > 0 then
            local stage = _stage_for(fdd.decay, pre, tuning)
            if stage ~= nil then
               _c.staged = _c.staged + 1
               if _stage_memo[fdd] == stage then
                  _c.redundant = _c.redundant + 1
               else
                  _c.changes = _c.changes + 1
                  _stage_memo[fdd] = stage
               end
            end
         end
      end)
      if not okS then _c.err = _c.err + 1 end
      return r
   end

   -- V-354: wrap _get_decay_rate on the INSTANCE (same v353 lesson).
   local okR = pcall(function()
      local oldRate = FDS._get_decay_rate
      assert(type(oldRate) == 'function', '_get_decay_rate saknas')
      local dR = debug.getinfo(oldRate, 'S')
      assert(dR.short_src:find('food_decay_service', 1, true)
         and dR.linedefined == 241 and dR.lastlinedefined == 274,
         '_get_decay_rate driftad: ' .. tostring(dR.linedefined))
      local clock = nil
      pcall(function()
         clock = require('lib.sub_profiler').pick_clock(2000, 0.0001)
      end)
      FDS._get_decay_rate = function(self, entity, tuning, rate)
         local t0 = clock and clock() or nil
         local r = oldRate(self, entity, tuning, rate)
         local okS = pcall(function()
            _c.v354_calls = _c.v354_calls + 1
            if t0 then
               _c.v354_wall_us = _c.v354_wall_us + (clock() - t0) * 1000000
            end
            -- Ground/storage split re-derived read-only (the body's
            -- own container lookup ran inside oldRate; this probe
            -- repeats ONLY the cheap classification, sampled 1/8).
            if _c.v354_calls % 8 == 0 and tuning
               and (tuning.storage_modifiers or tuning.any_storage_modifier
                    or tuning.ground_modifier) then
               local pid = entity:get_player_id()
               local storage = nil
               if pid and pid ~= '' then
                  local inv = stonehearth.inventory:get_inventory(pid)
                  storage = inv and inv:container_for(entity) or nil
               end
               if storage then
                  _c.v354_storage = _c.v354_storage + 1
                  if tuning.storage_modifiers then
                     for _ in pairs(tuning.storage_modifiers) do
                        _c.v354_material_iters = _c.v354_material_iters + 1
                     end
                  end
               else
                  _c.v354_ground = _c.v354_ground + 1
               end
            end
         end)
         if not okS then _c.err = _c.err + 1 end
         return r
      end
   end)
   if not okR then
      log:always('V244CENSUS v354-delen SKIPPED (rate-kropp driftad)')
   end

   radiant.set_realtime_interval('sperf v244 census', 60000, function()
      log:always('V244CENSUS SUMMARY increments=%d staged=%d redundant=%d changes=%d err=%d v354[calls=%d wall_us=%d sampl_storage=%d sampl_ground=%d mat_iters=%d]',
         _c.increments, _c.staged, _c.redundant, _c.changes, _c.err,
         _c.v354_calls, math.floor(_c.v354_wall_us + 0.5),
         _c.v354_storage, _c.v354_ground, _c.v354_material_iters)
   end)
   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('v244', _c)
   end)
end

function V244.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v244_census', false) ~= true then
      log:always('PATCH v244_census SKIPPED (gate off; census-first)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v244_census %s%s',
      ok and 'INSTALLED (decay stage re-application shadow)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
end

return V244
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 0f9ecbbd
