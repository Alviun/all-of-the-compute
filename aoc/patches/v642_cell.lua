--[[
   V-642 census cell (route aoc:drive_v642 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only). Legs: census on (v642_census=true) and census off (positive control: the same effect starts run).
     begin     snapshot of the census counters and both clocks (natural window start)
     window    natural deltas since begin: starts, would-hit outcomes, start wall time (all / animation / none / hits),
               missing animations, unbounded totals, dynamic work, new keys and generations, the busiest keys
     bench     native getter cost on the animation paths the census saw (top keys): `reps` calls each of
               _radiant.res.load_animation(path), animation:get_duration() and animation:get_reposition(), plus an
               empty loop of the same length; read-only, no effect is started
     control   positive control: two starts of stonehearth:effects:item_created (no animation track) on a throwaway
               transient entity outside the world, both stopped, the entity destroyed; census rows tagged as cell rows
     cleanup   lowers the cell flag and destroys a control entity left by a failed control
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v642_cell'))

local CONTROL_EFFECT = 'stonehearth:effects:item_created'

local function C()
   local m = require 'patches.v642_census'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

local st = nil
local ctl = nil

local function _rt()
   local h = rawget(_G, '_host')
   return (h and h.get_realtime_us) and h:get_realtime_us() or 0
end

local function _now()
   local ok, v = pcall(function() return radiant.gamestate.now() end)
   return (ok and tonumber(v)) or -1
end

local function _live()
   local Cm = C()
   local cls = Cm._class
   return (cls and rawget(cls, '_aoc_v642c') == true) and 1 or 0
end

local function _round(x, d) local m = 10 ^ (d or 1); return math.floor((tonumber(x) or 0) * m + 0.5) / m end

function CELL.begin(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      out.census_live_n = _live()
      out.nonce = tostring(radiant.util.get_config('v642_nonce', 'none'))
      local c, h = C().snapshot()
      st = { c0 = c, h0 = h, tick0 = _now(), rt0 = _rt() }
      out.starts_so_far = c.starts
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V642CELL begin ok=%d live=%s nonce=%s err=%s', out.ok_n, tostring(out.census_live_n), tostring(out.nonce), out.err)
   return out
end

function CELL.window(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(st ~= nil, 'no begin state')
      local c, h = C().snapshot()
      for _, k in ipairs({ 'starts', 'returned', 'hits', 'miss_first', 'miss_generation', 'miss_blink', 'miss_missing',
                           'miss_overflow', 'us_sum', 'starts_anim', 'us_anim_sum', 'starts_noanim', 'us_noanim_sum',
                           'us_hit_sum', 'anim_tracks', 'missing_anim', 'root_changed', 'with_args', 'with_handler',
                           'trigger_tracks', 'item_in_slot', 'unbounded', 'finite', 'keys', 'paths', 'generations',
                           'no_path', 'no_json', 'cell_starts', 'err', 'ring_dropped' }) do
         out['d_' .. k] = (c[k] or 0) - (st.c0[k] or 0)
      end
      out.us_max_session = c.us_max
      out.keys_total = c.keys
      local hd = {}
      for i = 1, #h do hd[i] = tostring((h[i] or 0) - (st.h0[i] or 0)) end
      out.hist = table.concat(hd, ',')   -- buckets <25,<50,<100,<200,<500,<1000,<2000,>=2000 us
      out.game_elapsed = _now() - st.tick0
      out.real_elapsed_ms = math.floor((_rt() - st.rt0) / 1000)
      local s = out.d_starts
      out.hit_permille = s > 0 and math.floor(1000 * out.d_hits / s) or -1
      out.us_mean = s > 0 and _round(out.d_us_sum / s, 2) or -1
      out.us_anim_mean = out.d_starts_anim > 0 and _round(out.d_us_anim_sum / out.d_starts_anim, 2) or -1
      out.us_noanim_mean = out.d_starts_noanim > 0 and _round(out.d_us_noanim_sum / out.d_starts_noanim, 2) or -1
      out.us_hit_mean = out.d_hits > 0 and _round(out.d_us_hit_sum / out.d_hits, 2) or -1
      out.anim_tracks_per_anim_start = out.d_starts_anim > 0 and _round(out.d_anim_tracks / out.d_starts_anim, 3) or -1
      local real_s = out.real_elapsed_ms / 1000
      out.starts_per_real_s = real_s > 0 and _round(s / real_s, 2) or -1
      out.us_per_real_s = real_s > 0 and _round(out.d_us_sum / real_s, 1) or -1
      local parts = {}
      for _, k in ipairs(C().top_keys(8)) do
         parts[#parts + 1] = string.format('%s|%s:%d/%d/%.1f', tostring(k.path), tostring(k.root), k.starts, k.hits, k.starts > 0 and k.us_sum / k.starts or 0)
      end
      out.top = table.concat(parts, ' ; ')
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V642CELL window ok=%d starts=%s hits=%s permille=%s us_mean=%s anim=%s/%s noanim=%s/%s real_ms=%s game=%s err=%s', out.ok_n,
      tostring(out.d_starts), tostring(out.d_hits), tostring(out.hit_permille), tostring(out.us_mean), tostring(out.d_starts_anim),
      tostring(out.us_anim_mean), tostring(out.d_starts_noanim), tostring(out.us_noanim_mean), tostring(out.real_elapsed_ms),
      tostring(out.game_elapsed), out.err)
   return out
end

-- Native getter cost on the census's own animation paths; read-only.
function CELL.bench(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local reps = math.max(10, math.min(2000, tonumber(arg and arg.reps) or 200))
      local max_paths = math.max(1, math.min(16, tonumber(arg and arg.paths) or 6))
      local load_animation = _radiant.res.load_animation
      assert(type(load_animation) == 'function', '_radiant.res.load_animation missing')
      local paths, seen = {}, {}
      for _, k in ipairs(C().top_keys(64)) do
         if k.anim > 0 and type(k.root) == 'string' then
            for _, a in ipairs(k.anim_names or {}) do
               local p = k.root .. '/' .. a
               if not seen[p] and #paths < max_paths then seen[p] = true; paths[#paths + 1] = p end
            end
         end
      end
      out.paths = #paths
      local t0 = _rt()
      for _ = 1, reps do end
      local empty_us = _rt() - t0
      out.empty_loop_ns = math.floor(1000 * empty_us / reps)
      local sum_load, sum_dur, sum_rep, measured, nils = 0, 0, 0, 0, 0
      local rows = {}
      for _, p in ipairs(paths) do
         local a
         t0 = _rt()
         for _ = 1, reps do a = load_animation(p) end
         local load_us = _rt() - t0
         if a == nil then
            nils = nils + 1
            rows[#rows + 1] = string.format('%s:load=%dns nil', p, math.floor(1000 * load_us / reps))
         else
            t0 = _rt()
            for _ = 1, reps do a:get_duration() end
            local dur_us = _rt() - t0
            t0 = _rt()
            for _ = 1, reps do a:get_reposition() end
            local rep_us = _rt() - t0
            sum_load, sum_dur, sum_rep = sum_load + load_us, sum_dur + dur_us, sum_rep + rep_us
            measured = measured + 1
            rows[#rows + 1] = string.format('%s:load=%dns dur=%dns rep=%dns', p, math.floor(1000 * load_us / reps),
               math.floor(1000 * dur_us / reps), math.floor(1000 * rep_us / reps))
         end
      end
      out.measured, out.nil_animations, out.reps = measured, nils, reps
      if measured > 0 then
         out.load_ns = math.floor(1000 * sum_load / (reps * measured))
         out.duration_ns = math.floor(1000 * sum_dur / (reps * measured))
         out.reposition_ns = math.floor(1000 * sum_rep / (reps * measured))
         out.getters_per_track_ns = out.load_ns + out.duration_ns + out.reposition_ns
      end
      out.rows = table.concat(rows, ' ; ')
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V642CELL bench ok=%d paths=%s measured=%s load_ns=%s dur_ns=%s rep_ns=%s empty_ns=%s err=%s', out.ok_n, tostring(out.paths),
      tostring(out.measured), tostring(out.load_ns), tostring(out.duration_ns), tostring(out.reposition_ns), tostring(out.empty_loop_ns), out.err)
   return out
end

function CELL.control(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(ctl == nil, 'control entity exists; cleanup first')
      local Cm = C()
      local live = _live()
      out.census_live_n = live
      local c0 = Cm.snapshot()
      local e = radiant.entities.create_entity('stonehearth:object:transient')
      ctl = { entity = e }
      local key = CONTROL_EFFECT .. '|nil'
      local k0 = Cm.key(key)
      local ks0, kh0 = k0 and k0.starts or 0, k0 and k0.hits or 0
      Cm._in_cell = true
      local okR, fx1, fx2 = pcall(function()
         local a = radiant.effects.run_effect(e, CONTROL_EFFECT)
         local b = radiant.effects.run_effect(e, CONTROL_EFFECT)
         return a, b
      end)
      Cm._in_cell = false
      assert(okR, tostring(fx1))
      out.fx_n = (fx1 ~= nil and 1 or 0) + (fx2 ~= nil and 1 or 0)
      out.fx_same_class_n = (fx1 and fx2 and getmetatable(fx1) == getmetatable(fx2)) and 1 or 0
      out.fx_path = tostring(type(fx1) == 'table' and rawget(fx1, '_effect_path'))
      out.fx_finite_n = (type(fx1) == 'table' and rawget(fx1, '_finish_timer') ~= nil) and 1 or 0
      local c1 = Cm.snapshot()
      out.d_starts = c1.starts - c0.starts
      out.d_cell_starts = c1.cell_starts - c0.cell_starts
      out.d_hits = c1.hits - c0.hits
      out.d_err = c1.err - c0.err
      local k1 = Cm.key(key)
      out.key_starts = (k1 and k1.starts or 0) - ks0
      out.key_hits = (k1 and k1.hits or 0) - kh0
      out.key_known_before_n = k0 and 1 or 0
      local outcomes = {}
      for i = #Cm._rows, 1, -1 do
         local r = Cm._rows[i]
         if r.cell == 1 and r.key == key then table.insert(outcomes, 1, r.outcome) end
         if #outcomes >= 2 then break end
      end
      out.outcomes = table.concat(outcomes, ',')
      for _, fx in ipairs({ fx1, fx2 }) do pcall(function() fx:stop() end) end
      local released = pcall(radiant.entities.destroy_entity, e)
      out.released_n = (released and not (e.is_valid and e:is_valid())) and 1 or 0
      ctl = nil
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V642CELL control ok=%d live=%s fx=%s starts=%s key=%s/%s outcomes=%s released=%s err=%s', out.ok_n, tostring(out.census_live_n),
      tostring(out.fx_n), tostring(out.d_starts), tostring(out.key_starts), tostring(out.key_hits), tostring(out.outcomes), tostring(out.released_n), out.err)
   return out
end

function CELL.cleanup(arg)
   local out = { ok_n = 0, cleanup_err = '', destroyed_n = 0 }
   local ok, err = pcall(function()
      pcall(function() C()._in_cell = false end)
      if ctl and ctl.entity then
         pcall(radiant.entities.destroy_entity, ctl.entity)
         out.destroyed_n = 1
      end
      ctl = nil
      st = nil
   end)
   out.ok_n = ok and 1 or 0
   if not ok then out.cleanup_err = tostring(err) end
   log:always('V642CELL cleanup ok=%d destroyed=%d err=%s', out.ok_n, out.destroyed_n, out.cleanup_err)
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v642_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2b4f74e8
