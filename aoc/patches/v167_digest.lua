--[[
   V-167 canonical restock digest (gate v167_digest, default OFF).
   G-474 paused A/A/B form: three runs from the SAME frozen save with
   the simulation paused through the whole snapshot. The named
   quiescence barrier is "post-load realtime T+90s, sim paused, no
   resets" -- identical in all three legs. A1==A2 (both stock) is the
   fixture gate; only then B (fix) must equal A exactly.

   The digest is READ-ONLY until the snapshot moment; the snapshot
   itself drains the four native PriorityQueues (pop-only API), which
   is destructive -- therefore it is the LAST act of the leg and the
   runner kills the game right after the END line. Normalized per
   G-474: internal controller ids, caches, filter keys and the running
   errand id are replaced by stable ordinals; gameplay data and order
   are NOT normalized.

   Rows are logged as 'V167DIGEST|<row>' and closed by
   'V167DIGEST END rows=<n>'; the runner hashes the ordered row text.
]]

local V167D = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v167d'))
local _installed = false
local _instances = {}
local _ledger = {}

local function _id_of(e)
   local ok, id = pcall(function() return e:get_id() end)
   return ok and id or -1
end

local function _install()
   local RD = radiant.mods.require('stonehearth.services.server.inventory.restock_director')
   assert(type(RD) == 'table', 'RestockDirector saknas')
   assert(rawget(RD, '_sperf_v167d') == nil, 'digest already installed')
   local orig_init = RD.__init
   assert(type(orig_init) == 'function', '__init saknas')
   RD._sperf_v167d = true

   -- Read-only capture: remember every live director and subscribe to
   -- the three PUBLIC restock events (listening does not change stock
   -- behavior; the async triggers fire regardless of listeners).
   RD.__init = function(self, ...)
      local r = orig_init(self, ...)
      pcall(function()
         _instances[#_instances + 1] = self
         for _, ev in ipairs({ 'errand_available', 'errand_started', 'errand_canceled' }) do
            radiant.events.listen(self, 'stonehearth:restock:' .. ev, function(_, errand_id)
               _ledger[#_ledger + 1] = { ev = ev, id = errand_id, dir = tostring(self._director_name) }
            end)
         end
      end)
      return r
   end
end

local function _drain_queue(q)
   -- Native queue API is top (prio, item) + pop (discard top). The
   -- drain is destructive -- only legal at snapshot time (the leg
   -- ends right after).
   local out = {}
   local ok, size = pcall(function() return q:get_size() end)
   if not ok then return out, false end
   for _ = 1, size do
      local okp, prio, item = pcall(function() return q:top() end)
      if not okp then return out, false end
      pcall(function() q:pop() end)
      out[#out + 1] = { id = _id_of(item), prio = tostring(prio) }
   end
   return out, true
end

local function _sorted_ids(map)
   local ids = {}
   for k in pairs(map or {}) do
      ids[#ids + 1] = tonumber(k) or _id_of(map[k]) or -1
   end
   -- entity_id -> Entity maps key on the numeric id already.
   table.sort(ids)
   return ids
end

local function _snapshot()
   local rows = {}
   local function row(s) rows[#rows + 1] = s end

   -- Stable director order: player_id, then director name.
   local dirs = {}
   for _, d in ipairs(_instances) do
      local okD = pcall(function() return d._director_name end)
      if okD and not (d._sperf_dead) then
         dirs[#dirs + 1] = d
      end
   end
   table.sort(dirs, function(a, b)
      if tostring(a._player_id) ~= tostring(b._player_id) then
         return tostring(a._player_id) < tostring(b._player_id)
      end
      return tostring(a._director_name) < tostring(b._director_name)
   end)

   for _, d in ipairs(dirs) do
      local pid = tostring(d._player_id)
      local name = tostring(d._director_name)
      row('D|' .. pid .. '|' .. name)

      -- Errand-id normalization map: sorted raw ids -> ordinals.
      local rawIds = {}
      for eid in pairs(d._errands or {}) do rawIds[#rawIds + 1] = eid end
      table.sort(rawIds)
      local ord = {}
      for i, eid in ipairs(rawIds) do ord[eid] = i end

      -- Queues in fixed name order, canonical priority order out.
      local qs = {
         { 'restockable', d._restockable_items_queue },
         { 'restockable_hq', d._restockable_high_quality_items_queue },
         { 'reconsider', d._reconsider_items_queue },
         { 'reconsider_hq', d._reconsider_high_quality_items_queue },
      }
      for _, q in ipairs(qs) do
         local items, okq = _drain_queue(q[2])
         local parts = {}
         for _, it in ipairs(items) do parts[#parts + 1] = it.id .. '@' .. it.prio end
         row('Q|' .. pid .. '|' .. name .. '|' .. q[1] .. '|' .. (okq and 'ok' or 'FAIL') .. '|' .. table.concat(parts, ','))
      end

      -- Sorted id sets; covered maps to normalized errand ordinals.
      row('F|' .. pid .. '|' .. name .. '|failed|' .. table.concat(_sorted_ids(d._failed_items), ','))
      row('F|' .. pid .. '|' .. name .. '|reconsidering|' .. table.concat(_sorted_ids(d._reconsidering_items), ','))
      local cov = {}
      for item_id, eid in pairs(d._covered_items or {}) do
         cov[#cov + 1] = tostring(item_id) .. '>' .. tostring(ord[eid] or ('?' .. tostring(eid)))
      end
      table.sort(cov)
      row('F|' .. pid .. '|' .. name .. '|covered|' .. table.concat(cov, ','))

      -- Errands as stable tuples in ordinal order. filter_key and the
      -- raw errand id are internal -> normalized; everything else is
      -- gameplay data and stays exact.
      local now = 0
      pcall(function() now = radiant.gamestate.now() end)
      for _, eid in ipairs(rawIds) do
         local e = d._errands[eid]
         local extras = {}
         for _, ex in ipairs(e.extra_items or {}) do extras[#extras + 1] = _id_of(ex) end
         table.sort(extras)
         local lease = '-'
         if e.lease_expiry then lease = 'rem:' .. tostring(e.lease_expiry - now) end
         local execu = e.executor and _id_of(e.executor) or '-'
         local loc = e.item_location and tostring(e.item_location) or '-'
         row('E|' .. pid .. '|' .. name .. '|' .. ord[eid]
            .. '|main:' .. _id_of(e.main_item)
            .. '|extras:' .. table.concat(extras, ';')
            .. '|storage:' .. _id_of(e.storage)
            .. '|executor:' .. tostring(execu)
            .. '|lease:' .. lease
            .. '|space_lease:' .. (e.storage_space_lease and 1 or 0)
            .. '|score:' .. tostring(e.score)
            .. '|loc:' .. loc)
      end

      -- Storage registrations: reserved/free capacity per storage in
      -- sorted id order (filter keys are internal -> only membership
      -- and per-storage capacity facts are digested).
      local sids = {}
      for sid in pairs(d._storage_filters or {}) do sids[#sids + 1] = sid end
      table.sort(sids)
      for _, sid in ipairs(sids) do
         local cap = '-'
         local reserved = '-'
         pcall(function()
            local ent = radiant.entities.get_entity(sid)
            local sc = ent and ent:get_component('stonehearth:storage')
            if sc then
               local okN, n = pcall(function() return sc:get_num_items() end)
               local okC, c = pcall(function() return sc:get_capacity() end)
               local okR, r = pcall(function() return sc:get_reserved_space() end)
               cap = (okN and tostring(n) or '?') .. '/' .. (okC and tostring(c) or '?')
               reserved = okR and tostring(r) or '?'
            end
         end)
         row('S|' .. pid .. '|' .. name .. '|' .. sid .. '|items:' .. cap .. '|reserved:' .. reserved)
      end
   end

   -- Ordered public restock event ledger (normalized errand ids are
   -- per-director; keep the raw arrival order -- order IS the data).
   for i, ev in ipairs(_ledger) do
      row('L|' .. i .. '|' .. ev.dir .. '|' .. ev.ev)
   end

   for _, r in ipairs(rows) do
      log:always('V167DIGEST|%s', r)
   end
   log:always('V167DIGEST END rows=%d directors=%d ledger=%d', #rows, #dirs, #_ledger)
end

function V167D.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v167_digest', false) ~= true then
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v167_digest %s%s',
      ok and 'INSTALLED (read-only capture; paused-snapshot at T+90s realtime)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then return end
   radiant.set_realtime_timer('sperf v167 digest snapshot', 90000, function()
      local okS, errS = pcall(_snapshot)
      if not okS then
         log:always('V167DIGEST END rows=-1 err=%s', tostring(errS))
      end
   end)
end

return V167D
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1dc1769e
