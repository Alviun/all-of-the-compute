--[[
   Merchants and automatic Maintain orders, batch 3 (Alviun 2026-11-25: the four restore what ACE's own code and help
   text intend). Server, with ACE; one kill switch each (default on), one INSTALLED/SKIPPED row each, MPGate.latched_for
   first and one bounded receipt each (never while V._cell_active). Every body is pinned by file, lines and body hash.
   Offline: tools/tests/v1284_merch.test.lua runs ACE's real bodies, stock against fix.
   V-1284 (v1284_fix) AceCraftOrderList:request_order_of (ace_craft_order_list.lua 382-404) turns the item count an
     automatic child order is asked for into batches, ceil(amount / produces), also for Maintain. A Maintain order
     compares at_least with the items in stock (AceCraftOrder:conditions_fulfilled, ace_craft_order.lua 550-599, pinned
     as the consumer) and ACE's own update of an existing child writes items too (ace_craft_order_list.lua 300-312).
     For a Maintain request the wrapper passes produces = 1, so at_least is the item count; Make keeps its batch
     rounding and a request whose recipe makes one item per batch is unchanged. Bold Coffee on Maintain with one
     ground portion: the grind's target was 1 (met, so nothing started; the brew needs 2), now 2.
   V-1285: a pinned replica of PlayerMercantile:_get_merchants_to_spawn (player_mercantile_controller.lua 428-522 of
     ACE 0.9.6.23) with one edit, read at call time.
     V-1285 (v1285_fix) without stalls the selection keeps one merchant to wait by the fire (:435-439) but built the
       tier-1 list only for a tier-1 stall (:455), so none was ever drawn. The tier-1 list is now built for a town
       without stalls too. Eligibility (city tier, preferences, cooldowns, kingdom, weather) and a zero roll are as before.
     V-1314 (a merchant drawn twice ended the selection) is ACE's own since 0.9.6.23: a drawn merchant leaves the bags
       of its tier and every lower one (AOC small fixes #5); the AOC edit and its switch are gone. V-1458 (the lists
       built at first use, off by default) is gone too: ACE's new removal reads every lower tier's list at the first
       draw, so nothing was left to save.
   V-1286 (v1286_fix) the morning queue _sv._merchants_to_spawn is saved, its arrival interval (:250-283) is not, and
     post_activate (:55-60) restores only the departure timer. After stock's post_activate a queue left by a save is
     resumed with stock's own _create_spawn_timer when merchants are enabled, no spawn timer runs, the queue is no
     longer than that morning's draw (num_merchants_last_spawned), the clock is past the morning draw (SPAWN_TIME) and
     every queued visit arrives before the departure (DEPART_TIME) at the interval's longest step. No saved state is
     added or written; a save made with it loads the same without AOC.
]]
local MPGate = require 'lib.mp_gate'
local RF = require 'lib.runtime_fault'
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1284'))

local V = {}
local _installed = false
local _c = { maintain_multi = 0, maintain_raised = 0,
             selections = 0, hearth_lists = 0, hearth_drawn = 0,
             queued_loads = 0, resumed = 0, resumed_visits = 0, resume_skipped = 0, resume_faults = 0,
             delivered_v1284 = 0, delivered_v1285 = 0, delivered_v1286 = 0 }
V.counters = _c
V._cell_active = false
V.on = {}
V.orig = {}
V.last_resume = 'none'   -- what the last post_activate with a queue decided (for the cell)

local function _receipt(key, msg)
   if V._cell_active or _c['delivered_' .. key] ~= 0 then return end
   _c['delivered_' .. key] = 1
   pcall(function() log:always('%s DELIVERED #1 %s', key:upper(), msg) end)
end

