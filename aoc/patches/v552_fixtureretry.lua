--[[
   V-552 (gate v552_fix, default on since its fix/control cells and G-1033; kill switch mods.aoc.v552_fix=false;
   client VM only, no MPGate: the widget and its retries are client-local lifecycle). The v552 cell's control leg is
   the observation that the stock retry outlives teardown.

   Stock FixtureWidget (stonehearth/services/client/widget/fixture_widget.lua) retries a missing owner on the next
   global 'radiant:client:data_restored': _wait_for_owner_preview (:157-164) and _wait_for_owner (:166-173) arm a
   listen_once on the radiant sender whose callback captures self and re-runs preview_data / update_data. destroy
   (:28-43) retires the blueprint trace, footprint, focus listener and debug box, but neither waiter, so a widget
   destroyed while it waits keeps a live one-shot whose callback runs on the retired widget (update_data re-arms it
   while the owner stays missing, :198-201). ACE (ace_fixture_widget.lua:6-16) only prepends _update_model.

   Form:
     - destroy: a wrapper on the live destroy slot (__user_destroy under unclasslib) marks the widget retired, then
       destroys each pending waiter handle and clears its field, then runs stock destroy exactly once. A handle whose
       destroy throws stays in its field and is counted; it is never booked as released.
     - waiters: replicas of :157-164 and :166-173 with one added guard: a callback delivered to a retired widget
       clears its own handle and returns without touching the widget. Live widgets keep stock statements and order,
       including the redundant update retry stock leaves armed after a later successful update (:193-196 retires
       only the preview waiter); retiring that generation changes visible preview output and is not in this form.
   Install refuses (stock stays) unless the two waiters, the destroy slot and the update_data / preview_data
   composition (stock, or ACE's prepend and/or Lostems' listed skin wrapper over stock, lib/reseat.lua) are the pinned
   bodies.

   Receipt: one bounded `V552 DELIVERED #1` the first time, outside a cell, a destroy retires a pending waiter that
   stock would have left live. Widgets in V552._cell_widgets, entity ids in V552._cell_ids, or destroys while
   V552._in_cell is set book cell_* counters only.
]]

local V552 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v552'))
local _installed = false
local _c = { waits_update = 0, waits_preview = 0, destroys = 0, retired_update = 0, retired_preview = 0,
             retire_failed = 0, late_noop_update = 0, late_noop_preview = 0, cell_destroys = 0,
             cell_retired_update = 0, cell_retired_preview = 0, delivered = 0, receipt_err = 0 }
V552.counters = _c
V552._in_cell = false
V552._cell_ids = {}
V552._cell_widgets = setmetatable({}, { __mode = 'k' })
V552.orig = nil
V552.fns = {}

local EVENT = 'radiant:client:data_restored'
local RETIRED = '_aoc_v552_retired'
local FW_SRC = 'services/client/widget/fixture_widget.lua'
local ACE_SRC = 'monkey_patches/ace_fixture_widget.lua'
local PINS = {
   destroy = { FW_SRC, 28, 43, 'e1a46036:425' },
   wait_preview = { FW_SRC, 157, 164, 'b5b3d473:517' },
   wait_update = { FW_SRC, 166, 173, 'cfee6cab:485' },
   update_data = { FW_SRC, 190, 229, '47b6dfc3:1927' },
   preview_data = { FW_SRC, 135, 155, '126d5451:1391' },
   ace_update_data = { ACE_SRC, 13, 16, '489ee857:179' },
   ace_preview_data = { ACE_SRC, 7, 10, 'a7343a47:180' },
}
V552.PINS = PINS

function V552.body_hash(fn)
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
   local h, why = V552.body_hash(fn)
   if h ~= p[4] then return false, 'body ' .. tostring(h or why) .. ' pinned ' .. p[4] end
   return true
end
V552._matches = _matches

local function _retired(self)
   return rawget(self, RETIRED) == true or rawget(self, '__destroyed') == true
end

