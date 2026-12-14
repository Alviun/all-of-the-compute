--[[
   V-508 (gate v508_fix, default ON, SP-only via lib.mp_gate; kill switch
   mods.aoc.v508_fix=false).

   ACE's Buff:_create_timer (monkey_patches/ace_buff.lua:221-256) handles
   partial expiry: the timer callback subtracts the whole
   `remove_stacks_on_expire` from the stack count but calls
   `_destroy_last_stack_modifiers()` exactly once, while `_create_modifiers`
   (:184-189) pushed one modifier group per stack. Sweltering (max 10,
   remove 6) keeps 9 groups of attribute strength on 4 counted stacks until
   full expiry or a load; soaked/minor_sting (remove 2) and light_headed
   (remove 3) share the shape.

   Form (G-810): ACE's _create_timer stays untouched. A narrow seam on
   _set_expiration_timer (:258-264) recognises ACE's expiry closure (the
   :233-253 body) and installs a wrapper that decides AT FIRE TIME: a latched
   MP session runs the captured original closure (exact first-branch stock
   fallback even when the timer was armed in single player); otherwise the
   corrected expiry runs, destroying exactly as many existing groups as stacks
   were removed, and re-arms through the same seam with the ORIGINAL closure.
   Full expiry, cooldown, saved deadline/dirty and callback order are
   unchanged; a removal of one keeps stock behaviour.
]]

local V508 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v508'))
local _installed = false
local _c = { timers = 0, partial_expiries = 0, extra_groups_destroyed = 0, mp_arm_stock = 0, mp_fire_stock = 0,
             unknown_shape_stock = 0, cell_partials = 0, err = 0 }
V508.counters = _c
V508._in_cell = false

-- Exact ledger shape the corrected expiry may touch: a dense integer array
-- (one modifier group per stack, :184-189). Anything else is handed to the
-- captured original closure BEFORE any mutation, so stock's own outcome
-- (including its throw on a nil ledger) is preserved rather than silently
-- turned into a fixed success (G-812).
local function _dense_ledger(t)
   if type(t) ~= 'table' then return false end
   local n, c = #t, 0
   for k in pairs(t) do
      c = c + 1
      if type(k) ~= 'number' or k < 1 or k > n or k % 1 ~= 0 then return false end
   end
   return c == n
end
V508._dense_ledger = _dense_ledger

-- ACE's expiry closure: defined at ace_buff.lua:233, ends :253.
local function _is_ace_callback(fn)
   if type(fn) ~= 'function' then return false end
   local ok, d = pcall(debug.getinfo, fn, 'S')
   return ok and type(d) == 'table' and tostring(d.short_src):find('ace_buff', 1, true) ~= nil
      and d.linedefined == 233 and d.lastlinedefined == 253
end
-- Seam (real by default; the cell injects identity/latch fakes).
V508._deps = { is_ace_callback = _is_ace_callback, latched = function() return false end }

-- Corrected expiry (ACE :232-250 with the group count fixed); `fn` is the
-- captured original closure, handed back to the seam for the re-arm.
-- The supported form (G-813), decided BEFORE any mutation; every other shape
-- runs the captured original closure so stock decides exactly as it would:
-- finite integer stacks and removal, removal > 1, a partial expiry
-- (stacks - removal > 0) and a dense ledger with exactly one group per
-- stack. Boolean flags, remove-one, full expiry, group/stack mismatch and
-- fractional removal are stock's.
local function _supported(self)
   local stacks = self._sv and self._sv.stacks
   local removal = self._json and self._json.remove_stacks_on_expire
   -- G-814: only the stacking policy whose expiry the contract covers, and
   -- only when the buff's release method is exactly ACE's :199-206 body (an
   -- instance or later class override is a different release owner).
   if not self._json or self._json.repeat_add_action ~= 'stack_and_refresh' then return false, 'policy' end
   if V508._release_fn == nil or self._destroy_last_stack_modifiers ~= V508._release_fn then return false, 'release_owner' end
   if type(stacks) ~= 'number' or stacks ~= stacks or stacks % 1 ~= 0 then return false, 'stacks' end
   if type(removal) ~= 'number' or removal ~= removal or removal % 1 ~= 0 or removal <= 1 then return false, 'removal' end
   if stacks - removal <= 0 then return false, 'full' end
   local ledger = self._attribute_modifiers
   if not _dense_ledger(ledger) or #ledger ~= stacks then return false, 'ledger' end
   return true
