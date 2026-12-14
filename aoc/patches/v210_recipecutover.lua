--[[
   V-210 (default ON since 2026-10-02, G-1009 GO after the paused UI pair; SP-only via
   lib.mp_gate; kill switch mods.aoc.v210_fix=false).

   JobInfoController stores every crafter's fully expanded recipe tree in
   saved/remoted state (`_sv.recipe_list`) although the tree is immutable
   after the builder and is rebuilt from the job description on every load
   (job_info_controller.lua:272-294, ace_job_info_controller.lua:273-304).
   A physical persist matrix that removed only that field from 12 player_1
   JobInfos shrank server_state.bin by 2 294 771 bytes (25.2 %).

   Form (research/V210_SINGLEPLAYER_RECIPE_CUTOVER_2026-08-28.md, blue):
     1. Preflight: ACE version, exact ACE/stock bodies, attested mod stack,
        singleplayer. Anything else stays stock before any wrapper.
     2. The ACE builder runs untouched; afterwards the completed tree (the
        very table ACE's transient indexes point into) is recorded per
        player/alias with a generation and published in ONE module-owned
        transient aggregate datastore per player: { epoch, jobs = { [alias]
        = { generation, recipe_list } } }. The store is never referenced from
        _sv. `_sv.recipe_list` stays authoritative and untouched.
     3. The local client (v210_recipe_overlay.js) traces the store, proves
        every root JobInfo alias has a store copy with the same generation
        and canonical digest, and sends one epoch/token ACK.
     4. Only then does the server nil `_sv.recipe_list` for the acknowledged
        aliases (one mark each), redirect get_recipe_list to the transient
        tree and serve the four scanning readers from it with exact replica
        bodies. A job added later stays stock until its own ACK.
     5. Any fault, MP latch or client fallback republishes every cut-over
        tree into _sv (one mark each) and latches stock for the session.
]]

local V210 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v210'))
local _installed = false
local _latched = false
-- Server twin of the overlay's digest (G-817 point 3: an ACK is bound to the
-- authoritative tree digest, never to a string length). Plain top-level require.
local DIGEST = require 'lib.v210_digest'
local _c = { builds = 0, published = 0, publish_err = 0, store_calls = 0, acks = 0, ack_rejected = 0, cutovers = 0,
             late_jobs = 0, republished = 0, stock_latched = 0, restore_debt = 0, digest_mismatch = 0, rollbacks = 0,
             getter_calls = 0, reader_calls = 0, reader_stock = 0, predigests = 0, unlock_before_build = 0, unlock_replayed = 0,
             resets = 0, destroys = 0, cell_cutovers = 0, err = 0 }
V210.counters = _c
V210._in_cell = false
V210._players = {}   -- player_id -> { store, epoch, token, jobs = { [alias] = { ctrl, tree, gen } }, cut = { [alias] = true }, acked = { [alias] = { generation, digest } } }

local ACE_VERSION_LOCK = '0.9.6.22/0.9.6.22b'   -- lib/ace_version.lua decides
local MPG = nil

-- Seam (real by default; the cell injects a fake datastore factory and clock).
V210._deps = {
   create_store = function() return radiant.create_datastore() end,
   latched = function() return _latched or (MPG ~= nil and MPG.latched()) end,
   next_tick = function(name, fn) radiant.on_game_loop_once(name, fn) end,
   -- the job's description names a recipe list, so activate() builds a tree for this controller
   awaits_build = function(ctrl)
      local url = ctrl._sv.description_url
      if type(url) ~= 'string' then return false end
      local json = radiant.resources.load_json(url, true, false)
      local crafter = type(json) == 'table' and json.crafter or nil
      return type(crafter) == 'table' and crafter.recipe_list ~= nil
   end,
}

-- Addendum CR-854 (control bit mods.aoc.v210_restore_unlock=false, for diagnosis only). A save made after the cutover
-- holds no tree until activate() rebuilds it, while the game's own save still carries the old one. ACE's geomancer
-- unlocks its helper recipes in other jobs from restore(), before that, and the unlock replica answered with the
-- game's "does not have any recipes" error for jobs that have them (16 error blocks per load in a town with a
-- geomancer). Such a call now waits on the controller and runs through the same replica as soon as the tree is
-- built, with the game's own returns, marks, events and errors; until then it answers what the saved state says.
-- A job whose description names no recipe list keeps the game's error at once.
local _restore_unlock = true
local function _replay_unlocks(JIC, self)
   local q = rawget(self, '_aoc_v210_unlocks')
   if q == nil then return end
   self._aoc_v210_unlocks = nil
   for _, u in ipairs(q) do
      local ok, err = pcall(JIC.manually_unlock_recipe, self, u[1], u[2])
      _c.unlock_replayed = _c.unlock_replayed + 1
      if not ok then
         _c.err = _c.err + 1
         log:always('V210 unlock asked before the tree was built failed afterwards: %s', tostring(err))
      end
   end
end

function V210.stock_now()
   return V210._deps.latched()
end

local function _player(pid, create)
   local rec = V210._players[pid]
   if rec == nil and create then
      rec = { store = nil, epoch = 1, token = 0, jobs = {}, cut = {}, acked = {}, publish_pending = false }
      V210._players[pid] = rec
   end
   return rec
end
V210._player = _player

