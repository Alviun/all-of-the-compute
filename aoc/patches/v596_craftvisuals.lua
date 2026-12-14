--[[
   V-596 (gate v596_fix, default ON since 2026-09-23 after the real fix/control cells, G-961; kill switch
   mods.aoc.v596_fix=false). Three ACE crafting visual scripts yield
   inside crafting_lib.craft_items, i.e. BEFORE the produce action commits ingredients, fuel and order
   (ace_produce_crafted_items.lua:20 craft_items -> :21 destroy_ingredients, :26 on_item_created,
   :27 progress_to_next_stage):

     fancy_effect_script.lua:3-9        on_craft: pickup_item -> ai:execute(run_effect raise_item) -> remove_carrying,
                                        while the product is not yet on the bench or registered.
     legendary_effect_script.lua:3-12   post_craft: a bulletin, then two run_effect yields.
     celebrate_effect_script.lua:4-9    post_craft: one run_effect yield on an RNG-chosen emote.

   An interrupt at any of those yields leaves a produced item, unparented ingredients and an uncommitted order.

   Ownership (G-957):
     * The wrapper sits on the LIVE class stonehearth.ai.actions.produce_crafted_items after ACE's mixin (its run is
       pinned to ace_produce_crafted_items.lua:7-63), never on ACE's mixin source table.
     * Each run gets its own record and hands the body an ai proxy; the proxy IS the run's identity. A script adapter
       queues only when it is called with an open proxy of a run owned by the same crafter; any other caller, and every
       call once MPGate has latched, runs the stock body. The record is weak-keyed by its proxy, so an abandoned
       coroutine takes its queue with it and a later run never inherits it.
     * Nothing queued is shown unless the body returns: on any error the queue is discarded without visuals and the
       same error object is rethrown.
     * fancy: the raise is not replayed later with a product taken back out of the pack. It runs at the body's own
       post-commit pickup of that exact product (:43/:45), between the pickup and add_carrying_to_crafting_items
       (:52), with the product in the hand exactly as stock carries it. After the yield the hand and the product's
       parent are re-read: the same product under the same parent -> the body packs it as usual; an empty hand ->
       nothing to pack; a destroyed product still in the carry block or anything else -> ai:abort, so neither this
       code nor the body touches that hand. On an error
       during the raise the exact product still in the hand is packed (the body's next synchronous step) before the
       error is rethrown.
     * legendary: the bulletin (:5-7) stays at its original position; the two emotes are queued in order.
     * celebrate: the RNG draw (:7) stays at its original position; only the chosen name is queued.
     * Queued emotes run in order after the body returned, i.e. after the commit and finish_crafting_progress.
   Unknown script bodies keep their own; an unknown produce body, an uncached load_script or any failed write keeps
   stock with a SKIPPED row, and all writes are applied together or rolled back.
]]

local V596 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v596'))
local _installed = false
local _c = { runs = 0, cell_runs = 0, delegated_mp = 0, stock_script = 0, queued_fancy = 0, queued_emotes = 0,
   raised = 0, raise_not_carried = 0, raise_product_gone = 0, raise_hand_replaced = 0, raise_abort_packed = 0,
   raise_abort_left = 0, drained_emotes = 0, cell_drained = 0, discarded_runs = 0, discarded_entries = 0,
   foreign_script = 0, delivered = 0 }
V596.counters = _c
V596._in_cell = false

---@type table|nil
local _mpg = nil
local _epoch = 0
-- Open runs keyed by the ai proxy handed to the body.
local _runs = setmetatable({}, { __mode = 'k' })

local PICKUPS = { ['stonehearth:pickup_item_on_table_adjacent'] = true, ['stonehearth:pickup_item_adjacent'] = true }
local CELEBRATIONS = { 'emote_dance_themonkey', 'emote_applaud', 'emote_proud', 'emote_dance_handsup', 'emote_applaud_upward', 'emote_fistpump' }
V596.ALIASES = {
   fancy = 'stonehearth_ace:craft_script:fancy_effect',
   legendary = 'stonehearth_ace:craft_script:legendary_effect',
   celebrate = 'stonehearth_ace:craft_script:celebrate_effect',
}

