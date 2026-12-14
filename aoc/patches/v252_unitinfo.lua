
local V252 = {}

local _installed = false
local _c = { json_loads = 0, json_skips = 0 }
V252.counters = _c

-- Injectable dependency seam without tail calls.
V252._dep_get_json = function(obj)
   local j = radiant.entities.get_json(obj)
   return j
end

local function _get_class()
   local UI = radiant.mods.require('stonehearth.components.unit_info.unit_info_component')
   assert(type(UI) == 'table', 'UnitInfoComponent saknas')
   return UI
end

local function _install(UI)
   local d = debug.getinfo(UI.restore, 'S')
   assert(d.short_src:find('ace_unit_info_component', 1, true)
      and d.linedefined == 51 and d.lastlinedefined == 69,
      'restore moved/wrapped: ' .. tostring(d.short_src)
      .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   V252._stock_restore = UI.restore

   UI.restore = function(self)
      if self._ace_old_restore then
         self:_ace_old_restore()
      end

      if self._sv.title_locked == nil then
         self._sv.title_locked = true
      end

      if self._sv.allow_customization == nil then
         local json = V252._dep_get_json(self) or {}
         self._sv.allow_customization = json.allow_customization or false
         _c.json_loads = _c.json_loads + 1
      else
         _c.json_skips = _c.json_skips + 1
      end

      -- Entities with titles require a custom name.
      if self._entity:get_component('stonehearth_ace:titles') then
         self:ensure_custom_name()
      end
   end
end

-- ==== Telemetry ==========================================================
local function _start_telemetry(log)
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('v252 telemetry', 60000, function()
      if done then
         return
      end
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      log:always('V252COUNTERS %s json_loads=%d json_skips=%d',
         finished and 'FINAL' or 'SUMMARY', _c.json_loads, _c.json_skips)
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)
end

-- ==== Cell ================================================================
local function _mk_ui(UI, sv, has_titles, calls)
   return setmetatable({
      _sv = sv,
      _entity = { get_component = function(_, name)
         if name == 'stonehearth_ace:titles' then
            return has_titles and {} or nil
         end
         return nil
      end },
      _ace_old_restore = function() calls[#calls + 1] = 'old_restore' end,
      ensure_custom_name = function() calls[#calls + 1] = 'ensure_custom_name' end,
   }, { __index = UI })
end

local function _sv_digest(sv, calls)
   return string.format('tl=%s ac=%s calls=%s',
      tostring(sv.title_locked), tostring(sv.allow_customization),
      table.concat(calls, ','))
end

local function _run_cell(k)
   local UI = _get_class()
   if not V252._stock_restore then
      return
   end

   local saved_dep = V252._dep_get_json
   local n = { c = 0 }
   local canned = { allow_customization = true }
   local ok, err = pcall(function()
      V252._dep_get_json = function(obj)
         n.c = n.c + 1
         return canned
      end

      local order_ok = true
      for _, ac in ipairs({ true, false }) do
         n.c = 0
         local calls = {}
         local f = _mk_ui(UI, { allow_customization = ac, title_locked = false }, true, calls)
         f:restore()
         if not (n.c == 0 and f._sv.allow_customization == ac
            and f._sv.title_locked == false
            and table.concat(calls, ',') == 'old_restore,ensure_custom_name') then
            order_ok = false
         end
      end
      k.modern_skip = order_ok and 1 or 0

      n.c = 0
      local calls2 = {}
      local f2 = _mk_ui(UI, {}, false, calls2)
      f2:restore()
      local leg_a = (n.c == 1 and f2._sv.allow_customization == true
         and f2._sv.title_locked == true
         and table.concat(calls2, ',') == 'old_restore')
      canned = nil   -- Missing JSON becomes an empty table, then false.
      n.c = 0
      local calls3 = {}
      local f3 = _mk_ui(UI, {}, false, calls3)
      f3:restore()
      k.legacy_loads = (leg_a and n.c == 1
         and f3._sv.allow_customization == false) and 1 or 0

      canned = { allow_customization = true }
      local parity_ok = true
      for _, sv0 in ipairs({
         { allow_customization = true, title_locked = false },
         { allow_customization = false },
         {},
      }) do
         local cS, cP = {}, {}
         local function clone(t)
            local o = {}
            for kk, vv in pairs(t) do o[kk] = vv end
            return o
         end
         local fS = _mk_ui(UI, clone(sv0), true, cS)
         local fP = _mk_ui(UI, clone(sv0), true, cP)
         fS.restore = V252._stock_restore
         local saved_gj = radiant.entities.get_json
         radiant.entities.get_json = function(obj) return canned end
         local okS = pcall(function() fS:restore() end)
         radiant.entities.get_json = saved_gj
         fP:restore()
         if not okS or _sv_digest(fS._sv, cS) ~= _sv_digest(fP._sv, cP) then
            parity_ok = false
         end
      end
      k.restore_parity = parity_ok and 1 or 0
   end)
   V252._dep_get_json = saved_dep
   if not ok then
      error(err, 0)
   end
end

function V252.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v252'))
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v252_fix SKIPPED (ACE absent)')
      return
   end
   local UI_ok, UI = pcall(_get_class)
   if not UI_ok then
      log:always('PATCH v252_fix SKIPPED err=%s', tostring(UI))
      return
   end

   if radiant.util.get_config('v252_fix', true) == true then
      local ok, err = pcall(_install, UI)
      log:always('PATCH v252_fix %s%s',
         ok and 'INSTALLED (lazy restore json read)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
   else
      log:always('PATCH v252_fix SKIPPED (kill switch)')
   end

   if radiant.util.get_config('v252_telemetry', false) == true then
      _start_telemetry(log)
   end

   if radiant.util.get_config('v252_cell', false) == true then
      local nonce = tostring(radiant.util.get_config('v252_nonce', 'none'))
      radiant.set_realtime_timer('v252 cell start', 25000, function()
         local k = { modern_skip = -1, legacy_loads = -1, restore_parity = -1, err = 0 }
         local okc, errc = pcall(_run_cell, k)
         if not okc then
            k.err = k.err + 1
            log:always('V252CELL korfel: %s', tostring(errc))
         end
         log:always('V252CELL RESULT nonce=%s schema=1 modern_skip=%d legacy_loads=%d restore_parity=%d err=%d',
            nonce, k.modern_skip, k.legacy_loads, k.restore_parity, k.err)
      end)
   end
end

return V252
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 53274406
