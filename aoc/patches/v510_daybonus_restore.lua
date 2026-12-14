--[[
   V-510 (gate v510_daybonus_fix, default ON, SP-only via lib.mp_gate; kill
   switch mods.aoc.v510_daybonus_fix=false). The gate/counter names are the
   fix's own (G-810): the older v510_wins bundle uses `v510_fix`/`v510`.

   The six deity day bonuses (health/hero/muse/peasant/racing/wisdom_day,
   data/buffs/deity_town_bonus/*) are persistent 24h parent buffs whose script
   on_buff_added grants a persistent 24h individual child buff to every
   (role-matching) citizen. Stock Buff.restore keeps the parent's absolute
   expiry, but post_activate -> _create_buff -> _create_script_controller
   (buff.lua:85-110, 303-312) rebuilds the script and runs on_buff_added
   AGAIN on every load; the surviving saved children are then re-added, and
   ACE on_repeat_add ('renew_duration', ace_buff.lua:277-281) re-arms each
   child to a fresh full day while the parent's deadline stands. Repeated
   loads renew again and role changes shift recipients.

   Form: exact replica of :303-312 whose ONLY change is skipping the
   first-time fanout (on_buff_added) for exactly those six parent scripts on
   RESTORE. The script controller is still constructed; on_buff_removed and
   every other script are untouched; a fresh grant runs as stock. A child
   missing at restore time is not silently granted a new full day (the
   parent's own deadline governs what remains).
]]

local V510 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v510'))
local _installed = false
local _c = { scripts = 0, restore_fanout_skipped = 0, cell_skipped = 0, fresh_fanout = 0, other_restore_fanout = 0, foreign_fanout = 0, err = 0 }
V510.counters = _c
V510._in_cell = false

-- The six parents: script alias -> the parent buff URI it belongs to. Both
-- must match (G-810: exact parent/data), and the LOADED on_buff_added must be
-- the first-party callback -- a foreign controller under the same alias keeps
-- stock fanout.
local DAY_PARENTS = {
   ['stonehearth:buff_scripts:deity_town_bonus:health_day'] = 'stonehearth:buffs:deity_town_bonus:health_day',
   ['stonehearth:buff_scripts:deity_town_bonus:hero_day'] = 'stonehearth:buffs:deity_town_bonus:hero_day',
   ['stonehearth:buff_scripts:deity_town_bonus:muse_day'] = 'stonehearth:buffs:deity_town_bonus:muse_day',
   ['stonehearth:buff_scripts:deity_town_bonus:peasant_day'] = 'stonehearth:buffs:deity_town_bonus:peasant_day',
   ['stonehearth:buff_scripts:deity_town_bonus:racing_day'] = 'stonehearth:buffs:deity_town_bonus:racing_day',
   ['stonehearth:buff_scripts:deity_town_bonus:wisdom_day'] = 'stonehearth:buffs:deity_town_bonus:wisdom_day',
}
V510.DAY_PARENTS = DAY_PARENTS

local function _first_party_callback(fn)
   if type(fn) ~= 'function' then return false end
   local ok, d = pcall(debug.getinfo, fn, 'S')
   if not ok or type(d) ~= 'table' then return false end
   local src = tostring(d.source or d.short_src or ''):gsub('\\', '/')
   return src:find('deity_town_bonus', 1, true) ~= nil and (src:find('stonehearth/', 1, true) ~= nil or src:find('stonehearth_ace/', 1, true) ~= nil)
end

-- Seam for the cell: script loading and callback attribution.
V510._deps = {
   load_script = function(script) return radiant.mods.load_script(script) end,
   first_party_callback = _first_party_callback,
}

local function _install()
   local Buff = radiant.mods.require('stonehearth.components.buffs.buff')
   assert(type(Buff) == 'table', 'Buff missing')
   assert(rawget(Buff, '_aoc_v510') == nil, 'already patched')
   local old = Buff._create_script_controller
   assert(type(old) == 'function', '_create_script_controller missing')
   local d = debug.getinfo(old, 'S')
   assert(d.short_src:find('components/buffs/buff', 1, true)
      and d.linedefined == 303 and d.lastlinedefined == 312,
      '_create_script_controller drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined))
   local MPG = require 'lib.mp_gate'
   Buff._aoc_v510 = true
   Buff._aoc_v510_old = old

   -- Exact replica of buff.lua:303-312; the ONLY change is the restore-only
   -- fanout skip for the six day-bonus parents.
   Buff._create_script_controller = function(self)
      if MPG.latched() then return old(self) end   -- SP-only
      local script = self._json.script

      if script then
         _c.scripts = _c.scripts + 1
         self._script_controller = V510._deps.load_script(script)()
         if self._script_controller.on_buff_added then
            local parent_uri = DAY_PARENTS[script]
            local exact = self._is_restore and parent_uri ~= nil
               and self._sv ~= nil and self._sv.uri == parent_uri
               and V510._deps.first_party_callback(self._script_controller.on_buff_added)
            if self._is_restore and parent_uri ~= nil and not exact then
               _c.foreign_fanout = _c.foreign_fanout + 1   -- same alias, unknown data/callback: stock fanout
            end
            if exact then
               -- the save leg's fixture parent carries its own saved marker: a load restores it before any cell runs
               if V510._in_cell or self._sv._aoc_v510_cell == true then
                  _c.cell_skipped = _c.cell_skipped + 1
               else
                  _c.restore_fanout_skipped = _c.restore_fanout_skipped + 1
                  -- One bounded receipt per VM at the first real delivery: stock
                  -- re-granted every child a fresh full day here.
                  if _c.restore_fanout_skipped == 1 then
                     log:always('V510 DELIVERED #1 restored day bonus kept its saved children (stock re-ran on_buff_added and renewed them to a new day): %s', tostring(script))
                  end
               end
            else
               if self._is_restore then _c.other_restore_fanout = _c.other_restore_fanout + 1 else _c.fresh_fanout = _c.fresh_fanout + 1 end
               self._script_controller:on_buff_added(self._sv._entity, self)
            end
         end
      end
   end
end

-- V510CELL (gate v510_cell), in either leg; the fix leg runs the installed replica, the control leg (kill switch)
-- the stock body through the same class slot.
--   V510CELL  synthetic buffs through the live Buff._create_script_controller with a stand-in script class.
--   V510REAL  the real Day of Wisdom on the town hearth (the producer's own target) and its real individual buffs
--             on the village's citizens; some game minutes later the load's script step is replayed on the live
--             parent and every child's deadline and reference count is read. No save is written or loaded.
-- The save/load leg at the end of the file (V510._save, driven by tools/cells/v510save.ps1 and v510load.ps1) puts
-- the same grant into a real save and reads the children after the engine's own restore.
local PLAYER = 'player_1'
local BUFF_PATH = 'stonehearth.components.buffs.buff'
local REAL_PARENT = 'stonehearth:buffs:deity_town_bonus:wisdom_day'
local REAL_CHILD = 'stonehearth:buffs:deity_town_bonus:wisdom_day:individual'
local REAL_GAP = 600       -- game seconds between the grant and the replayed restore step
local REAL_MAX_LOOPS = 6000

local function _pinned(fn, file, lo, hi)
   if type(fn) ~= 'function' then return false end
   local d = debug.getinfo(fn, 'S')
   return d.short_src:find(file, 1, true) ~= nil and d.linedefined == lo and d.lastlinedefined == hi
end

-- Runs the cell's own calls with the cell flag up and puts the product counters back afterwards; the calls are
-- synchronous, so no real traffic is booked in between. Returns what the cell itself moved.
local function _with_cell(fn)
   local snap = {}
   for k, v in pairs(_c) do snap[k] = v end
   V510._in_cell = true
   local ok, err = pcall(fn)
   V510._in_cell = false
   local moved = {}
   for k, v in pairs(snap) do moved[k] = _c[k] - v end
   for k, v in pairs(snap) do
      if k ~= 'cell_skipped' then _c[k] = v end
   end
   return ok, err, moved
end

local function _run_cell(fix)
   local Buff = radiant.mods.require(BUFF_PATH)
   if fix then
      assert(rawget(Buff, '_aoc_v510') == true, 'cell requires the fix installed')
   end
   local fails = {}
   local function check(cond, name) if not cond then fails[#fails + 1] = name end end
   local saved = V510._deps
   local real_load = radiant.mods.load_script
   local added = 0
   local first_party = true
   local function fake_load(script)
      return function() return { on_buff_added = function() added = added + 1 end, on_buff_removed = function() end } end
   end
   local rf0 = _c.restore_fanout_skipped
   local ok, err = _with_cell(function()
      local P = 'stonehearth:buff_scripts:deity_town_bonus:health_day'
      local function mk(script, restore, uri)
         return setmetatable({ _json = { script = script }, _is_restore = restore,
                               _sv = { _entity = {}, uri = uri or (script and V510.DAY_PARENTS[script]) or 'stonehearth:buffs:other' } }, { __index = Buff })
      end
      if not fix then
         -- Control: the same buffs through the stock body (buff.lua:303-312, under V-369's wrapper when that fix
         -- is on). Stock loads the script itself, so the stand-in class is handed over at radiant.mods.load_script.
         local stock = Buff._create_script_controller
         if rawget(Buff, '_aoc_v369') == true then stock = rawget(Buff, '_aoc_v369_old').create end
         check(rawget(Buff, '_aoc_v510') == nil and _pinned(stock, 'components/buffs/buff', 303, 312),
            'c0: the script seam ends in the stock body, no replica')
         radiant.mods.load_script = fake_load
         added = 0
         local a = mk(P, false); a:_create_script_controller()
         check(added == 1 and a._script_controller ~= nil, 'c1: a fresh day bonus fans out')
         added = 0
         local b = mk(P, true); b:_create_script_controller()
         check(added == 1 and b._script_controller ~= nil,
            string.format('c2: a restored day bonus fans out again (on_buff_added calls=%d) -- the defect', added))
         added = 0
         local c = mk('stonehearth:buff_scripts:something_else', true); c:_create_script_controller()
         check(added == 1, 'c3: another script fans out on restore')
         local d = mk(nil, true); d:_create_script_controller()
         check(d._script_controller == nil, 'c4: no script -> no controller')
         radiant.mods.load_script = real_load
         return
      end
      V510._deps = {
         load_script = fake_load,
         first_party_callback = function() return first_party end,
      }
      -- Arm 1: fresh parent grants (stock).
      added = 0
      local a = mk(P, false); a:_create_script_controller()
      check(added == 1 and a._script_controller ~= nil, 'arm1: ny dagbonus fanar ut som stock')
      -- Arm 2: restored parent keeps its children (no fanout), controller still built.
      added = 0
      local b = mk(P, true); b:_create_script_controller()
      check(added == 0 and b._script_controller ~= nil and b._script_controller.on_buff_removed ~= nil and _c.restore_fanout_skipped == rf0 and _c.cell_skipped >= 1,
         'arm2: restore -> ingen ny fanout, scriptcontroller finns (cellprovenans, inget riktigt kvitto)')
      -- Arm 2b (G-810): same alias but a foreign loaded callback -> stock fanout.
      added = 0; first_party = false
      local b2 = mk(P, true); b2:_create_script_controller()
      first_party = true
      check(added == 1 and _c.foreign_fanout >= 1, 'arm2b: frammande callback under samma alias -> stock fanout')
      -- Arm 2c (G-810): same alias but another parent buff URI -> stock fanout.
      added = 0
      local b3 = mk(P, true, 'stonehearth:buffs:other:parent'); b3:_create_script_controller()
      check(added == 1, 'arm2c: annan parent-URI under samma alias -> stock fanout')
      -- Arm 3: another script on restore still fans out (stock).
      added = 0
      local c = mk('stonehearth:buff_scripts:something_else', true); c:_create_script_controller()
      check(added == 1, 'arm3: andra skript fanar ut aven vid restore')
      -- Arm 4: no script -> nothing.
      local d = mk(nil, true); d:_create_script_controller()
      check(d._script_controller == nil, 'arm4: utan skript ingen controller')
      -- Arm 5: all six parents are gated, nothing else.
      local n = 0; for _ in pairs(V510.DAY_PARENTS) do n = n + 1 end
      check(n == 6 and V510.DAY_PARENTS['stonehearth:buff_scripts:deity_town_bonus:jungle_day'] == nil, 'arm5: exakt sex foraldrar (jungle/vigil/fast/poultry utanfor)')
      -- Arm 5b: the real first-party attribution accepts the real health_day script callback.
      local okR, real_cb = pcall(function() return radiant.mods.load_script(P)().on_buff_added end)
      check(okR and saved.first_party_callback(real_cb) == true and saved.first_party_callback(function() end) == false,
         'arm5b: riktiga attributionen godtar det riktiga skriptets callback och avvisar en aoc-closure')
      -- Arm 6 (control): the stock body fans out on restore.
      added = 0
      local e = mk(P, true)
      radiant.mods.load_script = V510._deps.load_script
      local okc = pcall(function() Buff._aoc_v510_old(e) end)
      radiant.mods.load_script = real_load
      check(okc and added == 1, 'arm6: stockkroppen fanar ut vid restore -- defekten')
   end)
   V510._deps = saved
   radiant.mods.load_script = real_load
   if not ok then fails[#fails + 1] = 'kast: ' .. tostring(err) end
   log:always('V510CELL %s arms=%d mode=%s%s', #fails == 0 and 'PASS' or 'FAIL', fix and 9 or 5, fix and 'fix' or 'control',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

-- The real arm's state between its two steps.
local _real = nil

local function _real_teardown(st)
   if not st then return end
   -- only what the cell's own grant put there: a refused fixture (buffs found before the grant) is left alone
   if st.granted then
      -- every citizen: a control re-fanout also reaches those who arrived between the two steps
      pcall(function()
         for _, citizen in stonehearth.population:get_population(PLAYER):get_citizens():each() do
            if radiant.entities.has_buff(citizen, REAL_CHILD) then radiant.entities.remove_buff(citizen, REAL_CHILD, true) end
         end
      end)
      pcall(function()
         if st.holder:is_valid() then radiant.entities.remove_buff(st.holder, REAL_PARENT, true) end
      end)
   end
   if st.proxy then
      pcall(function() radiant.entities.destroy_entity(st.holder) end)
   end
end

local function _real_fail(st, mode, why)
   _real_teardown(st)
   _real = nil
   log:always('V510REAL FAIL mode=%s err=[%s]', mode, tostring(why))
end

-- The fresh grant, exactly as CheerTownBonus:_add_buff makes it (add_buff on the town hearth); fills st.
local function _grant_into(st)
   local Buff = radiant.mods.require(BUFF_PATH)
   st.replica = rawget(Buff, '_aoc_v510') == true and 1 or 0
   local pop = stonehearth.population:get_population(PLAYER)
   assert(pop, 'no population for ' .. PLAYER)
   local town = stonehearth.town:get_town(PLAYER)
   local hearth = town and town:get_hearth()
   if hearth and hearth:is_valid() then
      st.holder, st.holder_kind = hearth, 'hearth'
   else
      -- no hearth in this town: a disposable object of the player's carries the parent
      st.holder, st.holder_kind, st.proxy = radiant.entities.create_entity('stonehearth:object:transient', { owner = PLAYER }), 'proxy', true
   end
   assert(not radiant.entities.has_buff(st.holder, REAL_PARENT), 'the holder already carries the day bonus')
   for _, citizen in pop:get_citizens():each() do
      assert(not radiant.entities.has_buff(citizen, REAL_CHILD), 'a citizen already carries the individual bonus')
   end
   st.parent = radiant.entities.add_buff(st.holder, REAL_PARENT)
   assert(st.parent ~= nil, 'the day bonus was not added')
   st.granted = true
   st.t0 = stonehearth.calendar:get_elapsed_time()
   st.parent_expire = st.parent._sv.expire_time
   for _, citizen in pop:get_citizens():each() do
      local bc = citizen:get_component('stonehearth:buffs')
      local child = bc and bc._sv.buffs[REAL_CHILD]
      if child then
         st.children[#st.children + 1] = { citizen = citizen, expire = child._sv.expire_time, refs = bc._sv.ref_counts[REAL_CHILD] }
      end
   end
   assert(#st.children >= 1, 'the fresh grant reached no citizen')
   assert(type(st.parent_expire) == 'number', 'the day bonus has no deadline')
end

-- Step 1 of the real arm.
local function _real_grant(fix)
   local mode = fix and 'fix' or 'control'
   local st = { fix = fix, children = {} }
   local ok, err = _with_cell(function() _grant_into(st) end)
   if not ok then
      _real_fail(st, mode, err)
      return
   end
   _real = st
   log:always('V510REAL GRANTED mode=%s holder=%s children=%d t0=%d replica=%d (restore step after %d game seconds)',
      mode, st.holder_kind, #st.children, st.t0, st.replica, REAL_GAP)
end

-- Step 2: what a load does to the saved parent. Buff:restore marks the instance (buff.lua:55) and post_activate ->
-- _create_buff reaches the script seam (:108); both are replayed here on the live parent.
local function _real_restore_step()
   local st = _real
   local mode = st.fix and 'fix' or 'control'
   local f = { alive = 0, kept = 0, renewed = 0, refs_grown = 0, rebuilt = -1, parent_kept = -1, gap = -1, shift_lo = 0, shift_hi = 0 }
   local ok, err, moved = _with_cell(function()
      f.gap = stonehearth.calendar:get_elapsed_time() - st.t0
      local parent = st.parent
      local old_controller = parent._script_controller
      local was = parent._is_restore
      parent._is_restore = true
      local okc, errc = pcall(function() parent:_create_script_controller() end)
      parent._is_restore = was
      assert(okc, errc)
      f.rebuilt = (parent._script_controller ~= nil and parent._script_controller ~= old_controller) and 1 or 0
      f.parent_kept = (parent._sv.expire_time == st.parent_expire) and 1 or 0
      for _, c in ipairs(st.children) do
         local bc = c.citizen:is_valid() and c.citizen:get_component('stonehearth:buffs')
         local child = bc and bc._sv.buffs[REAL_CHILD]
         if child and type(child._sv.expire_time) == 'number' then
            local shift = child._sv.expire_time - c.expire
            f.alive = f.alive + 1
            if shift == 0 then f.kept = f.kept + 1 elseif shift > 0 then f.renewed = f.renewed + 1 end
            if (bc._sv.ref_counts[REAL_CHILD] or 0) > c.refs then f.refs_grown = f.refs_grown + 1 end
            if f.alive == 1 or shift < f.shift_lo then f.shift_lo = shift end
            if f.alive == 1 or shift > f.shift_hi then f.shift_hi = shift end
         end
      end
   end)
   _real_teardown(st)
   _real = nil
   local pass
   if not ok then
      pass = false
   elseif st.fix then
      -- every saved child keeps its deadline and its single reference; the controller is rebuilt
      pass = st.replica == 1 and f.alive >= 1 and f.kept == f.alive and f.refs_grown == 0 and f.rebuilt == 1
         and f.parent_kept == 1 and f.gap >= REAL_GAP and moved.restore_fanout_skipped == 0 and moved.cell_skipped == 1
   else
      -- stock: every child starts a new full day from the replayed load (its deadline moves by the time that
      -- passed since the grant) and gains a reference, while the parent's own deadline stands -- the defect
      pass = st.replica == 0 and f.alive >= 1 and f.renewed == f.alive and f.refs_grown == f.alive and f.rebuilt == 1
         and f.parent_kept == 1 and f.gap >= REAL_GAP and math.abs(f.shift_lo - f.gap) <= 1 and math.abs(f.shift_hi - f.gap) <= 1
   end
   log:always('V510REAL %s mode=%s children=%d kept=%d renewed=%d refs_grown=%d shift=%d..%d gap=%d parent_kept=%d rebuilt=%d holder=%s replica=%d receipt=+%d cell_skipped=+%d err=[%s]',
      pass and 'PASS' or 'FAIL', mode, f.alive, f.kept, f.renewed, f.refs_grown, f.shift_lo, f.shift_hi, f.gap,
      f.parent_kept, f.rebuilt, tostring(st.holder_kind), st.replica or -1, moved.restore_fanout_skipped or 0,
      moved.cell_skipped or 0, ok and '' or tostring(err))
end

-- One step per call; true when the real arm is over. The listener in _arm_cell calls it once per game loop.
local function _real_tick(ts, fix)
   if ts.phase == 0 then
      ts.phase = 1
      _real_grant(fix)
      return _real == nil
   end
   ts.loops = ts.loops + 1
   local gap = stonehearth.calendar:get_elapsed_time() - _real.t0
   if gap >= REAL_GAP then
      _real_restore_step()
      return true
   end
   if ts.loops > REAL_MAX_LOOPS then
      _real_fail(_real, fix and 'fix' or 'control', string.format('the game clock moved %d s in %d game loops (needs %d)', gap, ts.loops, REAL_GAP))
      return true
   end
   return false
end

-- Exposed for the offline test.
V510._cell = { run = _run_cell, tick = _real_tick, gap = REAL_GAP }

local function _arm_cell(fix)
   local fired = false
   local function arm()
      if fired then return end
      fired = true
      local okc, errc = pcall(_run_cell, fix)
      if not okc then log:always('V510CELL FAIL err=%s', tostring(errc)) end
      -- The real arm needs game time to pass between its steps: one step per game loop, from a listener made
      -- here (never from inside a game-loop callback, where the listener table is being walked).
      local ts, listener = { phase = 0, loops = 0 }, nil
      listener = radiant.events.listen(radiant, 'radiant:gameloop', function()
         local okr, done = pcall(_real_tick, ts, fix)
         if not okr then
            _real_fail(_real, fix and 'fix' or 'control', done)
            done = true
         end
         if done and listener then
            listener:destroy()
            listener = nil
         end
      end)
   end
   radiant.events.listen_once(radiant, 'aoc:benchmark:world_ready', arm)
   radiant.events.listen_once(radiant, 'radiant:new_game', arm)
   radiant.events.listen_once(radiant, 'radiant:game_loaded', arm)
end

local function _want_cell()
   local want_cell = radiant.util.get_config('v510_cell', false)
   return want_cell == true or want_cell == 'true'
end

function V510.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v510_daybonus_fix', true) ~= true then
      log:always('PATCH v510_daybonus_fix SKIPPED (kill switch mods.aoc.v510_daybonus_fix=false)')
      -- Control leg: the same cell against the stock body.
      if _want_cell() then
         _arm_cell(false)
      end
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v510_daybonus_fix SKIPPED err=%s', tostring(err))
      return
   end
   log:always('PATCH v510_daybonus_fix INSTALLED (six day-bonus parents skip on_buff_added on restore when data and loaded callback are exact; children keep their saved deadline)')
   pcall(function() require('lib.perf_counters').register('v510_daybonus', _c) end)
   if _want_cell() then
      _arm_cell(true)
   end
end

-- Save/load leg (tools/cells/v510save.ps1 and v510load.ps1 through aoc:drive_v1960 daybonus_save / daybonus_load).
-- The save half grants the real day bonus as the real arm does and marks the parent as the fixture's; the mark is
-- saved with the buff, so the engine's restore of it in the loaded world books as the cell's and leaves the bounded
-- receipt unspent. The load half reads the same buffs after that restore: no step of the load is replayed.
local _save = nil

local function _split(s)
   local out = {}
   for v in tostring(s or ''):gmatch('[^;]+') do out[#out + 1] = tonumber(v) end
   return out
end

local function _save_state(out)
   local st = _save
   out.now = stonehearth.calendar:get_elapsed_time()
   out.t0 = st.t0
   out.gap = out.now - st.t0
   out.holder_kind = st.holder_kind
   out.holder_id = st.holder:get_id()
   out.replica_n = st.replica
   local hbc = st.holder:is_valid() and st.holder:get_component('stonehearth:buffs')
   local parent = hbc and hbc._sv.buffs[REAL_PARENT]
   out.parent_n = (parent ~= nil and parent == st.parent) and 1 or 0
   out.marker_n = (parent and parent._sv._aoc_v510_cell == true) and 1 or 0
   out.parent_expire = parent and string.format('%.3f', parent._sv.expire_time) or ''
   local ids, expires, refs = {}, {}, {}
   for _, c in ipairs(st.children) do
      local bc = c.citizen:is_valid() and c.citizen:get_component('stonehearth:buffs')
      local child = bc and bc._sv.buffs[REAL_CHILD]
      if child and type(child._sv.expire_time) == 'number' then
         ids[#ids + 1] = tostring(c.citizen:get_id())
         expires[#expires + 1] = string.format('%.3f', child._sv.expire_time)
         refs[#refs + 1] = tostring(bc._sv.ref_counts[REAL_CHILD] or 0)
      end
   end
   -- lists as text: the host hands them to the load half unparsed
   out.children, out.granted = #ids, #st.children
   out.ids, out.expires, out.refs = table.concat(ids, ';'), table.concat(expires, ';'), table.concat(refs, ';')
end

V510._save = {}

function V510._save.grant()
   local out = { ok_n = 0 }
   if _save ~= nil or _real ~= nil then
      out.err = 'a day-bonus fixture is already up'
      return out
   end
   local st = { children = {} }
   local ok, err = _with_cell(function()
      _grant_into(st)
      st.parent._sv._aoc_v510_cell = true
      st.parent.__saved_variables:mark_changed()
      if st.proxy then
         -- parented into the world next to a citizen, so the save carries the holder like any placed object
         st.placed = pcall(function()
            radiant.terrain.place_entity(st.holder, radiant.entities.get_world_grid_location(st.children[1].citizen))
         end)
      end
   end)
   if not ok then
      _real_teardown(st)
      out.err = tostring(err)
      return out
   end
   _save = st
   _save_state(out)
   out.placed_n = st.placed and 1 or 0
   out.ok_n = 1
   return out
end

function V510._save.state()
   local out = { ok_n = 0 }
   if _save == nil then
      out.err = 'no day-bonus fixture'
      return out
   end
   local ok, err = pcall(_save_state, out)
   out.ok_n = ok and 1 or 0
   if not ok then out.err = tostring(err) end
   return out
end

function V510._save.cleanup()
   local out = { ok_n = 1, had_n = _save and 1 or 0, left = 0 }
   local st = _save
   _save = nil
   _with_cell(function() _real_teardown(st) end)
   pcall(function()
      for _, citizen in stonehearth.population:get_population(PLAYER):get_citizens():each() do
         if radiant.entities.has_buff(citizen, REAL_CHILD) then out.left = out.left + 1 end
      end
   end)
   return out
end

-- Load half. arg: holder_id, parent_expire and the three lists exactly as the save half reported them.
function V510._save.read(arg)
   local out = { ok_n = 0, parent_n = 0, marker_n = 0, restored_n = 0, controller_n = 0, parent_shift = 0, asked = 0,
                 alive = 0, missing = 0, kept = 0, renewed = 0, refs_grown = 0, shift_lo = 0, shift_hi = 0 }
   local ok, err = pcall(function()
      arg = arg or {}
      local Buff = radiant.mods.require(BUFF_PATH)
      out.replica_n = rawget(Buff, '_aoc_v510') == true and 1 or 0
      out.now = stonehearth.calendar:get_elapsed_time()
      out.cell_skipped, out.restore_fanout_skipped = _c.cell_skipped, _c.restore_fanout_skipped
      out.other_restore_fanout, out.foreign_fanout = _c.other_restore_fanout, _c.foreign_fanout
      local holder = radiant.entities.get_entity(tonumber(arg.holder_id))
      local hbc = holder and holder:is_valid() and holder:get_component('stonehearth:buffs')
      local parent = hbc and hbc._sv.buffs[REAL_PARENT]
      if parent then
         out.parent_n = 1
         out.marker_n = parent._sv._aoc_v510_cell == true and 1 or 0
         -- set by Buff:restore only: this instance came out of the save
         out.restored_n = rawget(parent, '_is_restore') == true and 1 or 0
         out.controller_n = parent._script_controller ~= nil and 1 or 0
         out.parent_shift = parent._sv.expire_time - tonumber(arg.parent_expire)
      end
      local ids, expires, refs = _split(arg.ids), _split(arg.expires), _split(arg.refs)
      assert(#ids >= 1 and #ids == #expires and #ids == #refs, 'the saved lists do not match')
      out.asked = #ids
      for i = 1, #ids do
         local e = radiant.entities.get_entity(ids[i])
         local bc = e and e:is_valid() and e:get_component('stonehearth:buffs')
         local child = bc and bc._sv.buffs[REAL_CHILD]
         if child and type(child._sv.expire_time) == 'number' then
            -- a restored timer is re-created from the saved deadline; the native timer keeps whole seconds
            local shift = child._sv.expire_time - expires[i]
            out.alive = out.alive + 1
            if math.abs(shift) <= 1 then out.kept = out.kept + 1 elseif shift > 1 then out.renewed = out.renewed + 1 end
            if (bc._sv.ref_counts[REAL_CHILD] or 0) > refs[i] then out.refs_grown = out.refs_grown + 1 end
            if out.alive == 1 or shift < out.shift_lo then out.shift_lo = shift end
            if out.alive == 1 or shift > out.shift_hi then out.shift_hi = shift end
         else
            out.missing = out.missing + 1
         end
      end
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

return V510
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 6c0a9e20