-- a function's chunk source (the full path: short_src is cut at 60 characters) ends with the pinned path
local function _src(fn)
   local d = debug.getinfo(fn, 'S')
   local s = tostring(d and (d.source or d.short_src) or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   return d, s
end
local function _ends(src, suffix)
   if src == suffix then return true end
   local n = #suffix
   return #src > n and src:sub(-n) == suffix and src:sub(-n - 1, -n - 1) == '/'
end

-- Lua 5.1 dump minus the chunk name (V-282's body hash): code, constants, line info and nested closures
function V.body_hash(fn)
   if type(fn) ~= 'function' then return nil, 'not a function' end
   local ok, d = pcall(function()
      local BD = require('lib.body_dump')
      local s = BD.dump(fn)
      return s
   end)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil, 'dump failed' end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil, 'unexpected size_t ' .. tostring(sizet) end
   local len = 0
   for k = sizet, 1, -1 do len = len * 256 + d:byte(12 + k) end
   local b = d:sub(12 + sizet + len + 1)
   if #b == 0 then return nil, 'empty body' end
   local h = 5381
   for k = 1, #b do h = (h * 33 + b:byte(k)) % 4294967296 end
   return string.format('%08x:%d', h, #b)
end

local function _hashed(fn, pin)
   if type(fn) ~= 'function' then return false, pin[2] .. ' missing' end
   local d, src = _src(fn)
   if not _ends(src, pin[3]) or d.linedefined ~= pin[4] or d.lastlinedefined ~= pin[5] then
      return false, pin[2] .. ' is not ' .. pin[3] .. ':' .. pin[4] .. '-' .. pin[5] .. ' (read ' .. src .. ':' ..
         tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ')'
   end
   local h, e = V.body_hash(fn)
   if h ~= pin[6] then return false, pin[2] .. ' body differs: read ' .. tostring(h or e) .. ' pinned ' .. pin[6] end
   return true
end

local COL = 'stonehearth.components.workshop.craft_order_list'
local CO = 'stonehearth.components.workshop.craft_order'
local PMC = 'stonehearth_ace.services.server.mercantile.player_mercantile_controller'
local PMC_FILE = 'services/server/mercantile/player_mercantile_controller.lua'
V.PINS = {
   request = { COL, 'request_order_of', 'monkey_patches/ace_craft_order_list.lua', 382, 404, '8e4f742d:1188' },
   -- the consumer that compares at_least with items (V-130's A2 memo may hold the slot: its original is pinned)
   consumer = { CO, 'conditions_fulfilled', 'monkey_patches/ace_craft_order.lua', 550, 599, '10080316:1987' },
   select = { PMC, '_get_merchants_to_spawn', PMC_FILE, 428, 522, '091489f6:3650' },
   post = { PMC, 'post_activate', PMC_FILE, 55, 60, 'f53c6571:202' },
   -- the interval resumed ('5m+20m', non-persistent) and the morning draw that waits while it runs
   spawn_timer = { PMC, '_create_spawn_timer', PMC_FILE, 250, 283, '00a14adc:2112' },
   morning = { PMC, 'determine_daily_merchants', PMC_FILE, 218, 229, '62575ad2:790' },
}
V.SPAWN_STEP = { '5m', '20m' }   -- _create_spawn_timer's '5m+20m': 5 minutes plus up to 20

-- player_mercantile_controller.lua's own file locals, as the replica uses them (bound at install)
local rng, mercantile_constants
local mlog = require('lib.quiet_log').wrap(radiant.log.create_logger('player_mercantile_controller'))

-- V-1284 -----------------------------------------------------------------------------------------------------------------
local function _w1284(orig)
   return function(self, player_id, recipe_info, produces, amount, building, insert_order, condition, associated_orders, ...)
      if MPGate.latched_for('v1284_fix') then
         return orig(self, player_id, recipe_info, produces, amount, building, insert_order, condition, associated_orders, ...)
      end
      -- the body's Maintain branch (condition.type ~= 'make') stores ceil(amount / produces) as at_least
      if type(condition) == 'table' and condition.type ~= 'make' and type(produces) == 'number' and produces > 1
            and type(amount) == 'number' then
         _c.maintain_multi = _c.maintain_multi + 1
         local batches = math.ceil(amount / produces)
         if batches < amount then
            _c.maintain_raised = _c.maintain_raised + 1
            _receipt('v1284', string.format('an automatic Maintain order keeps the %s items its parent recipe needs (stock kept %s)',
               tostring(amount), tostring(batches)))
         end
         produces = 1
      end
      return orig(self, player_id, recipe_info, produces, amount, building, insert_order, condition, associated_orders, ...)
   end
end

-- V-1285 ----------------------------------------------------------------------------------------------------------------
-- player_mercantile_controller.lua 428-522 (ACE 0.9.6.23) with V-1285's tier-1 list for a town without stalls (fix85)
local function R_select(self, num_merchants, fix85)
   local merchants_list = {}
   
   if num_merchants > 0 then
      local merchants = {}

      -- first load up the possible merchant stalls they could use
      -- if there are no stalls, we only want to get a single merchant and have them hang out by the fire
      self._sv.limited_by_stalls = self._sv.num_stalls < num_merchants
      local has_stalls = self._sv.num_stalls > 0
      if not has_stalls then
         num_merchants = 1
      end

      local pop = stonehearth.population:get_population(self._sv.player_id)
      local city_tier = pop:get_city_tier()
      local cur_weather = stonehearth.weather:get_current_weather()
      local cur_weather_uri = cur_weather and cur_weather:get_uri()

      -- generate bags of merchants to draw from and then draw them until we've reached num_merchants
      -- first get as many exclusive merchants as we can (skip if no exclusive stalls)
      local exclusives = next(self._sv.exclusive_stalls) and self:_get_available_exclusive_merchants(cur_weather_uri, self._sv.exclusive_stalls, city_tier)
      local exclusive_stalls = self._sv.exclusive_stalls
      local used_exclusive_stalls = {}
      local used_tier_stalls = {0, 0, 0}
      local max_tier = has_stalls and mercantile_constants.MAX_STALL_TIER or 1
      local tier_stalls = self._sv.tier_stalls
      -- V-1285: the one visitor of a town without stalls is drawn from the tier-1 list
      local hearth = fix85 and not has_stalls
      if hearth then _c.hearth_lists = _c.hearth_lists + 1 end
      local tier_category_merchants = {
         ((tier_stalls[1] or 0) > 0 or hearth) and self:_get_available_category_merchants(cur_weather_uri, 1, city_tier),
         max_tier > 1 and (tier_stalls[2] or 0) > 0 and self:_get_available_category_merchants(cur_weather_uri, 2, city_tier),
         max_tier > 2 and (tier_stalls[3] or 0) > 0 and self:_get_available_category_merchants(cur_weather_uri, 3, city_tier),
      }

      while num_merchants > 0 do
         -- alternate exclusive and tier merchants, starting with exclusive if possible
         local added = false
         while exclusives and not exclusives:is_empty() do
            local merchant = exclusives:choose_random()
            exclusives:remove(merchant)
            -- make sure we still have a stall that can support this merchant
            local uri = merchant.required_stall
            if (exclusive_stalls[uri] or 0) > (used_exclusive_stalls[uri] or 0) then
               mlog:debug('%s selected exclusive merchant %s', self._sv.player_id, merchant.key)
               merchants[merchant.key] = true
               num_merchants = num_merchants - 1
               used_exclusive_stalls[uri] = (used_exclusive_stalls[uri] or 0) + 1
               added = true
               break
            end
         end

         if num_merchants > 0 and max_tier > 0 then
            -- start with the highest tier stalls
            local tier = max_tier
            while tier > 0 and ((has_stalls and (tier_stalls[tier] or 0) <= used_tier_stalls[tier]) or
                  not tier_category_merchants[tier] or tier_category_merchants[tier]:is_empty()) do
               tier = tier - 1
            end
            if tier > 0 then
               -- we have category merchants for a valid tier
               local merchant = tier_category_merchants[tier]:choose_random()

               -- also remove it from all lower tiers so we don't try to draw the same merchant again later
               for rem_tier = tier, 1, -1 do
                  if tier_category_merchants[rem_tier] then
                     tier_category_merchants[rem_tier]:remove(merchant)
                  end
               end

               mlog:debug('%s selected category tier %s merchant %s', self._sv.player_id, tier, merchant)
               merchants[merchant] = true
               num_merchants = num_merchants - 1
               used_tier_stalls[tier] = used_tier_stalls[tier] + 1
               added = true
            else
               -- no more tier merchants, so don't keep trying
               max_tier = 0
            end
         end

         if not added and num_merchants > 0 then
            -- not enough qualified merchants available for the stalls and num_merchants
            mlog:debug('%s not enough qualified merchants!', self._sv.player_id)
            break
         end
      end

      if hearth and next(merchants) then
         _c.hearth_drawn = _c.hearth_drawn + 1
         _receipt('v1285', 'a town without market stalls drew its merchant for the fire (' .. tostring(next(merchants)) .. ')')
      end

      -- transform merchants table into a shuffled list
      for merchant, _ in pairs(merchants) do
         table.insert(merchants_list, rng:get_int(1, #merchants_list + 1), merchant)
      end
   end

   return merchants_list
end
V.R_select = R_select

local function _wselect(orig)
   return function(self, num_merchants, ...)
      local f85 = V.on.v1285_fix == true and not MPGate.latched_for('v1285_fix')
      if not f85 or type(num_merchants) ~= 'number' then return orig(self, num_merchants, ...) end
      _c.selections = _c.selections + 1
      return R_select(self, num_merchants, f85)
   end
end

-- V-1286 -----------------------------------------------------------------------------------------------------------------
-- after a load: the queued visits of this morning get stock's spawn interval again, inside the arrival window
local function _resume(self)
   local sv = self._sv
   local queue = type(sv) == 'table' and sv._merchants_to_spawn or nil
   if type(queue) ~= 'table' or #queue == 0 then return 'none' end
   _c.queued_loads = _c.queued_loads + 1
   local n = #queue
   if not sv.enabled then return 'disabled' end
   if self._spawning_timer then return 'timer' end
   local drawn = sv.num_merchants_last_spawned
   if type(drawn) ~= 'number' or n > drawn then return 'not_this_draw' end
   local cal = stonehearth.calendar
   local now = cal:get_seconds_since_last_midnight()
   local first = cal:parse_time(mercantile_constants.SPAWN_TIME)
   local depart = cal:parse_time(mercantile_constants.DEPART_TIME)
   local step = cal:parse_duration(V.SPAWN_STEP[1]) + cal:parse_duration(V.SPAWN_STEP[2])
   if type(now) ~= 'number' or now <= first then return 'before_draw' end
   if now + n * step >= depart then return 'after_window' end
   self:_create_spawn_timer()
   _c.resumed = _c.resumed + 1
   _c.resumed_visits = _c.resumed_visits + n
   _receipt('v1286', string.format('a save loaded during the morning arrivals resumed %d queued merchant visit(s)', n))
   return 'resumed'
end

local function _w1286(orig)
   return function(self, ...)
      local a, b = orig(self, ...)
      if MPGate.latched_for('v1286_fix') then return a, b end
      local ok, why = pcall(_resume, self)
      if not ok then
         _c.resume_faults = _c.resume_faults + 1
         RF.once('v1286.resume', why)
         why = 'fault'
      elseif why ~= 'none' and why ~= 'resumed' then
         _c.resume_skipped = _c.resume_skipped + 1
      end
      if why ~= 'none' then V.last_resume = why end
      return a, b
   end
end

local TEXT = {
   v1284_fix = 'an automatic Maintain order for an ingredient keeps as many items as its parent recipe needs; Make unchanged',
   v1285_fix = 'a town without market stalls can draw its one merchant for the fire from the tier-1 list',
   v1286_fix = 'a save loaded during the morning arrivals resumes the queued merchant visits of that morning',
}

local function _class(path)
   return radiant.mods.require(path)
end
local function _slot(id)
   local P = V.PINS[id]
   local C = _class(P[1])
   assert(type(C) == 'table', P[1] .. ' missing')
   local f = rawget(C, P[2])
   local ok, why = _hashed(f, P)
   assert(ok, why)
   return C, f
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   local keys = { 'v1284_fix', 'v1285_fix', 'v1286_fix' }
   if radiant.util.get_config('patches_enabled', true) == false then
      for _, k in ipairs(keys) do log:always('PATCH %s SKIPPED (patches disabled -- baseline mode)', k) end
      return
   end
   local want, err = {}, {}
   for _, k in ipairs(keys) do want[k] = radiant.util.get_config(k, true) ~= false end
   if rawget(_G, 'stonehearth_ace') == nil then
      for _, k in ipairs(keys) do if want[k] then err[k] = 'ACE not loaded' end end
   end
   local K
   if want.v1285_fix or want.v1286_fix then
      local ok, why = pcall(function()
         local C = radiant.mods.require('stonehearth.constants')
         K = type(C) == 'table' and C.mercantile or nil
         assert(type(K) == 'table' and type(K.MAX_STALL_TIER) == 'number' and type(K.SPAWN_TIME) == 'string'
            and type(K.DEPART_TIME) == 'string', 'mercantile constants missing')
      end)
      if not ok then
         for _, k in ipairs({ 'v1285_fix', 'v1286_fix' }) do if want[k] and not err[k] then err[k] = tostring(why) end end
      end
   end
   -- every check of one switch before its first slot is written
   local p84, psel, p86
   if want.v1284_fix and not err.v1284_fix then
      local ok, why = pcall(function()
         local C, f = _slot('request')
         local OC = _class(V.PINS.consumer[1])
         assert(type(OC) == 'table', 'CraftOrder class missing')
         local cf = rawget(OC, '_sperf_old_conditions_fulfilled')
         if type(cf) ~= 'function' then cf = rawget(OC, 'conditions_fulfilled') end
         local okc, wc = _hashed(cf, V.PINS.consumer)
         assert(okc, wc)
         p84 = { C = C, f = f }
      end)
      if not ok then err.v1284_fix = tostring(why) end
   end
   if want.v1285_fix and not err.v1285_fix then
      local ok, why = pcall(function()
         local C, f = _slot('select')
         psel = { C = C, f = f }
      end)
      if not ok then
         if not err.v1285_fix then err.v1285_fix = tostring(why) end
      end
   end
   if want.v1286_fix and not err.v1286_fix then
      local ok, why = pcall(function()
         local C, f = _slot('post')
         _slot('spawn_timer')
         _slot('morning')
         p86 = { C = C, f = f }
      end)
      if not ok then err.v1286_fix = tostring(why) end
   end
   if p84 then
      V.orig.request_order_of = p84.f
      p84.C.request_order_of = _w1284(p84.f)
      V.on.v1284_fix = true
   end
   if psel then
      rng, mercantile_constants = _radiant.math.get_default_rng(), K
      V.on.v1285_fix = true
      V.orig._get_merchants_to_spawn = psel.f
      psel.C._get_merchants_to_spawn = _wselect(psel.f)
   end
   if p86 then
      mercantile_constants = K
      V.orig.post_activate = p86.f
      p86.C.post_activate = _w1286(p86.f)
      V.on.v1286_fix = true
   end
   for _, k in ipairs(keys) do
      if not want[k] then
         log:always('PATCH %s SKIPPED (kill switch mods.aoc.%s=false)', k, k)
      elseif err[k] then
         log:always('PATCH %s SKIPPED err=%s', k, err[k])
      else
         log:always('PATCH %s INSTALLED (%s)', k, TEXT[k])
      end
   end
   pcall(function() require('lib.perf_counters').register('v1284', _c) end)
end

function V.state()
   local o = {}
   for k, v in pairs(_c) do o[k] = v end
   for _, k in ipairs({ 'v1284_fix', 'v1285_fix', 'v1286_fix' }) do o['on_' .. k] = V.on[k] and 1 or 0 end
   o.last_resume = V.last_resume
   return o
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 93bcc0c6
