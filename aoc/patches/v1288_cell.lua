--[[
   V-288 native test (server route aoc:drive_v1288 via call_handlers/cell_dispatch_handler.lua, pseudo-id 1288; gated
   by mods.aoc.drive_rpc; harness only). Read only: the module under test is patches/v288_dephase.lua (v288_fix).

   'watchdogs' reads every player inventory's _restock_director_watchdogs (stonehearth.inventory._sv.inventories):
   for a V-288 proxy its owner key, slot, offset, bootstrap/interval state and the native deadline it owns; for a
   stock handle its native deadline. Reported: counts, distinct slots, the spread of first deadlines relative to the
   calendar, and the module's counters -- the G-1135 owner/time contract on the live objects.
]]

local CELL = {}

local function V()
   local m = require 'patches.v288_dephase'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

local function _num(f)
   local ok, v = pcall(f)
   return ok and type(v) == 'number' and v or nil
end

function CELL.watchdogs(arg)
   local out = { ok_n = 0, err = '', now = -1, inventories = 0, handles = 0, proxies = 0, stock = 0, keyed = 0,
                 booted = 0, dead = 0, active = 0, distinct_slots = 0, list = '' }
   local ok, err = pcall(function()
      local M = V()
      local P = M._Proxy
      out.now = stonehearth.calendar:get_elapsed_time()
      local slots, rows = {}, {}
      local min_d, max_d
      for player, inv in pairs(stonehearth.inventory._sv.inventories or {}) do
         out.inventories = out.inventories + 1
         for type_id, w in pairs(rawget(inv, '_restock_director_watchdogs') or {}) do
            out.handles = out.handles + 1
            if getmetatable(w) == P then
               out.proxies = out.proxies + 1
               if w._key then out.keyed = out.keyed + 1 end
               if w._booted then out.booted = out.booted + 1 end
               if w._dead then out.dead = out.dead + 1 end
               if w:is_active() then out.active = out.active + 1 end
               if w._slot and not slots[w._slot] then
                  slots[w._slot] = true
                  out.distinct_slots = out.distinct_slots + 1
               end
               local exp = w._native and _num(function() return w._native:get_expire_time() end)
               if exp then
                  local d = exp - out.now
                  min_d = (min_d == nil or d < min_d) and d or min_d
                  max_d = (max_d == nil or d > max_d) and d or max_d
               end
               if #rows < 12 then
                  rows[#rows + 1] = string.format('%s slot=%s off=%.1f booted=%s exp=%s', tostring(w._key), tostring(w._slot),
                     w._offset or -1, tostring(w._booted == true), exp and string.format('%.1f', exp) or 'nil')
               end
            else
               out.stock = out.stock + 1
               if #rows < 12 then
                  rows[#rows + 1] = string.format('%s|%s stock exp=%s', tostring(player), tostring(type_id),
                     tostring(_num(function() return w:get_expire_time() end)))
               end
            end
         end
      end
      out.next_min = min_d or -1
      out.next_max = max_d or -1
      out.list = table.concat(rows, ' ; ')
      for k, v in pairs(M.counters) do out['c_' .. k] = v end
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- Native fault arm (G-1165/G-1172, fix leg only). One booted, active proxy of an inventory other than player_1
-- (lowest key, deterministic) gets an owned wrapper around its REAL native interval whose first destroy throws, and
-- a counting wrapper around ACE's function. 'fault' destroys the proxy (the throw keeps the handle owned and the
-- native interval alive); 'fault_state' reads, after that interval's deadline, whether the generation guard
-- suppressed the fire without running ACE's function; 'fault_retry' destroys again and the real handle is released.
local S = { probe = nil }

