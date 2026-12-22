--[[
   Re-seat under a known wrapper (2026-11-21; Alviun: "kör på och gör hela steg 1").

   Several mods replace a game function with a wrapper that keeps the function it wrapped in a field of the same class
   and calls it as self:<backup>(...). When such a mod patches before AOC, an AOC fix that pins the game's body finds
   the wrapper in the slot and refused to install (the voluntary diagnostics: V-520 off at 44 % of installs, V-076 30 %,
   V-552 27 %, V-488 24 %, V-404 19 %, V-361 15 %, V-071 11 %, V-1200 10 %). The fix can instead sit in the backup field:
   the mod's wrapper runs, calls its backup, and the backup is the fix over the game's body, the same order as when
   AOC patches first.

   A wrapper is recognised only by its file, its line span and the string.dump hash of its body (the same matcher as
   V-098's pins), and only listed wrappers count: any other function in the slot keeps the refusal. resolve() follows a
   listed wrapper to its backup field and answers that field only when the function there passes the fix's own base
   check; the fix then installs into the field it is given.

   Late mixins: Hunter takes the functions it wraps from ACE's patch table, not from the live slot, so when it patches
   AFTER AOC it puts ACE's body back under its wrapper and the fix is gone. watch() registers a fix's slot; after every
   radiant.mixin (lib/late_mixin.lua calls after_mixin) a watched slot that now holds a listed wrapper whose backup
   passes the base check gets the fix's function in the backup field again, once per class and field.
   Kill switch mods.aoc.reseat_fix=false: every fix refuses a wrapped slot as before.

   Known copies (2026-11-23; the players' diagnostics of 2026-11-22: V-844's move-order half gone on 31 % of installs,
   V-1230's prime note on 14 %): some mods put their own copy of a game function in the slot, with no backup and
   without calling the game's body. A fix whose hook only runs the slot's function and then does its own work is
   valid on top of such a copy once the copy has been read. BODIES lists those copies like wrappers (file, span,
   hash); over() registers a fix's wrapping function, and after a radiant.mixin has put a listed copy in the slot the
   fix wraps that copy, once. Any other function in the slot is left alone and reported by V-1264 as before.
]]

local RS = {}

-- file suffix, first and last line, body hash, backup field, mod
RS.WRAPPERS = {
   { mod = 'lostems', src = 'lostems/monkey_patches/lostems_blueprint.lua', first = 21, last = 32, hash = 'eb372b8c:764', backup = '_old_lostems_diff' },
   { mod = 'lostems', src = 'lostems/monkey_patches/lostems_fixture_widget.lua', first = 29, last = 38, hash = '7c1c42fa:564', backup = '_old_lostems_update_data' },
   { mod = 'lostems', src = 'lostems/monkey_patches/lostems_fixture_widget.lua', first = 17, last = 26, hash = '4885e9fe:565', backup = '_old_lostems_preview_data' },
   { mod = 'hunter', src = 'hunter/monkey_patches/hunter_combat_service.lua', first = 17, last = 32, hash = '88fd048c:754', backup = '_hunter_old__calculate_damage' },
   { mod = 'hunter', src = 'hunter/monkey_patches/hunter_combat_service.lua', first = 39, last = 42, hash = '0d57f86c:247', backup = '_hunter_old__on_target_killed' },
   { mod = 'ethereal_storage', src = 'ethereal_storage/monkey_patches/es_storage_component.lua', first = 25, last = 31, hash = '029511a8:245', backup = '_es_old_restore' },
   { mod = 'core_dani', src = 'core_dani/monkey_patches/core_dani_selection_service.lua', first = 5, last = 14, hash = 'f9bad63f:492', backup = '_core_dani_old_select_entity' },
   { mod = 'autoharvest_mod', src = 'autoharvest_mod/monkey_patches/autoharvest_task_tracker_component.lua', first = 19, last = 33, hash = '32bd2b3a:825', backup = '_autoharvest_old_cancel_current_task' },
   -- 2026-12-01: RenewableResourceNode:spawn_resource, its task listeners around the backup it calls (V-580 reads the
   -- chain only; off on 36 of 115 installs on 0.98.6+ before this)
   { mod = 'autoharvest_mod', src = 'autoharvest_mod/monkey_patches/autoharvest_renewable_resource_node_component.lua', first = 23, last = 34, hash = 'f62f30a7:601', backup = '_autoharvest_backup_spawn_resource' },
   -- calls the original through its own module table; the copy radiant.mixin leaves in the class is only read, never
   -- re-seated (own_table): a fix wraps it from outside (V-520's preview)
   { mod = 'building_template_fixer', src = 'building_template_fixer/monkey_patches/invalid_template_service.lua', first = 9, last = 22, hash = 'b85489fe:871', backup = '_old_load_template_data', own_table = true },
   -- 2026-12-20: JobComponent:level_up (Nordlingmod, Workshop 1384858026; a worker's first level skips the effects);
   -- it takes the slot's function when its patch is required, so it also wraps a fix that is already there. V-1375 was
   -- off for 15 players, all with Nordlingmod
   { mod = 'nordlingmod', src = 'nordlingmod/monkey_patches/nordlingmod_job_component.lua', first = 5, last = 11, hash = '56ee273b:351', backup = 'nordlingmod_old_level_up' },
   -- 2026-12-20, Underground Building (Workshop 3808093236, version 3; on at 19 installs, 6 of them patching before AOC on
   -- 1.0.0.x): its wrappers keep the function they wrapped in a local, which this VM cannot reach (no debug.getupvalue),
   -- so a fix may only wrap them from outside (outer): V-100 runs after the call, V-1543 must stop a far plan before the
   -- mod's own underground copy of clone_nav_grid, which does not call the function it wrapped
   { mod = 'underground_building', src = 'underground_building/patches/server_patches.lua', first = 427, last = 451, hash = '9e78e0f2:1442', outer = true },
   { mod = 'underground_building', src = 'underground_building/patches/server_patches.lua', first = 550, last = 583, hash = '37d4622f:2304', outer = true },
}
-- a mod's own copy of a game function: file suffix, first and last line, body hash, mod
RS.BODIES = {
   -- stock's EntityFormsComponent._place_item plus the placed ghost's skin; returns nothing, as stock's and ACE's
   { mod = 'lostems', src = 'lostems/monkey_patches/lostems_entity_forms_component.lua', first = 68, last = 110, hash = '0002ca13:2197' },
   -- stock's PopulationFaction._assign_citizen_traits with other trait counts; writes self._prime_traits as stock does
   { mod = 'swamp_goblins', src = 'swamp_goblins/services/server/population/custom_population_faction.lua', first = 33, last = 91, hash = '6c6d08fd:2318' },
   -- 2026-12-01: stock's FixtureData:dangerous_rotate with the fixture's mod_options handed to __init; it reads and
   -- turns self.direction as stock does (V-521 wraps it; off on 34 of 115 installs on 0.98.6+ before this)
   { mod = 'lostems', src = 'lostems/monkey_patches/lostems_fixture_data.lua', first = 58, last = 89, hash = 'b06c98de:1113' },
   -- 2026-12-11, Extra Map Options 25.1.8 (on at 289 of 353 installs; four updates since 2020, the last 2025-01-08).
   -- Stock's GameCreationService:new_game_command plus an eighth argument kept in self._extra_map_options; the same
   -- calls and the same return value (V-386 wraps it; off at 230 of 353 installs before this)
   { mod = 'extra_map_options', src = 'extra_map_options/services/server/game_creation/game_creation_service.lua', first = 4, last = 26, hash = '4d78f549:1394' },
   -- Stock's MicroMapGenerator:_match_plains_percentile with another percentile in the mod's canyons and superflat
   -- modes: one get_percentile_altitude call, then the same constant shift of every sample (V-387 runs this body
   -- against its sort snapshot; it is never wrapped)
   { mod = 'extra_map_options', src = 'extra_map_options/services/server/world_generation/micro_map_generator.lua', first = 159, last = 175, hash = 'dbdcc220:847' },
   -- 2026-12-11, Hunter (Workshop 2232330782, newest file 2025-06-18; on at 117 of 353 installs). Its own copies, mixed
   -- in at stonehearth_ace:server:required_loaded, before or after AOC depending on the install:
   -- DonationDialogEncounter:start, an older ACE body (no expiry listener, quest type, not sticky) plus a reward list cut
   -- at ten rows (V-518 reads it, V-1225 replaces it with its own replica of this body)
   { mod = 'hunter', src = 'hunter/monkey_patches/hunter_donation_dialog_encounter.lua', first = 7, last = 127, hash = '59669039:4593' },
   -- DispatchQuest:restore, :_on_try_dispatch and :_return_citizens: the game's bodies plus the citizen's pets suspended
   -- with the citizen and continued on return (V-546 accepts the first, guards the second, replicates the third)
   { mod = 'hunter', src = 'hunter/monkey_patches/hunter_dispatch_quest_encounter.lua', first = 6, last = 35, hash = '27e02ae3:1730' },
   { mod = 'hunter', src = 'hunter/monkey_patches/hunter_dispatch_quest_encounter.lua', first = 37, last = 70, hash = '26f79daf:1563' },
   { mod = 'hunter', src = 'hunter/monkey_patches/hunter_dispatch_quest_encounter.lua', first = 72, last = 110, hash = '79fe7a3a:1534' },
   -- 2026-12-20, Ethereal Storage (Workshop 2596418451, version 3): RestockDirector:_is_storage_higher_priority_for_item,
   -- ACE's body with universal storage taken as a lower crate (and no stockpile case); V-188 and V-206 run their copy
   -- of this body (on at 36 installs, 14 on 1.0.0.x, where V-188 and V-206 were off)
   { mod = 'ethereal_storage', src = 'ethereal_storage/monkey_patches/es_restock_director.lua', first = 42, last = 67, hash = '6e8d543d:1177' },
}
local _c = { resolved = 0, refused = 0, late = 0, late_faults = 0, over = 0 }
RS.counters = _c

-- kill switch mods.aoc.reseat_fix=false: no wrapper is followed and nothing is re-seated (each fix refuses as before)
local _on = nil
local function _enabled()
   if _on == nil then
      _on = true
      pcall(function() _on = radiant.util.get_config('reseat_fix', true) ~= false end)
   end
   return _on
end
RS._enabled = _enabled

-- V-098's body hash (djb2 over the string.dump body after the chunk name), here so the client VM needs no server module
local function _hash(fn)
   if type(string.dump) ~= 'function' then return nil end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil end
   local len = 0
   for k = sizet, 1, -1 do len = len * 256 + d:byte(12 + k) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil end
   local h = 5381
   for k = 1, #body do h = (h * 33 + body:byte(k)) % 4294967296 end
   return string.format('%08x:%d', h, #body)
end
RS._hash = _hash

local function _src(fn)
   local d = debug.getinfo(fn, 'S')
   return tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower(), d.linedefined, d.lastlinedefined
end

-- the listed wrapper entry for fn, or nil (answers are kept per function and list length: a hash is a string.dump)
local _memo = setmetatable({}, { __mode = 'k' })
function RS.wrapper_of(fn)
   if type(fn) ~= 'function' then return nil end
   local m = _memo[fn]
   if m and m.n == #RS.WRAPPERS then return m.w or nil end
   local s, a, b = _src(fn)
   local hit, h = false, nil
   for _, w in ipairs(RS.WRAPPERS) do
      if s:sub(-#w.src) == w.src and a == w.first and b == w.last then
         h = h or _hash(fn)
         if h == w.hash then hit = w; break end
      end
   end
   _memo[fn] = { n = #RS.WRAPPERS, w = hit }
   return hit or nil
end

-- The listed wrapper entry for fn when the re-seat is on (reseat_fix), else nil: what a fix may accept. wrapper_of
-- itself answers regardless, for reach() (diagnostics only).
function RS.known(fn)
   if not _enabled() then return nil end
   return RS.wrapper_of(fn)
end

-- the listed copy entry for fn, or nil (kept per function and list length, as wrapper_of)
local _memo_copy = setmetatable({}, { __mode = 'k' })
function RS.copy_of(fn)
   if type(fn) ~= 'function' then return nil end
   local m = _memo_copy[fn]
   if m and m.n == #RS.BODIES then return m.w or nil end
   local s, a, b = _src(fn)
   local hit, h = false, nil
   for _, w in ipairs(RS.BODIES) do
      if s:sub(-#w.src) == w.src and a == w.first and b == w.last then
         h = h or _hash(fn)
         if h == w.hash then hit = w; break end
      end
   end
   _memo_copy[fn] = { n = #RS.BODIES, w = hit }
   return hit or nil
end

-- the listed copy entry for fn when the re-seat is on, else nil: what a fix may accept in its slot at install
function RS.known_copy(fn)
   if not _enabled() then return nil end
   return RS.copy_of(fn)
end

-- The field of cls that holds the base the fix pins: `field` itself when its function passes is_base, else the backup
-- of a listed wrapper found there (one step, then a second for a wrapper over a wrapper). Answers field, function,
-- wrapper entry (nil when the slot itself is the base), or nil and the reason.
function RS.resolve(cls, field, is_base)
   local f, via = field, nil
   for _ = 1, 3 do
      local fn = rawget(cls, f)
      if fn == nil then fn = cls[f] end
      if type(fn) == 'function' and is_base(fn) then
         if via then _c.resolved = _c.resolved + 1 end
         return f, fn, via
      end
      local w = RS.known(fn)
      if not w or w.own_table or w.outer then
         _c.refused = _c.refused + 1
         if w and w.outer then return nil, w.mod .. '\'s wrapper keeps the function it wraps in a local' end
         if w then return nil, w.mod .. '\'s wrapper calls a backup this class does not hold' end
         return nil, (via and ('under ' .. via.mod .. ' the backup is not the pinned body') or 'not the pinned body or a known wrapper')
      end
      via = w
      f = w.backup
   end
   _c.refused = _c.refused + 1
   return nil, 'wrapper chain too long'
end

-- a short phrase for an install row
function RS.where(field, via)
   if not via then return '' end
   return string.format('; under %s\'s wrapper, in %s', via.mod, field)
end

-- watched slots: { cls, field, is_base, fn, key, done }
local _watch = {}
function RS.watch(key, cls, field, is_base, fn, log_fn)
   _watch[#_watch + 1] = { key = key, cls = cls, field = field, is_base = is_base, fn = fn, log_fn = log_fn, done = {} }
end

-- slots a fix wraps: { key, cls, field, wrap, ours }. wrap(fn) answers the fix's function around fn; `current` is the
-- function the fix has in the slot now.
local _over = {}
function RS.over(key, cls, field, wrap, current, log_fn)
   local o = { key = key, cls = cls, field = field, wrap = wrap, log_fn = log_fn, ours = setmetatable({}, { __mode = 'k' }) }
   if type(current) == 'function' then o.ours[current] = true end
   _over[#_over + 1] = o
end

function RS.watched(cls, field)
   for _, w in ipairs(_watch) do
      if w.cls == cls and w.field == field then return true end
   end
   for _, o in ipairs(_over) do
      if o.cls == cls and o.field == field then return true end
   end
   return false
end

-- after a radiant.mixin onto cls: a watched slot of that class now holding a listed wrapper whose backup is the base
-- gets the fix's function in the backup field. Answers { [watched field] = true } for every watched slot whose fix
-- now runs (re-seated now, or already under the wrapper).
function RS.after_mixin(cls)
   local done = {}
   if not _enabled() then return done end
   for _, w in ipairs(_watch) do
      if w.cls == cls then
         local ok = pcall(function()
            local cur = rawget(cls, w.field)
            if cur == w.fn then
               done[w.field] = true
               return
            end
            local wrapper = RS.wrapper_of(cur)
            if wrapper and not wrapper.own_table and wrapper.backup then
               local base = rawget(cls, wrapper.backup)
               if base == w.fn then
                  done[w.field] = true
               elseif type(base) == 'function' and not w.done[wrapper.backup] and w.is_base(base) then
                  rawset(cls, wrapper.backup, w.fn)
                  w.done[wrapper.backup] = true
                  done[w.field] = true
                  _c.late = _c.late + 1
                  if w.log_fn then
                     pcall(w.log_fn, string.format('PATCH %s INSTALLED (again under %s\'s wrapper, in %s, after that mod patched)', w.key, wrapper.mod, wrapper.backup))
                  end
               end
            end
         end)
         if not ok then _c.late_faults = _c.late_faults + 1 end
      end
   end
   -- a wrapped slot that now holds a listed copy: the fix goes on top of it, once per copy
   for _, o in ipairs(_over) do
      if o.cls == cls then
         local ok = pcall(function()
            local cur = rawget(cls, o.field)
            if type(cur) ~= 'function' then return end
            if o.ours[cur] then
               done[o.field] = true
               return
            end
            local copy = RS.copy_of(cur)
            if not copy then return end
            local w = o.wrap(cur)
            assert(type(w) == 'function' and w ~= cur, 'wrap gave no new function')
            rawset(cls, o.field, w)
            o.ours[w] = true
            done[o.field] = true
            _c.over = _c.over + 1
            for _, n in ipairs(RS._notes()) do
               if n.key == o.key and n.cls == cls and n.field == o.field then n.fn = w end
            end
            if o.log_fn then
               pcall(o.log_fn, string.format('PATCH %s INSTALLED (again over %s\'s own %s, after that mod patched)', o.key, copy.mod, o.field))
            end
         end)
         if not ok then _c.late_faults = _c.late_faults + 1 end
      end
   end
   return done
end

-- Reach (cells): each fix notes the slot a caller uses and its own function. reach() follows that slot through listed
-- wrappers' backup fields and answers per key 'slot' (the fix is in the slot), 'via <mods>' (under those wrappers) or
-- 'lost <source of what is there>'. In telemetry sessions one RESEAT REACH row per VM is logged after the world loads.
local _notes = {}
local _row_armed = false
function RS._notes() return _notes end
function RS.reach()
   local out = {}
   for _, n in ipairs(_notes) do
      local cur, via, res = rawget(n.cls, n.field), {}, nil
      for _ = 1, 4 do
         if cur == n.fn then res = (#via == 0) and 'slot' or ('via ' .. table.concat(via, '+')); break end
         local w = RS.wrapper_of(cur)
         if not w then break end
         via[#via + 1] = w.mod
         if w.outer then break end
         cur = rawget(n.cls, w.backup)
      end
      if not res then
         local d = type(cur) == 'function' and debug.getinfo(cur, 'S')
         res = 'lost ' .. (d and (tostring(d.short_src) .. ':' .. tostring(d.linedefined)) or type(cur))
      end
      out[#out + 1] = { key = n.key, res = res }
   end
   return out
end
function RS.note(key, cls, field, fn)
   _notes[#_notes + 1] = { key = key, cls = cls, field = field, fn = fn }
   RS.arm_row()
end
-- also armed by lib/late_mixin.lua's install, so a VM where every fix refused still writes its (empty) row
function RS.arm_row()
   if _row_armed then return end
   _row_armed = true
   pcall(function()
      if require('lib.telemetry_gate').enabled() ~= true then return end
      local log = require('lib.quiet_log').wrap(radiant.log.create_logger('reseat'))
      -- every mod has patched at required_loaded, before this fires
      radiant.set_realtime_timer('aoc reseat reach', 45000, function()
         local parts = {}
         for _, r in ipairs(RS.reach()) do parts[#parts + 1] = r.key .. '=' .. r.res end
         log:always('RESEAT REACH side=%s enabled=%s %s', rawget(radiant, 'is_server') and 'server' or 'client', tostring(_enabled()),
            table.concat(parts, ' '))
      end)
   end)
end

-- tests only
function RS._reset() _watch = {}; _over = {}; _notes = {}; _on = nil; for k in pairs(_c) do _c[k] = 0 end end
function RS._reconfig() _on = nil end

return RS
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f67bbc94
