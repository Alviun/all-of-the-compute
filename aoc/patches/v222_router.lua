--[[
   V222ROUTER phase 1 (gate v222_router, default OFF) -- transient
   per-player inventory-event router for CraftOrderLists (V-222).
   Stock: EVERY list owns three listeners on the player inventory
   (craft_order_list.lua:40-47) and every mutation invalidates every
   list (V-133: 41 700 invalidations/105 ms per 5 min). Phase 1 shares
   the three handles per player and broadcasts to member lists in
   exact registration order, calling the existing
   _on_inventory_changed -- semantically identical to stock
   (the contract's always-broadcast fallback), no selective index yet.
   Phase 2 (proven uri/material/equivalent/workshop/maintain indexing
   with a facts mirror) is the booked residual.

   V-130 contract: the router owns the _inv_gen bump -- exactly once
   per inventory mutation event, not once per list callback. v130's
   own per-call bump stays active only when the router is off
   (V130.set_external_gen_owner).

   Cell (gate v222_cell): membership>0, stock listeners absent on
   members, one synthetic event -> exactly one call per member in
   registration order, reentrant leave mid-dispatch skipped.
]]

local V222 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v222'))

local _installed = false
local _c = { players = 0, members = 0, joined = 0, left = 0,
             events = 0, calls = 0, err = 0 }
V222.counters = _c

-- player_id -> { order = {list...}, index = weak(list->i), n = int,
--                handles = {h1,h2,h3} }
local _routers = {}

local function _router_for(player_id)
   local r = _routers[player_id]
   if r == nil then
      r = { order = {}, index = setmetatable({}, { __mode = 'k' }), n = 0,
            handles = nil }
      _routers[player_id] = r
      _c.players = _c.players + 1
   end
   return r
end

local function _dispatch(r, e)
   _c.events = _c.events + 1
   -- V-130 contract: one gen bump per inventory mutation event.
   pcall(function()
      local V130 = require 'patches.v130_wins'
      if type(V130.bump_inv_gen) == 'function' then
         V130.bump_inv_gen()
      end
   end)
   local snap = {}
   for i = 1, r.n do
      snap[#snap + 1] = r.order[i]
   end
   for _, m in ipairs(snap) do
      if m and r.index[m] then
         _c.calls = _c.calls + 1
         local ok = pcall(function()
            m:_on_inventory_changed(e)
         end)
         if not ok then
            _c.err = _c.err + 1
         end
      end
   end
end

local function _ensure_handles(r, inventory)
   if r.handles ~= nil then
      return
   end
   local function h(ev)
      return radiant.events.listen(inventory, ev, function(e)
         _dispatch(r, e)
      end)
   end
   r.handles = {
      h('stonehearth:inventory:item_added'),
      h('stonehearth:inventory:item_updated'),
      h('stonehearth:inventory:item_removed'),
   }
end

local function _drop_if_empty(player_id, r)
   if r.n_active and r.n_active > 0 then return end
   local live = 0
   for i = 1, r.n do
      if r.order[i] and r.index[r.order[i]] then live = live + 1 end
   end
   if live > 0 then return end
   if r.handles then
      for _, hh in ipairs(r.handles) do
         pcall(function() hh:destroy() end)
      end
      r.handles = nil
   end
   _routers[player_id] = nil
   _c.players = _c.players - 1
end

function V222._join(r, m)
   r.n = r.n + 1
   r.order[r.n] = m
   r.index[m] = r.n
   _c.members = _c.members + 1
   _c.joined = _c.joined + 1
end

function V222._leave(player_id, m)
   local r = _routers[player_id]
   if not r then return end
   local i = r.index[m]
   if i then
      r.order[i] = false
      r.index[m] = nil
      _c.members = _c.members - 1
      _c.left = _c.left + 1
      _drop_if_empty(player_id, r)
   end
end

V222._dispatch = _dispatch
V222._router_for = _router_for

-- Transactional install body (V-302 adoption).
function V222.txn_body(t)
   local COL
   t:preflight(function()
      COL = radiant.mods.require('stonehearth.components.workshop.craft_order_list')
      assert(type(COL) == 'table', 'CraftOrderList saknas')
      assert(type(COL.post_activate) == 'function' and type(COL._on_inventory_changed) == 'function',
         'listform driftad')
      local dp = debug.getinfo(COL.post_activate, 'S')
      assert(dp.short_src:find('craft_order_list', 1, true)
         and dp.linedefined == 40 and dp.lastlinedefined == 47,
         'post_activate okand kropp: ' .. tostring(dp.short_src) .. ':' .. tostring(dp.linedefined))
      assert(rawget(COL, '_sperf_v222') == nil, 'already installed')
   end)
   t:sentinel(COL, '_sperf_v222', true)
   t:fault('after_sentinel')

   local old_post = COL.post_activate
   t:mut(COL, 'post_activate', function(self, ...)
      local r0 = old_post(self, ...)
      local ok = pcall(function()
         -- Stock created three per-list handles; replace with router
         -- membership in exact activation order.
         for _, f in ipairs({ '_item_added_listener', '_item_changed_listener',
                              '_item_removed_listener' }) do
            if self[f] then
               self[f]:destroy()
               self[f] = nil
            end
         end
         local pid = self._sv and self._sv._player_id
         if pid then
            self._sperf_v222_pid = pid
            local r = _router_for(pid)
            V222._join(r, self)
            local inventory = stonehearth.inventory:get_inventory(pid)
            if inventory then
               _ensure_handles(r, inventory)
            end
         end
      end)
      if not ok then _c.err = _c.err + 1 end
      return r0
   end)
   t:fault('after_post_activate')

   local dname = type(rawget(COL, '__user_destroy')) == 'function' and '__user_destroy' or 'destroy'
   local old_destroy = COL[dname]
   t:mut(COL, dname, function(self, ...)
      local ok = pcall(function()
         if self._sperf_v222_pid then
            V222._leave(self._sperf_v222_pid, self)
            self._sperf_v222_pid = nil
         end
      end)
      if not ok then _c.err = _c.err + 1 end
      return old_destroy(self, ...)
   end)
   t:commit()
end

local function _install()
   local TXN = require 'lib.txn_install'
   local ok, err = TXN.run('v222_router', V222.txn_body)
   if not ok then
      error(err, 0)
   end
   -- Hand the gen ownership to the router (V-130 contract).
   pcall(function()
      local V130 = require 'patches.v130_wins'
      if type(V130.set_external_gen_owner) == 'function' then
         V130.set_external_gen_owner(true)
      end
   end)
end

pcall(function()
   require('lib.txn_registry').add{
      name = 'v222_router',
      body = V222.txn_body,
      faults = { 'after_sentinel', 'after_post_activate' },
      is_stock = function()
         local COL = radiant.mods.require('stonehearth.components.workshop.craft_order_list')
         return rawget(COL, '_sperf_v222') == nil
            and debug.getinfo(COL.post_activate, 'S').linedefined == 40
      end,
      is_installed = function()
         local COL = radiant.mods.require('stonehearth.components.workshop.craft_order_list')
         return rawget(COL, '_sperf_v222') == true
            and debug.getinfo(COL.post_activate, 'S').short_src:find('aoc/patches/', 1, true) ~= nil
      end,
   }
end)

local function _run_cell()
   local COL = radiant.mods.require('stonehearth.components.workshop.craft_order_list')
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   if rawget(COL, '_sperf_v222') == nil then
      log:always('V222CELL FAIL fails=[routern inte installerad (v222_router=true kravs)]')
      return
   end

   check(_c.members > 0, 'medlemmar > 0 (' .. tostring(_c.members) .. ')')
   -- No member may retain stock listeners.
   local stray = 0
   for pid, r in pairs(_routers) do
      for i = 1, r.n do
         local m = r.order[i]
         if m and r.index[m] then
            if m._item_added_listener ~= nil or m._item_changed_listener ~= nil
                  or m._item_removed_listener ~= nil then
               stray = stray + 1
            end
         end
      end
   end
   check(stray == 0, 'inga kvarvarande stocklyssnare (' .. stray .. ')')

   -- Synthetic order/reentrancy arms on a scratch router (never the
   -- live player router).
   local r = { order = {}, index = setmetatable({}, { __mode = 'k' }), n = 0 }
   local seen = {}
   local function mk(name)
      return { name = name, _on_inventory_changed = function(self, e)
         seen[#seen + 1] = self.name
      end }
   end
   local A, B, C2 = mk('A'), mk('B'), mk('C')
   V222._join(r, A); V222._join(r, B); V222._join(r, C2)
   local ev0, calls0 = _c.events, _c.calls
   V222._dispatch(r, {})
   check(table.concat(seen, '') == 'ABC', 'ordning A,B,C (' .. table.concat(seen, '') .. ')')
   check(_c.events == ev0 + 1 and _c.calls == calls0 + 3, 'en dispatch per medlem')
   B._on_inventory_changed = function(self, e)
      seen[#seen + 1] = 'B'
      r.index[C2] = nil
   end
   seen = {}
   V222._dispatch(r, {})
   check(table.concat(seen, '') == 'AB', 'reentrant leave: C hoppas over (' .. table.concat(seen, '') .. ')')

   log:always('V222CELL %s members=%d events=%d calls=%d err=%d%s',
      #fails == 0 and 'PASS' or 'FAIL', _c.members, _c.events, _c.calls, _c.err,
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V222.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   -- Default ON in 0.70.0 (cell PASS + live 76185/0 err; retrospective regression coverage).
   -- Default OFF per G-389/G-391: the dispatch pcall-swallows
   -- subscriber errors instead of preserving verified stock error/
   -- order semantics, and the module installs a permanent 5 s reporter
   -- in normal release. Re-enable only after rethrow/interleaving are
   -- lossless and reporting is telemetry-gated.
   local want = radiant.util.get_config('v222_router', false) == true
   local want_cell = radiant.util.get_config('v222_cell', false) == true
   if not want and not want_cell then
      return
   end
   if want then
      local ok, err = pcall(_install)
      log:always('PATCH v222_router %s%s',
         ok and 'INSTALLED (per-player inventoryrouter fas 1, always-broadcast)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
   end
   if want_cell then
      radiant.set_realtime_timer('sperf v222 cell', 75000, function()
         local ok, err = pcall(_run_cell)
         if not ok then
            log:always('V222CELL FAIL err=%s', tostring(err))
         end
      end)
   end

   local ticks = 0
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('sperf v222 router', 5000, function()
      if done then return end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if finished or ticks % 12 == 0 then
         log:always('V222ROUTER %s players=%d members=%d events=%d calls=%d err=%d',
            finished and 'FINAL' or 'SUMMARY',
            _c.players, _c.members, _c.events, _c.calls, _c.err)
      end
      if finished then
         done = true
         if interval then interval:destroy(); interval = nil end
      end
   end)
end

return V222
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5ecdfd4f
