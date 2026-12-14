--[[
   V-630 legacy-list cell (route aoc:drive_v630 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only) for patches/v630_legacylist.lua (gate v630_legacy_fix).

   Every hunt is a REAL ACE EggHunt script controller (stonehearth_ace:game_master:encounters:firstbloom:egg_hunt) started
   with the authored egg data of ACE's own encounter JSON and an inert ctx (encounter/arc stand-ins count music stops and
   out edges; bulletins dropped), so the shipped start/start_hunt build the count-down list and register the shipped
   listener. Eggs are consumed through their own TransformComponent: a reveal is request_transform (what the reveal
   command's call handler runs), a collection is transform(citizen) (what the collect action runs at completion); both
   reach the hunt through transform_firstbloom_egg_hunt.lua's real 'firstbloom:egg_hunt' event.
   Steered hunts keep the class's own _create_egg (placement, RNG, water check) and only choose the uri per count-down
   index (practice: 5/6/8 a basket, the rest the plain egg), so the agent's C2 sequence is reproducible. Unsteered hunts
   run the shipped producer unchanged.

   One synchronous RPC per command; each creates, judges and destroys its own hunt, so no timer can fire inside it:
     seq             practice, steered: Re5 (fields), Cf1 Ce3 Ce1 Re8 Re6 (audit), Ce2 Ce4 Ce7 Cf2 Cf3 (audit, end)
     deadline        practice, steered: the six C2 ops, then the duration timer's bound target _end_hunt
     parity          easy, steered without hidden eggs: all 12 collected in a zig-zag key order (stock scores every one)
     rebind {layout} practice, steered: the load boundary emulated in place as in the V-628 cell (shipped listener
                     dropped, restore + post_activate re-bind through V-628); layout 'desc' first re-lays the list with
                     its keys inserted descending (an emulated restore order; the native deserializer's order is not
                     established); then the eleven seq ops through the re-bound listener
     natural {key}   practice/easy/normal/hard, unsteered: list shape, every hidden egg revealed, then every egg collected,
                     both in descending key order
   Each hunt carries the saved marker _sv._aoc_v630_cell and the RPC raises the V-630/V-628 _cell_active flags, so the
   products book cell counters only. Counters come back as deltas over the command (lc_*: V-630, rc_*: V-628). Flags are
   numbers (1/0); a reply never uses the key `n`.
]]

local CELL = {}
local CMD = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v630_cell'))

local ALIAS = 'stonehearth_ace:game_master:encounters:firstbloom:egg_hunt'
local MODULE = 'stonehearth_ace.services.server.game_master.controllers.encounters.firstbloom.egg_hunt_encounter'
local ENC = '/stonehearth_ace/data/gm/campaigns/firstbloom/arcs/trigger/encounters/'
local EVENT = 'firstbloom:egg_hunt'
local BASKET = 'stonehearth_ace:gizmos:firstbloom:hunt_egg:basket'
local SIZES = {
   practice = { file = 'practice_egg_hunt.json' },
   easy = { file = 'egg_hunt_quest_easy.json' },
   normal = { file = 'egg_hunt_quest.json' },
   hard = { file = 'egg_hunt_quest_hard.json' },
}
-- The agent's C2 sequence (count-down indices): on the stock list the e6 reveal overwrites e7's slot.
local C2_HIDDEN = { [5] = true, [6] = true, [8] = true }
local C2_FIRST = 'Re5'
local C2_MID = 'Cf1 Ce3 Ce1 Re8 Re6'
local C2_TAIL = 'Ce2 Ce4 Ce7 Cf2 Cf3'
local PARITY_OPS = 'Ce12 Ce1 Ce11 Ce2 Ce10 Ce3 Ce9 Ce4 Ce8 Ce5 Ce7 Ce6'
local TRACE_MAX = 600

local function _valid(e) return e ~= nil and e.is_valid ~= nil and e:is_valid() end

local function _copy(t)
   if type(t) ~= 'table' then return t end
   local c = {}
   for k, v in pairs(t) do c[k] = _copy(v) end
   return c
end

local function _append(s, item)
   if s == '' then return tostring(item) end
   return s .. ',' .. tostring(item)
end