-- One-way stock latch: every cut-over tree goes back into _sv (marked once) and
-- the module serves stock for the rest of the session.
-- Restore every cut tree of one player into _sv. An alias whose restore throws
-- stays in rec.cut as restore debt (retried on the next stock-path call); the
-- transient tree is never dropped before its restore succeeded (G-817 point 2).
local function _restore_cut(rec, names)
   local debt, restored = 0, 0
   for alias in pairs(rec.cut) do
      local j = rec.jobs[alias]
      local put = false
      local okr, er = pcall(function()
         if j and j.ctrl and j.ctrl._sv and type(j.tree) == 'table' then
            if j.ctrl._sv.recipe_list == nil then
               j.ctrl._sv.recipe_list = j.tree
               put = true
            end
            -- Always mark: a previous attempt may have placed the tree and then
            -- failed to mark it (that is exactly the debt being retried).
            j.ctrl.__saved_variables:mark_changed()
         end
      end)
      if okr then
         rec.cut[alias] = nil
         if put then
            restored = restored + 1
            if names then names[#names + 1] = tostring(alias) end
         end
         -- Cumulative per player since the latch: the client's release is bound
         -- to the root carrying every alias ever republished, whatever the order
         -- in which its (possibly retried) republish replies arrive (G-818).
         rec.restored = rec.restored or {}
         rec.restored[alias] = true
      else
         debt = debt + 1
         log:always('V210 restore debt %s: %s', tostring(alias), tostring(er))
      end
   end
   _c.republished = _c.republished + restored
   return restored, debt
end

-- Returns the number of trees restored by this call, their aliases and the
-- restore debt left afterwards. Latches on the first call; later calls only
-- retry outstanding restore debt.
local function _republish_and_latch(reason)
   local first = not _latched
   _latched = true
   if first then _c.stock_latched = _c.stock_latched + 1 end
   local restored, debt, names = 0, 0, {}
   for _, rec in pairs(V210._players) do
      local r, d = _restore_cut(rec, names)
      restored, debt = restored + r, debt + d
      if first then
         pcall(function() if rec.store then rec.store:destroy() end end)
         rec.store = nil
      end
   end
   _c.restore_debt = debt
   if first or restored > 0 or debt > 0 then
      log:always('V210 STOCK LATCHED (%s): %d tree(s) republished into _sv now (%d total), restore debt %d, transient stores released',
         tostring(reason), restored, _c.republished, debt)
   end
   table.sort(names)
   return restored, names, debt
end
V210._restore_cut = _restore_cut
V210._republish_and_latch = _republish_and_latch

local function _fault(where, err)
   _c.err = _c.err + 1
   log:always('V210 fault at %s: %s', tostring(where), tostring(err))
   _republish_and_latch('fault:' .. tostring(where))
end

-- Addendum CR-840: the ACK used to digest every tree in the one update the client's ACK arrived in (588 ms on
-- Ottoman after a load). After a publish each tree is digested in an update of its own, one per tick, into the same
-- per-generation memo the ACK reads; a tree the ACK finds undigested is digested there as before. A tree is only
-- ever replaced by _build_craftable_recipe_list, which raises its generation, so the memo is the ACK's own value.
local function _predigest_step(pid)
   local rec = _player(pid, false)
   if rec == nil then return end
   rec.predigest_pending = false
   if V210.stock_now() then return end
   for _, j in pairs(rec.jobs) do
      if type(j.tree) == 'table' and (j.digest_gen ~= j.gen or type(j.digest) ~= 'string') then
         local ok, d = pcall(DIGEST.digest, j.tree)
         if not ok then
            _c.err = _c.err + 1
            log:always('V210 predigest failed: %s', tostring(d))
            return
         end
         j.digest, j.digest_gen = d, j.gen
         _c.predigests = _c.predigests + 1
         rec.predigest_pending = true
         local okS = pcall(V210._deps.next_tick, 'aoc v210 predigest ' .. tostring(pid), function() _predigest_step(pid) end)
         if not okS then rec.predigest_pending = false end
         return
      end
   end
end
V210._predigest_step = _predigest_step

local function _schedule_predigest(pid)
   local rec = _player(pid, false)
   if rec == nil or rec.predigest_pending then return end
   rec.predigest_pending = true
   local ok = pcall(V210._deps.next_tick, 'aoc v210 predigest ' .. tostring(pid), function() _predigest_step(pid) end)
   if not ok then rec.predigest_pending = false end
end

-- Publish the player's aggregate once per tick (ACE creates every job
-- controller in one activation pass; one payload, not one per alias).
local function _publish_now(pid)
   local rec = _player(pid, false)
   if rec == nil then return end
   rec.publish_pending = false
   if _latched then return end
   local ok, err = pcall(function()
      if rec.store == nil then rec.store = V210._deps.create_store() end
      -- Generations only. A datastore is an object-store citizen and is
      -- serialized into server_state.bin whether or not _sv references it
      -- (batch64: the cut-over save carried 12 tree copies inside this store
      -- and grew). The trees themselves travel only in the store_for RPC reply.
      local jobs = {}
      for alias, j in pairs(rec.jobs) do
         jobs[alias] = { generation = j.gen }
      end
      rec.store:set_data({ epoch = rec.epoch, jobs = jobs })
      _c.published = _c.published + 1
   end)
   if not ok then
      _c.publish_err = _c.publish_err + 1
      _fault('publish', err)
      return
   end
   _schedule_predigest(pid)
end
V210._publish_now = _publish_now

local function _schedule_publish(pid)
   local rec = _player(pid, true)
   if rec.publish_pending then return end
   rec.publish_pending = true
   local ok, err = pcall(V210._deps.next_tick, 'aoc v210 publish ' .. tostring(pid), function() _publish_now(pid) end)
   if not ok then
      rec.publish_pending = false
      _fault('schedule', err)
   end
end

-- The transient tree for a controller (identical to _sv.recipe_list before cutover).
local function _tree_of(self)
   local t = rawget(self, '_aoc_v210_tree')
   if t ~= nil then return t end
   return self._sv.recipe_list
end
V210._tree_of = _tree_of

-- ---------------------------------------------------------------- ACK / cutover
-- Returns ok, reason. `aliases` = { [alias] = { generation = n, digest = 'xxxxxxxx' } }.
function V210.ack(pid, epoch, token, aliases)
   _c.acks = _c.acks + 1
   if V210.stock_now() then _c.ack_rejected = _c.ack_rejected + 1; return false, 'stock' end
   local rec = _player(pid, false)
   if rec == nil or rec.store == nil then _c.ack_rejected = _c.ack_rejected + 1; return false, 'no store' end
   if epoch ~= rec.epoch then _c.ack_rejected = _c.ack_rejected + 1; return false, 'wrong epoch' end
   if token ~= rec.token then _c.ack_rejected = _c.ack_rejected + 1; return false, 'stale token' end
   if type(aliases) ~= 'table' or next(aliases) == nil then _c.ack_rejected = _c.ack_rejected + 1; return false, 'empty ack' end
   -- Validate everything before mutating anything.
   for alias, entry in pairs(aliases) do
      local j = rec.jobs[alias]
      if j == nil then _c.ack_rejected = _c.ack_rejected + 1; return false, 'unknown alias ' .. tostring(alias) end
      if type(entry) ~= 'table' or entry.generation ~= j.gen then _c.ack_rejected = _c.ack_rejected + 1; return false, 'stale generation ' .. tostring(alias) end
      if type(entry.digest) ~= 'string' or #entry.digest < 8 then _c.ack_rejected = _c.ack_rejected + 1; return false, 'digest missing ' .. tostring(alias) end
      if rec.acked[alias] and rec.acked[alias].generation == j.gen then _c.ack_rejected = _c.ack_rejected + 1; return false, 'duplicate ack ' .. tostring(alias) end
      -- Bound to the authoritative tree: the server's own digest of exactly this
      -- generation's table (memoized per generation) must equal the client's.
      if j.digest_gen ~= j.gen or type(j.digest) ~= 'string' then
         j.digest = DIGEST.digest(j.tree)
         j.digest_gen = j.gen
      end
      if entry.digest ~= j.digest then
         _c.ack_rejected = _c.ack_rejected + 1
         _c.digest_mismatch = _c.digest_mismatch + 1
         return false, 'digest mismatch ' .. tostring(alias)
      end
   end
   local n = 0
   local ok, err = pcall(function()
      for alias, entry in pairs(aliases) do
         local j = rec.jobs[alias]
         -- Rollback ownership is registered BEFORE the destructive write (G-817
         -- point 2): a fault anywhere after this line can always find the tree.
         rec.cut[alias] = true
         if j.ctrl and j.ctrl._sv and j.ctrl._sv.recipe_list ~= nil then
            j.ctrl._sv.recipe_list = nil
            local okm, em = pcall(function() j.ctrl.__saved_variables:mark_changed() end)
            if not okm then
               -- Immediate rollback of this alias. It leaves rec.cut only when the
               -- rollback's own mark succeeded; otherwise it stays as restore debt
               -- for the fault path and later retries (G-818 point 2: a swallowed
               -- second mark fault must not drop the alias from the ledger).
               j.ctrl._sv.recipe_list = j.tree
               local okb = pcall(function() j.ctrl.__saved_variables:mark_changed() end)
               if okb then rec.cut[alias] = nil end
               _c.rollbacks = _c.rollbacks + 1
               error('mark_changed after cutover: ' .. tostring(em), 0)
            end
         end
         rec.acked[alias] = { generation = j.gen, digest = entry.digest }
         n = n + 1
      end
   end)
   if not ok then
      _fault('ack', err)
      return false, 'fault'
   end
   if V210._in_cell then
      _c.cell_cutovers = _c.cell_cutovers + n
   else
      _c.cutovers = _c.cutovers + n
      -- One bounded receipt per VM at the first real delivery.
      if _c.cutovers == n then
         log:always('V210 DELIVERED #1 %d recipe tree(s) left saved/remoted JobInfo state after the local client acknowledged its transient copy', n)
      end
   end
   return true, n