local function _is_cell(self)
   if V552._in_cell or V552._cell_widgets[self] then return true end
   local ok, id = pcall(function() return self._entity:get_id() end)
   return ok and V552._cell_ids[id] == true
end

-- A callback the native event manager delivered to a retired widget: its one-shot is consumed, so its own handle
-- leaves the field (a different handle is left alone) and nothing else happens.
local function _late(self, field, handle, kind)
   local k = 'late_noop_' .. kind
   _c[k] = _c[k] + 1
   if rawequal(rawget(self, field), handle) then   -- native handles: never __eq (lua-pitfalls 15)
      self[field] = nil
   end
end

-- fixture_widget.lua:157-164 with the retired guard.
function V552.fns.wait_preview(self, preview_data)
   if not self._waiting_preview_listener then
      local handle
      handle = radiant.events.listen_once(radiant, EVENT, function()
            if _retired(self) then
               _late(self, '_waiting_preview_listener', handle, 'preview')
               return
            end
            self._waiting_preview_listener = nil
            self:preview_data(preview_data)
         end)
      self._waiting_preview_listener = handle
      _c.waits_preview = _c.waits_preview + 1
   end
end

-- fixture_widget.lua:166-173 with the retired guard.
function V552.fns.wait_update(self)
   if not self._waiting_listener then
      local handle
      handle = radiant.events.listen_once(radiant, EVENT, function()
            if _retired(self) then
               _late(self, '_waiting_listener', handle, 'update')
               return
            end
            self._waiting_listener = nil
            self:update_data(self._sv.data)
         end)
      self._waiting_listener = handle
      _c.waits_update = _c.waits_update + 1
   end
end

-- Destroys one pending waiter; a throwing native destroy keeps the handle owned (counted, logged, bounded).
local function _retire(self, field, kind)
   local h = self[field]
   if h == nil then return false end
   local ok, err = pcall(function() h:destroy() end)
   if not ok then
      _c.retire_failed = _c.retire_failed + 1
      if _c.retire_failed <= 3 then
         log:always('V552 %s waiter handle destroy failed (%d/3 rows); the handle stays on the retired widget and its late callback no-ops: %s',
            kind, _c.retire_failed, tostring(err))
      end
      return false
   end
   if rawequal(self[field], h) then
      self[field] = nil
   end
   return true
end

local function _book(self, cell, ru, rp)
   if cell then
      _c.cell_destroys = _c.cell_destroys + 1
      if ru then _c.cell_retired_update = _c.cell_retired_update + 1 end
      if rp then _c.cell_retired_preview = _c.cell_retired_preview + 1 end
      return
   end
   _c.destroys = _c.destroys + 1
   if ru then _c.retired_update = _c.retired_update + 1 end
   if rp then _c.retired_preview = _c.retired_preview + 1 end
   if _c.delivered == 0 and (ru or rp) then
      _c.delivered = 1
      if not pcall(function()
         log:always('V552 DELIVERED #1 fixture widget %s destroyed with a pending owner retry (update=%s preview=%s); the one-shot%s retired before teardown instead of firing on the retired widget',
            tostring(self._entity), tostring(ru), tostring(rp), (ru and rp) and 's were' or ' was')
      end) then _c.receipt_err = _c.receipt_err + 1 end
   end
end

-- Retire the owned waiters first, then stock destroy exactly once (also when it throws, the waiters are gone).
function V552.fns.destroy(self, ...)
   local cell = _is_cell(self)
   self[RETIRED] = true
   local ru = _retire(self, '_waiting_listener', 'update')
   local rp = _retire(self, '_waiting_preview_listener', 'preview')
   _book(self, cell, ru, rp)
   return V552.orig.destroy(self, ...)
end