-- The authored hunt data; the loaded JSON is a shared cache, so the hunt gets a copy without bulletins.
local function _info(file)
   local j = radiant.resources.load_json(ENC .. file)
   assert(type(j) == 'table' and type(j['firstbloom:egg_hunt_info']) == 'table', 'no egg hunt info in ' .. file)
   local info = _copy(j['firstbloom:egg_hunt_info'])
   info.bulletins = nil
   return info
end

local function _ctx(out)
   out.music_stops = 0
   out.edges = 0
   return {
      player_id = 'player_1',
      encounter = { stop_encounter_music = function() out.music_stops = out.music_stops + 1 end },
      arc = { trigger_next_encounter = function() out.edges = out.edges + 1 end },
   }
end

local function _citizen()
   local c
   for _, e in stonehearth.population:get_population('player_1'):get_citizens():each() do
      c = e
      break
   end
   assert(_valid(c), 'no citizen for player_1')
   return c
end

local function _stat(c)
   local sc = c:get_component('stonehearth_ace:statistics')
   return sc and tonumber(sc:get_stat('totals', 'firstbloom_eggs_collected', 0)) or 0
end

local function _loc(e)
   local l = _valid(e) and radiant.entities.get_world_grid_location(e)
   return l and string.format('%d,%d,%d', l.x, l.y, l.z) or 'nil'
end

local function _timer_active(t)
   if t == nil then return -1 end
   local ok, v = pcall(function() return t:is_active() end)
   if not ok then return -1 end
   return v and 1 or 0
end

local function _expire(t)
   if t == nil then return -1 end
   local ok, v = pcall(function() return t:get_expire_time() end)
   return ok and tonumber(v) or -1
end