end

-- Endpoint payload for the requesting player; nil = stock.
function V210.store_for(pid)
   _c.store_calls = _c.store_calls + 1
   if V210.stock_now() then V210.retry_debt(); return nil, 'stock' end
   local rec = _player(pid, false)
   if rec == nil then return nil, 'no jobs' end
   if rec.store == nil then _publish_now(pid) end
   if rec.store == nil then return nil, 'no store' end
   -- A new page generation gets a new token: an ACK from a torn-down page can never land.
   rec.token = rec.token + 1
   -- The trees ride in the reply only (never in the datastore, never saved):
   -- the same tables the readers serve, tagged with their generation. They
   -- travel as ONE JSON string (lib.json_full): the engine's reply encoder
   -- drops booleans in V-360-degraded sessions (batch65: 0/12 digests matched,
   -- batch66: even `ok` arrived empty), and a string is immune to that hole.
   local trees = {}
   for alias, j in pairs(rec.jobs) do
      if type(j.tree) == 'table' then
         trees[alias] = { generation = j.gen, recipe_list = j.tree }
      end
   end
   local JSON = require 'lib.json_full'
   local trees_json, jerr = JSON.encode(trees)
   if trees_json == nil then
      _fault('encode', jerr)
      return nil, 'encode'
   end
   return { epoch = rec.epoch, token = rec.token, store = rec.store, acked = rec.acked, trees = trees, trees_json = trees_json }
end