-- The live re-entry methods: stock, reached through ACE's prepend and/or a listed wrapper (Lostems' skin wrapper, which
-- calls its original first and then applies the fixture's skin), each layer calling the one it captured. Answers the
-- layers from the slot down, e.g. 'stock', 'ace', 'ace+lostems' (ACE's prepend over Lostems over stock).
local function _composition(FW, name, stock_pin, ace_pin, ace_old)
   local RS = require 'lib.reseat'
   local fn, field, layers = rawget(FW, name), name, {}
   for _ = 1, 3 do
      if _matches(fn, stock_pin) then
         return #layers == 0 and 'stock' or table.concat(layers, '+')
      end
      local okA, whyA = _matches(fn, ace_pin)
      local w = not okA and RS.known(fn) or nil
      if okA then
         layers[#layers + 1] = 'ace'
         field = ace_old
      elseif w then
         layers[#layers + 1] = w.mod
         field = w.backup
      elseif field == name then
         error(name .. ' is neither the pinned stock body nor the pinned ACE prepend: ' .. tostring(whyA), 0)
      else
         local _, whyO = _matches(fn, stock_pin)
         error(field .. ' is not the pinned stock body: ' .. tostring(whyO), 0)
      end
      fn = rawget(FW, field)
   end
   error(name .. ': more than three layers over the stock body', 0)
end

local function _class()
   local FW = radiant.mods.require('stonehearth.services.client.widget.fixture_widget')
   assert(type(FW) == 'table', 'FixtureWidget missing')
   return FW
end

-- 'stock/stock' (vanilla), 'ace/ace', or with Lostems' layer, e.g. 'ace+lostems/ace+lostems'; errors on any other
-- shape. Our install does not touch these slots.
function V552.composition(FW)
   FW = FW or _class()
   local cu = _composition(FW, 'update_data', PINS.update_data, PINS.ace_update_data, '_ace_old_update_data')
   local cp = _composition(FW, 'preview_data', PINS.preview_data, PINS.ace_preview_data, '_ace_old_preview_data')
   return cu .. '/' .. cp
end

function V552.resolve()
   local FW = _class()
   assert(rawget(FW, '_aoc_v552') == nil, 'already patched')
   assert(type(rawget(FW, '__user_destroy')) == 'function' and type(FW.destroy) == 'function',
      'unclass destroy slot missing (no raw __user_destroy behind a destroy dispatcher)')
   for _, ch in ipairs({
      { rawget(FW, '__user_destroy'), PINS.destroy, 'FixtureWidget.__user_destroy' },
      { rawget(FW, '_wait_for_owner_preview'), PINS.wait_preview, 'FixtureWidget._wait_for_owner_preview' },
      { rawget(FW, '_wait_for_owner'), PINS.wait_update, 'FixtureWidget._wait_for_owner' },
   }) do
      local ok, why = _matches(ch[1], ch[2])
      assert(ok, ch[3] .. ' is not the pinned stock body: ' .. tostring(why))
   end
   return FW, V552.composition(FW)
end

function V552.arm()
   local FW, comp = V552.resolve()
   V552.orig = { destroy = rawget(FW, '__user_destroy'), wait_update = rawget(FW, '_wait_for_owner'),
                 wait_preview = rawget(FW, '_wait_for_owner_preview'), slot = '__user_destroy' }
   -- plain field sets after every check: all or none
   FW._wait_for_owner_preview = V552.fns.wait_preview
   FW._wait_for_owner = V552.fns.wait_update
   FW.__user_destroy = V552.fns.destroy
   FW._aoc_v552 = true
   return comp
end

function V552.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v552_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   -- default on since its fix/control cells (R31/R32) and G-1033 (C720): only the explicit kill switch skips
   if radiant.util.get_config('v552_fix', 'unset') == false then
      log:always('PATCH v552_fix SKIPPED (kill switch mods.aoc.v552_fix=false)')
      return
   end
   local comp = nil
   local ok, err = pcall(function() comp = V552.arm() end)
   log:always('PATCH v552_fix %s', ok and ('INSTALLED (FixtureWidget retires its pending owner retries on destroy; a late delivery to a retired widget no-ops; update/preview composition ' .. tostring(comp) .. '; client-local)')
      or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v552', _c) end)
   end
end

return V552
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file d026ba86