function CELL.fault(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local M = V()
      local P = M._Proxy
      local pick, pick_key
      for player, inv in pairs(stonehearth.inventory._sv.inventories or {}) do
         if player ~= 'player_1' then
            for _, w in pairs(rawget(inv, '_restock_director_watchdogs') or {}) do
               if getmetatable(w) == P and w._key and w._booted and not w._dead and w:is_active() and
                     (pick_key == nil or w._key < pick_key) then
                  pick, pick_key = w, w._key
               end
            end
         end
      end
      assert(pick, 'no booted proxy outside player_1')
      local real = pick._native
      local probe = { p = pick, real = real, thrown = 0, released = 0, fn_runs = 0, sup0 = M.counters.suppressed }
      pick._native = {
         destroy = function()
            if probe.thrown == 0 then
               probe.thrown = 1
               error('v1288 cell: injected native release fault', 0)
            end
            real:destroy()
            probe.released = 1
         end,
         is_active = function() return real:is_active() end,
         get_expire_time = function() return real:get_expire_time() end,
         get_duration = function() return real:get_duration() end,
      }
      local fn = pick._fn
      pick._fn = function(...) probe.fn_runs = probe.fn_runs + 1; return fn(...) end
      probe.wrapper = pick._native
      out.key = pick._key
      out.now = stonehearth.calendar:get_elapsed_time()
      out.expire = real:get_expire_time()
      local okD = pcall(function() pick:destroy() end)
      out.destroy_threw = okD and 0 or 1
      out.dead = pick._dead and 1 or 0
      out.kept = rawequal(pick._native, probe.wrapper) and 1 or 0
      out.native_active = real:is_active() and 1 or 0
      S.probe = probe
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.fault_state(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local pr = assert(S.probe, 'no fault probe')
      out.now = stonehearth.calendar:get_elapsed_time()
      out.suppressed_delta = V().counters.suppressed - pr.sup0
      out.fn_runs = pr.fn_runs
      out.native_active = pr.real:is_active() and 1 or 0
      out.expire = pr.real:get_expire_time()
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.fault_retry(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local pr = assert(S.probe, 'no fault probe')
      local okD, errD = pcall(function() pr.p:destroy() end)
      out.retry_ok = okD and 1 or 0
      out.retry_err = okD and '' or tostring(errD)
      out.released = pr.released
      out.native_active = pr.real:is_active() and 1 or 0
      out.native_nil = pr.p._native == nil and 1 or 0
      out.fn_runs = pr.fn_runs
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- V-761/V-778 reboot observer (G-1174 observation GO; read only, harness only). 'observe_start' samples every live
-- restock director each 20 s of real time: identity, last_success_time, errands, an active nearby item search, queue
-- sizes and failed/reconsidering counts. A changed identity under the same inventory/type is a reboot: its record
-- keeps the old director's last sample (pre-state) and follows the new director (errands seen, last_success advanced
-- = a completed errand, active search seen) until the next reboot of that slot. 'observe_report' returns the records.
local OBS = { loop = nil, slots = {}, reboots = {}, samples = 0 }

local function _size(q) local ok, n = pcall(function() return q:get_size() end); return ok and n or -1 end
local function _count(t) local n = 0; for _ in pairs(t or {}) do n = n + 1 end; return n end

local function _sample_director(d)
   local s = {}
   pcall(function()
      s.last = d:get_last_success_time()
      s.errands = _count(rawget(d, '_errands'))
      s.search = rawget(d, '_active_nearby_item_search') ~= nil and 1 or 0
      s.restockable = _size(rawget(d, '_restockable_items_queue')) + _size(rawget(d, '_restockable_high_quality_items_queue'))
      s.reconsider = _size(rawget(d, '_reconsider_items_queue')) + _size(rawget(d, '_reconsider_high_quality_items_queue'))
      s.failed = _count(rawget(d, '_failed_items'))
      s.reconsidering = _count(rawget(d, '_reconsidering_items'))
      s.started = rawget(d, '_started') and 1 or 0
   end)
   return s
end

local function _observe_tick()
   OBS.samples = OBS.samples + 1
   local now = stonehearth.calendar:get_elapsed_time()
   for player, inv in pairs(stonehearth.inventory._sv.inventories or {}) do
      for ty, d in pairs(rawget(inv, '_restock_directors') or {}) do
         local key = tostring(player) .. '|' .. tostring(ty)
         local slot = OBS.slots[key]
         local s = _sample_director(d)
         if slot and not rawequal(slot.d, d) then
            -- a reboot of this slot: close the previous follow-up, open a new one with the old director's last sample
            if slot.rec then slot.rec.next_reboot_at = now end
            -- the exact creation time when the V-288 proxy recorded this reboot, else this first sample's value
            local exact = V()._reboots[d]
            local rec = { key = key, at = now, pre = slot.last, created = exact and exact.created or s.last,
                          exact = exact and 1 or 0, post_errands_max = 0, post_completed = 0, post_search_seen = 0, post_samples = 0 }
            OBS.reboots[#OBS.reboots + 1] = rec
            slot = { d = d, rec = rec }
            OBS.slots[key] = slot
         elseif not slot then
            slot = { d = d }
            OBS.slots[key] = slot
         end
         local rec = slot.rec
         if rec then
            rec.post_samples = rec.post_samples + 1
            if (s.errands or 0) > rec.post_errands_max then rec.post_errands_max = s.errands end
            if s.last and rec.created and s.last ~= rec.created then rec.post_completed = 1 end
            if s.search == 1 then rec.post_search_seen = 1 end
         end
         slot.last = s
      end
   end
end

-- Errand outcome counter (harness only, both legs): pass-through wrappers on the live RestockDirector class count
-- try_start_errand / finish_errand / _on_errand_failed calls (arguments, results and errors unchanged); removed by
-- observe_report when still the installed wrapper.
local ERR = { on = false, started = 0, finished = 0, failed = 0, wrapped = {} }

local function _count_errands()
   if ERR.on then return end
   local RD = radiant.mods.require('stonehearth.services.server.inventory.restock_director')
   for _, name in ipairs({ 'try_start_errand', 'finish_errand', '_on_errand_failed' }) do
      local orig = rawget(RD, name)
      if type(orig) == 'function' then
         local key = (name == 'try_start_errand' and 'started') or (name == 'finish_errand' and 'finished') or 'failed'
         local w = function(...) ERR[key] = ERR[key] + 1; return orig(...) end
         rawset(RD, name, w)
         ERR.wrapped[#ERR.wrapped + 1] = { RD = RD, name = name, orig = orig, w = w }
      end
   end
   ERR.on = true
end

local function _uncount_errands()
   for _, e in ipairs(ERR.wrapped) do
      if rawequal(rawget(e.RD, e.name), e.w) then rawset(e.RD, e.name, e.orig) end
   end
   ERR.wrapped, ERR.on = {}, false
end

function CELL.observe_start(arg)
   V()._observe = true
   if OBS.loop == nil then
      _observe_tick()
      OBS.loop = radiant.set_realtime_interval('aoc v1288 reboot observer', 20000, function() pcall(_observe_tick) end)
   end
   local okE, eE = pcall(_count_errands)
   return { ok_n = 1, slots = _count(OBS.slots), errands_counting = okE and ERR.on and 1 or 0, errands_err = okE and '' or tostring(eE) }
end

function CELL.observe_report(arg)
   local out = { ok_n = 1, samples = OBS.samples, slots = _count(OBS.slots), reboots = #OBS.reboots, rows = '' }
   local rows = {}
   local futile, recovered, open = 0, 0, 0
   for i, r in ipairs(OBS.reboots) do
      local p = r.pre or {}
      if r.next_reboot_at == nil then open = open + 1 elseif r.post_completed == 1 then recovered = recovered + 1 else futile = futile + 1 end
      if #rows < 40 then
         rows[#rows + 1] = string.format('%s at=%.0f exact=%d pre[errands=%s search=%s restockable=%s reconsider=%s failed=%s reconsidering=%s idle_h=%.1f] post[samples=%d errands_max=%d completed=%d search_seen=%d next_reboot_h=%s]',
            r.key, r.at, r.exact or 0, tostring(p.errands), tostring(p.search), tostring(p.restockable), tostring(p.reconsider), tostring(p.failed),
            tostring(p.reconsidering), p.last and (r.at - p.last) / 3600 or -1, r.post_samples, r.post_errands_max, r.post_completed,
            r.post_search_seen, r.next_reboot_at and string.format('%.1f', (r.next_reboot_at - r.at) / 3600) or 'open')
      end
   end
   out.closed_no_completion, out.closed_completed, out.open = futile, recovered, open
   out.rows = table.concat(rows, ' ;; ')
   out.errands_started, out.errands_finished, out.errands_failed = ERR.started, ERR.finished, ERR.failed
   pcall(_uncount_errands)
   if OBS.loop then pcall(function() OBS.loop:destroy() end); OBS.loop = nil end
   V()._observe = false
   return out
end

-- V-761 start pacing (patches/v761_pace.lua, v761_pace_fix): the module's counters, read only
function CELL.pace(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local m = require 'patches.v761_pace'
      for k, v in pairs(m.counters) do out['c_' .. k] = v end
      for k, v in pairs(m.frames or {}) do out[k] = v end
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v1288_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 50ee4ad2