local function _latched()
   return _mpg ~= nil and _mpg.latched()
end

-- Entity identity by id: luabind may push a new wrapper for the same entity, and == between two wrappers throws.
local function _id(e)
   if e ~= nil and e:is_valid() then
      return e:get_id()
   end
   return nil
end

local function _pack(...)
   return select('#', ...), { ... }
end

local function _count(t)
   local n = 0
   for _ in pairs(t) do n = n + 1 end
   return n
end

local function _basename(short_src)
   local s = tostring(short_src):gsub('\\', '/')
   return s:match('([^/]+)%.lua$') or s
end

local function _is_known(fn, file, lo, hi)
   if type(fn) ~= 'function' then return false end
   local d = debug.getinfo(fn, 'S')
   return _basename(d.short_src) == file and d.linedefined == lo and d.lastlinedefined == hi
end

local function _owned(ai, crafter)
   if ai == nil or _latched() then return nil end
   local run = _runs[ai]
   if run ~= nil and run.open and _id(crafter) == run.crafter_id then
      return run
   end
   return nil
end

-- ---- fancy: the raise at the body's own post-commit pickup -----------------------------------------------------------

function V596._pickup_then_raise(run, id, name, args, ...)
   local ai, entity = run.ai, run.entity
   local n, r = _pack(ai:execute(name, args, ...))
   if _id(radiant.entities.get_carrying(entity)) ~= id then
      _c.raise_not_carried = _c.raise_not_carried + 1
      return unpack(r, 1, n)
   end
   local parent_id = _id(radiant.entities.get_parent(args.item))
   local ok, err = pcall(ai.execute, ai, 'stonehearth:run_effect', { effect = 'raise_item' })
   local held = radiant.entities.get_carrying(entity)
   local now_id = _id(held)
   local mine = now_id == id and _id(radiant.entities.get_parent(args.item)) == parent_id
   if not ok then
      local cc = mine and entity:get_component('stonehearth:crafter') or nil
      if cc then
         cc:add_carrying_to_crafting_items()
         _c.raise_abort_packed = _c.raise_abort_packed + 1
      else
         _c.raise_abort_left = _c.raise_abort_left + 1
      end
      error(err, 0)
   end
   if now_id == nil then
      _c.raise_product_gone = _c.raise_product_gone + 1
      if held ~= nil then
         -- A destroyed product left in the carry block would reach the pack as nil (add_carrying_to_crafting_items ->
         -- storage_component.lua:387 item:get_id()); end the action here instead of touching the hand.
         ai:abort('v596: the carried product was destroyed during the fancy raise')
      end
   elseif not mine then
      _c.raise_hand_replaced = _c.raise_hand_replaced + 1
      ai:abort('v596: the carried item changed during the fancy raise')
   else
      _c.raised = _c.raised + 1
      run.moved = run.moved + 1
   end
   return unpack(r, 1, n)
end

local function _proxy(run)
   local ai = run.ai
   return setmetatable({
      execute = function(_, name, args, ...)
         if run.open and PICKUPS[name] and type(args) == 'table' then
            local id = _id(args.item)
            if id ~= nil and run.fancy[id] then
               run.fancy[id] = nil
               return V596._pickup_then_raise(run, id, name, args, ...)
            end
         end
         return ai:execute(name, args, ...)
      end,
   }, { __index = function(_, k)
      local v = ai[k]
      if type(v) == 'function' then return function(_, ...) return v(ai, ...) end end
      return v
   end })
end

-- ---- script adapters ---------------------------------------------------------------------------------------------------

