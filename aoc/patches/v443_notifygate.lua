--[[
   V-443 (CPU/AI; default ON since its fix/control cells under Alviun's behaviour choice, G-1066; any explicit value
   other than true is the kill switch mods.aoc.v443_fix; SP only via lib.mp_gate).

   ACE FoodAvailableObserver:_wakeup (stonehearth_ace/monkey_patches/ace_food_available_observer.lua:52-102) starts a
   ground and a public-storage item-finder search on every hungry wakeup. Their exhaustion feeds only ACE's "where is
   the food" notification, which _set_failure (:36-50) gates on the client gameplay setting
   stonehearth_ace.show_food_unfindable_notification after both searches exhausted. Their found callbacks re-arm the
   observer's 45-60 s re-check (stock _reset_timer :83-100 -> _on_started_looking :67-75, one default-RNG draw).

   Behaviour contract (approved by Alviun): while the setting reads off, a wakeup runs only ACE's prelude (:53-56, the
   triggered timer destroyed and cleared) and starts neither search. The pair a previous wakeup left in _ground_if /
   _storage_if is released the way _reset_timer releases it (field:destroy(), field = nil); with V-424 live this is
   the same pair V-424 would have released after the body, minus the new pair. Accepted consequences while the
   setting is off: no found -> _reset_timer -> _on_started_looking re-arm and its default-RNG draw, no exhaustion
   bookkeeping in _failures (its only reader is the notification). A setting turned on again takes effect at the next
   hungry wakeup; a skipped search's exhaustion timing is not reconstructed.

   Unchanged: the setting read is the notification's own call (stonehearth.client_state:get_client_gameplay_setting
   with the entity's player id, 'stonehearth_ace', the field and default true), made at decision time on the live
   store, so every writer (bulk set_gameplay_settings, set_gameplay_setting, _set_gameplay_setting,
   reset_gameplay_setting, V-119/V-122 wrappers) is seen without a cache or event. Only an exact false skips. The
   setting is read only when the player's client state and its stonehearth_ace table already exist, so the read can
   neither add a client state (stock get_client_state :128-133) nor create a settings table; otherwise, on a getter
   error, with the setting on, in MP, and for observers in a V-424 cell, the live chain (V-424's wrapper or ACE's body)
   runs unchanged. No RNG draw, timer, notification or _failures write is added.

   Install refuses unless _wakeup is ACE's pinned body or the loaded V-424 wrapper (pinned span/hash, the module's own
   function, its sentinel, wrapping the pinned ACE body), _set_failure is ACE's pinned body, the getter is ACE's pinned
   body or V-120's pinned wrapper over it, and ACE's ClientState store getters and stock get_client_states /
   get_client_state match their pins. Installs after V424Fix and V120Defaults.

   Receipt: one bounded `V443 DELIVERED #1` the first time, outside a cell, a wakeup skips the two searches. Observers
   whose entity id is in V443._cell_ids, or wakeups while V443._in_cell is set, book cell_* counters only.
]]

local MPGate = require 'lib.mp_gate'
local TXN = require 'lib.txn_install'

local V443 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v443'))
local _installed = false
local _c = { wakeups = 0, skipped = 0, ran_on = 0, no_state = 0, no_store = 0, getter_err = 0,
             released_prev = 0, release_err = 0, v424_retry = 0, v424_retry_err = 0, delegated_mp = 0, v424_cell = 0,
             cell_wakeups = 0, cell_skipped = 0, cell_ran = 0, cell_released_prev = 0,
             delivered = 0, receipt_err = 0 }
V443.counters = _c
V443._in_cell = false
V443._cell_ids = {}
V443.orig = nil
V443.shape = nil
V443.v424 = nil
V443.getter_owner = nil

local ACE_VERSION_LOCK = '0.9.6.22/0.9.6.22b'   -- lib/ace_version.lua decides
local MOD, FIELD = 'stonehearth_ace', 'show_food_unfindable_notification'
local ACE_OBS = 'monkey_patches/ace_food_available_observer.lua'
local PINS = {
   wakeup_ace = { ACE_OBS, 52, 102, '1b2d62a8:2082' },
   wakeup_v424 = { 'patches/v424_finderowner.lua', 256, 277, '5c24dd90:1160' },
   set_failure = { ACE_OBS, 36, 50, 'ed72c089:833' },
   getter_ace = { 'monkey_patches/ace_client_state_service.lua', 10, 18, '7798a2cf:372' },
   getter_v120 = { 'patches/v120_defaults.lua', 68, 82, '3d2a326d:690' },
   store_get = { 'monkey_patches/ace_client_state.lua', 36, 44, 'f5a05800:293' },
   store_mod = { 'monkey_patches/ace_client_state.lua', 20, 34, '3d877ba0:335' },
   store_all = { 'monkey_patches/ace_client_state.lua', 10, 18, '08ea1b3a:203' },
   client_states = { 'services/server/client_state/client_state_service.lua', 124, 126, '11785311:125' },
   client_state = { 'services/server/client_state/client_state_service.lua', 128, 133, '4abba7c7:359' },
}
V443.PINS = PINS
local FIELDS = { '_ground_if', '_storage_if' }

