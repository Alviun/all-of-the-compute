--[[
   V-909 A builder placing building fixtures takes more of the same fixture along in its backpack (gate v909_fix, default
   OFF until its build-world fix/control; mods.aoc.v909_fix=true installs it; server, MPGate first; ACE only).

   ACE's build_item_type_on_structure (build_item_type_on_structure.lua:245-270) places one fixture per trip: find an
   item of the requested type, pick it up, walk to the nearest ghost of that type, reserve it, place it. Every fixture is
   a separate walk between the stockpile and the building; in the build world 10-11.5 % of all worker samples are these
   walks, and the dining hall's 22 fixtures (10 chairs, 4 tables) take 8-10 game hours.

   ACE already serves a fixture from the builder's own backpack: find_reachable_entity_type_anywhere returns at once for
   a carried or backpacked match (:111-142) and pickup_item_type takes it out of the backpack through the stock proxy.

   Fix: the compound factory keeps its stock sequence; its instantiate_action builds the node with one AOC step after
   the pickup (aoc:v909:stash_same_type, mixed into stonehearth:ai_pack:construction). At the stockpile that step puts
   the carried fixture into the backpack, picks up to MAX_EXTRA more items that pass the same pickup filter and lie
   ADJACENT to the builder, and takes the first fixture back into its hands. The builder does not move, so the rest of
   the chain (ghost path, reserve, place) runs on the plan it thought. Extras are capped by the town's open requests for
   that type minus the matching items other citizens carry or hold in their backpacks and the builder's own backpack,
   and by the free backpack slots. Only the ghost step's ai.BACK offset moves (4 -> 5); its PREV/BACK(2) neighbours
   keep theirs. Requests, leases, ghosts and placement are ACE's. MP and an entity without the step get the stock node.

   Adjacent only and through the stock RUN bodies: a sub-action executed from a step's run thinks on the planned state
   of that point (carrying the fixture), not the live one (c152/c153: every pickup_item_into_backpack stayed dead,
   'already carrying'), and ai.CURRENT does not exist in a run (c155). Planned walks to farther extras (c156/c157,
   priority forms of the step) gave no build-time gain and were removed on Alviun's word (2026-11-05).
]]

local MPGate = require 'lib.mp_gate'

local V909 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v909'))
local _installed = false
local _c = { nodes = 0, nodes_stock = 0, plans = 0, no_need = 0, no_room = 0, no_candidates = 0, stashed = 0,
             extras_planned = 0, extras_picked = 0, extras_gone = 0, timeouts = 0, mp = 0, faults = 0, delivered = 0,
             not_adjacent = 0, marked = 0, idle_kept = 0 }
V909.counters = _c
V909._cell_active = false
V909.FACTORY = 'stonehearth_ace:actions:build_item_type_on_structure'
V909.STASH = 'aoc:actions:v909:stash_same_type'
V909.STEP = 'aoc:v909:stash_same_type'
V909.PACK = 'stonehearth:ai_pack:construction'
V909.RADIUS = 2   -- search cube around the builder; only adjacent items are taken
-- Stock's idle form DropCarryingWhenIdle ('stonehearth:idle', priority 1) is ready whenever the hands or the BACKPACK
-- hold anything and then drops the whole backpack on the ground within 3 blocks (drop_backpack_contents_on_ground;
-- ACE only adds one idle breath first). Between two placements the builder re-thinks its next chain, the idle form
-- wins that gap and the stashed fixtures land on the floor of the building (Alviun, c156); a restock errand, patrol
-- or workshop also starts with that dump. Both stock bodies (the idle form's think and the dump's run) belong to V-839,
-- which keeps a backpack through a registered hold: V-909's hold keeps it while the hands are empty and the backpack
-- holds only fixtures V-909 stashed for this builder that the town still needs, for at most KEEP_S game seconds;
-- anything else in the backpack, a need that went away or an old stash: stock.
V909.KEEP_S = 7200   -- two game hours
local _stashed = setmetatable({}, { __mode = 'k' })   -- item -> { owner = builder id, at = game seconds }
V909.MAX_EXTRA = 4

-- the exact ACE sequence (build_item_type_on_structure.lua:246-270) and the field each placeholder reads. In the game a
-- placeholder prints as 'Placeholder <address> : __call.<field>' (c128), so its BACK offset cannot be read back; the
-- file is identified instead by two ACE bodies in it that no AOC patch wraps.
local WANT = { 'stonehearth:abort_on_event_triggered', 'stonehearth:find_reachable_entity_type_anywhere',
               'stonehearth:pickup_item_type', 'stonehearth:goto_entity_type', 'stonehearth:reserve_entity',
               'stonehearth:place_carrying_on_structure_adjacent' }
