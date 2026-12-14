--[[
   V-282 (P15, blue; client only; gate v282_fix, default on since 0.70.0, kill switch mods.aoc.v282_fix=false; cell
   gate v282_cell, default off).

   WidgetComponent:_start (references/stonehearth/services/client/widget/widget.lua:135-159) evaluates the spam
   logger's arguments e:down(1) and e:up(1) unconditionally (:136) and reads the same two button states again for its
   branches (:141, :144); nothing mutates the event in between. Stock therefore reads 3 times on a down event and 4
   times on up/move events. The fix is an exact-body replica that reads `local down = e:down(1)` and
   `local up = e:up(1)` once, in stock's order, and uses exactly those booleans in the branches. Point2
   allocation, double-click rules, callback order, _mouse_down writes, return value and error propagation are stock's.
   No memo across events, no change to _dragging, WidgetService or the event object, no saved or remoted state.
   Client-local, so no MPGate; nothing here proves multiplayer parity.

   Log parity: stock's `log` is a file local of widget.lua (the sandbox has no debug.getupvalue). Its category is
   (__get_current_module_name(3) or 'c') .. '.widget' (radiant/modules/log.lua:129), read from the defining chunk's
   source (radiant/lib/env.lua:23-43), i.e. 'stonehearth.widget'; a logger created here would be 'aoc.widget' with
   its own level. create_logger fixed the spam method once from Log.get_log_level(category) (log.lua:138,183), whose
   per-category cache never changes (log.lua:40-47). So stock's spam writes exactly when get_log_level(category) >=
   SPAM, for the whole session. The replica reads that level through the captured, pinned Log.get_log_level: at
   SPAM or above it delegates to the captured stock body (exact row through stock's own logger, stock's reads);
   below it runs the hoisted form, where stock's spam call is set_log_level's no-op closure (log.lua:176).
   Provenance: that equality holds only if stock's logger came from the stock factory. The live create_logger (its
   hash covers set_log_level and the level closures), return_logger (no recycled logger state), is_enabled,
   get_log_level and env.lua's __get_current_module_name (the category rule; a wrapper or replacement would shift
   the stack or the name) are therefore required at their pinned bodies, and Log.SPAM at 9; any foreign one SKIPs.
   Boundary: a second log.lua instance replacing radiant.log, or a logger re-levelled through debug access the
   sandbox does not have, would diverge; this is not a general logger guarantee.

   Install: the live _start must be the pinned stock body (path suffix, line span and string.dump body hash), the
   class unpatched and the logger factory pinned as above; otherwise SKIPPED and stock stays. The master switch
   patches_enabled=false skips as well.

   Receipt: one bounded `V282 DELIVERED #1` the first time a real (userdata) mouse event reached the hoisted form
   outside the cell; it names the branch and the reads stock would have made there. Table events (offline suites,
   the cell), delegated calls and events while V282._cell_active is set never consume it.

   Cell (gate v282_cell): in both legs the captured stock body is driven with counting fake events (positive control:
   3 reads on down, 4 on up/move). The fix leg also proves the live replica reads exactly twice (stock's count when
   the stock logger is at spam) with stock's order and the same results, callbacks, Point2 coordinates, _mouse_down
   writes and error order (a read throwing at index 1/2 throws in both; at index 3/4 only stock throws). The control
   leg proves the live _start is the untouched stock.
]]

local V282 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v282'))

local _installed = false
local _c = { delivered = 0, book_faults = 0, delegated = 0 }
V282.counters = _c
V282._cell_active = false

local CLASS = 'stonehearth.services.client.widget.widget'
local SUB_CATEGORY = 'widget'
local SPAM = 9
-- { source suffix, linedefined, lastlinedefined, string.dump body hash }
local PIN = { 'services/client/widget/widget.lua', 135, 159, '79ccd7a9:970' }
local LOG_SRC = 'radiant/modules/log.lua'
-- The logger factory as the game loads it (radiant.smod; byte-identical to references/), as pinned by V-283.
local LOG_PINS = {
   get_log_level = { LOG_SRC, 40, 47, 'eaa9e42e:245' },
   is_enabled = { LOG_SRC, 49, 51, '7735aedc:198' },
   return_logger = { LOG_SRC, 113, 122, 'fb34b872:381' },
   create_logger = { LOG_SRC, 124, 185, '684d3ee1:2650' },
}
local ENV_PIN = { 'radiant/lib/env.lua', 23, 43, '737cafdd:693' }
V282.PIN = PIN
V282.LOG_PIN = LOG_PINS.get_log_level
V282.LOG_PINS = LOG_PINS
V282.ENV_PIN = ENV_PIN
V282.category = nil