-- Returns the number of trees republished into _sv by this call, the
-- CUMULATIVE sorted aliases republished for this player since the latch, and
-- the restore debt still outstanding. The client holds a bare root until a
-- reply reports zero debt and the root carries every listed tree.
function V210.client_stock(pid, reason)
   local restored, _, debt = _republish_and_latch('client:' .. tostring(reason))
   local names = {}
   local rec = _player(pid, false)
   if rec and rec.restored then
      for alias in pairs(rec.restored) do names[#names + 1] = tostring(alias) end
   end
   table.sort(names)
   return restored, names, debt
end

-- Outstanding restore debt is retried on every stock-path call.
function V210.retry_debt()
   if _latched and _c.restore_debt > 0 then
      return _republish_and_latch('retry')
   end
   return 0, {}, 0
end

-- ---------------------------------------------------------------- install
local function _pin(fn, name, file, lo, hi)
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(d.short_src:find(file, 1, true) and d.linedefined == lo and d.lastlinedefined == hi,
      name .. ' is not the expected body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   return fn
end

local function _install()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
   local info = radiant.resources.load_json('/stonehearth_ace/version.json')
   assert(info and require('lib.ace_version').known(info.version, 'v210_recipecutover'), 'ACE version mismatch: ' .. tostring(info and info.version))
   -- Attested executable mod stack only: V-211's known set (vanilla, ACE, AOC,
   -- test/benchmark), content-only building-template packs by class (the
   -- ACE-respected info.is_building_template_mod flag, as V-191 does) and the
   -- explicitly source-censused code mods below. Anything else stays stock.
   local V211 = require 'patches.v211_leases'
   assert(type(V211._census_ok) == 'function', 'modstack census missing')
   -- extra_map_options v3 (steam 1385348318), read 2026-09-06: 13 Lua files, all
   -- world generation / physics / game creation, zero references to recipe_list,
   -- job_info, get_recipe or player jobs.
   local ALLOWED_CODE_MODS = { extra_map_options = { version = '3' } }
   local unknown = {}
   for _, mod in ipairs(radiant.resources.get_mod_list()) do
      local okK = V211._census_ok({ mod }, nil)
      if not okK then
         local allowed = false
         pcall(function()
            local mf = radiant.resources.load_manifest(mod)
            local mi = mf and mf.info
            if mi and mi.is_building_template_mod == true then allowed = true end
            local a = ALLOWED_CODE_MODS[mod]
            if a and mi and tostring(mi.version) == a.version then allowed = true end
         end)
         if not allowed then unknown[#unknown + 1] = mod end
      end
   end
   if #unknown > 0 then
      error('modstack-guard, fail-closed by design: ' .. table.concat(unknown, ','), 0)
   end
   MPG = require 'lib.mp_gate'
   if MPG.latched() then error('multiplayer session (sp-only)', 0) end

   local JIC = radiant.mods.require('stonehearth.services.server.job.job_info_controller')
   assert(type(JIC) == 'table', 'JobInfoController missing')
   assert(rawget(JIC, '_aoc_v210') == nil, 'already patched')
   local old_build = _pin(JIC._build_craftable_recipe_list, '_build_craftable_recipe_list', 'ace_job_info_controller', 273, 304)
   local old_get = _pin(JIC.get_recipe_list, 'get_recipe_list', 'job_info_controller', 150, 152)
   local old_unlock = _pin(JIC.manually_unlock_recipe, 'manually_unlock_recipe', 'job_info_controller', 200, 232)
   local old_lock = _pin(JIC.manually_lock_recipe, 'manually_lock_recipe', 'ace_job_info_controller', 127, 159)
   local old_lock_cat = _pin(JIC.manually_lock_recipe_category, 'manually_lock_recipe_category', 'ace_job_info_controller', 161, 187)
   local old_unlock_all = _pin(JIC.manually_unlock_all_recipes, 'manually_unlock_all_recipes', 'ace_job_info_controller', 189, 210)
   local dname = (type(rawget(JIC, 'destroy')) ~= 'function' and type(JIC.__user_destroy) == 'function') and '__user_destroy' or 'destroy'
   local old_destroy = _pin(JIC[dname], dname, 'job_info_controller', 136, 138)
   local PJC = radiant.mods.require('stonehearth.services.server.job.player_jobs_controller')
   assert(type(PJC) == 'table', 'PlayerJobsController missing')
   local old_reset = _pin(PJC.reset, 'reset', 'ace_player_jobs_controller', 15, 19)
   _pin(PJC._ensure_job_id, '_ensure_job_id', 'ace_player_jobs_controller', 250, 258)

   JIC._aoc_v210 = true
   JIC._aoc_v210_old = { build = old_build, get = old_get, unlock = old_unlock, lock = old_lock, lock_cat = old_lock_cat, unlock_all = old_unlock_all, destroy = old_destroy }

   -- 2. Record the completed tree after ACE's builder; _sv stays authoritative.
   -- (table lookup, not the captured local: the cell swaps in a stand-in original)
   JIC._build_craftable_recipe_list = function(self, ...)
      local r = JIC._aoc_v210_old.build(self, ...)
      if V210.stock_now() then _replay_unlocks(JIC, self); return r end
      local ok, err = pcall(function()
         local tree = self._sv.recipe_list
         local pid, alias = self._sv.player_id, self._sv.alias
         if type(tree) ~= 'table' or pid == nil or alias == nil then return end
         local rec = _player(pid, true)
         local j = rec.jobs[alias]
         if j == nil then
            j = { ctrl = self, tree = tree, gen = 0 }
            rec.jobs[alias] = j
            if next(rec.cut) ~= nil then _c.late_jobs = _c.late_jobs + 1 end
         end
         j.ctrl, j.tree, j.gen = self, tree, j.gen + 1
         self._aoc_v210_tree = tree
         -- A rebuild put the tree back into _sv (stock); that alias needs a fresh ACK.
         rec.cut[alias] = nil
         rec.acked[alias] = nil
         _c.builds = _c.builds + 1
         _schedule_publish(pid)
      end)
      if not ok then _fault('build', err) end
      _replay_unlocks(JIC, self)
      return r
   end

   JIC.get_recipe_list = function(self)
      if V210.stock_now() then return old_get(self) end
      _c.getter_calls = _c.getter_calls + 1
      return _tree_of(self)
   end

   -- 4. Exact replicas of the four scanning readers on the transient tree
   --    (stock :200-232 and ACE :127-159, :161-187, :189-210); returns, marks,
   --    events and radiant.verify errors are unchanged.
   JIC.manually_unlock_recipe = function(self, recipe_key, ignore_missing)
      if V210.stock_now() then _c.reader_stock = _c.reader_stock + 1; return old_unlock(self, recipe_key, ignore_missing) end
      _c.reader_calls = _c.reader_calls + 1
      local list = _tree_of(self)
      if not list then
         -- Addendum CR-854: the tree of this job is still to be built (see _replay_unlocks)
         local okA, awaits = pcall(V210._deps.awaits_build, self)
         if _restore_unlock and okA and awaits == true then
            local q = rawget(self, '_aoc_v210_unlocks')
            if q == nil then q = {}; self._aoc_v210_unlocks = q end
            q[#q + 1] = { recipe_key, ignore_missing }
            _c.unlock_before_build = _c.unlock_before_build + 1
            if _c.unlock_before_build == 1 and not V210._in_cell then
               log:always('V210 DELIVERED #2 a recipe unlock asked for before the recipe tree was rebuilt after a load (%s for %s) waits for the tree instead of raising the game\'s "does not have any recipes" error',
                  tostring(recipe_key), tostring(self._sv.alias))
            end
            local unlocked = self._sv.manually_unlocked
            return type(unlocked) == 'table' and unlocked[recipe_key] == true
         end
         radiant.verify(false, "Attempting to manually unlock recipe %s when job %s does not have any recipes!", recipe_key, self._sv.alias)
         return false
      end
      local found_recipe = nil
      for category, category_data in pairs(list) do
         if category_data.recipes then
            for recipe_short_key, recipe_data in pairs(category_data.recipes) do
               if recipe_data.recipe and recipe_data.recipe.recipe_key == recipe_key then
                  found_recipe = recipe_data.recipe
                  break
               end
            end
         end
         if found_recipe then
            break
         end
      end
      if not found_recipe then
         if not ignore_missing then
            radiant.verify(false, "Attempting to manually unlock recipe %s when job %s does not have such a recipe!", recipe_key, self._sv.alias)
         end
         return false
      end

      self._sv.manually_unlocked[recipe_key] = true
      self.__saved_variables:mark_changed()

      radiant.events.trigger(radiant, 'radiant:crafting:recipe_revealed', {recipe_data = found_recipe})

      return true
   end

   JIC.manually_lock_recipe = function(self, recipe_key, ignore_missing)
      if V210.stock_now() then _c.reader_stock = _c.reader_stock + 1; return old_lock(self, recipe_key, ignore_missing) end
      _c.reader_calls = _c.reader_calls + 1
      local list = _tree_of(self)
      if not list then
         radiant.verify(false, "Attempting to manually lock recipe %s when job %s does not have any recipes!", recipe_key, self._sv.alias)
         return false
      end
      local found_recipe = nil
      for category, category_data in pairs(list) do
         if category_data.recipes then
            for recipe_short_key, recipe_data in pairs(category_data.recipes) do
               if recipe_data.recipe and recipe_data.recipe.recipe_key == recipe_key then
                  found_recipe = recipe_data.recipe
                  break
               end
            end
         end
         if found_recipe then
            break
         end
      end
      if not found_recipe then
         if not ignore_missing then
            radiant.verify(false, "Attempting to manually lock recipe %s when job %s does not have such a recipe!", recipe_key, self._sv.alias)
         end
         return false
      end

      self._sv.manually_unlocked[recipe_key] = nil
      self.__saved_variables:mark_changed()

      radiant.events.trigger(radiant, 'stonehearth_ace:crafting:recipe_hidden', {recipe_data = found_recipe})

      return true
   end

   JIC.manually_lock_recipe_category = function(self, category_key, ignore_missing)
      if V210.stock_now() then _c.reader_stock = _c.reader_stock + 1; return old_lock_cat(self, category_key, ignore_missing) end
      _c.reader_calls = _c.reader_calls + 1
      local list = _tree_of(self)
      if not list then
         radiant.verify(false, "Attempting to manually lock recipe category %s when job %s does not have any recipes!", category_key, self._sv.alias)
         return false
      end
      local found_category = false
      for category, category_data in pairs(list) do
         if category == category_key and category_data.recipes then
            found_category = true
            for recipe_short_key, recipe_data in pairs(category_data.recipes) do
               if recipe_data.recipe and recipe_data.recipe.recipe_key then
                  self._sv.manually_unlocked[recipe_data.recipe.recipe_key] = nil
               end
            end
            self.__saved_variables:mark_changed()
         end
      end
      if not found_category then
         if not ignore_missing then
            radiant.verify(false, "Attempting to manually lock recipe category %s when job %s does not have such a recipe category!", category_key, self._sv.alias)
         end
         return false
      end

      return true
   end

   JIC.manually_unlock_all_recipes = function(self)
      if V210.stock_now() then _c.reader_stock = _c.reader_stock + 1; return old_unlock_all(self) end
      _c.reader_calls = _c.reader_calls + 1
      local list = _tree_of(self)
      if not list then
         return false
      end
      for category, category_data in pairs(list) do
         if category_data.recipes then
            for recipe_short_key, recipe_data in pairs(category_data.recipes) do
               local recipe_key = recipe_data.recipe and recipe_data.recipe.recipe_key
               if recipe_key then
                  if not self._sv.manually_unlocked[recipe_key] then
                     self._sv.manually_unlocked[recipe_key] = true
                     radiant.events.trigger(radiant, 'radiant:crafting:recipe_revealed', {recipe_data = recipe_data.recipe})
                  end
               end
            end
         end
      end

      self.__saved_variables:mark_changed()
      return true
   end

   -- Controller teardown releases its registry entry; the store is republished.
   JIC[dname] = function(self, ...)
      pcall(function()
         local pid, alias = self._sv and self._sv.player_id, self._sv and self._sv.alias
         local rec = pid and _player(pid, false)
         if rec and alias and rec.jobs[alias] and rec.jobs[alias].ctrl == self then
            rec.jobs[alias] = nil
            rec.cut[alias] = nil
            rec.acked[alias] = nil
            _c.destroys = _c.destroys + 1
            if not _latched then _schedule_publish(pid) end
         end
         self._aoc_v210_tree = nil
      end)
      return JIC._aoc_v210_old.destroy(self, ...)
   end

   -- PlayerJobs reset recreates every controller: drop the player's registry
   -- and store first so the fresh builders start a new epoch.
   PJC.reset = function(self, ...)
      pcall(function()
         local pid = self._sv and self._sv.player_id
         local rec = pid and _player(pid, false)
         if rec then
            pcall(function() if rec.store then rec.store:destroy() end end)
            V210._players[pid] = nil
            local fresh = _player(pid, true)
            fresh.epoch = rec.epoch + 1
            _c.resets = _c.resets + 1
         end
      end)
      return old_reset(self, ...)
   end

   -- 5. MP latch mid-session: republish before any remote client can read state.
   MPG.subscribe('v210_recipecutover', function(reason) _republish_and_latch('mp:' .. tostring(reason)) end)
end

-- V210CELL (gate v210_cell): server contract on synthetic controllers through
-- the installed wrappers -- builder capture/identity, getter, the four readers
-- against the saved stock bodies (returns, marks, events), publish coalescing,
-- ACK validation matrix, cutover, late alias, destroy/reset, fault republish.
-- V210CELL (gate v210_cell): the server contract on synthetic controllers
-- driven THROUGH the installed wrappers (the ACE builder is swapped for a
-- stand-in whose tree is already in _sv): builder capture/identity, one
-- coalesced publish, getter, the four readers against the saved stock bodies
-- (returns, marks, events), the ACK validation matrix, cutover, late alias,
-- rebuild after cutover, destroy, fault republish and stock latch.
local function _run_cell()
   local JIC = radiant.mods.require('stonehearth.services.server.job.job_info_controller')
   assert(rawget(JIC, '_aoc_v210') == true, 'cell requires the fix installed')
   local old = JIC._aoc_v210_old
   local fails = {}
   local function check(cond, name) if not cond then fails[#fails + 1] = name end end
   local saved_deps, saved_players, saved_build = V210._deps, V210._players, old.build
   local ticks = {}
   V210._players = {}
   V210._deps = {
      create_store = function()
         local s = { data = nil, sets = 0, destroyed = false }
         function s:set_data(d) self.data = d; self.sets = self.sets + 1 end
         function s:get_data() return self.data end
         function s:destroy() self.destroyed = true end
         return s
      end,
      latched = function() return _latched end,
      next_tick = function(_, fn) ticks[#ticks + 1] = fn end,
      awaits_build = function(ctrl) return ctrl._cell_awaits == true end,
   }
   local function tick() local t = ticks; ticks = {}; for _, fn in ipairs(t) do fn() end end
   -- Stand-in for ACE's builder: the synthetic controller already carries its tree in _sv.
   old.build = function() end
   V210._in_cell = true
   local PID = 'aoc_v210_cell'
   -- Event parity is observed by recording the trigger itself: the cell runs
   -- inline inside the world-ready trigger, and radiant.events.listen registers
   -- listeners made at trigger depth > 1 in a side table that never receives
   -- the synchronous triggers below (batch60: 0 events seen by listeners).
   local events = {}
   local saved_trigger = radiant.events.trigger
   local WATCHED = { ['radiant:crafting:recipe_revealed'] = true, ['stonehearth_ace:crafting:recipe_hidden'] = true }
   radiant.events.trigger = function(obj, event, ...)
      if obj == radiant and WATCHED[event] then events[#events + 1] = event end
      return saved_trigger(obj, event, ...)
   end
   local recording_trigger = radiant.events.trigger
   local dname = (type(rawget(JIC, 'destroy')) ~= 'function' and type(JIC.__user_destroy) == 'function') and '__user_destroy' or 'destroy'
   local ok, err = pcall(function()
      local function tree(prefix)
         return { tools = { recipes = { hammer = { recipe = { recipe_key = 'tools:' .. prefix .. '_hammer', manual_unlock = true } },
                                        saw = { recipe = { recipe_key = 'tools:' .. prefix .. '_saw' } } } },
                  furniture = { recipes = { chair = { recipe = { recipe_key = 'furniture:' .. prefix .. '_chair', manual_unlock = true } } } } }
      end
      local function mk(alias, prefix, pid)
         local marks = 0
         local obj = setmetatable({
            _sv = { player_id = pid or PID, alias = alias, manually_unlocked = {}, recipe_list = tree(prefix) },
            marks = function() return marks end,
         }, { __index = JIC })
         -- _throw_marks simulates a failing mark_changed (G-817 point 2 rollback arms);
         -- _throw_n fails exactly the next n calls (G-818: two faults, then success).
         obj.__saved_variables = { mark_changed = function()
            if obj._throw_marks then error('mark boom', 0) end
            if (obj._throw_n or 0) > 0 then obj._throw_n = obj._throw_n - 1; error('mark boom', 0) end
            marks = marks + 1
         end }
         return obj
      end
      -- Arm 1/2: two builds through the wrapper -> same table recorded (no copy), generation 1, ONE coalesced publish.
      local a, b = mk('aoc:jobs:a', 'a'), mk('aoc:jobs:b', 'b')
      a:_build_craftable_recipe_list('aoc:test:index')
      b:_build_craftable_recipe_list('aoc:test:index')
      local rec = V210._player(PID, false)
      check(rec and rec.jobs['aoc:jobs:a'] and rec.jobs['aoc:jobs:a'].tree == a._sv.recipe_list and rec.jobs['aoc:jobs:a'].gen == 1
         and a._aoc_v210_tree == a._sv.recipe_list and #ticks == 1,
         'arm1: bygget registrerar samma tabell (ingen kopia), generation 1, EN schemalagd publicering for tva byggen')
      tick()
      check(rec.store and rec.store.sets == 1 and rec.store.data.epoch == 1 and rec.store.data.jobs['aoc:jobs:a'].generation == 1
         and rec.store.data.jobs['aoc:jobs:b'].generation == 1 and rec.store.data.jobs['aoc:jobs:b'].recipe_list == nil,
         'arm2: aggregatstoren publicerad en gang med bada alias, generationer utan trad (storen sparas)')
      -- Arm 2b (addendum CR-840): after the publish each tree is digested in a tick of its own into the ACK's memo.
      local pd0 = _c.predigests
      tick()
      local one = _c.predigests == pd0 + 1 and #ticks == 1
      tick()
      tick()
      local ja, jb = rec.jobs['aoc:jobs:a'], rec.jobs['aoc:jobs:b']
      check(one and _c.predigests == pd0 + 2 and #ticks == 0 and ja.digest_gen == 1 and jb.digest_gen == 1
         and ja.digest == DIGEST.digest(a._sv.recipe_list) and jb.digest == DIGEST.digest(b._sv.recipe_list),
         'arm2b: efter publiceringen far varje trad sin digest i ett eget varv, samma som ACK:ens')
      -- Arm 3: getter serves the identical tree before cutover.
      check(a:get_recipe_list() == a._sv.recipe_list, 'arm3: gettern ger samma trad fore cutover')
      -- Arm 4: reader parity against the saved stock bodies on twin controllers (returns, marks, events).
      local ta, tb = mk('aoc:jobs:twin', 'a'), mk('aoc:jobs:twin2', 'a')
      local e0 = #events
      local r1 = ta:manually_unlock_recipe('tools:a_hammer')
      local ev1 = #events - e0
      local r1s = old.unlock(tb, 'tools:a_hammer')
      local ev1s = #events - e0 - ev1
      check(r1 == true and r1s == true and ev1 == 1 and ev1s == 1 and ta.marks() == tb.marks() and ta._sv.manually_unlocked['tools:a_hammer'] == true,
         'arm4a: unlock identisk med stock (retur, mark, reveal-event)')
      check(ta:manually_unlock_recipe('tools:nope', true) == false and old.unlock(tb, 'tools:nope', true) == false, 'arm4b: saknat recept med ignore_missing -> false som stock')
      local r3, r3s = ta:manually_lock_recipe('tools:a_hammer'), old.lock(tb, 'tools:a_hammer')
      check(r3 == true and r3s == true and ta._sv.manually_unlocked['tools:a_hammer'] == nil and events[#events] == 'stonehearth_ace:crafting:recipe_hidden', 'arm4c: lock identisk med stock (hidden-event)')
      local r4, r4s = ta:manually_unlock_all_recipes(), old.unlock_all(tb)
      check(r4 == true and r4s == true and ta._sv.manually_unlocked['tools:a_hammer'] == true and ta._sv.manually_unlocked['furniture:a_chair'] == true and ta.marks() == tb.marks(),
         'arm4d: unlock_all identisk med stock')
      local r5, r5s = ta:manually_lock_recipe_category('tools'), old.lock_cat(tb, 'tools')
      check(r5 == true and r5s == true and ta._sv.manually_unlocked['tools:a_hammer'] == nil and ta._sv.manually_unlocked['furniture:a_chair'] == true and ta.marks() == tb.marks(),
         'arm4e: lock_category identisk med stock')
      check(ta:manually_lock_recipe_category('nope', true) == false and old.lock_cat(tb, 'nope', true) == false, 'arm4f: okand kategori med ignore_missing -> false som stock')
      -- Arm 4g (addendum CR-854), on a player of its own: no tree yet (a save made after the cutover, before activate
      -- rebuilds it). Unlocks wait without error, mark or reveal and answer what is saved; the build replays them with
      -- the game's own outcome; a job that gets no tree, and the control bit, keep the game's error at once.
      local RPID = PID .. '_restore'
      local tn = mk('aoc:jobs:notree', 'a', RPID)
      tn._sv.recipe_list = nil
      tn._cell_awaits = true
      tn._sv.manually_unlocked['tools:a_hammer'] = true
      local e4, m4, ub0, rp0, verifies = #events, tn.marks(), _c.unlock_before_build, _c.unlock_replayed, 0
      local saved_verify = radiant.verify
      radiant.verify = function(cond) if not cond then verifies = verifies + 1 end end
      local okg, erg = pcall(function()
         local x1 = tn:manually_unlock_recipe('tools:a_hammer', true)   -- already saved as unlocked
         local x2 = tn:manually_unlock_recipe('tools:a_saw', true)      -- in the tree, not unlocked yet
         local x3 = tn:manually_unlock_recipe('tools:nope', true)       -- not in the tree
         check(x1 == true and x2 == false and x3 == false and verifies == 0 and #events == e4 and tn.marks() == m4
            and _c.unlock_before_build == ub0 + 3 and tn._sv.manually_unlocked['tools:a_saw'] == nil,
            'arm4g1: upplasningar fore tradet vantar utan fel, mark eller reveal och svarar det sparade')
         tn._sv.recipe_list = tree('a')
         tn:_build_craftable_recipe_list('aoc:test:index')
         check(_c.unlock_replayed == rp0 + 3 and verifies == 0 and #events == e4 + 2 and tn.marks() == m4 + 2
            and tn._sv.manually_unlocked['tools:a_hammer'] == true and tn._sv.manually_unlocked['tools:a_saw'] == true
            and tn._sv.manually_unlocked['tools:nope'] == nil and rawget(tn, '_aoc_v210_unlocks') == nil,
            'arm4g2: bygget spelar upp dem med spelets utfall (tva upplasta med mark och reveal, det saknade tyst)')
         local tx = mk('aoc:jobs:nolist', 'a', RPID)
         tx._sv.recipe_list = nil
         local x4 = tx:manually_unlock_recipe('tools:a_hammer', true)
         check(x4 == false and verifies == 1 and rawget(tx, '_aoc_v210_unlocks') == nil, 'arm4g3: ett jobb utan receptlista far spelets fel direkt')
         local ty = mk('aoc:jobs:bitoff', 'a', RPID)
         ty._sv.recipe_list = nil
         ty._cell_awaits = true
         _restore_unlock = false
         local x5 = ty:manually_unlock_recipe('tools:a_hammer', true)
         _restore_unlock = true
         check(x5 == false and verifies == 2 and rawget(ty, '_aoc_v210_unlocks') == nil, 'arm4g4: kontrollbiten av ger spelets fel som forut')
      end)
      _restore_unlock = true
      radiant.verify = saved_verify
      check(okg, 'arm4g: kast ' .. tostring(erg))
      -- the build above published for its own player; drain it and drop that player so the arms below see only PID
      for _ = 1, 6 do if #ticks == 0 then break end; tick() end
      V210._players[RPID] = nil
      -- Arm 5: store endpoint + ACK rejection matrix (nothing mutated).
      local payload = V210.store_for(PID)
      check(payload and payload.epoch == 1 and payload.token == 1 and payload.store == rec.store
         and payload.trees and payload.trees['aoc:jobs:b'] and payload.trees['aoc:jobs:b'].generation == 1
         and payload.trees['aoc:jobs:b'].recipe_list == b._sv.recipe_list
         and type(payload.trees_json) == 'string' and payload.trees_json:find('"aoc:jobs:b":{"generation":1,"recipe_list":{', 1, true) ~= nil
         and payload.trees_json:find('"manual_unlock":true', 1, true) ~= nil,
         'arm5a: store-endpointen ger epoch/token/store, traden (samma tabell) och trees_json med booleaner i svaret')
      local okE = V210.ack(PID, 2, 1, { ['aoc:jobs:a'] = { generation = 1, digest = 'deadbeef' } })
      local okT = V210.ack(PID, 1, 0, { ['aoc:jobs:a'] = { generation = 1, digest = 'deadbeef' } })
      local okA = V210.ack(PID, 1, 1, { ['aoc:jobs:zzz'] = { generation = 1, digest = 'deadbeef' } })
      local okG = V210.ack(PID, 1, 1, { ['aoc:jobs:a'] = { generation = 7, digest = 'deadbeef' } })
      local okD = V210.ack(PID, 1, 1, { ['aoc:jobs:a'] = { generation = 1 } })
      local okM = V210.ack(PID, 1, 1, { ['aoc:jobs:a'] = { generation = 1, digest = 'deadbeef' }, ['aoc:jobs:zzz'] = { generation = 1, digest = 'deadbeef' } })
      check(okE == false and okT == false and okA == false and okG == false and okD == false and okM == false and a._sv.recipe_list ~= nil and next(rec.cut) == nil,
         'arm5b: fel epoch/token/alias/generation/digest och delvis ogiltig ACK avvisas utan mutation')
      -- G-817 point 3: epoch/token/generation right but the digest is not this tree's -> rejected, nothing removed.
      local dm0 = _c.digest_mismatch
      local okW, whyW = V210.ack(PID, 1, 1, { ['aoc:jobs:a'] = { generation = 1, digest = 'NOT-A-DIGEST' } })
      check(okW == false and tostring(whyW):find('digest mismatch', 1, true) ~= nil and _c.digest_mismatch == dm0 + 1 and a._sv.recipe_list ~= nil and next(rec.cut) == nil,
         'arm5c: ratt epoch/token/generation men fel digest avvisas (digest mismatch), tradet orort')
      local dA = DIGEST.digest(a._sv.recipe_list)
      -- Arm 6: a valid ACK cuts over exactly the acknowledged alias with one mark; readers keep working.
      local marksA0 = a.marks()
      local okV, n = V210.ack(PID, 1, 1, { ['aoc:jobs:a'] = { generation = 1, digest = dA } })
      check(okV == true and n == 1 and a._sv.recipe_list == nil and a.marks() == marksA0 + 1 and rec.cut['aoc:jobs:a'] == true and b._sv.recipe_list ~= nil
         and rec.acked['aoc:jobs:a'].digest == dA, 'arm6a: giltig ACK (serverns egen digest) -> _sv.recipe_list nil for exakt det aliaset, en mark')
      check(a:get_recipe_list() == a._aoc_v210_tree and a:manually_unlock_recipe('tools:a_saw') == true and a._sv.manually_unlocked['tools:a_saw'] == true,
         'arm6b: efter cutover lasar gettern och unlock det transienta tradet')
      check(V210.ack(PID, 1, 1, { ['aoc:jobs:a'] = { generation = 1, digest = dA } }) == false, 'arm6c: duplicerad ACK avvisas')
      -- Arm 7: a late alias after cutover is published with its own generation and stays stock until its own ACK.
      local lj0 = _c.late_jobs
      local c = mk('aoc:jobs:c', 'c')
      c:_build_craftable_recipe_list('aoc:test:index')
      tick()
      check(_c.late_jobs == lj0 + 1 and rec.store.data.jobs['aoc:jobs:c'].generation == 1 and c._sv.recipe_list ~= nil and rec.cut['aoc:jobs:c'] == nil,
         'arm7a: sent jobb publiceras med egen generation och forblir stock')
      local payload2 = V210.store_for(PID)
      local okL = V210.ack(PID, 1, payload2.token, { ['aoc:jobs:c'] = { generation = 1, digest = DIGEST.digest(c._sv.recipe_list) } })
      check(okL == true and c._sv.recipe_list == nil and rec.cut['aoc:jobs:c'] == true, 'arm7b: ACK for det sena jobbet skar over exakt det')
      -- Arm 8: a rebuild after cutover puts the tree back into _sv (stock) and needs a fresh ACK.
      a._sv.recipe_list = tree('a')
      a:_build_craftable_recipe_list('aoc:test:index')
      tick()
      check(rec.jobs['aoc:jobs:a'].gen == 2 and rec.cut['aoc:jobs:a'] == nil and rec.acked['aoc:jobs:a'] == nil and rec.store.data.jobs['aoc:jobs:a'].generation == 2
         and a._sv.recipe_list ~= nil, 'arm8: ombygge efter cutover -> generation 2, tradet ater i _sv, ny ACK kravs')
      -- Arm 9: controller destroy through the wrapper releases its entry and republishes.
      local sets0 = rec.store.sets
      b[dname](b)
      tick()
      check(rec.jobs['aoc:jobs:b'] == nil and rec.store.sets == sets0 + 1 and rec.store.data.jobs['aoc:jobs:b'] == nil and b._aoc_v210_tree == nil,
         'arm9: destroy slapper posten och publicerar om')
      -- Arm 10: fault -> every cut-over tree republished into _sv, stock latched, store released; ACK/store go stock.
      local store_before = rec.store
      V210._republish_and_latch('cell')
      check(c._sv.recipe_list == c._aoc_v210_tree and next(rec.cut) == nil and rec.store == nil and store_before.destroyed == true and V210.stock_now() == true,
         'arm10a: fault -> republicerat till _sv, stock latchad, store slappt')
      check(V210.ack(PID, 1, 1, { ['aoc:jobs:c'] = { generation = 1, digest = 'cafebabe' } }) == false and V210.store_for(PID) == nil
         and c:manually_unlock_recipe('tools:c_saw') == true and c._sv.manually_unlocked['tools:c_saw'] == true,
         'arm10b: efter latch avvisas ACK, store-endpointen ger stock och lasarna gar stockvagen')
      -- Arm 11 (G-817 point 2 / G-818): mark_changed throws right after the nil write -> the
      -- tree is rolled back at once (rollback ownership was registered before the write). With
      -- the mark failing constantly the alias STAYS as restore debt (the rollback mark failed
      -- too); the next stock-path call pays it once the mark works again.
      _latched = false
      local PID2 = 'aoc_v210_cell2'
      local e = mk('aoc:jobs:e', 'e', PID2)
      e:_build_craftable_recipe_list('aoc:test:index')
      tick()
      local pay2 = V210.store_for(PID2)
      local rec2 = V210._player(PID2, false)
      local rb0 = _c.rollbacks
      e._throw_marks = true
      local okR, whyR = V210.ack(PID2, pay2.epoch, pay2.token, { ['aoc:jobs:e'] = { generation = 1, digest = DIGEST.digest(e._sv.recipe_list) } })
      check(okR == false and tostring(whyR) == 'fault' and e._sv.recipe_list == e._aoc_v210_tree and rec2.cut['aoc:jobs:e'] == true
         and _c.rollbacks == rb0 + 1 and _c.restore_debt == 1 and V210.stock_now() == true,
         'arm11a: mark_changed kastar konstant -> tradet ater i _sv direkt, aliaset kvar som skuld (1), stock latchad')
      e._throw_marks = false
      local marksE0 = e.marks()
      V210.retry_debt()
      check(rec2.cut['aoc:jobs:e'] == nil and _c.restore_debt == 0 and e._sv.recipe_list == e._aoc_v210_tree and e.marks() == marksE0 + 1,
         'arm11b: nasta stockvagsanrop betalar rollback-skulden: tradet kvar i _sv och markerat')
      -- Arm 11c (G-818 exact case): the first TWO marks fail (cut mark + rollback mark), the
      -- third succeeds -> the fault path's restore marks the restored tree; nothing is lost.
      _latched = false
      local PID4 = 'aoc_v210_cell4'
      local g = mk('aoc:jobs:g', 'g', PID4)
      g:_build_craftable_recipe_list('aoc:test:index')
      tick()
      local pay4 = V210.store_for(PID4)
      local rec4 = V210._player(PID4, false)
      local rb1 = _c.rollbacks
      g._throw_n = 2
      local okC = V210.ack(PID4, pay4.epoch, pay4.token, { ['aoc:jobs:g'] = { generation = 1, digest = DIGEST.digest(g._sv.recipe_list) } })
      check(okC == false and g._sv.recipe_list == g._aoc_v210_tree and next(rec4.cut) == nil and _c.restore_debt == 0
         and g.marks() == 1 and g._throw_n == 0 and _c.rollbacks == rb1 + 1 and V210.stock_now() == true,
         'arm11c: tva markfel (cut + rollback) sedan framgang -> felvagen markerar det aterstallda tradet, ingen skuld, inget tappat')
      -- Arm 12 (G-817 point 2): a republish whose mark fails keeps the alias as restore debt and
      -- retries it on the next stock-path call; the transient tree is never dropped meanwhile.
      _latched = false
      local PID3 = 'aoc_v210_cell3'
      local f = mk('aoc:jobs:f', 'f', PID3)
      f:_build_craftable_recipe_list('aoc:test:index')
      tick()
      local pay3 = V210.store_for(PID3)
      local rec3 = V210._player(PID3, false)
      local okF = V210.ack(PID3, pay3.epoch, pay3.token, { ['aoc:jobs:f'] = { generation = 1, digest = DIGEST.digest(f._aoc_v210_tree) } })
      f._throw_marks = true
      local restored1, _, debt1 = V210._republish_and_latch('cell-debt')
      check(okF == true and restored1 == 0 and rec3.cut['aoc:jobs:f'] == true and _c.restore_debt == 1 and rec3.jobs['aoc:jobs:f'].tree == f._aoc_v210_tree,
         'arm12a: misslyckad republish behaller aliaset som aterstallningsskuld och tradet lever kvar')
      -- G-818: the client-facing reply carries the debt (republished=0 is not "all restored").
      local cs_n, cs_names, cs_debt = V210.client_stock(PID3, 'cell')
      check(debt1 == 1 and cs_n == 0 and cs_debt == 1 and #cs_names == 0,
         'arm12c: republish-svaret bar skulden (restore_debt=1) medan aliaset annu inte ar aterstallt')
      f._throw_marks = false
      local marksF0 = f.marks()
      local _, _, debt2 = V210.retry_debt()
      local _, cs_names2, cs_debt2 = V210.client_stock(PID3, 'cell')
      check(rec3.cut['aoc:jobs:f'] == nil and _c.restore_debt == 0 and debt2 == 0 and f._sv.recipe_list == f._aoc_v210_tree and f.marks() == marksF0 + 1
         and cs_debt2 == 0 and #cs_names2 == 1 and cs_names2[1] == 'aoc:jobs:f',
         'arm12b: nasta stockvagsanrop betalar skulden: tradet i _sv och markerat; svaret listar aliaset kumulativt utan skuld')
   end)
   -- Restore the trigger only if it is still ours (no yield happened above).
   if radiant.events.trigger == recording_trigger then
      radiant.events.trigger = saved_trigger
   else
      fails[#fails + 1] = 'radiant.events.trigger byttes under cellen; original ej aterstalld'
   end
   -- Restore the live session state.
   _latched = false
   old.build = saved_build
   V210._players = saved_players
   V210._deps = saved_deps
   V210._in_cell = false
   if not ok then fails[#fails + 1] = 'kast: ' .. tostring(err) end
   log:always('V210CELL %s arms=28 cell_cutovers=%d real_cutovers=%d%s', #fails == 0 and 'PASS' or 'FAIL',
      _c.cell_cutovers, _c.cutovers, #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V210.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v210_fix', true) == false then
      log:always('PATCH v210_fix SKIPPED (kill switch mods.aoc.v210_fix=false)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v210_fix SKIPPED (ACE not present; stock builder shape not covered)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      local msg = tostring(err)
      if msg:find('modstack-guard', 1, true) then
         log:always('PATCH v210_fix SKIPPED (%s)', msg)
      elseif msg:find('multiplayer session', 1, true) then
         log:always('PATCH v210_fix SKIPPED (gate off: multiplayer session, sp-only)')
      else
         log:always('PATCH v210_fix SKIPPED err=%s', msg)
      end
      return
   end
   _restore_unlock = radiant.util.get_config('v210_restore_unlock', true) ~= false
   V210._active = true   -- read by the v210_probe endpoint (persistence legs)
   log:always('PATCH v210_fix INSTALLED (transient recipe-tree authority per player; _sv.recipe_list stays until the local client ACKs; one-way cutover, stock latch on fault/MP)')
   pcall(function() require('lib.perf_counters').register('v210', _c) end)
   local want_cell = radiant.util.get_config('v210_cell', false)
   if want_cell == true or want_cell == 'true' then
      local fired = false
      local function arm() if fired then return end; fired = true; local okc, errc = pcall(_run_cell); if not okc then log:always('V210CELL FAIL err=%s', tostring(errc)) end end
      radiant.events.listen_once(radiant, 'aoc:benchmark:world_ready', arm)
      radiant.events.listen_once(radiant, 'radiant:new_game', arm)
      radiant.events.listen_once(radiant, 'radiant:game_loaded', arm)
   end
end

return V210
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a46b85dc