local WANT_ARGS = {
   [2] = { filter_fn = 'iconic_filter' },
   [3] = { filter_fn = 'iconic_filter', owner_player_id = 'owner_player_id' },
   [4] = { filter_fn = 'ghost_filter' },
   [5] = { entity = 'destination_entity' },
   [6] = { ghost = 'destination_entity' },
}
local WANT_KEYS = { [2] = 'description,filter_fn,material', [3] = 'description,filter_fn,owner_player_id',
                    [4] = 'description,filter_fn', [5] = 'entity', [6] = 'ghost' }
local GHOST_STEP = 4
local SRC = 'stonehearth_ace/ai/actions/build_item_type_on_structure.lua'

local function _keys(t)
   local k = {}
   for name in pairs(t or {}) do k[#k + 1] = name end
   table.sort(k)
   return table.concat(k, ',')
end
local PINS = {
   start = { SRC, 239, 242, '1967ee65:332' },
   _on_items_changed = { SRC, 183, 190, 'df7017e6:211' },
}
V909.PINS = PINS

local function _matches(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

-- the field a placeholder reads: its text after the last '.'. The game's C++ placeholder prints as
-- 'Placeholder (<address> : __call.<field>)' (c151, userdata, 58 bytes), so a closing parenthesis, trailing NULs and
-- whitespace are ignored.
local function _field(v)
   return (tostring(v):gsub('[%z%s%)]+$', '')):match('%.([%w_]+)$')
end

-- what a step argument really is, for the SKIPPED row: type, length, the text with control bytes escaped, the last bytes
local function _describe(v)
   local okT, s = pcall(tostring, v)
   s = okT and s or ('<tostring failed: ' .. tostring(s) .. '>')
   local tail = {}
   for i = math.max(1, #s - 5), #s do tail[#tail + 1] = string.format('%02X', s:byte(i)) end
   local text = (s:sub(1, 120):gsub('%c', function(c) return '\\' .. c:byte() end))
   return string.format('%s len=%d text=[%s] tail=%s', type(v), #s, text, table.concat(tail, ' '))
end
V909._field = _field

local function _check(seq, base)
   for name, pin in pairs(PINS) do
      local ok, why = _matches(rawget(base, name), pin)
      assert(ok, name .. ' is not the pinned ACE body: ' .. tostring(why))
   end
   assert(#seq == #WANT, 'build_item_type_on_structure sequence has ' .. tostring(#seq) .. ' steps')
   for i, name in ipairs(WANT) do
      assert(seq[i].name == name, 'build_item_type_on_structure step ' .. i .. ' is ' .. tostring(seq[i].name))
   end
   for i, want in pairs(WANT_ARGS) do
      for k, v in pairs(want) do
         local arg = seq[i].args[k]
         local got = _field(arg)
         assert(got == v, 'step ' .. i .. ' ' .. k .. ' reads ' .. tostring(got) .. ' (' .. _describe(arg) .. ')')
      end
   end
   for i, keys in pairs(WANT_KEYS) do
      assert(_keys(seq[i].args) == keys, 'step ' .. i .. ' arguments are ' .. _keys(seq[i].args))
   end
   assert(seq[GHOST_STEP].args.description == 'find ghost for iconic', 'ghost step description changed')
end

local function _has_step(entity)
   local aic = entity and entity:get_component('stonehearth:ai')
   local rc = aic and rawget(aic, '_ref_counts')
   return rc ~= nil and rc:get_ref_count(V909.STASH) > 0
end
V909._has_step = _has_step

local function _uri_matches(entry, uri)
   if entry.iconic_uri == uri then return true end
   if entry.require_exact then return false end
   local alt = radiant.entities.get_alternate_uris(entry.iconic_uri)
   return alt ~= nil and alt[uri] ~= nil
end

-- open requests for this uri in the builder's town, minus matching items other citizens carry or hold in a backpack
function V909._room_for_more(entity, uri)
   local pid = radiant.entities.get_work_player_id(entity)
   local town = stonehearth.town:get_town(pid)
   if not town then return 0 end
   local open = 0
   for _, entry in pairs(town:get_requested_build_placement_tasks() or {}) do
      if _uri_matches(entry, uri) then open = open + (entry.count or 0) end
   end
   local held = 0
   local pop = stonehearth.population:get_population(pid)
   local cits = pop and pop:get_citizens()
   if cits then
      local me = entity:get_id()
      for _, c in cits:each() do
         if c and c:is_valid() and c:get_id() ~= me then
            local carried = radiant.entities.get_carrying(c)
            if carried and carried:get_uri() == uri then held = held + 1 end
            local sc = c:get_component('stonehearth:storage')
            if sc then
               for _, it in pairs(sc:get_items() or {}) do
                  if it:get_uri() == uri then held = held + 1 end
               end
            end
         end
      end
   end
   return open - 1 - held
end

local function _cube(pos)
   local R = V909.RADIUS
   return _radiant.csg.Cube3(_radiant.csg.Point3(pos.x - R, pos.y - 2, pos.z - R),
                             _radiant.csg.Point3(pos.x + R + 1, pos.y + 3, pos.z + R + 1))
end

local function _own_same(sc, uri)
   local n = 0
   for _, it in pairs(sc and sc:get_items() or {}) do if it:get_uri() == uri then n = n + 1 end end
   return n
end

-- in-place form, run time at the stockpile: the carried fixture and the ADJACENT extras worth taking, nearest first
function V909.plan(entity, filter_fn)
   _c.plans = _c.plans + 1
   local carried = radiant.entities.get_carrying(entity)
   if not carried or not carried:is_valid() or type(filter_fn) ~= 'function' then _c.no_need = _c.no_need + 1 return nil end
   local sc = entity:get_component('stonehearth:storage')
   local more = V909._room_for_more(entity, carried:get_uri()) - _own_same(sc, carried:get_uri())
   if more <= 0 then _c.no_need = _c.no_need + 1 return nil end
   local free = sc and (sc:get_capacity() - sc:get_num_items() - 1) or 0
   if free <= 0 then _c.no_room = _c.no_room + 1 return nil end
   local n = math.min(V909.MAX_EXTRA, more, free)
   local pos = radiant.entities.get_world_grid_location(entity)
   if not pos then _c.no_candidates = _c.no_candidates + 1 return nil end
   local cid = carried:get_id()
   local cand = {}
   for _, e in pairs(radiant.terrain.get_entities_in_cube(_cube(pos)) or {}) do
      if e:get_id() ~= cid and filter_fn(e) and stonehearth.ai:can_acquire_ai_lease(e, entity) then
         local p = radiant.entities.get_world_grid_location(e)
         if p then
            if radiant.entities.is_adjacent_to(entity, e) then
               cand[#cand + 1] = { e = e, d = p:distance_to_squared(pos) }
            else
               _c.not_adjacent = _c.not_adjacent + 1
            end
         end
      end
   end
   if #cand == 0 then _c.no_candidates = _c.no_candidates + 1 return nil end
   table.sort(cand, function(a, b) if a.d ~= b.d then return a.d < b.d end return a.e:get_id() < b.e:get_id() end)
   local extras = {}
   for i = 1, math.min(n, #cand) do extras[i] = cand[i].e end
   _c.extras_planned = _c.extras_planned + #extras
   return { carried = carried, carried_id = cid, extras = extras, start = pos }
end

-- an adjacent extra still lies in the world, still passes the filter and is still free for this builder
function V909.still_free(entity, item, filter_fn)
   local ok = item:is_valid() and radiant.entities.get_world_grid_location(item) ~= nil and filter_fn(item)
      and stonehearth.ai:can_acquire_ai_lease(item, entity) and radiant.entities.is_adjacent_to(entity, item)
   if not ok then _c.extras_gone = _c.extras_gone + 1 end
   return ok
end

function V909.picked(entity)
   _c.extras_picked = _c.extras_picked + 1
end

local function _receipt()
   if V909._cell_active or _c.delivered ~= 0 or _c.extras_picked == 0 then return end
   _c.delivered = 1
   pcall(function() log:always('V909 DELIVERED #1 a builder took more of the same fixture along in its backpack') end)
end

function V909.done(entity, plan)
   _c.stashed = _c.stashed + 1
   _receipt()
end

local function _now()
   local ok, t = pcall(function() return stonehearth.calendar:get_elapsed_time() end)
   return ok and type(t) == 'number' and t or 0
end

-- a fixture V-909 put into this builder's backpack (the idle hold below keeps it while it is needed)
function V909.mark(entity, item)
   if item and item:is_valid() then
      _stashed[item] = { owner = entity:get_id(), at = _now() }
      _c.marked = _c.marked + 1
   end
end

-- true while the backpack holds only fixtures V-909 stashed for this builder, within KEEP_S, that the town still needs
-- (open requests minus what other citizens carry or hold covers every one of them)
function V909.keeps_backpack(entity)
   if radiant.entities.get_carrying(entity) then return false end
   local sc = entity:get_component('stonehearth:storage')
   if not sc or sc:is_empty() then return false end
   local now, me, per = _now(), entity:get_id(), {}
   for _, it in pairs(sc:get_items() or {}) do
      local s = _stashed[it]
      if not s or s.owner ~= me or now - s.at > V909.KEEP_S then return false end
      local uri = it:get_uri()
      per[uri] = (per[uri] or 0) + 1
   end
   for uri, n in pairs(per) do
      -- _room_for_more counts the one in hand (open - 1 - held elsewhere); here the hands are empty
      if V909._room_for_more(entity, uri) + 1 < n then return false end
   end
   return true
end

-- the hold rides V-839's seam on stock's idle drop and backpack dump (one owner of those two bodies; V-839 installs
-- first): without it the stashed fixtures would be dropped between placements, so V-909 installs only with it
local function _register_hold()
   local V839 = require 'patches.v839_combatdrop'
   assert(type(V839) == 'table' and type(V839.add_hold) == 'function' and V839.is_active(),
      'needs v839_fix (V-839 owns the idle drop and backpack dump seam the hold uses)')
   V839.add_hold('v909', function(entity)
      if MPGate.latched() then return false end
      local keep = V909.keeps_backpack(entity)
      if keep then _c.idle_kept = _c.idle_kept + 1 end
      return keep
   end)
end
function V909._install()
   local svc = stonehearth.ai
   assert(type(svc) == 'table' and type(svc.create_activity) == 'function' and type(svc.create_compound_action_node) == 'function',
      'AiService surface missing')
   local f = radiant.mods.load_script(V909.FACTORY)
   assert(type(f) == 'table' and type(rawget(f, '_activity_sequence')) == 'table', V909.FACTORY .. ' is not a compound factory')
   local base = rawget(f, '_base_action')
   assert(type(base) == 'table' and base.does == 'stonehearth_ace:build_item_type_on_structure', V909.FACTORY .. ' does ' .. tostring(base and base.does))
   assert(rawget(f, 'instantiate_action') == nil and rawget(f, '_aoc_v909') == nil, V909.FACTORY .. ' already patched')
   local d = debug.getinfo(f.instantiate_action, 'S')
   assert(tostring(d.short_src):find('compound_action_factory', 1, true) and d.linedefined == 68 and d.lastlinedefined == 76,
      'instantiate_action is not the stock body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined))
   local seq = rawget(f, '_activity_sequence')
   _check(seq, base)
   local pack = radiant.resources.load_json(V909.PACK)
   local have = false
   for _, a in ipairs(type(pack) == 'table' and pack.actions or {}) do if a == V909.STASH then have = true end end
   assert(have, V909.STASH .. ' not in ' .. V909.PACK .. ' (mixinto missing)')
   local stash = radiant.mods.load_script(V909.STASH)
   assert(type(stash) == 'table' and stash.does == V909.STEP, 'step action missing')
   local seq2 = { seq[1], seq[2], seq[3],
                  svc:create_activity(V909.STEP, { filter_fn = svc.BACK(4).iconic_filter, owner_player_id = svc.BACK(4).owner_player_id }),
                  svc:create_activity('stonehearth:goto_entity_type', { filter_fn = svc.BACK(5).ghost_filter, description = 'find ghost for iconic' }),
                  seq[5], seq[6] }
   rawset(stash, '_aoc_v909', V909)
   -- without the backpack hold the stashed fixtures would be dropped between placements: install both or neither
   _register_hold()
   local orig = f.instantiate_action
   rawset(f, '_aoc_v909', true)
   rawset(f, 'instantiate_action', function(self, entity, debug_route, parent_node)
      local latched = MPGate.latched()
      if latched or not _has_step(entity) then
         if latched then _c.mp = _c.mp + 1 end
         _c.nodes_stock = _c.nodes_stock + 1
         return orig(self, entity, debug_route, parent_node)
      end
      _c.nodes = _c.nodes + 1
      return stonehearth.ai.create_compound_action_node(entity, debug_route, rawget(self, '_base_action'), seq2,
         rawget(self, '_think_output_placeholders'), parent_node, rawget(self, '_disable_preemption'))
   end)
end

function V909.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v909_fix', false) ~= true then
      log:always('PATCH v909_fix SKIPPED (default off; mods.aoc.v909_fix=true installs it)')
      return
   end
   local ok, err = pcall(function()
      assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
      V909._install()
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v909', _c) end) end
   log:always('PATCH v909_fix %s', ok and 'INSTALLED (a builder takes more of the same fixture along in its backpack)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V909
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 17e3e7f2