function V596._make_fancy(old)
   return function(ai, crafter, workshop, recipe, ingredients, product, item, extra_products)
      local run = _owned(ai, crafter)
      if run == nil then
         _c.stock_script = _c.stock_script + 1
         return old(ai, crafter, workshop, recipe, ingredients, product, item, extra_products)
      end
      local id = _id(item)
      if id ~= nil then
         run.fancy[id] = true
         _c.queued_fancy = _c.queued_fancy + 1
      end
   end
end

function V596._make_legendary(L, old)
   return function(ai, crafter, workshop, recipe, all_products)
      local run = _owned(ai, crafter)
      if run == nil then
         _c.stock_script = _c.stock_script + 1
         return old(ai, crafter, workshop, recipe, all_products)
      end
      if crafter and recipe and stonehearth.client_state:get_client_gameplay_setting(crafter:get_player_id(), 'stonehearth_ace', 'show_legendary_craft_notification', true) then
         L._show_bulletin(crafter, recipe)
      end
      local q = run.queue
      q[#q + 1] = 'emote_confetti'
      q[#q + 1] = 'emote_delighted'
      _c.queued_emotes = _c.queued_emotes + 2
   end
end

function V596._make_celebrate(rng, old)
   return function(ai, crafter, workshop, recipe, all_products)
      local run = _owned(ai, crafter)
      if run == nil then
         _c.stock_script = _c.stock_script + 1
         return old(ai, crafter, workshop, recipe, all_products)
      end
      local q = run.queue
      q[#q + 1] = CELEBRATIONS[rng:get_int(1, #CELEBRATIONS)]
      _c.queued_emotes = _c.queued_emotes + 1
   end
end

-- ---- the produce action ------------------------------------------------------------------------------------------------

local function _drain(run)
   local q = run.queue
   run.queue = nil   -- V-1077: the run is closed; every reader checks run.open first
   run.fancy = nil
   local ai = run.ai
   for i = 1, #q do
      local ok, err = pcall(ai.execute, ai, 'stonehearth:run_effect', { effect = q[i] })
      if not ok then
         -- An abort here ends the action after its commit; the rest of the queue is dropped with it.
         _c.discarded_entries = _c.discarded_entries + (#q - i)
         error(err, 0)
      end
      if run.cell then _c.cell_drained = _c.cell_drained + 1 else _c.drained_emotes = _c.drained_emotes + 1 end
      run.moved = run.moved + 1
   end
   if run.moved > 0 and not run.cell and _c.delivered == 0 then
      _c.delivered = 1
      log:always('V596 DELIVERED #1 crafting visuals for %s ran after the output/ingredient/order commit (%d moved; the shipped scripts yielded before it)', tostring(run.entity), run.moved)
   end
end

function V596._make_run(old_run)
   return function(self, ai, entity, args)
      if _latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old_run(self, ai, entity, args)
      end
      local crafter_id = _id(entity)
      if ai == nil or crafter_id == nil then
         return old_run(self, ai, entity, args)
      end
      _epoch = _epoch + 1
      local run = { ai = ai, entity = entity, crafter_id = crafter_id, epoch = _epoch, open = true, fancy = {},
         queue = {}, moved = 0, cell = V596._in_cell }
      if run.cell then _c.cell_runs = _c.cell_runs + 1 else _c.runs = _c.runs + 1 end
      local proxy = _proxy(run)
      _runs[proxy] = run
      local ok, err = pcall(old_run, self, proxy, entity, args)
      run.open = false
      _runs[proxy] = nil
      if not ok then
         local left = #run.queue + _count(run.fancy)
         if left > 0 then
            _c.discarded_runs = _c.discarded_runs + 1
            _c.discarded_entries = _c.discarded_entries + left
         end
         run.queue = nil
         run.fancy = nil
         error(err, 0)
      end
      _drain(run)
   end
end

-- ---- install -------------------------------------------------------------------------------------------------------------

-- Validates everything and returns the complete write list; performs no write.
function V596._plan(deps)
   local A = deps.require('stonehearth.ai.actions.produce_crafted_items')
   assert(type(A) == 'table' and A.does == 'stonehearth:produce_crafted_items', 'live produce class missing')
   assert(rawget(A, '_aoc_v596_old_run') == nil, 'already patched')
   local run = A.run
   if not _is_known(run, 'ace_produce_crafted_items', 7, 63) then
      local d = type(run) == 'function' and debug.getinfo(run, 'S') or nil
      error('produce run is not ACE :7-63: ' .. (d and (_basename(d.short_src) .. ':' .. d.linedefined .. '-' .. d.lastlinedefined) or type(run)), 0)
   end
   local writes = {
      { t = A, k = '_aoc_v596_old_run', v = run },
      { t = A, k = 'run', v = V596._make_run(run) },
   }
   local known = 0
   local function script(alias, key, file, lo, hi, make)
      local s = deps.load_script(alias)
      if s == nil then return end
      assert(type(s) == 'table' and rawequal(s, deps.load_script(alias)), 'load_script does not return the cached script for ' .. alias)
      assert(rawget(s, '_aoc_v596_old') == nil, 'script already patched: ' .. alias)
      local old = s[key]
      if not _is_known(old, file, lo, hi) then
         _c.foreign_script = _c.foreign_script + 1
         return
      end
      writes[#writes + 1] = { t = s, k = '_aoc_v596_old', v = old }
      writes[#writes + 1] = { t = s, k = key, v = make(s, old) }
      known = known + 1
   end
   script(V596.ALIASES.fancy, 'on_craft', 'fancy_effect_script', 3, 9, function(_, old) return V596._make_fancy(old) end)
   script(V596.ALIASES.legendary, 'post_craft', 'legendary_effect_script', 3, 12, function(L, old)
      assert(type(L._show_bulletin) == 'function', 'legendary _show_bulletin missing')
      return V596._make_legendary(L, old)
   end)
   script(V596.ALIASES.celebrate, 'post_craft', 'celebrate_effect_script', 4, 9, function(_, old) return V596._make_celebrate(deps.rng, old) end)
   assert(known > 0, 'no known visual script matched')
   return writes, known
end

function V596._open_runs()
   return _count(_runs)
end

-- All writes or none. Each slot's previous raw value is recorded BEFORE its write is attempted, so a write that lands
-- and then throws (a foreign __newindex) is rolled back too; a write that did not land as a raw slot counts as failed.
function V596._apply(writes)
   local done = {}
   local ok, err = pcall(function()
      for _, w in ipairs(writes) do
         done[#done + 1] = { t = w.t, k = w.k, old = rawget(w.t, w.k) }
         w.t[w.k] = w.v
         assert(rawequal(rawget(w.t, w.k), w.v), 'write not published: ' .. tostring(w.k))
      end
   end)
   if not ok then
      for i = #done, 1, -1 do
         rawset(done[i].t, done[i].k, done[i].old)
      end
      error(err, 0)
   end
end

function V596._install(deps)
   _mpg = deps.mpg
   local writes, known = V596._plan(deps)
   V596._apply(writes)
   return known
end

function V596.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v596_fix', true) == false then
      log:always('PATCH v596_fix SKIPPED (kill switch v596_fix=false)')
      return
   end
   local mpg = require 'lib.mp_gate'
   local ok, n = pcall(V596._install, { require = radiant.mods.require, load_script = radiant.mods.load_script,
      rng = _radiant.math.get_default_rng(), mpg = mpg })
   if not ok then
      _mpg = nil
      log:always('PATCH v596_fix SKIPPED err=%s', tostring(n))
      return
   end
   log:always('PATCH v596_fix INSTALLED (%d known crafting visual scripts; yields run after the produce commit in owned SP runs, stock otherwise)', tonumber(n) or 0)
   pcall(function() require('lib.perf_counters').register('v596', _c) end)
end

return V596
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f63af4dd