end
V508._supported = _supported

local function _corrected_fire(self, fn)
   if not _supported(self) then
      _c.unknown_shape_stock = _c.unknown_shape_stock + 1
      return fn()
   end
   local removal = self._json.remove_stacks_on_expire
   self._sv.stacks = self._sv.stacks - removal
   -- One group per stack was created (:184-189): release exactly the groups
   -- of the stacks that just expired.
   for _ = 1, removal do
      self:_destroy_last_stack_modifiers()
   end
   -- The re-arm is part of the outcome: a throw here propagates like stock's
   -- and nothing below is counted or receipted (G-812).
   self:_set_expiration_timer(self._default_duration, fn)
   if V508._in_cell then
      _c.cell_partials = _c.cell_partials + 1
   else
      _c.partial_expiries = _c.partial_expiries + 1
      _c.extra_groups_destroyed = _c.extra_groups_destroyed + (removal - 1)
      -- One bounded receipt per VM at the first real delivery.
      if _c.extra_groups_destroyed == removal - 1 then
         log:always('V508 DELIVERED #1 partial buff expiry released %d modifier groups for %d expired stacks (ACE released one)', removal, removal)
      end
   end
end
V508._corrected_fire = _corrected_fire

local function _install()
   local Buff = radiant.mods.require('stonehearth.components.buffs.buff')
   assert(type(Buff) == 'table', 'Buff missing')
   assert(rawget(Buff, '_aoc_v508') == nil, 'already patched')
   local ct = Buff._create_timer
   assert(type(ct) == 'function', '_create_timer missing')
   local d = debug.getinfo(ct, 'S')
   assert(d.short_src:find('ace_buff', 1, true) and d.linedefined == 221 and d.lastlinedefined == 256,
      '_create_timer is not the ACE body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local old_set = Buff._set_expiration_timer
   assert(type(old_set) == 'function', '_set_expiration_timer missing')
   local ds = debug.getinfo(old_set, 'S')
   assert(ds.short_src:find('ace_buff', 1, true) and ds.linedefined == 258 and ds.lastlinedefined < 266,
      '_set_expiration_timer is not the ACE body: ' .. tostring(ds.short_src) .. ':' .. tostring(ds.linedefined) .. '-' .. tostring(ds.lastlinedefined))
   local rel = Buff._destroy_last_stack_modifiers
   assert(type(rel) == 'function', '_destroy_last_stack_modifiers missing')
   local dr = debug.getinfo(rel, 'S')
   assert(dr.short_src:find('ace_buff', 1, true) and dr.linedefined == 199 and dr.lastlinedefined == 206,
      '_destroy_last_stack_modifiers is not the ACE body: ' .. tostring(dr.short_src) .. ':' .. tostring(dr.linedefined) .. '-' .. tostring(dr.lastlinedefined))
   V508._release_fn = rel   -- identity compared at every fire, before any mutation
   local MPG = require 'lib.mp_gate'
   V508._deps.latched = function() return MPG.latched() end
   Buff._aoc_v508 = true
   Buff._aoc_v508_old_set = old_set

   -- MP first at the arm as well as at the fire (G-812): a latched session
   -- schedules stock's own closure and creates no wrapper or counter. Only
   -- ACE's own expiry closure is wrapped; any other callback passes through.
   Buff._set_expiration_timer = function(self, duration, fn)
      if V508._deps.latched() then
         _c.mp_arm_stock = _c.mp_arm_stock + 1
         return old_set(self, duration, fn)
      end
      if V508._deps.is_ace_callback(fn) then
         _c.timers = _c.timers + 1
         local wrapped = function()
            if V508._deps.latched() then
               _c.mp_fire_stock = _c.mp_fire_stock + 1
               return fn()   -- stock first at fire time
            end
            return _corrected_fire(self, fn)
         end
         return old_set(self, duration, wrapped)
      end
      return old_set(self, duration, fn)
   end
end

-- V508CELL (gate v508_cell): synthetic buffs with N modifier groups armed
-- through the REAL class seam (ACE's _set_expiration_timer with the calendar
-- timer stubbed); the ACE :233-253 closure is stood in by a per-instance
-- replica registered with the identity seam. Stock behaviour as control,
-- MP-at-fire as the first-branch fallback arm.
local function _run_cell()
   local Buff = radiant.mods.require('stonehearth.components.buffs.buff')
   assert(rawget(Buff, '_aoc_v508') == true, 'cell requires the fix installed')
   local fails = {}
   local function check(cond, name) if not cond then fails[#fails + 1] = name end end
   local saved_deps = V508._deps
   local cal = stonehearth.calendar
   local saved_set_timer = cal.set_timer
   local ace_like = setmetatable({}, { __mode = 'k' })
   V508._deps = { is_ace_callback = function(fn) return ace_like[fn] == true end, latched = function() return false end }
   V508._in_cell = true
   local ok, err = pcall(function()
      local function mk(stacks, remove)
         -- Everything ACE's real _set_expiration_timer (:258-264) touches on the buff:
         -- _timer (from the stubbed calendar), _sv.expire_time and __saved_variables:mark_changed().
         local s = setmetatable({ _sv = { stacks = stacks, max_stacks = stacks }, _json = { remove_stacks_on_expire = remove, repeat_add_action = 'stack_and_refresh' },
                                  __saved_variables = { mark_changed = function() end },
                                  _default_duration = '1h', _attribute_modifiers = {}, destroyed = 0, fired = nil, arms = 0 }, { __index = Buff })
         for i = 1, stacks do
            local grp = {}
            grp[1] = { destroy = function() s.destroyed = s.destroyed + 1 end }
            s._attribute_modifiers[i] = grp
         end
         s.destroy = function(self) self.full = true end
         -- Stand-in for ACE's :233-253 closure (one group released, re-arm with itself).
         local destroy_fn
         destroy_fn = function()
            local stacks_to_remove = s._json.remove_stacks_on_expire
            if stacks_to_remove then
               s._sv.stacks = s._sv.stacks - (type(stacks_to_remove) == 'number' and stacks_to_remove or 1)
               if s._sv.stacks > 0 then
                  s:_destroy_last_stack_modifiers()
                  s:_set_expiration_timer(s._default_duration, destroy_fn)
                  return
               end
            end
            s._removed_due_to_expiration = true
            s._sv.stacks = 0
            s:destroy()
         end
         s.ace_fn = destroy_fn
         return s
      end
      -- The calendar timer is stubbed: it records the callback the seam handed to ACE's setter
      -- (ACE :259 reads the timer's expire time right after set_timer).
      cal.set_timer = function(_, reason, duration, cb)
         local t = { destroy = function() end, is_active = function() return true end, get_expire_time = function() return 0 end, cb = cb }
         return t
      end
      local function arm(s, ace) if ace then ace_like[s.ace_fn] = true end; s:_set_expiration_timer('1h', s.ace_fn); s.arms = s.arms + 1 end
      local function fire(s) s._timer.cb() end
      -- Arm 1 (sweltering shape): 10 stacks, remove 6 -> 4 stacks, 4 groups; re-armed through the seam.
      local a = mk(10, 6); arm(a, true); fire(a)
      check(a._sv.stacks == 4 and #a._attribute_modifiers == 4 and a.destroyed == 6 and not a.full and a._timer and a._timer.cb ~= a.ace_fn,
         string.format('arm1: 10-6 -> stacks=%d groups=%d destroyed=%d, ateramerad via seamen', a._sv.stacks, #a._attribute_modifiers, a.destroyed))
      -- Arm 2 (control): a callback the seam does not recognise runs ACE's behaviour: 9 groups on 4 stacks.
      local b = mk(10, 6); arm(b, false); fire(b)
      check(b._sv.stacks == 4 and #b._attribute_modifiers == 9 and b._timer.cb == b.ace_fn,
         string.format('arm2: okand callback -> ACE-beteende %d grupper pa %d stackar -- defekten', #b._attribute_modifiers, b._sv.stacks))
      -- Arm 3: remove 1 behaves exactly like stock.
      local c = mk(4, 1); arm(c, true); fire(c)
      check(c._sv.stacks == 3 and #c._attribute_modifiers == 3, 'arm3: remove=1 som stock (3/3)')
      -- Arm 4: full expiry (2-2) destroys the buff.
      local d = mk(2, 2); arm(d, true); fire(d)
      check(d.full == true and d._sv.stacks == 0 and d._removed_due_to_expiration == true, 'arm4: 2-2 -> full expiry som stock')
      -- Arm 5: boolean remove flag removes one stack and one group.
      local e = mk(3, true); arm(e, true); fire(e)
      check(e._sv.stacks == 2 and #e._attribute_modifiers == 2, 'arm5: boolean flagga -> en stack, en grupp')
      -- Arm 6 (G-813): fewer groups than stacks is a mismatch -> the captured original runs (stock: one group).
      local f = mk(5, 3); table.remove(f._attribute_modifiers); table.remove(f._attribute_modifiers); table.remove(f._attribute_modifiers)
      local us6 = _c.unknown_shape_stock
      arm(f, true); fire(f)
      check(f._sv.stacks == 2 and #f._attribute_modifiers == 1 and _c.unknown_shape_stock == us6 + 1, 'arm6: farre grupper an stackar -> originalclosuren (stock 2/1), ingen fixvag')
      -- Arm 7 (G-810): armed in SP, MP latched at FIRE -> the captured original closure runs (stock 4/9).
      local g = mk(10, 6); arm(g, true)
      V508._deps.latched = function() return true end
      local mp0 = _c.mp_fire_stock
      fire(g)
      V508._deps.latched = function() return false end
      check(g._sv.stacks == 4 and #g._attribute_modifiers == 9 and _c.mp_fire_stock == mp0 + 1,
         'arm7: MP latched vid fire -> originalclosuren kor (stock 4/9), first-branch fallback')
      -- Arm 8 (G-812): MP latched at ARM -> stock's closure is scheduled as-is, no wrapper, no timer counter.
      local h = mk(10, 6)
      V508._deps.latched = function() return true end
      local t0, ma0 = _c.timers, _c.mp_arm_stock
      arm(h, true)
      V508._deps.latched = function() return false end
      check(h._timer and h._timer.cb == h.ace_fn and _c.timers == t0 and _c.mp_arm_stock == ma0 + 1,
         'arm8: MP latched vid arm -> originalclosuren schemalagd oforandrad, ingen wrapper/raknare')
      fire(h)
      check(h._sv.stacks == 4 and #h._attribute_modifiers == 9, 'arm8b: den oforandrade closuren ger stock 4/9')
      -- Arm 9 (G-812): nil modifier ledger -> the captured original runs before any mutation and
      -- throws exactly like stock (same error text, no fixed success, no counter).
      local i1, i2 = mk(10, 6), mk(10, 6)
      i1._attribute_modifiers, i2._attribute_modifiers = nil, nil
      arm(i1, false); arm(i2, true)
      local cp0, us0 = _c.cell_partials, _c.unknown_shape_stock
      local okS, errS = pcall(fire, i1)
      local okF, errF = pcall(fire, i2)
      check(okS == false and okF == false and tostring(errS) == tostring(errF) and _c.cell_partials == cp0 and _c.unknown_shape_stock == us0 + 1
         and i2._sv.stacks == i1._sv.stacks,
         string.format('arm9: nil-ledger -> stock och fix kastar lika (okS=%s okF=%s same=%s), ingen tyst success', tostring(okS), tostring(okF), tostring(tostring(errS) == tostring(errF))))
      -- Arm 10 (G-812): a throwing re-arm propagates and is never counted as a success.
      local j = mk(10, 6); arm(j, true)
      j._set_expiration_timer = function() error('rearm fault', 0) end
      local cp1 = _c.cell_partials
      local okJ, errJ = pcall(fire, j)
      check(okJ == false and tostring(errJ) == 'rearm fault' and _c.cell_partials == cp1 and j._sv.stacks == 4 and #j._attribute_modifiers == 4,
         string.format('arm10: kastande rearm -> felet propagerar (%s), ingen success raknad', tostring(errJ)))
      -- Arm 11 (G-813): dense ledger with fewer groups than stacks (10/6, 2 groups) -> original (stock 4/1).
      local k = mk(10, 6)
      k._attribute_modifiers = { k._attribute_modifiers[1], k._attribute_modifiers[2] }
      local us11 = _c.unknown_shape_stock
      arm(k, true); fire(k)
      check(k._sv.stacks == 4 and #k._attribute_modifiers == 1 and _c.unknown_shape_stock == us11 + 1, 'arm11: tat ledger med farre grupper an stackar -> originalclosuren (stock 4/1)')
      -- Arm 12 (G-813): fractional removal (2.5) -> original (stock: 7.5 stacks, ONE group released -> 9).
      local l = mk(10, 2.5)
      local us12 = _c.unknown_shape_stock
      arm(l, true); fire(l)
      check(l._sv.stacks == 7.5 and #l._attribute_modifiers == 9 and _c.unknown_shape_stock == us12 + 1,
         string.format('arm12: fraktionell removal -> originalclosuren (stock 7.5/9), fick %s/%d', tostring(l._sv.stacks), #l._attribute_modifiers))
      -- Arm 13 (G-814): another stacking policy ('refresh') -> original (stock 4/9), never the fix.
      local m = mk(10, 6)
      m._json.repeat_add_action = 'refresh'
      local us13 = _c.unknown_shape_stock
      arm(m, true); fire(m)
      check(m._sv.stacks == 4 and #m._attribute_modifiers == 9 and _c.unknown_shape_stock == us13 + 1, 'arm13: policy refresh -> originalclosuren (stock 4/9)')
      -- Arm 14 (G-814): an instance override of the release method -> original runs it exactly ONCE (stock),
      -- the fix (six calls) never runs against a foreign release owner.
      local n = mk(10, 6)
      local rel_calls = 0
      n._destroy_last_stack_modifiers = function(self) rel_calls = rel_calls + 1; return Buff._destroy_last_stack_modifiers(self) end
      local us14 = _c.unknown_shape_stock
      arm(n, true); fire(n)
      check(n._sv.stacks == 4 and #n._attribute_modifiers == 9 and rel_calls == 1 and _c.unknown_shape_stock == us14 + 1,
         string.format('arm14: instansoverride av release -> originalclosuren (stock 4/9, %d anrop)', rel_calls))
   end)
   cal.set_timer = saved_set_timer
   V508._deps = saved_deps
   V508._in_cell = false
   if not ok then fails[#fails + 1] = 'kast: ' .. tostring(err) end
   log:always('V508CELL %s arms=14%s', #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V508.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v508_fix', true) ~= true then
      log:always('PATCH v508_fix SKIPPED (kill switch mods.aoc.v508_fix=false)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v508_fix SKIPPED (ACE not present; stock has no partial stack expiry)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v508_fix SKIPPED err=%s', tostring(err))
      return
   end
   log:always('PATCH v508_fix INSTALLED (expiry seam on _set_expiration_timer: partial expiry releases one modifier group per expired stack; stock closure in MP at arm and fire; unknown ledger shapes stay stock)')
   pcall(function() require('lib.perf_counters').register('v508', _c) end)
   local want_cell = radiant.util.get_config('v508_cell', false)
   if want_cell == true or want_cell == 'true' then
      local fired = false
      local function arm() if fired then return end; fired = true; local okc, errc = pcall(_run_cell); if not okc then log:always('V508CELL FAIL err=%s', tostring(errc)) end end
      radiant.events.listen_once(radiant, 'aoc:benchmark:world_ready', arm)
      radiant.events.listen_once(radiant, 'radiant:new_game', arm)
      radiant.events.listen_once(radiant, 'radiant:game_loaded', arm)
   end
end

return V508
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f6ba00dd