local function _sorted_keys(list)
   local keys = {}
   for k in pairs(list) do keys[#keys + 1] = k end
   table.sort(keys, function(a, b)
      if type(a) == type(b) and type(a) == 'number' then return a < b end
      return tostring(a) < tostring(b)
   end)
   return keys
end

-- count, highest key, all keys numeric, border (#)
local function _shape(list)
   local count, maxk, numeric = 0, 0, true
   for k in pairs(list) do
      count = count + 1
      if type(k) ~= 'number' then numeric = false elseif k > maxk then maxk = k end
   end
   return count, maxk, numeric, #list
end

local function _track(st, name, e)
   st.by[name] = e
   st.owned[#st.owned + 1] = e
   if _valid(e) then st.name_of[e:get_id()] = name end
end

-- 'hidden' (reveals into an egg), 'egg' (collected), 'not_ready' (no transform options) or 'invalid'
local function _kind(e)
   if not _valid(e) then return 'invalid', nil end
   local tc = e:get_component('stonehearth_ace:transform')
   local data = tc and tc:get_transform_options()
   if type(data) ~= 'table' then return 'not_ready', tc end
   if type(data.transform_uri) == 'string' and data.transform_uri ~= '' then return 'hidden', tc end
   return 'egg', tc
end

local function _preflight(out)
   local C = radiant.mods.require(MODULE)
   assert(type(C) == 'table', 'EggHunt class missing')
   out.wrapped_n = rawget(C, '_aoc_v630_legacy') == true and 1 or 0
   out.v628_n = rawget(C, '_aoc_v628') == true and 1 or 0
   assert(out.v628_n == 1, 'V-628 is not installed on the EggHunt class')
   local MPG = require 'lib.mp_gate'
   assert(not MPG.latched(), 'MP gate latched')
   return C, _citizen()
end

-- A real hunt. steer: count-down index -> true for a basket; nil runs the shipped producer unchanged.
local function _start(st, C, sz, steer)
   local out = st.out
   local info = _info(sz.file)
   st.info = info
   out.amount = info.eggs.amount
   local tiers = info.tiers
   out.last_tier = tostring(tiers[#tiers])
   local hunt = radiant.create_controller(ALIAS)
   assert(hunt, 'create_controller returned nothing')
   st.hunt = hunt
   hunt._sv._aoc_v630_cell = true   -- saved provenance marker: the product books this hunt as cell traffic
   if steer then
      local create = rawget(C, '_create_egg')
      local amount, made = info.eggs.amount, 0
      hunt._create_egg = function(self, uri)
         made = made + 1
         local idx = amount - made + 1
         local e
         if steer[idx] then
            e = create(self, BASKET, { town = { BASKET }, wild = { BASKET } })
         else
            e = create(self, uri, {})
         end
         _track(st, 'e' .. idx, e)
         return e
      end
   end
   local ok, err = pcall(hunt.start, hunt, _ctx(out), info)
   hunt._create_egg = nil
   st.timer0 = hunt._sv.duration
   if not steer and type(hunt._sv.eggs) == 'table' then
      for _, k in ipairs(_sorted_keys(hunt._sv.eggs)) do _track(st, 'k' .. tostring(k), hunt._sv.eggs[k]) end
   end
   if not ok then error(err, 0) end
end

-- The list right after start (prefix a_) and the steering check.
local function _fixture(st, steer)
   local hunt, out = st.hunt, st.out
   local list = hunt._sv.eggs
   local count, maxk, numeric, border = _shape(list)
   out.a_count, out.a_max_key, out.a_border, out.a_holes = count, maxk, border, maxk - count
   out.a_numeric_n = numeric and 1 or 0
   local km, hidden, not_ready = {}, 0, 0
   for _, k in ipairs(_sorted_keys(list)) do
      local e = list[k]
      km[#km + 1] = tostring(k) .. '=' .. tostring(_valid(e) and st.name_of[e:get_id()] or '?')
      local kind = _kind(e)
      if kind == 'hidden' then hidden = hidden + 1 elseif kind ~= 'egg' then not_ready = not_ready + 1 end
   end
   out.a_keymap = table.concat(km, ' ')
   out.a_hidden = hidden
   out.a_not_ready = not_ready
   if steer then
      local good = 1
      for idx = 1, out.amount do
         local kind = _kind(st.by['e' .. idx])
         if kind ~= 'hidden' and kind ~= 'egg' then good = 0 end
         if (kind == 'hidden') ~= (steer[idx] == true) then good = 0 end
      end
      out.a_steer_ok_n = good
   end
   out.a_listener_n = hunt._listener ~= nil and 1 or 0
   out.a_timer_active_n = _timer_active(st.timer0)
   out.a_expire = _expire(st.timer0)
   out.a_marker_n = hunt._sv._aoc_v630_cell == true and 1 or 0
   out.a_sv_plain_n = (getmetatable(hunt._sv) == nil and getmetatable(list) == nil) and 1 or 0
end

local function _refuse(out, op, why)
   out.op_refused = out.op_refused + 1
   out.refused = _append(out.refused, op .. '=' .. tostring(why))
   return false
end

local function _reveal(st, name, op)
   local out = st.out
   local e = st.by[name]
   local kind, tc = _kind(e)
   if kind ~= 'hidden' then return _refuse(out, op, kind) end
   local form
   local l = radiant.events.listen(e, 'stonehearth_ace:on_transformed', function(ev)
      form = ev and ev.transformed_form
   end)
   local ok, err = pcall(function() tc:request_transform('player_1') end)
   pcall(function() l:destroy() end)
   if not ok then error(err, 0) end
   out.reveals = out.reveals + 1
   if not _valid(form) then
      out.reveal_missing = out.reveal_missing + 1
      return false
   end
   if _valid(e) then out.hidden_left = out.hidden_left + 1 end
   st.nf = st.nf + 1
   local fname = 'f' .. st.nf
   _track(st, fname, form)
   st.form_of[name] = fname
   return true
end

local function _collect(st, name, op, citizen)
   local out = st.out
   local e = st.by[name]
   local kind, tc = _kind(e)
   if kind ~= 'egg' then return _refuse(out, op, kind) end
   local s0 = st.hunt._sv.score
   tc:transform(citizen, nil)
   out.collects = out.collects + 1
   if st.hunt._sv.score == s0 then
      out.unscored = out.unscored + 1
      out.unscored_names = _append(out.unscored_names, name)
   end
   if _valid(e) then out.collect_alive = out.collect_alive + 1 end
   return true
end

-- Plays R<name>/C<name> ops; after each op the border and the highest key are recorded.
local function _play(st, ops, citizen)
   local out = st.out
   local trace = {}
   for op in ops:gmatch('%S+') do
      local kind, name = op:sub(1, 1), op:sub(2)
      if st.by[name] == nil then
         _refuse(out, op, 'unknown')
      elseif kind == 'R' then
         _reveal(st, name, op)
      else
         _collect(st, name, op, citizen)
      end
      local list = st.hunt._sv.eggs
      if type(list) == 'table' then
         local count, maxk, _, border = _shape(list)
         if border < maxk then out.below_steps = out.below_steps + 1 end
         trace[#trace + 1] = string.format('%s:%d/%d/%d', op, border, maxk, count)
      end
   end
   local t = table.concat(trace, ' ')
   out.trace = (out.trace == '') and t or (out.trace .. ' ' .. t)
   if #out.trace > TRACE_MAX then out.trace = out.trace:sub(1, TRACE_MAX) end
end

-- Live tracked entities the list does not hold (lost), dead listed entries (stale), duplicates.
local function _audit(st, p)
   local out = st.out
   local listed, stale, dup, valid = {}, 0, 0, 0
   for _, v in pairs(st.hunt._sv.eggs or {}) do
      if _valid(v) then
         local id = v:get_id()
         if listed[id] then dup = dup + 1 end
         listed[id] = true
         valid = valid + 1
      else
         stale = stale + 1
      end
   end
   local lost = {}
   for _, e in ipairs(st.owned) do
      if _valid(e) and not listed[e:get_id()] then lost[#lost + 1] = tostring(st.name_of[e:get_id()]) end
   end
   table.sort(lost)
   out[p .. 'listed'] = valid
   out[p .. 'stale'] = stale
   out[p .. 'dup'] = dup
   out[p .. 'lost_count'] = #lost
   out[p .. 'lost'] = table.concat(lost, ',')
end

local function _end_facts(st, citizen, stat0)
   local hunt, out = st.hunt, st.out
   out.score = tonumber(hunt._sv.score) or -1
   out.finished_n = hunt._sv.already_finished and 1 or 0
   out.tier = tostring(hunt._sv.resolved_out_edge)
   out.top_tier_n = (hunt._sv.resolved_out_edge ~= nil and tostring(hunt._sv.resolved_out_edge) == out.last_tier) and 1 or 0
   out.stat_delta = _stat(citizen) - stat0
   out.timer_left_n = hunt._sv.duration ~= nil and 1 or 0
   local count, maxk = _shape(hunt._sv.eggs or {})
   out.end_count, out.end_max_key = count, maxk
end

-- The facts around the first consumption: references in key order, positions, timer, score, _info, ctx.
local function _fields_before(st)
   local hunt = st.hunt
   local f = { list = hunt._sv.eggs, timer = hunt._sv.duration, info = hunt._sv._info, ctx = hunt._sv.ctx, ids = {}, ents = {}, locs = {} }
   f.expire = _expire(f.timer)
   for _, k in ipairs(_sorted_keys(f.list)) do
      local e = f.list[k]
      local id = _valid(e) and e:get_id() or -1
      f.ids[#f.ids + 1] = id
      f.ents[id] = e
      f.locs[id] = _loc(e)
   end
   return f
end

local function _fields_after(st, f, consumed_id, form)
   local hunt, out = st.hunt, st.out
   local list = hunt._sv.eggs
   local count, maxk, _, border = _shape(list)
   out.f_count, out.f_max_key, out.f_border = count, maxk, border
   out.f_dense_n = (count == maxk) and 1 or 0
   out.f_list_replaced_n = rawequal(list, f.list) and 0 or 1
   local form_id = _valid(form) and form:get_id() or -2
   local want, now = {}, {}
   for i, id in ipairs(f.ids) do want[i] = (id == consumed_id) and form_id or id end
   for _, k in ipairs(_sorted_keys(list)) do
      local e = list[k]
      now[#now + 1] = _valid(e) and e:get_id() or -1
   end
   out.f_order_kept_n = table.concat(want, ',') == table.concat(now, ',') and 1 or 0
   local moved = 0
   for id, e in pairs(f.ents) do
      if id ~= consumed_id and _loc(e) ~= f.locs[id] then moved = moved + 1 end
   end
   out.f_moved = moved
   out.f_form_at_egg_n = (_valid(form) and _loc(form) == f.locs[consumed_id]) and 1 or 0
   out.f_timer_same_n = rawequal(hunt._sv.duration, f.timer) and 1 or 0
   out.f_timer_active_n = _timer_active(f.timer)
   out.f_expire_same_n = (_expire(f.timer) == f.expire and f.expire ~= -1) and 1 or 0
   out.f_info_same_n = rawequal(hunt._sv._info, f.info) and 1 or 0
   out.f_ctx_same_n = rawequal(hunt._sv.ctx, f.ctx) and 1 or 0
   out.f_score = tonumber(hunt._sv.score) or -1
end

function CMD.seq(st, out)
   local C, citizen = _preflight(out)
   _start(st, C, SIZES.practice, C2_HIDDEN)
   _fixture(st, C2_HIDDEN)
   local stat0 = _stat(citizen)
   local e5 = st.by.e5
   local e5_id = _valid(e5) and e5:get_id() or -3
   local f = _fields_before(st)
   _play(st, C2_FIRST, citizen)
   _fields_after(st, f, e5_id, st.by.f1)
   _play(st, C2_MID, citizen)
   _audit(st, 'm_')
   _play(st, C2_TAIL, citizen)
   _audit(st, 'z_')
   _end_facts(st, citizen, stat0)
end

function CMD.deadline(st, out)
   local C, citizen = _preflight(out)
   _start(st, C, SIZES.practice, C2_HIDDEN)
   _fixture(st, C2_HIDDEN)
   local stat0 = _stat(citizen)
   _play(st, C2_FIRST .. ' ' .. C2_MID, citizen)
   _audit(st, 'm_')
   -- the deadline: the duration timer's bound target (radiant.bind(self, '_end_hunt')); the hunt's destroy kills the timer
   st.hunt:_end_hunt()
   local orphans = {}
   for _, e in ipairs(st.owned) do
      if _valid(e) then orphans[#orphans + 1] = tostring(st.name_of[e:get_id()]) end
   end
   table.sort(orphans)
   out.d_orphans = #orphans
   out.d_orphan_names = table.concat(orphans, ',')
   _end_facts(st, citizen, stat0)
end

function CMD.parity(st, out)
   local C, citizen = _preflight(out)
   _start(st, C, SIZES.easy, {})
   _fixture(st, {})
   local stat0 = _stat(citizen)
   _play(st, PARITY_OPS, citizen)
   _audit(st, 'z_')
   _end_facts(st, citizen, stat0)
end

function CMD.rebind(st, out, arg)
   local layout = type(arg) == 'table' and arg.layout or 'same'
   assert(layout == 'same' or layout == 'desc', 'unknown layout ' .. tostring(layout))
   out.layout = layout
   local C, citizen = _preflight(out)
   _start(st, C, SIZES.practice, C2_HIDDEN)
   _fixture(st, C2_HIDDEN)
   local hunt = st.hunt
   -- the load boundary as the V-628 cell emulates it: the transient listener is gone, the saved _sv stays
   if hunt._listener then
      hunt._listener:destroy()
      hunt._listener = nil
   end
   if layout == 'desc' then
      local list = hunt._sv.eggs
      local keys = _sorted_keys(list)
      local relaid = {}
      for i = #keys, 1, -1 do relaid[keys[i]] = list[keys[i]] end
      hunt._sv.eggs = relaid
   end
   local count, maxk, _, border = _shape(hunt._sv.eggs)
   out.b_count, out.b_max_key, out.b_border = count, maxk, border
   hunt:restore()
   hunt:post_activate()
   out.b_rebound_n = hunt._aoc_v628_listener ~= nil and 1 or 0
   out.b_shipped_listener_n = hunt._listener ~= nil and 1 or 0
   local stat0 = _stat(citizen)
   _play(st, C2_FIRST .. ' ' .. C2_MID, citizen)
   _audit(st, 'm_')
   _play(st, C2_TAIL, citizen)
   _audit(st, 'z_')
   _end_facts(st, citizen, stat0)
end

function CMD.natural(st, out, arg)
   local key = type(arg) == 'table' and arg.key or nil
   local sz = SIZES[tostring(key)]
   assert(sz, 'unknown size ' .. tostring(key))
   out.key = tostring(key)
   local C, citizen = _preflight(out)
   -- V-1160 (tools/cells/eggnil.ps1): `unplaced` new citizens of the player's population that are never put into the
   -- world, so ACE's own _create_egg draws a citizen without a location in its first way of placing an egg. They are
   -- destroyed when the hunt has started, whatever its start did.
   local unplaced = {}
   local want = math.floor(tonumber(type(arg) == 'table' and arg.unplaced or 0) or 0)
   if want > 0 then
      local pop = stonehearth.population:get_population('player_1')
      for _ = 1, want do unplaced[#unplaced + 1] = pop:create_new_citizen() end
   end
   out.unplaced = #unplaced
   local V1160
   pcall(function() V1160 = require 'patches.v1160_eggplace' end)
   local function v1160_row()
      local c = V1160 and V1160.counters or nil
      return c and string.format('eggs=%d no_place=%d placed_after=%d given_up=%d', c.eggs, c.no_place, c.placed_after, c.given_up) or 'absent'
   end
   local function drop_unplaced()
      local gone = 0
      for i, e in ipairs(unplaced) do
         if e and e:is_valid() then
            if pcall(radiant.entities.destroy_entity, e) then gone = gone + 1 end
         end
         unplaced[i] = nil
      end
      out.unplaced_gone = gone
   end
   if V1160 then V1160._cell_active = true end
   local okS, errS = pcall(_start, st, C, sz, nil)
   if V1160 then V1160._cell_active = false end
   out.v1160 = v1160_row()
   drop_unplaced()
   if not okS then error(errS, 0) end
   -- V-629: the real hunt's duration timer right after start (game hours left) and its counters
   pcall(function()
      out.hunt_hours = math.floor(stonehearth.calendar:get_remaining_time(st.hunt._sv.duration, 'h') * 100 + 0.5) / 100
      out.v629 = 'absent'   -- V-629 is retired with ACE 0.9.6.22
   end)
   _fixture(st, nil)
   local stat0 = _stat(citizen)
   local keys = _sorted_keys(st.hunt._sv.eggs)
   -- V-842: the placed eggs' smallest pairwise distance and how many pairs lie within the authored 15 blocks
   pcall(function()
      local pts = {}
      for _, e in pairs(st.hunt._sv.eggs) do
         local p = _valid(e) and radiant.entities.get_world_grid_location(e)
         if p then pts[#pts + 1] = p end
      end
      local best, close = nil, 0
      for i = 1, #pts do
         for j = i + 1, #pts do
            local d = pts[i]:distance_to(pts[j])
            if not best or d < best then best = d end
            if d <= 15 then close = close + 1 end
         end
      end
      out.eggs_placed = #pts
      out.egg_min_dist = best and math.floor(best * 10 + 0.5) / 10 or -1
      out.egg_close_pairs = close
      local V842
      pcall(function() V842 = require 'patches.v842_eggspacing' end)
      out.v842 = V842 and string.format('eggs=%d retries=%d spaced=%d kept_close=%d', V842.counters.eggs, V842.counters.retries,
         V842.counters.spaced, V842.counters.kept_close) or 'absent'
   end)
   local reveal = {}
   for i = #keys, 1, -1 do
      local name = 'k' .. tostring(keys[i])
      if _kind(st.by[name]) == 'hidden' then reveal[#reveal + 1] = 'R' .. name end
   end
   _play(st, table.concat(reveal, ' '), citizen)
   local collect = {}
   for i = #keys, 1, -1 do
      local name = 'k' .. tostring(keys[i])
      collect[#collect + 1] = 'C' .. (st.form_of[name] or name)
   end
   _play(st, table.concat(collect, ' '), citizen)
   _audit(st, 'z_')
   _end_facts(st, citizen, stat0)
end

-- Entities first (the shipped destroy only drops the table), then the hunt: its own destroy stops the duration timer
-- and the shipped listener, V-628's wrapper retires a re-bound one. A probe event afterwards must reach no hunt body.
local function _teardown(st, out, V, R)
   out.td_destroyed, out.td_still_valid = 0, 0
   out.td_hunt_destroyed_n, out.td_listener_left_n, out.td_eggs_cleared_n = 0, -1, 0
   local hunt = st.hunt
   pcall(function()
      for _, e in ipairs(st.owned) do
         if _valid(e) then
            radiant.entities.destroy_entity(e)
            out.td_destroyed = out.td_destroyed + 1
         end
      end
   end)
   if hunt then
      pcall(function()
         for _, e in pairs(hunt._sv.eggs or {}) do
            if _valid(e) then
               radiant.entities.destroy_entity(e)
               out.td_destroyed = out.td_destroyed + 1
            end
         end
      end)
      local ok, err = pcall(function() hunt:destroy() end)
      if not ok then out.td_err = tostring(err) end
      out.td_hunt_destroyed_n = hunt.__destroyed == true and 1 or 0
      out.td_listener_left_n = (hunt._listener ~= nil or hunt._aoc_v628_listener ~= nil) and 1 or 0
      out.td_eggs_cleared_n = (type(hunt._sv) == 'table' and hunt._sv.eggs == nil) and 1 or 0
      -- the cell's stand-in ctx (closures) does not stay in the destroyed datastore
      pcall(function() hunt._sv.ctx = nil end)
   end
   out.td_timer_active_n = _timer_active(st.timer0)
   for _, e in ipairs(st.owned) do
      if _valid(e) then out.td_still_valid = out.td_still_valid + 1 end
   end
   local c0, r0 = V.counters.calls, R.counters.callbacks
   pcall(function() radiant.events.trigger(stonehearth.game_master, EVENT, {}) end)
   out.td_probe_calls = V.counters.calls - c0
   out.td_probe_callbacks = R.counters.callbacks - r0
end

local function _snap(V, R)
   local s = { l = {}, r = {} }
   for k, v in pairs(V.counters) do if type(v) == 'number' then s.l[k] = v end end
   for k, v in pairs(R.counters) do if type(v) == 'number' then s.r[k] = v end end
   return s
end

local function _deltas(out, s0, V, R)
   for k, v in pairs(V.counters) do if type(v) == 'number' then out['lc_' .. k] = v - (s0.l[k] or 0) end end
   for k, v in pairs(R.counters) do if type(v) == 'number' then out['rc_' .. k] = v - (s0.r[k] or 0) end end
end

local function _run(cmd, arg)
   local V = require 'patches.v630_legacylist'
   local R = require 'patches.v628_egghuntrebind'
   local out = { cmd = cmd, ok_n = 0, err = '', td_err = '', reveals = 0, reveal_missing = 0, hidden_left = 0, collects = 0,
                 collect_alive = 0, unscored = 0, unscored_names = '', op_refused = 0, refused = '', below_steps = 0, trace = '' }
   local st = { out = out, by = {}, name_of = {}, owned = {}, form_of = {}, nf = 0 }
   local s0 = _snap(V, R)
   V._cell_active, R._cell_active = true, true
   local ok, err = pcall(CMD[cmd], st, out, arg)
   if ok then out.ok_n = 1 else out.err = tostring(err) end
   _teardown(st, out, V, R)
   V._cell_active, R._cell_active = false, false
   _deltas(out, s0, V, R)
   log:always('V630CELL %s%s ok=%d count=%s max_key=%s border=%s score=%s lost=%s unscored=%s cell_repaired=%s still_valid=%d err=%s',
      cmd, (type(arg) == 'table' and (arg.layout or arg.key)) and (' ' .. tostring(arg.layout or arg.key)) or '', out.ok_n,
      tostring(out.a_count), tostring(out.a_max_key), tostring(out.a_border), tostring(out.score), tostring(out.z_lost or out.m_lost),
      tostring(out.unscored_names), tostring(out.lc_cell_repaired), out.td_still_valid, tostring(out.err))
   return out
end

function CELL.drive(cmd, arg)
   assert(type(cmd) == 'string' and CMD[cmd] ~= nil, 'unknown V-630 command ' .. tostring(cmd))
   return _run(cmd, arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9bee093f
