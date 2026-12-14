--[[
   V-470 / V-471 / V-472 host cell (throwaway worlds only; RPC aoc:drive_v470,
   gated by mods.aoc.drive_rpc). Real component instances on real entities:
     firepit  stonehearth:decoration:firepit                    stonehearth:firepit              V-471
     planter  stonehearth_ace:planters:small                    stonehearth_ace:herbalist_planter V-470
     granter  stonehearth_ace:mountain_folk:banner:strength:token stonehearth:town_bonus_granter V-472

   Three phases per arm (kind, n), each its own RPC so the engine's async trace
   delivery lands between them:
     arm     create n entities owned by player_1 and place them (the normal
             startup callbacks fire on the next loops);
     remove  wrap the callback targets ON THE INSTANCE with counters (firepit
             _startup/_shutdown, planter _restart_timers/_create_planter_tasks/
             _stop_growth/_destroy_planter_tasks, granter _grant_to/
             _ungrant_from), remove the component (= destroy(), the slot the
             fix wraps), record whether the trace fields are nil, then trigger
             what only a surviving trace can deliver: unplace+place for the
             parent traces, owner A->B->A for the player-id trace;
     judge   count the calls that reached the dead component (fix: 0,
             control: >0 = the resurrection the finding describes), undo any
             side effects (alarms, tasks, re-granted town bonus), destroy the
             entities and reconcile the fix module's counters exactly
             (destroys == n, handles_destroyed == n * fields, failed == 0).
   Row: V470CELL <kind> PASS|FAIL leg=.. n=.. fields_before=.. fields_nil=..
        resurrect_calls=.. resurrect_entities=.. fix_destroys=.. fix_handles=..
        fix_failed=.. bonus_refs_ok=.. destroyed=.. err=..
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v470cell'))

local KINDS = {
   firepit = { id = 'v471', uri = 'stonehearth:decoration:firepit', comp = 'stonehearth:firepit',
               fields = { '_parent_trace' }, hooks = { '_startup', '_shutdown' }, trigger = 'parent',
               bonus_uri = nil },
   planter = { id = 'v470', uri = 'stonehearth_ace:planters:small', comp = 'stonehearth_ace:herbalist_planter',
               fields = { '_added_to_world_listener', '_player_id_trace' },
               hooks = { '_restart_timers', '_create_planter_tasks', '_stop_growth', '_stop_bonus_growth', '_destroy_planter_tasks' },
               trigger = 'both', bonus_uri = nil },
   granter = { id = 'v472', uri = 'stonehearth_ace:mountain_folk:banner:strength:token', comp = 'stonehearth:town_bonus_granter',
               fields = { '_player_id_trace' }, hooks = { '_grant_to', '_ungrant_from' }, trigger = 'owner',
               bonus_uri = 'stonehearth_ace:mountain_folk:town_bonus:might' },
}
local TOWN_A = 'player_1'
local TOWN_B = 'aoc_v472_b'

local _fx = { anchor = nil, town_b = nil, town_b_err = '', live = {} }

local function _P3(x, y, z) return _radiant.csg.Point3(x, y, z) end

local function _anchor(player_id)
   local cube = _radiant.csg.Cube3(_P3(-256, -64, -256), _P3(256, 128, 256))
   for _, e in pairs(radiant.terrain.get_entities_in_cube(cube)) do
      if e and e:is_valid() and radiant.entities.get_player_id(e) == player_id and e:get_component('stonehearth:job') then
         return radiant.entities.get_world_grid_location(e)
      end
   end
   return nil
end

local function _snapshot(id)
   -- plain require: the module is always present in aoc (a pcall'd require
   -- would break env.lua's caller-level resolution)
   local T = require 'patches.v470_trace_teardown'
   local c = T.counters and T.counters[id]
   if not c then return { present = false, destroys = 0, handles_destroyed = 0, handle_destroy_failed = 0 } end
   return { present = true, destroys = c.destroys, handles_destroyed = c.handles_destroyed, handle_destroy_failed = c.handle_destroy_failed }
end

local function _bonus_refs(player_id, uri)
   if not uri then return 0 end
   local ok, n = pcall(function()
      local town = stonehearth.town:get_town(player_id)
      if not town then return -1 end
      local refs = rawget(town, '_sv')._town_bonus_refs
      return (refs and refs[uri]) or 0
   end)
   return ok and n or -2
end

-- A second real town so the owner A->B->A trigger never dereferences a nil town.
-- Town:_instantiate_task_groups (town.lua:236) indexes the player's population,
-- so the population must exist first (player_service.lua:45 order); an NPC
-- population creates no default parties. Disposable micro world only.
local function _town_b()
   if _fx.town_b ~= nil then return _fx.town_b end
   local ok, err = pcall(function()
      if not stonehearth.population:get_population(TOWN_B) then
         stonehearth.population:add_population(TOWN_B, 'stonehearth:kingdoms:ascendancy', true)
      end
      local t = stonehearth.town:get_town(TOWN_B)
      if not t then t = stonehearth.town:add_town(TOWN_B) end
      _fx.town_b = t and true or false
   end)
   if not ok then _fx.town_b = false; _fx.town_b_err = tostring(err) end
   return _fx.town_b
end

local function _wrap_hooks(c, hooks, hits)
   for _, name in ipairs(hooks) do
      local orig = c[name]
      if type(orig) == 'function' then
         -- instance-level override: only this component object is observed,
         -- and only AFTER its destroy has returned (destroy itself legitimately
         -- calls _shutdown / _stop_growth / _ungrant_from)
         c[name] = function(self, ...)
            if hits.armed then
               hits[name] = (hits[name] or 0) + 1
               hits.total = hits.total + 1
            end
            return orig(self, ...)
         end
      end
   end
end

local function _fields_set(c, fields)
   local n = 0
   for _, f in ipairs(fields) do if c[f] ~= nil then n = n + 1 end end
   return n
end

function CELL.setup()
   _fx.anchor = _anchor(TOWN_A)
   assert(_fx.anchor, 'no citizen anchor')
   local tb = _town_b()
   local snaps = {}
   for name, K in pairs(KINDS) do snaps[name] = _snapshot(K.id).present end
   log:always('V470CELL SETUP anchor=%s town_b=%s counters_firepit=%s planter=%s granter=%s err=%s',
      tostring(_fx.anchor), tostring(tb), tostring(snaps.firepit), tostring(snaps.planter), tostring(snaps.granter), _fx.town_b_err)
   return { anchor = tostring(_fx.anchor), town_b = tb == true, town_b_err = _fx.town_b_err,
            counters_present = { firepit = snaps.firepit, planter = snaps.planter, granter = snaps.granter } }
end

-- Phase 1: create and place n entities of the kind.
function CELL.arm(arg)
   local kind = type(arg) == 'table' and arg.kind or arg
   local K = assert(KINDS[kind], 'unknown kind ' .. tostring(kind))
   -- The driver sends `count` (a response key `n` is not serializable, see the
   -- return below); `n` is still accepted from older callers.
   local n = tonumber(type(arg) == 'table' and (arg.count or arg.n) or 1) or 1
   assert(_fx.live[kind] == nil, kind .. ' arm still live; judge it first')
   local anchor = _fx.anchor or _anchor(TOWN_A)
   assert(anchor, 'no citizen anchor')
   _fx.anchor = anchor
   local L = { K = K, n = n, ents = {}, before = _snapshot(K.id), err = 0, first_err = '',
               refs_a_before = _bonus_refs(TOWN_A, K.bonus_uri), refs_b_before = _bonus_refs(TOWN_B, K.bonus_uri) }
   local offx = (kind == 'firepit' and -8) or (kind == 'planter' and 8) or 0
   for i = 1, n do
      local ok, err = pcall(function()
         local e = radiant.entities.create_entity(K.uri, { owner = TOWN_A })
         local p = radiant.terrain.get_point_on_terrain(_P3(anchor.x + offx + (i % 24), anchor.y, anchor.z + 8 + math.floor(i / 24) * 2))
         radiant.terrain.place_entity(e, p)
         L.ents[#L.ents + 1] = { e = e, p = p, hits = { total = 0 }, c = nil, fields_before = 0, fields_nil_after = false, removed = false }
      end)
      if not ok then L.err = L.err + 1; if L.first_err == '' then L.first_err = tostring(err) end end
   end
   _fx.live[kind] = L
   -- Never a key named `n` in an RPC response: the engine serializes such a
   -- table as an array and the client sees no named fields (batch30/36).
   return { kind = kind, count = n, created = #L.ents, err = L.err, first_err = L.first_err }
end

-- Phase 2: observe, remove the component (destroy), then trigger the traces.
function CELL.remove(arg)
   local kind = type(arg) == 'table' and arg.kind or arg
   local L = assert(_fx.live[kind], 'no live arm for ' .. tostring(kind))
   local K = L.K
   local town_b = (K.trigger ~= 'parent') and _town_b() or nil
   local out = { kind = kind, removed = 0, fields_before = 0, fields_nil_after = 0, triggered = 0, err = 0, first_err = '', town_b = town_b == true }
   for _, r in ipairs(L.ents) do
      local ok, err = pcall(function()
         local e = r.e
         assert(e:is_valid(), 'entity invalid before remove')
         local c = e:get_component(K.comp)
         assert(c, 'component missing: ' .. K.comp)
         r.c = c
         r.fields_before = _fields_set(c, K.fields)
         out.fields_before = out.fields_before + r.fields_before
         _wrap_hooks(c, K.hooks, r.hits)
         r.hits.armed = false
         e:remove_component(K.comp)
         r.hits.armed = true
         r.removed = true
         out.removed = out.removed + 1
         r.fields_nil_after = (_fields_set(c, K.fields) == 0)
         if r.fields_nil_after then out.fields_nil_after = out.fields_nil_after + 1 end
         -- what only a surviving trace can deliver. Unparent here and put
         -- the entity back in the separate `reparent` phase: both moves in
         -- one frame collapse to "no change" for the mob trace (batch37
         -- firepit control saw zero deliveries), so each transition needs
         -- its own frame.
         if K.trigger == 'parent' or K.trigger == 'both' then
            radiant.terrain.remove_entity(e)
            r.unparented = true
            out.triggered = out.triggered + 1
         end
         if (K.trigger == 'owner' or K.trigger == 'both') and town_b then
            radiant.entities.set_player_id(e, TOWN_B)
            radiant.entities.set_player_id(e, TOWN_A)
            out.triggered = out.triggered + 1
         end
      end)
      if not ok then out.err = out.err + 1; if out.first_err == '' then out.first_err = tostring(err) end end
   end
   L.err = L.err + out.err
   if L.first_err == '' then L.first_err = out.first_err end
   L.remove_out = out
   return out
end

-- Phase 2b: place the unparented entities back so the parent trace gets its
-- second transition in a frame of its own.
function CELL.reparent(arg)
   local kind = type(arg) == 'table' and arg.kind or arg
   local L = assert(_fx.live[kind], 'no live arm for ' .. tostring(kind))
   local out = { kind = kind, replaced = 0, pushed = 0, err = 0, first_err = '' }
   for _, r in ipairs(L.ents) do
      if r.unparented then
         local ok, err = pcall(function()
            assert(r.e:is_valid(), 'entity invalid before reparent')
            radiant.terrain.place_entity(r.e, r.p)
            r.unparented = false
            out.replaced = out.replaced + 1
         end)
         if not ok then out.err = out.err + 1; if out.first_err == '' then out.first_err = tostring(err) end end
      end
      -- V-471 positive control: real parent changes never reached the removed
      -- firepit (batch39), so ask the SURVIVING trace itself to re-deliver its
      -- state (stock post_activate :36 does the same on restore). A destroyed
      -- or nil'ed handle (fix leg) has nothing to push; a live one delivers
      -- _startup to the dead component.
      local tr = r.c and rawget(r.c, '_parent_trace') or nil
      if tr ~= nil and type(tr) ~= 'boolean' then
         local okp = pcall(function()
            if type(tr.push_object_state) == 'function' then tr:push_object_state(); out.pushed = out.pushed + 1 end
         end)
         if not okp then out.err = out.err + 1 end
      end
   end
   L.err = L.err + out.err
   if L.first_err == '' then L.first_err = out.first_err end
   if L.remove_out then
      L.remove_out.triggered = L.remove_out.triggered + out.replaced
      L.remove_out.pushed = (L.remove_out.pushed or 0) + out.pushed
   end
   return out
end

-- Phase 3: count resurrection calls, undo side effects, destroy, reconcile.
function CELL.judge(arg)
   local kind = type(arg) == 'table' and arg.kind or arg
   local leg = tostring(type(arg) == 'table' and arg.leg or 'fix')
   local L = assert(_fx.live[kind], 'no live arm for ' .. tostring(kind))
   local K = L.K
   local ro = L.remove_out or { removed = 0, fields_before = 0, fields_nil_after = 0, triggered = 0 }
   local out = { kind = kind, id = K.id, leg = leg, count = L.n, created = #L.ents, removed = ro.removed, fields_before = ro.fields_before,
                 fields_nil = ro.fields_nil_after, triggered = ro.triggered, pushed = ro.pushed or 0, resurrect_calls = 0, resurrect_entities = 0, destroyed = 0,
                 err = L.err, first_err = L.first_err, cleanup_err = 0 }
   -- Bonus parity BEFORE the judge undoes anything (G-796): the town's ref
   -- count as the triggers left it. Fix: unchanged from the arm baseline;
   -- control: the resurrected _grant_to shows as +1 per re-granted entity.
   out.refs_a_pre_cleanup = _bonus_refs(TOWN_A, K.bonus_uri)
   out.refs_b_pre_cleanup = _bonus_refs(TOWN_B, K.bonus_uri)
   out.bonus_parity_pre_cleanup = (out.refs_a_pre_cleanup == L.refs_a_before) and (out.refs_b_pre_cleanup == L.refs_b_before)
   local hook_hits = {}
   for _, r in ipairs(L.ents) do
      if r.hits.total > 0 then
         out.resurrect_entities = out.resurrect_entities + 1
         out.resurrect_calls = out.resurrect_calls + r.hits.total
         for k, v in pairs(r.hits) do if type(v) == 'number' and k ~= 'total' then hook_hits[k] = (hook_hits[k] or 0) + v end end
      end
      -- undo what a resurrected callback may have created on the dead component
      if r.c then
         local okc = pcall(function()
            local c = r.c
            if kind == 'firepit' then
               if c._sunrise_alarm or c._sunset_alarm or (c._sv and c._sv.seats) then c:_shutdown() end
            elseif kind == 'planter' then
               c:_stop_growth(); c:_stop_bonus_growth(); c:_destroy_planter_tasks()
            elseif kind == 'granter' then
               if c._sv and c._sv.granted_to_player_id then c:_ungrant_from(c._sv.granted_to_player_id) end
            end
         end)
         if not okc then out.cleanup_err = out.cleanup_err + 1 end
      end
      local okD = pcall(function() radiant.entities.destroy_entity(r.e) end)
      if okD and not r.e:is_valid() then out.destroyed = out.destroyed + 1 end
   end
   local after = _snapshot(K.id)
   out.counters_present = after.present
   out.fix_destroys = after.destroys - L.before.destroys
   out.fix_handles = after.handles_destroyed - L.before.handles_destroyed
   out.fix_failed = after.handle_destroy_failed - L.before.handle_destroy_failed
   out.refs_a_before, out.refs_b_before = L.refs_a_before, L.refs_b_before
   out.refs_a_after, out.refs_b_after = _bonus_refs(TOWN_A, K.bonus_uri), _bonus_refs(TOWN_B, K.bonus_uri)
   out.bonus_refs_ok = (out.refs_a_after == out.refs_a_before) and (out.refs_b_after == out.refs_b_before)
   local parts = {}
   for k, v in pairs(hook_hits) do parts[#parts + 1] = k .. '=' .. v end
   table.sort(parts)
   out.hooks = table.concat(parts, ',')
   local nf = L.n * #K.fields
   local pass
   if leg == 'fix' then
      pass = out.created == L.n and out.removed == L.n and out.fields_before == nf and out.fields_nil == L.n
         and out.resurrect_calls == 0 and after.present and out.fix_destroys == L.n and out.fix_handles == nf and out.fix_failed == 0
         and out.destroyed == L.n and out.err == 0 and out.cleanup_err == 0 and out.bonus_refs_ok
   else
      -- positive control: the handles survive destroy and the trigger reaches the dead component
      pass = out.created == L.n and out.removed == L.n and out.fields_before == nf and out.fields_nil == 0
         and out.resurrect_calls > 0 and (not after.present) and out.destroyed == L.n and out.err == 0 and out.cleanup_err == 0 and out.bonus_refs_ok
   end
   out.pass = pass
   log:always('V470CELL %s %s leg=%s n=%d fields_before=%d fields_nil=%d triggered=%d resurrect_calls=%d resurrect_entities=%d hooks=%s fix_destroys=%d fix_handles=%d fix_failed=%d counters=%s bonus_refs_ok=%s refs_a=%d/%d refs_b=%d/%d destroyed=%d err=%d cleanup_err=%d%s',
      kind, pass and 'PASS' or 'FAIL', leg, L.n, out.fields_before, out.fields_nil, out.triggered, out.resurrect_calls, out.resurrect_entities, out.hooks,
      out.fix_destroys, out.fix_handles, out.fix_failed, tostring(after.present), tostring(out.bonus_refs_ok), out.refs_a_before, out.refs_a_after,
      out.refs_b_before, out.refs_b_after, out.destroyed, out.err, out.cleanup_err, out.first_err ~= '' and (' first_err=' .. out.first_err) or '')
   _fx.live[kind] = nil
   return out
end

function CELL.teardown()
   local left = 0
   for kind, L in pairs(_fx.live) do
      for _, r in ipairs(L.ents) do
         pcall(function() if r.e and r.e:is_valid() then radiant.entities.destroy_entity(r.e) end end)
         left = left + 1
      end
      _fx.live[kind] = nil
   end
   log:always('V470CELL TEARDOWN leftover_destroyed=%d', left)
   return { leftover_destroyed = left }
end

-- offline test surface
CELL._KINDS = KINDS
CELL._wrap_hooks = _wrap_hooks
CELL._fields_set = _fields_set
CELL._state = function() return _fx end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3c55a7aa
