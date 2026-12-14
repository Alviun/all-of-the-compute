
local V258 = {}

local _installed = false
local _c = { adds = 0, incremental_hits = 0, stock_computes = 0,
             old_chunks_skipped = 0, shadow_checks = 0, shadow_mismatch = 0,
             reentrant_bails = 0, gen_mismatch = 0, dangling_blocked = 0 }
V258.counters = _c

local Region3 = _radiant.csg.Region3
local Cube3 = _radiant.csg.Cube3
local Point3 = _radiant.csg.Point3

local _fixture_on = false
local _log = nil

local function _guard(fn, file, from, to, name)
   local d = debug.getinfo(fn, 'S')
   assert(d.short_src:find(file, 1, true)
      and d.linedefined == from and d.lastlinedefined == to,
      name .. ' moved/wrapped: ' .. tostring(d.short_src)
      .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
end

local function _count_registered_scaffolding_chunks(self)
   local n = 0
   for _, chunks in pairs(self._sv._incomplete_chunks) do
      for _, _s in ipairs(chunks) do
         n = n + 1
      end
   end
   return n
end

local function _clear_cache(self)
   self._sperf258_ref = nil
   self._sperf258_snap = nil
   self._sperf258_ctx = nil
   self._sperf258_gen = nil
end

-- G-327 repair, corrected per G-563: the signature follows STOCK's
-- true compute input -- _incomplete_chunks LIST membership -> map
-- handle -> validity -> final bounds TRANSLATED by
-- (chunk_origin - structure_origin) -- and takes a read-only
-- exclude_id instead of any temporary map mutation. It also reports
-- the DANGLING class (list entry with a missing or dead map handle):
-- that state nil-derefs in stock's own compute (scaffolding.lua:161,
-- R8a), so callers must repair/block, never delegate into the known
-- crash branch.
local function _input_generation(self, exclude_id)
   local origin = nil
   pcall(function()
      origin = radiant.entities.get_world_grid_location(self._entity)
   end)
   local parts = {}
   local dangling = false
   for _, chunks in pairs(self._sv._incomplete_chunks) do
      for _, s_id in ipairs(chunks) do
         if s_id ~= exclude_id then
            local sig = tostring(s_id)
            local chunk = self._sv._scaffolding_chunks[s_id]
            if chunk == nil then
               sig = sig .. ':dangling'
               dangling = true
            else
               local okb = pcall(function()
                  if chunk:is_valid() then
                     local sr = chunk:get('stonehearth:build2:scaffolding_region')
                     local co = radiant.entities.get_world_grid_location(chunk)
                     local b = sr:get_final():get_bounds()
                     local off = (origin ~= nil and co ~= nil)
                        and tostring(co - origin) or 'nooff'
                     sig = sig .. ':' .. tostring(b.min) .. '/'
                        .. tostring(b.max) .. '@' .. off
                  else
                     sig = sig .. ':dead'
                     dangling = true
                  end
               end)
               if not okb then
                  sig = sig .. ':err'
                  dangling = true
               end
            end
            parts[#parts + 1] = sig
         end
      end
   end
   table.sort(parts)
   return table.concat(parts, '|'), dangling
end
V258._input_generation = _input_generation

local function _install()
   local SC = radiant.mods.require('stonehearth.components.building2.scaffolding.scaffolding')
   local ST = radiant.mods.require('stonehearth.components.building2.structure')
   assert(type(SC) == 'table' and type(ST) == 'table', 'build2-klasser saknas')
   _guard(SC.add_region, 'scaffolding', 224, 249, 'add_region')
   _guard(SC._compute_clip_mask, 'scaffolding', 154, 174, '_compute_clip_mask')
   _guard(SC._update_clip_mask, 'scaffolding', 176, 190, '_update_clip_mask')
   _guard(ST.update_clip_mask, 'structure', 415, 417, 'Structure.update_clip_mask')
   _guard(ST.get_clip_mask, 'structure', 419, 421, 'Structure.get_clip_mask')

   local stock_add = SC.add_region
   local stock_compute = SC._compute_clip_mask
   local stock_update = SC._update_clip_mask
   V258._stock_add = stock_add
   V258._stock_compute = stock_compute
   V258._stock_update = stock_update

   -- SP-only: a latched multiplayer session runs the three stock bodies.
   local MPG = require 'lib.mp_gate'
   SC.add_region = function(self, region_id, cube_w, building_chunk, scaffolding_chunk)
      if MPG.latched() then return stock_add(self, region_id, cube_w, building_chunk, scaffolding_chunk) end
      _c.adds = _c.adds + 1
      if self._sperf258_ctx ~= nil then
         _c.reentrant_bails = _c.reentrant_bails + 1
         _clear_cache(self)
         return stock_add(self, region_id, cube_w, building_chunk, scaffolding_chunk)
      end
      self._sperf258_ctx = { chunk = scaffolding_chunk }
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local ok, err = pcall(stock_add, self, region_id, cube_w, building_chunk, scaffolding_chunk)
      self._sperf258_ctx = nil
      if not ok then
         self._sperf258_ref = nil
         self._sperf258_snap = nil
         self._sperf258_gen = nil
         error(err, 0)
      end
   end

   -- G-579: the dangling repair is a COHESIVE compute->publish->notify
   -- transaction owned by the _update wrap below, never a half mask
   -- from the compute seam. Only proven nil/dead entries are skipped;
   -- ANY fault from a live handle propagates verbatim exactly like
   -- stock. The notify tail runs stock's own order over the map
   -- (scaffolding.lua:182-189), live chunks only.
   local function _valid_only_transaction(self)
      local origin = radiant.entities.get_world_grid_location(self._entity)
      local mask = Region3()
      for _, chunks in pairs(self._sv._incomplete_chunks) do
         for _, s_id in ipairs(chunks) do
            local chunk = self._sv._scaffolding_chunks[s_id]
            -- Skip ONLY the proven-missing/dead classes; everything a
            -- live handle throws propagates verbatim (no half mask).
            if chunk ~= nil and chunk:is_valid() then
               local chunk_origin = radiant.entities.get_world_grid_location(chunk)
               local final = chunk:get('stonehearth:build2:scaffolding_region'):get_final():translated(chunk_origin - origin)
               local fb = final:get_bounds()
               mask:add_cube(Cube3(
                  Point3(fb.min.x, fb.max.y, fb.min.z),
                  Point3(fb.max.x, 999999, fb.max.z)))
            end
         end
      end
      mask:optimize('scaffolding clip mask')
      self._structure_c:update_clip_mask(mask)
      for _, scaffolding_chunk in pairs(self._sv._scaffolding_chunks) do
         if scaffolding_chunk ~= nil and scaffolding_chunk:is_valid() then
            local building_chunk = scaffolding_chunk:get_component('stonehearth:build2:scaffolding_region'):get_building_chunk()
            if building_chunk:is_valid() then
               scaffolding_chunk:get_component('stonehearth:build2:chunk'):_on_structure_updated()
            end
         end
      end
      return mask
   end
   V258._valid_only_transaction = _valid_only_transaction

   SC._compute_clip_mask = function(self)
      if MPG.latched() then self._sperf258_ctx = nil; return stock_compute(self) end
      local ctx = self._sperf258_ctx
      self._sperf258_ctx = nil   -- Consume once per add operation.
      if ctx ~= nil and self._sperf258_ref ~= nil and self._sperf258_snap ~= nil
            and self._sperf258_gen ~= nil then
         local candidate = nil
         local skipped = 0
         -- V301-EXEMPT-WIRED: the error branch below reports v258_fix.candidate.
         local okc, errc = pcall(function()
            -- Input-generation attest with a READ-ONLY exclude of the
            -- new chunk (stock add_region registered it before this
            -- compute) -- no temporary map mutation (G-563).
            do
               local nc = ctx.chunk
               local cid = nc and nc.get_id and nc:get_id() or nil
               local now_gen = _input_generation(self, cid)
               if now_gen ~= self._sperf258_gen then
                  _c.gen_mismatch = _c.gen_mismatch + 1
                  return   -- candidate stays nil -> stock compute below
               end
            end
            local cur = self._structure_c:get_clip_mask()
            if cur ~= nil
               and rawequal(cur, self._sperf258_ref)
               and cur:equals(self._sperf258_snap)
            then
               local chunk = ctx.chunk
               if chunk ~= nil and chunk:is_valid()
                  and self._sv._scaffolding_chunks[chunk:get_id()] == chunk
                  and self._entity:is_valid()
               then
                  local origin = radiant.entities.get_world_grid_location(self._entity)
                  local chunk_origin = radiant.entities.get_world_grid_location(chunk)
                  local final = chunk:get('stonehearth:build2:scaffolding_region'):get_final():translated(chunk_origin - origin)
                  local final_bounds = final:get_bounds()
                  local cand = Region3(cur)
                  cand:add_cube(Cube3(
                        Point3(final_bounds.min.x, final_bounds.max.y, final_bounds.min.z),
                        Point3(final_bounds.max.x, 999999, final_bounds.max.z)
                     )
                  )
                  cand:optimize('scaffolding clip mask')
                  if _fixture_on then
                     skipped = _count_registered_scaffolding_chunks(self) - 1
                  end
                  candidate = cand
               end
            end
         end)
         if okc and candidate ~= nil then
            _c.incremental_hits = _c.incremental_hits + 1
            -- One bounded receipt per VM at the first real delivery.
            if _c.incremental_hits == 1 then _log:always('V258 DELIVERED #1 incremental clip mask reused (stock recomputed the whole mask)') end
            if skipped > 0 then
               _c.old_chunks_skipped = _c.old_chunks_skipped + skipped
            end
            if _fixture_on then
               _c.shadow_checks = _c.shadow_checks + 1
               -- V301-EXEMPT: Failures are reported through the owning result channel.
               local oks, shadow = pcall(stock_compute, self)
               if not oks or shadow == nil
                  or not candidate:equals(shadow)
                  or candidate:get_area() ~= shadow:get_area() then
                  _c.shadow_mismatch = _c.shadow_mismatch + 1
                  _log:error('V258FIXTURE mismatch: cand_area=%s shadow_area=%s',
                     tostring(candidate:get_area()),
                     tostring(oks and shadow and shadow:get_area() or 'ERR'))
               end
            end
            return candidate
         end
         if not okc then
            require('lib.runtime_fault').once('v258_fix.candidate', errc)
         end
         self._sperf258_ref = nil
         self._sperf258_snap = nil
      end
      _c.stock_computes = _c.stock_computes + 1
      return stock_compute(self)
   end

   SC._update_clip_mask = function(self)
      if MPG.latched() then return stock_update(self) end
      -- G-579 dangling transaction: detected BEFORE stock runs, so a
      -- list entry whose map handle is missing/dead never reaches
      -- stock's compute (:161) nor its notify tail (:182-189) -- both
      -- deref dead handles. The transaction publishes and notifies
      -- live chunks in stock order itself; live faults propagate
      -- verbatim with the cache cleared.
      local dang = false
      pcall(function()
         local _, d = _input_generation(self, nil)
         dang = d and true or false
      end)
      if dang then
         _c.dangling_blocked = _c.dangling_blocked + 1
         if _c.dangling_blocked <= 3 then
            _log:always('V258 DANGLING-TRANSACTION #%d: list entry without a live map handle -- valid-only compute+publish+notify replaces the stock crash path',
               _c.dangling_blocked)
         end
         _clear_cache(self)
         local okt, terr = pcall(_valid_only_transaction, self)
         if not okt then
            error(terr, 0)
         end
         -- Re-attest on the freshly published mask.
         local oka2 = pcall(function()
            local cur = self._structure_c:get_clip_mask()
            if cur ~= nil then
               self._sperf258_ref = cur
               self._sperf258_snap = Region3(cur)
               self._sperf258_gen = _input_generation(self)
            end
         end)
         if not oka2 then
            _clear_cache(self)
         end
         return
      end
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local ok, err = pcall(stock_update, self)
      if not ok then
         _clear_cache(self)
         error(err, 0)
      end
      local oka, aerr = pcall(function()
         local cur = self._structure_c:get_clip_mask()
         if cur ~= nil then
            self._sperf258_ref = cur
            self._sperf258_snap = Region3(cur)
            self._sperf258_gen = _input_generation(self)
         else
            self._sperf258_ref = nil
            self._sperf258_snap = nil
            self._sperf258_gen = nil
         end
      end)
      if not oka then
         self._sperf258_ref = nil
         self._sperf258_snap = nil
         self._sperf258_gen = nil
         require('lib.runtime_fault').once('v258_fix.attest', aerr)
      end
   end
end

-- ==== Telemetry ==========================================================
local function _start_telemetry(log)
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('v258 telemetry', 60000, function()
      if done then
         return
      end
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      log:always('V258COUNTERS %s adds=%d incremental_hits=%d stock_computes=%d old_chunks_skipped=%d shadow_checks=%d shadow_mismatch=%d reentrant_bails=%d gen_mismatch=%d dangling_blocked=%d',
         finished and 'FINAL' or 'SUMMARY',
         _c.adds, _c.incremental_hits, _c.stock_computes, _c.old_chunks_skipped,
         _c.shadow_checks, _c.shadow_mismatch, _c.reentrant_bails, _c.gen_mismatch,
         _c.dangling_blocked)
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
local function _mk_world(SC)
   local published = { masks = {}, tails = 0 }
   local structure_sv = { _clip_mask = nil }
   local structure_c = {
      update_clip_mask = function(_, mask)
         structure_sv._clip_mask = mask
         published.masks[#published.masks + 1] = mask
      end,
      get_clip_mask = function()
         return structure_sv._clip_mask
      end,
   }
   local self_entity = { is_valid = function() return true end }
   local fake = setmetatable({
      _sv = { _incomplete_chunks = {}, _scaffolding_chunks = {}, _regions = {} },
      _listeners = {},
      _structure_c = structure_c,
      _entity = self_entity,
   }, { __index = SC })

   local function mk_chunk(id, cube)
      local sr = {
         get_final = function() return Region3(cube) end,
         get_building_chunk = function()
            return { is_valid = function() return true end }
         end,
      }
      local chunk_c = { _on_structure_updated = function() published.tails = published.tails + 1 end }
      return {
         get_id = function() return id end,
         is_valid = function() return true end,
         get = function(_, name) return sr end,
         get_component = function(_, name)
            if name == 'stonehearth:build2:scaffolding_region' then
               return sr
            end
            return chunk_c
         end,
      }
   end
   local function mk_building(id)
      return { get_id = function() return id end,
               is_valid = function() return true end }
   end
   return fake, published, mk_chunk, mk_building
end

local function _run_cell(k)
   if not V258._stock_add then
      return
   end
   local SC = radiant.mods.require('stonehearth.components.building2.scaffolding.scaffolding')
   local saved_loc = radiant.entities.get_world_grid_location
   local ok, err = pcall(function()
      radiant.entities.get_world_grid_location = function() return Point3(0, 0, 0) end

      local fake, published, mk_chunk, mk_building = _mk_world(SC)
      local b1 = mk_building(101)
      local c1 = mk_chunk(11, Cube3(Point3(0, 0, 0), Point3(4, 3, 4)))
      local c2 = mk_chunk(12, Cube3(Point3(6, 0, 0), Point3(9, 5, 2)))
      local stock0 = _c.stock_computes
      local hits0 = _c.incremental_hits
      fake:add_region('r1', Cube3(Point3(0, 0, 0), Point3(4, 3, 4)), b1, c1)
      local after_first = { stock = _c.stock_computes - stock0, hits = _c.incremental_hits - hits0,
                            pubs = #published.masks, tails = published.tails }
      fake:add_region('r2', Cube3(Point3(6, 0, 0), Point3(9, 5, 2)), b1, c2)
      local fast_mask = published.masks[#published.masks]
      local full = V258._stock_compute(fake)
      k.fast_equals_stock = (after_first.stock == 1 and after_first.hits == 0
         and _c.incremental_hits - hits0 == 1
         and #published.masks == 2 and published.tails == after_first.tails + 2
         and fast_mask ~= nil and fast_mask:equals(full)
         and fast_mask:get_area() == full:get_area()) and 1 or 0

      local c3 = mk_chunk(13, Cube3(Point3(20, 0, 0), Point3(22, 2, 2)))
      fake._structure_c.get_clip_mask():add_cube(Cube3(Point3(50, 0, 50), Point3(51, 1, 51)))
      local stock2 = _c.stock_computes
      fake:add_region('r3', Cube3(Point3(20, 0, 0), Point3(22, 2, 2)), b1, c3)
      k.mutation_stock = (_c.stock_computes == stock2 + 1) and 1 or 0

      local bid = b1:get_id()
      local list = fake._sv._incomplete_chunks[bid]
      for i = #list, 1, -1 do
         if list[i] == 11 then
            table.remove(list, i)
         end
      end
      fake._sv._scaffolding_chunks[11] = nil
      local stock3 = _c.stock_computes
      fake:_update_clip_mask()
      local after_completion_stock = _c.stock_computes == stock3 + 1
      local c4 = mk_chunk(14, Cube3(Point3(30, 0, 0), Point3(33, 4, 3)))
      local hits3 = _c.incremental_hits
      fake:add_region('r4', Cube3(Point3(30, 0, 0), Point3(33, 4, 3)), b1, c4)
      local mask4 = published.masks[#published.masks]
      local full4 = V258._stock_compute(fake)
      k.completion_rearm = (after_completion_stock
         and _c.incremental_hits == hits3 + 1
         and mask4:equals(full4)) and 1 or 0

      local c5 = mk_chunk(15, Cube3(Point3(40, 0, 0), Point3(41, 1, 1)))
      local stock4 = _c.stock_computes
      fake._sperf258_ctx = { chunk = { is_valid = function() return false end,
                                       get_id = function() return 999 end } }
      local m = fake:_compute_clip_mask()
      k.dead_ctx_stock = (_c.stock_computes == stock4 + 1 and m ~= nil) and 1 or 0

      local defect = Region3(full4)
      defect:add_cube(Cube3(Point3(90, 0, 90), Point3(91, 1, 91)))
      k.control_seen = ((not defect:equals(full4))
         or defect:get_area() ~= full4:get_area()) and 1 or 0

      -- ===== G-327 quarantine arms (input-generation repair) =====

      -- Arm Q1 (the counterexample, G-563-corrected): stock's
      -- scaffold-completion removes ONLY the map entry
      -- (:141-148); the list entry stays until parent completion.
      -- That state nil-derefs in stock's own compute, so the fix must
      -- BLOCK (hold the current mask, loudly) -- never delegate. When
      -- the parent completion later removes the list entry, the next
      -- add re-attests through stock and then runs incrementally.
      local cQ = mk_chunk(16, Cube3(Point3(60, 0, 0), Point3(62, 2, 2)))
      fake:add_region('rq', Cube3(Point3(60, 0, 0), Point3(62, 2, 2)), b1, cQ)
      fake._sv._scaffolding_chunks[14] = nil       -- MAP-ONLY (stock-true)
      local db0 = _c.dangling_blocked
      local pubs0 = #published.masks
      local cQ2 = mk_chunk(17, Cube3(Point3(70, 0, 0), Point3(71, 1, 1)))
      local okQ = pcall(function()
         fake:add_region('rq2', Cube3(Point3(70, 0, 0), Point3(71, 1, 1)), b1, cQ2)
      end)
      local maskQb = published.masks[#published.masks]
      k.removal_failopen = (okQ
         and _c.dangling_blocked >= db0 + 1
         and #published.masks == pubs0 + 1
         and maskQb ~= nil
         -- G-573: the JUST-registered live chunk must be IN the
         -- rebuilt mask and the removed chunk's contribution OUT.
         and maskQb:contains(Point3(70, 10, 0))
         and not maskQb:contains(Point3(30, 40, 0))) and 1 or 0
      -- Parent completion resolves the dangling entry; the next add
      -- goes stock (fresh attest) and the one after runs incrementally.
      for _, chunks in pairs(fake._sv._incomplete_chunks) do
         for i = #chunks, 1, -1 do
            if chunks[i] == 14 or chunks[i] == 17 then table.remove(chunks, i) end
         end
      end
      fake._sv._scaffolding_chunks[17] = nil
      local stockQ = _c.stock_computes
      local cQ3b = mk_chunk(24, Cube3(Point3(64, 0, 0), Point3(65, 1, 1)))
      fake:add_region('rq3b', Cube3(Point3(64, 0, 0), Point3(65, 1, 1)), b1, cQ3b)
      local maskQ = published.masks[#published.masks]
      local fullQ = V258._stock_compute(fake)
      k.removal_failopen = (k.removal_failopen == 1
         and _c.stock_computes == stockQ + 1
         and maskQ:equals(fullQ)) and 1 or 0

      -- Arm Q3: duplicated bounds -- two chunks with identical final
      -- bounds are disambiguated by id in the signature; the second
      -- add stays incremental and equals stock.
      local cD1 = mk_chunk(20, Cube3(Point3(90, 0, 0), Point3(92, 2, 2)))
      local cD2 = mk_chunk(21, Cube3(Point3(90, 0, 0), Point3(92, 2, 2)))
      fake:add_region('rd1', Cube3(Point3(90, 0, 0), Point3(92, 2, 2)), b1, cD1)
      local hitsD = _c.incremental_hits
      fake:add_region('rd2', Cube3(Point3(90, 0, 0), Point3(92, 2, 2)), b1, cD2)
      local maskD = published.masks[#published.masks]
      local fullD = V258._stock_compute(fake)
      k.dup_bounds = (_c.incremental_hits == hitsD + 1
         and maskD:equals(fullD)
         and maskD:get_area() == fullD:get_area()) and 1 or 0

      -- Arm Q4: cancel + re-add -- a full removal (map + list, the
      -- parent-completion shape) sends the next add to stock (fresh
      -- attest), and the add after THAT is incremental again with a
      -- stock-equal mask.
      fake._sv._scaffolding_chunks[20] = nil
      for _, chunks in pairs(fake._sv._incomplete_chunks) do
         for i = #chunks, 1, -1 do
            if chunks[i] == 20 then table.remove(chunks, i) end
         end
      end
      local cR = mk_chunk(20, Cube3(Point3(90, 0, 0), Point3(92, 2, 2)))
      local stockR = _c.stock_computes
      fake:add_region('rr', Cube3(Point3(90, 0, 0), Point3(92, 2, 2)), b1, cR)
      local hitsR = _c.incremental_hits
      local cR2 = mk_chunk(22, Cube3(Point3(96, 0, 0), Point3(97, 1, 1)))
      fake:add_region('rr2', Cube3(Point3(96, 0, 0), Point3(97, 1, 1)), b1, cR2)
      local maskR = published.masks[#published.masks]
      local fullR = V258._stock_compute(fake)
      k.cancel_readd = (_c.stock_computes == stockR + 1
         and _c.incremental_hits == hitsR + 1
         and maskR:equals(fullR)) and 1 or 0

      -- Arm Q5: reentrant add bails to stock AND the published mask
      -- still equals a full recompute.
      local cN = mk_chunk(23, Cube3(Point3(100, 0, 0), Point3(101, 1, 1)))
      local bails0 = _c.reentrant_bails
      fake._sperf258_ctx = { chunk = cN }
      fake:add_region('rn', Cube3(Point3(100, 0, 0), Point3(101, 1, 1)), b1, cN)
      local maskN = published.masks[#published.masks]
      local fullN = V258._stock_compute(fake)
      k.reentrant_correct = (_c.reentrant_bails == bails0 + 1
         and maskN:equals(fullN)) and 1 or 0

      -- Arm Q2 (LAST; G-573: a generically destroyed entity does NOT
      -- revive): a registered chunk dies in place with no event. The
      -- repair must PERSISTENTLY exclude it while every live chunk --
      -- including one registered after the death -- appears in the
      -- published mask.
      local dead = { valid = true }
      local cQ3 = mk_chunk(18, Cube3(Point3(80, 0, 0), Point3(81, 1, 1)))
      cQ3.is_valid = function() return dead.valid end
      fake:add_region('rq3', Cube3(Point3(80, 0, 0), Point3(81, 1, 1)), b1, cQ3)
      dead.valid = false                              -- dies, and STAYS dead
      local dbQ2 = _c.dangling_blocked
      local cQ4 = mk_chunk(19, Cube3(Point3(84, 0, 0), Point3(85, 1, 1)))
      local okQ2 = pcall(function()
         fake:add_region('rq4', Cube3(Point3(84, 0, 0), Point3(85, 1, 1)), b1, cQ4)
      end)
      local maskD2 = published.masks[#published.masks]
      k.dead_chunk_failopen = (okQ2
         and _c.dangling_blocked >= dbQ2 + 1
         and maskD2:contains(Point3(84, 10, 0))
         and not maskD2:contains(Point3(80, 10, 0))) and 1 or 0
   end)
   radiant.entities.get_world_grid_location = saved_loc
   if not ok then
      error(err, 0)
   end
end

function V258.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v258'))
   _log = log

   -- Default ON since 2026-09-05 (SP-only via lib.mp_gate). The incremental
   -- path is guarded by the full input generation (list membership ->
   -- handle -> validity -> translated bounds) and the dangling
   -- compute+publish+notify transaction; kill switch mods.aoc.v258_fix=false.
   if radiant.util.get_config('v258_fix', true) == true then
      _fixture_on = radiant.util.get_config('v258_fixture', false) == true
      local ok, err = pcall(_install)
      log:always('PATCH v258_fix %s%s',
         ok and ('INSTALLED (incremental clip mask' .. (_fixture_on and ', fixture ON' or '') .. ')')
            or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
   else
      log:always('PATCH v258_fix SKIPPED (kill switch mods.aoc.v258_fix=false)')
   end

   if radiant.util.get_config('v258_telemetry', false) == true or _fixture_on then
      _start_telemetry(log)
   end

   if radiant.util.get_config('v258_cell', false) == true then
      local nonce = tostring(radiant.util.get_config('v258_nonce', 'none'))
      radiant.set_realtime_timer('v258 cell start', 25000, function()
         local k = { fast_equals_stock = -1, mutation_stock = -1,
                     completion_rearm = -1, dead_ctx_stock = -1,
                     control_seen = -1, removal_failopen = -1,
                     dead_chunk_failopen = -1, dup_bounds = -1,
                     cancel_readd = -1, reentrant_correct = -1, err = 0 }
         local okc, errc = pcall(_run_cell, k)
         if not okc then
            k.err = k.err + 1
            log:always('V258CELL korfel: %s', tostring(errc))
         end
         log:always('V258CELL RESULT nonce=%s sha=%s schema=4 fast_equals_stock=%d mutation_stock=%d completion_rearm=%d dead_ctx_stock=%d control_seen=%d removal_failopen=%d dead_chunk_failopen=%d dup_bounds=%d cancel_readd=%d reentrant_correct=%d err=%d',
            nonce, tostring(radiant.util.get_config('v258_sha', 'na')), k.fast_equals_stock, k.mutation_stock, k.completion_rearm,
            k.dead_ctx_stock, k.control_seen, k.removal_failopen,
            k.dead_chunk_failopen, k.dup_bounds, k.cancel_readd,
            k.reentrant_correct, k.err)
      end)
   end
end

return V258
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e728fd2e