function V443.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil, 'no dump' end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil, 'dump failed' end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil, 'unexpected size_t ' .. tostring(sizet) end
   local len = 0
   for k = sizet, 1, -1 do len = len * 256 + d:byte(12 + k) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil, 'empty body' end
   local h = 5381
   for k = 1, #body do
      h = (h * 33 + body:byte(k)) % 4294967296
   end
   return string.format('%08x:%d', h, #body)
end

local function _ends_with_path(src, suffix)
   if src == suffix then return true end
   local n = #suffix
   return #src > n and src:sub(-n) == suffix and src:sub(-n - 1, -n - 1) == '/'
end

local function _matches(fn, p)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   if not (_ends_with_path(src, p[1]) and d.linedefined == p[2] and d.lastlinedefined == p[3]) then
      return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
   end
   local h, why = V443.body_hash(fn)
   if h ~= p[4] then return false, 'body ' .. tostring(h or why) .. ' pinned ' .. p[4] end
   return true
end
V443._matches = _matches

local function _pin(fn, p, what)
   local ok, why = _matches(fn, p)
   assert(ok, what .. ' is not the pinned body: ' .. tostring(why))
end

local function _entity_id(self)
   local ok, id = pcall(function() return self._entity:get_id() end)
   if ok then return id end
   return nil
end

local function _in(set, flag, self)
   if flag then return true end
   if next(set) == nil then return false end
   local id = _entity_id(self)
   return id ~= nil and set[id] == true
end

-- (true) only for an exact false read through the notification's own getter on an existing store.
local function _setting_off(self)
   local ok, off, why = pcall(function()
      local css = stonehearth.client_state
      local pid = self._entity:get_player_id()
      local states = css:get_client_states()
      local st = states and states[pid]
      if st == nil then return false, 'no_state' end
      local all = st._sv and st._sv._gameplay_settings
      if type(all) ~= 'table' or type(all[MOD]) ~= 'table' then return false, 'no_store' end
      return css:get_client_gameplay_setting(pid, MOD, FIELD, true) == false, nil
   end)
   if not ok then
      _c.getter_err = _c.getter_err + 1
      if _c.getter_err <= 3 then
         pcall(function() log:always('V443 setting read failed, the wakeup runs unchanged #%d: %s', _c.getter_err, tostring(off)) end)
      end
      return false
   end
   if why == 'no_state' then _c.no_state = _c.no_state + 1 elseif why == 'no_store' then _c.no_store = _c.no_store + 1 end
   return off
end

local function _receipt(self)
   if _c.delivered ~= 0 then return end
   _c.delivered = 1
   if not pcall(function()
      log:always('V443 DELIVERED #1 a FoodAvailable wakeup of %s skipped the ground and storage food searches while %s.%s is off (stock starts both; their only consumer is that notification)',
         tostring(self and self._entity), MOD, FIELD)
   end) then _c.receipt_err = _c.receipt_err + 1 end
end

-- ACE prelude (:53-56), then the previous pair released as _reset_timer releases it (:84-92). A throwing destroy
-- leaves its handle in the field, still owned: the next _reset_timer, V-145's destroy or V-424's next retain retries.
local function _skip(self, cell)
   if self._looking_timeout then
      self._looking_timeout:destroy()
      self._looking_timeout = nil
   end
   for _, f in ipairs(FIELDS) do
      local h = self[f]
      if h ~= nil then
         local ok, err = pcall(function() h:destroy() end)
         if ok then
            self[f] = nil
            if cell then _c.cell_released_prev = _c.cell_released_prev + 1 else _c.released_prev = _c.released_prev + 1 end
         else
            _c.release_err = _c.release_err + 1
            if _c.release_err <= 3 then
               pcall(function() log:always('V443 release of the previous %s failed (kept in the field) #%d: %s', f, _c.release_err, tostring(err)) end)
            end
         end
      end
   end
   -- V-424 retries its failed releases at each wrapped wakeup; a skipped wakeup keeps that cadence
   local m = V443.v424
   if V443.shape == 'v424' and m ~= nil and #m._pending > 0 then
      _c.v424_retry = _c.v424_retry + 1
      if not pcall(m._retry, #m._pending) then _c.v424_retry_err = _c.v424_retry_err + 1 end
   end
   if cell then
      _c.cell_skipped = _c.cell_skipped + 1
   else
      _c.skipped = _c.skipped + 1
      _receipt(self)
   end
end

local function _wakeup(self, ...)
   if MPGate.latched() then
      _c.delegated_mp = _c.delegated_mp + 1
      V443.orig(self, ...)
      return
   end
   local cell = _in(V443._cell_ids, V443._in_cell, self)
   local m = V443.v424
   if not cell and m ~= nil and _in(m._cell_ids, m._in_cell, self) then
      -- a V-424 cell drives the searches themselves
      _c.v424_cell = _c.v424_cell + 1
      V443.orig(self, ...)
      return
   end
   if cell then _c.cell_wakeups = _c.cell_wakeups + 1 else _c.wakeups = _c.wakeups + 1 end
   if not _setting_off(self) then
      if cell then _c.cell_ran = _c.cell_ran + 1 else _c.ran_on = _c.ran_on + 1 end
      V443.orig(self, ...)
      return
   end
   _skip(self, cell)
end
V443.wakeup = _wakeup

local function _load_v424()
   local ok, m = pcall(function()
      local x = require 'patches.v424_finderowner'   -- not a tail call: env.lua resolves the requiring module from this frame
      return x
   end)
   if ok and type(m) == 'table' then return m end
   return nil
end

local function _resolve()
   local FAO = radiant.mods.require('stonehearth.ai.observers.food_available_observer')
   assert(type(FAO) == 'table', 'FoodAvailableObserver missing')
   _pin(rawget(FAO, '_set_failure'), PINS.set_failure, 'FoodAvailableObserver._set_failure')
   local live = rawget(FAO, '_wakeup')
   local m = _load_v424()
   local shape
   if _matches(live, PINS.wakeup_ace) then
      shape = 'ace'
   else
      local okW, whyW = _matches(live, PINS.wakeup_v424)
      assert(okW, '_wakeup is neither the pinned ACE body nor the pinned V-424 wrapper: ' .. tostring(whyW))
      assert(m ~= nil and rawequal(m.wakeup, live), 'the V-424 wrapper in the slot is not the loaded module\'s')
      assert(rawget(FAO, '_aoc_v424') == true, 'V-424 sentinel missing')
      _pin(m.orig, PINS.wakeup_ace, 'V-424 wrapped body')
      shape = 'v424'
   end
   if m ~= nil and not (type(m._cell_ids) == 'table' and type(m._pending) == 'table' and type(m._retry) == 'function') then
      assert(shape ~= 'v424', 'V-424 surface (_cell_ids/_pending/_retry) missing')
      m = nil
   end
   local css = stonehearth.client_state
   assert(type(css) == 'table', 'client_state service missing')
   local getter = css.get_client_gameplay_setting
   local gowner
   if _matches(getter, PINS.getter_ace) then
      gowner = 'ace'
   else
      _pin(getter, PINS.getter_v120, 'get_client_gameplay_setting')
      _pin(rawget(css, '_sperf_v120_old_get'), PINS.getter_ace, 'V-120 wrapped getter')
      gowner = 'v120'
   end
   _pin(css.get_client_states, PINS.client_states, 'ClientStateService.get_client_states')
   _pin(css.get_client_state, PINS.client_state, 'ClientStateService.get_client_state')
   local CS = radiant.mods.require('stonehearth.services.server.client_state.client_state')
   assert(type(CS) == 'table', 'ClientState missing')
   _pin(CS.get_gameplay_setting, PINS.store_get, 'ClientState.get_gameplay_setting')
   _pin(CS.get_gameplay_settings, PINS.store_mod, 'ClientState.get_gameplay_settings')
   _pin(CS.get_all_gameplay_settings, PINS.store_all, 'ClientState.get_all_gameplay_settings')
   return FAO, live, shape, m, gowner
end
V443._resolve = _resolve

-- deps = { version = ACE version string, fault_arm = string|nil }
function V443.arm(deps)
   return TXN.run('v443_fix', function(t)
      local FAO, live, shape, m, gowner
      t:preflight(function()
         assert(require('lib.ace_version').known(deps.version, 'v443_notifygate'), 'ACE ' .. tostring(deps.version) .. ' != locked ' .. ACE_VERSION_LOCK)
         FAO, live, shape, m, gowner = _resolve()
         assert(rawget(FAO, '_aoc_v443') == nil, 'already patched')
      end)
      V443.orig, V443.shape, V443.v424, V443.getter_owner = live, shape, m, gowner
      t:mut(FAO, '_wakeup', _wakeup)
      t:fault('after_wakeup')
      t:sentinel(FAO, '_aoc_v443', true)
      t:commit()
   end, deps.fault_arm)
end

function V443.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v443_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   -- Default ON since 2026-10-09 (G-1066 under Alviun's decision; C-720: fix 16/0 cells_fix_20261009_080814, control
   -- 15/0 cells_control_20261009_082926); any explicit value other than true is the kill switch.
   local flag = radiant.util.get_config('v443_fix', nil)
   if flag ~= nil and flag ~= true then
      log:always('PATCH v443_fix SKIPPED (kill switch mods.aoc.v443_fix=%s)', tostring(flag))
      return
   end
   local ok, err = pcall(function()
      assert(rawget(_G, 'stonehearth_ace'), 'ACE not present (vanilla mode)')
      local info = radiant.resources.load_json('/stonehearth_ace/version.json')
      local okA, errA = V443.arm({ version = info and tostring(info.version) })
      assert(okA, errA)
   end)
   log:always('PATCH v443_fix %s', ok and ('INSTALLED (FoodAvailable wakeups skip the ground/storage food searches while '
      .. MOD .. '.' .. FIELD .. ' reads false; chain ' .. tostring(V443.shape) .. ', getter ' .. tostring(V443.getter_owner)
      .. '; MP delegates to stock)') or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v443', _c) end)
   end
end

return V443
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3df15c88