-- Bound at install.
local _get_level = nil
local _cat = nil

-- Lua 5.1 dump: 12-byte header, then the top-level source string (size_t length + bytes). Skipping it keeps the
-- hash independent of the load path while covering code, constants, line info and nested closures.
function V282.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil, 'no dump' end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil, 'dump failed' end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil, 'unexpected size_t ' .. tostring(sizet) end
   local len = 0
   for k = sizet, 1, -1 do len = len * 256 + d:byte(12 + k) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil, 'empty body' end
   local h = 5381
   for k = 1, #body do
      h = (h * 33 + body:byte(k)) % 4294967296
   end
   return string.format('%08x:%d', h, #body)
end

local function _ends_with_path(src, suffix)
   if src == suffix then return true end
   local n = #suffix
   return #src > n and src:sub(-n) == suffix and src:sub(-n - 1, -n - 1) == '/'
end

local function _check(fn, pin, what)
   if type(fn) ~= 'function' then return false, what .. ' missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   if not (_ends_with_path(src, pin[1]) and d.linedefined == pin[2] and d.lastlinedefined == pin[3]) then
      return false, what .. ' drifted: ' .. src .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
   end
   local h, why = V282.body_hash(fn)
   if h ~= pin[4] then
      return false, what .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. pin[4]
   end
   return true
end

function V282.check_pin(fn)
   return _check(fn, PIN, '_start')
end

-- radiant/lib/env.lua:31-42 applied to a chunk source; nil where __get_current_module_name returns nil.
function V282.module_name(source)
   if type(source) ~= 'string' or source:sub(1, 1) ~= '@' then
      return nil
   end
   local modname = source:match('@([^/\\]*)')
   if not modname then
      modname = source:match('@\\.[/\\]([^/\\]*)')
   end
   return modname
end

-- The replica's own reads are the changed outcome: stock reads 3 times on this branch when down is set, 4 otherwise.
-- Called only until the receipt is out, and only for a real event outside the cell.
local function _deliver(down)
   _c.delivered = 1
   log:always('V282 DELIVERED #1 a real widget mouse event was answered with 2 button-state reads (%s branch; stock reads %d there)',
      down and 'down' or 'up/move', down and 3 or 4)
end

local function _install()
   local WC = radiant.mods.require(CLASS)
   assert(type(WC) == 'table', 'WidgetComponent missing')
   assert(rawget(WC, '_sperf_v282') == nil, 'already patched')
   local stock = rawget(WC, '_start')
   local ok, why = V282.check_pin(stock)
   assert(ok, why)
   local L = radiant.log
   assert(type(L) == 'table', 'radiant.log missing')
   for _, name in ipairs({ 'get_log_level', 'is_enabled', 'return_logger', 'create_logger' }) do
      ok, why = _check(rawget(L, name), LOG_PINS[name], name)
      assert(ok, why)
   end
   ok, why = _check(rawget(_G, '__get_current_module_name'), ENV_PIN, '__get_current_module_name')
   assert(ok, why)
   assert(rawget(L, 'SPAM') == SPAM, 'Log.SPAM changed: ' .. tostring(rawget(L, 'SPAM')))
   local get_level = rawget(L, 'get_log_level')
   local cat = (V282.module_name(debug.getinfo(stock, 'S').source) or 'c') .. '.' .. SUB_CATEGORY
   local level = get_level(cat)
   assert(type(level) == 'number', 'log level for ' .. cat .. ' is ' .. type(level))
   local Point2 = _radiant.csg.Point2

   -- Nothing published until every guard held.
   _get_level = get_level
   _cat = cat
   V282.category = cat
   V282._stock_start = stock
   -- Exact stock body :135-159 with the two reads hoisted; stock's spam row is a no-op below SPAM.
   WC._start = function(self, e, double_click)
      local lvl = get_level(cat)
      if type(lvl) ~= 'number' or lvl >= SPAM then
         _c.delegated = _c.delegated + 1
         return stock(self, e, double_click)
      end
      local down = e:down(1)
      local up = e:up(1)

      local result = false
      local p = Point2(e.x, e.y)

      if down then
         result = self._mouse_down_cb(p)
         self._mouse_down = true
      elseif up then
         if not double_click and self._mouse_down then
            result = self._clicked_cb(p)
            result = self._mouse_up_cb(p) or result
            self._mouse_down = false
         elseif double_click then
            result = self._double_click_cb(p)
            result = self._mouse_up_cb(p) or result
         end
      else
         self._mouse_move_cb(p)
         -- TODO: fixme
         result = true
      end
      if _c.delivered == 0 and not V282._cell_active and type(e) == 'userdata' then
         if not pcall(_deliver, down) then _c.delivered = 1; _c.book_faults = _c.book_faults + 1 end
      end
      return result
   end
   WC._sperf_v282 = true
   return cat, level
end

-- ---- cell ------------------------------------------------------------------------------------------------------------
local function _run_cell(leg)
   local WC = radiant.mods.require(CLASS)
   local fails = {}
   local arms = 0
   local function check(cond, name)
      arms = arms + 1
      if not cond then fails[#fails + 1] = name end
   end
   local fixed = rawget(WC, '_sperf_v282') == true
   local stock = fixed and V282._stock_start or rawget(WC, '_start')
   local live = WC._start
   local pin_ok, pin_why = V282.check_pin(stock)
   check(pin_ok, 'stock body pinned: ' .. tostring(pin_why))
   if leg == 'fix' then
      check(fixed and live ~= stock, 'fix leg: replica installed')
   else
      check(not fixed and live == stock, 'control leg: live _start is the untouched stock')
   end
   -- At SPAM the replica delegates to stock, so it then reads exactly as stock does.
   local spam_on = fixed and not (type(_get_level(_cat)) == 'number' and _get_level(_cat) < SPAM)

   local reads, order
   local function mk_event(dstate, ustate, throw_at)
      reads, order = 0, {}
      return { x = 3, y = 4,
         down = function(_, b)
            reads = reads + 1; order[#order + 1] = 'd' .. tostring(b)
            if reads == throw_at then error('READ' .. reads, 0) end
            return dstate
         end,
         up = function(_, b)
            reads = reads + 1; order[#order + 1] = 'u' .. tostring(b)
            if reads == throw_at then error('READ' .. reads, 0) end
            return ustate
         end }
   end
   local calls
   local function mk_inst(mouse_down)
      calls = {}
      local function cb(tag, ret)
         return function(p)
            calls[#calls + 1] = tag .. '@' .. tostring(p and p.x) .. ',' .. tostring(p and p.y)
            return ret
         end
      end
      return setmetatable({
         _entity = 'v282 cell',
         _mouse_down = mouse_down,
         _mouse_down_cb = cb('down', 'D'),
         _mouse_up_cb = cb('up', 'U'),
         _clicked_cb = cb('click', 'C'),
         _double_click_cb = cb('dbl', 'B'),
         _mouse_move_cb = cb('move', 'M'),
      }, { __index = WC })
   end
   local function run(fn, dstate, ustate, dbl, mouse_down, throw_at)
      local inst = mk_inst(mouse_down)
      local ev = mk_event(dstate, ustate, throw_at)
      local ok, r = pcall(fn, inst, ev, dbl)
      return { ok = ok, r = ok and tostring(r) or tostring(r), reads = reads, order = table.concat(order, ','),
               calls = table.concat(calls, ';'), md = tostring(inst._mouse_down) }
   end
   local cases = {
      { 'down', true, false, false, nil, 3 },
      { 'click', false, true, false, true, 4 },
      { 'up_without_down', false, true, false, nil, 4 },
      { 'double_click', false, true, true, true, 4 },
      { 'move', false, false, false, nil, 4 },
      { 'both_set', true, true, false, nil, 3 },
   }
   for _, c in ipairs(cases) do
      local s = run(stock, c[2], c[3], c[4], c[5])
      check(s.ok and s.reads == c[6], 'stock ' .. c[1] .. ' reads ' .. tostring(s.reads) .. ' (positive control wants ' .. c[6] .. ')')
      if leg == 'fix' then
         local f = run(live, c[2], c[3], c[4], c[5])
         local want_reads, want_order = 2, 'd1,u1'
         if spam_on then want_reads, want_order = s.reads, s.order end
         check(f.ok and f.reads == want_reads and f.order == want_order, 'fix ' .. c[1] .. ' reads ' .. tostring(f.reads) .. ' order ' .. f.order)
         check(f.r == s.r and f.calls == s.calls and f.md == s.md,
            'fix ' .. c[1] .. ' parity r=' .. f.r .. '/' .. s.r .. ' calls=' .. f.calls .. '/' .. s.calls .. ' md=' .. f.md .. '/' .. s.md)
      else
         local l = run(live, c[2], c[3], c[4], c[5])
         check(l.reads == c[6], 'control ' .. c[1] .. ' live reads ' .. tostring(l.reads))
      end
   end
   if leg == 'fix' then
      -- error order: a read throwing at index 1/2 throws in both forms; 3/4 only in stock (both when delegating)
      for _, t in ipairs({ { 1, true, false }, { 2, false, false }, { 3, true, false }, { 4, false, false } }) do
         local s = run(stock, t[2], t[3], false, nil, t[1])
         local f = run(live, t[2], t[3], false, nil, t[1])
         if t[1] <= 2 or spam_on then
            check(not s.ok and not f.ok and s.r == f.r and f.calls == s.calls, 'throw at read ' .. t[1] .. ' both ' .. s.r .. '/' .. f.r)
         else
            check(not s.ok and f.ok and f.calls ~= '', 'throw at read ' .. t[1] .. ' stock only (fix ok=' .. tostring(f.ok) .. ')')
         end
      end
      -- a callback error reaches the caller unchanged in both forms
      local inst_s, inst_f = mk_inst(nil), mk_inst(nil)
      inst_s._mouse_down_cb = function() error('CB', 0) end
      inst_f._mouse_down_cb = inst_s._mouse_down_cb
      local okS, eS = pcall(stock, inst_s, mk_event(true, false), false)
      local okF, eF = pcall(live, inst_f, mk_event(true, false), false)
      check(not okS and not okF and eS == eF and inst_s._mouse_down == nil and inst_f._mouse_down == nil, 'callback error parity')
   end
   return fails, arms
end
V282._run_cell = _run_cell

function V282.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v282_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   local want_fix = radiant.util.get_config('v282_fix', true) == true
   local want_cell = radiant.util.get_config('v282_cell', false) == true
   if want_fix then
      local ok, cat, level = pcall(_install)
      log:always('PATCH v282_fix %s%s',
         ok and 'INSTALLED (hoistade musknappslasningar i Widget._start)' or 'SKIPPED',
         ok and (' (logger ' .. tostring(cat) .. ' level ' .. tostring(level) .. ')') or (' (' .. tostring(cat) .. ' -- stock kept)'))
   else
      log:always('PATCH v282_fix SKIPPED (kill switch mods.aoc.v282_fix=false)')
   end
   if want_cell then
      local leg = want_fix and 'fix' or 'control'
      radiant.set_realtime_timer('sperf v282 cell', 30000, function()
         V282._cell_active = true
         local ok, fails, arms = pcall(_run_cell, leg)
         V282._cell_active = false
         if not ok then
            log:always('V282CELL FAIL leg=%s err=%s', leg, tostring(fails))
            return
         end
         log:always('V282CELL %s leg=%s arms=%d%s', #fails == 0 and 'PASS' or 'FAIL', leg, arms,
            #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
      end)
   end
end

return V282
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 62362b65
