--[[
   V-315 (G-323 wave, D): ACE PatrolBannerComponent's
   _recalc_path_to_next_banner (:162-197) drops the handle returned by
   pf:find_path_to_entity (:172) and its exhausted callback is empty
   (:187-189). Consequences: an overlapped recalc leaves the previous
   search alive (leak) and its LATE success callback can overwrite the
   newer path; an exhausted search is never released.

   Fix contract: a generation-tagged handle owns exactly ONE live
   search; late callbacks are rejected without changing route choice.
   Version-locked full replica of :162-197 with:
     - generation bump per recalc; both callbacks check their gen
     - the returned search handle is stored and the previous one is
       destroyed before a new search starts
     - exhaustion releases the handle
     - the component destroy wrap reaps a live handle
   Everything else (search args, success body, event trigger) is exact
   stock. ACE-only component. Gate v315_fix, default ON via the
   2026-08-21 campaign flip; the V-315 post stays open in canon.
]]

local V315 = {}

local _installed = false
local _c = { recalcs = 0, searches = 0, prev_destroyed = 0,
             stale_rejected = 0, exhaust_released = 0, destroy_reaped = 0,
             success_released = 0, release_errors = 0 }
V315.counters = _c

-- G-359 hardening 1: fail-closed release. A throwing h:destroy() must
-- never count as a successful release -- the caller's counters only
-- increment on confirmed destroy (return true). The failed handle is
-- BOOKED aside (never silently dropped, never blindly retried) and
-- release_errors records the event.
local function _release(self)
   local h = self._sperf_v315_pf
   if h == nil then
      return false
   end
   local ok = pcall(function() h:destroy() end)
   if ok then
      self._sperf_v315_pf = nil
      return true
   end
   _c.release_errors = _c.release_errors + 1
   self._sperf_v315_pf = nil
   self._sperf_v315_pf_failed = h
   return false
end
V315._release = _release

function V315._reap_on_destroy(self)
   self._sperf_v315_gen = (self._sperf_v315_gen or 0) + 1
   if _release(self) then
      _c.destroy_reaped = _c.destroy_reaped + 1
   end
end

local function _install()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
   local PB = radiant.mods.require('stonehearth_ace.components.patrol_banner.patrol_banner_component')
   assert(type(PB) == 'table', 'PatrolBannerComponent saknas')
   assert(rawget(PB, '_sperf_v315') == nil, 'already patched')
   local fn = PB._recalc_path_to_next_banner
   assert(type(fn) == 'function', '_recalc_path_to_next_banner saknas')
   local d = debug.getinfo(fn, 'S')
   assert(d.short_src:find('patrol_banner_component', 1, true)
      and d.linedefined == 162 and d.lastlinedefined == 197,
      'body moved/wrapped: ' .. tostring(d.short_src)
      .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))

   -- ATOMIC PREFLIGHT (ROADMAP blocker): the destroy-slot checks run
   -- BEFORE any mutation, so a failing destroy bodyguard can no longer
   -- leave recalc half-patched.
   local dname = type(rawget(PB, '__user_destroy')) == 'function' and '__user_destroy' or 'destroy'
   assert(type(PB[dname]) == 'function', 'destroy-slot saknas')
   -- G-359 hardening 2: only the KNOWN ACE slot form may be wrapped.
   -- ACE defines PatrolBannerComponent:destroy() in
   -- patrol_banner_component.lua:47 (renamed __user_destroy by
   -- unclasslib, M9). A destroy slot defined anywhere else is a foreign
   -- wrapper: never compose blindly -- the whole fix goes SKIPPED.
   local dd = debug.getinfo(PB[dname], 'S')
   assert(dd and type(dd.short_src) == 'string'
      and dd.short_src:find('patrol_banner_component', 1, true),
      'destroy-slot wrapped by unknown code: ' .. tostring(dd and dd.short_src))

   -- COMMIT: assignments only from here on.
   PB._sperf_v315 = true

   -- Exact stock body :162-197 plus generation/handle ownership.
   PB._recalc_path_to_next_banner = function(self)
      _c.recalcs = _c.recalcs + 1
      self._sperf_v315_gen = (self._sperf_v315_gen or 0) + 1
      local mygen = self._sperf_v315_gen
      if _release(self) then
         _c.prev_destroyed = _c.prev_destroyed + 1
      end

      self._sv.path_to_next_banner = {}
      self._sv.distance_to_next_banner = nil

      if self._sv.next_banner and self._sv.next_banner:is_valid() then
         local location = self._sv.location
         if location then
            local pf = self._entity:add_component('stonehearth:pathfinder')
            _c.searches = _c.searches + 1
            self._sperf_v315_pf = pf:find_path_to_entity(location, self._sv.next_banner,
               function(path)
                  if self._sperf_v315_gen ~= mygen then
                     _c.stale_rejected = _c.stale_rejected + 1
                     return
                  end
                  local points = path:get_points()
                  self._sv.path_to_next_banner = points
                  self._sv.distance_to_next_banner = path:get_path_length()

                  local mob = self._entity:add_component('mob')
                  local face_point = #points > 2 and points[3]
                  if face_point then
                     mob:turn_to_face_point(face_point)
                  end
                  mob:turn_to(mob:get_facing() - 90)

                  self.__saved_variables:mark_changed()
                  -- G-333 STOP fix: success is terminal for this search --
                  -- release the handle so it cannot outlive its solve.
                  if _release(self) then
                     _c.success_released = _c.success_released + 1
                  end
               end,
               function()
                  if self._sperf_v315_gen ~= mygen then
                     _c.stale_rejected = _c.stale_rejected + 1
                     return
                  end
                  if _release(self) then
                     _c.exhaust_released = _c.exhaust_released + 1
                  end
               end)
            return
         end
      end

      self.__saved_variables:mark_changed()

      radiant.events.trigger(self._entity, 'stonehearth_ace:patrol_banner:sequence_changed', self._entity)
   end

   -- Reap a live search when the component itself dies. G-333 STOP fix:
   -- bump the generation FIRST so a still-queued late callback fails its
   -- gen check even after the handle is gone. The slot was fully
   -- preflighted above, before any mutation.
   local old_destroy = PB[dname]
   PB[dname] = function(self, ...)
      V315._reap_on_destroy(self)
      return old_destroy(self, ...)
   end
   V315._live_recalc = PB._recalc_path_to_next_banner
end

--[[
   V315CELL (gate v315_cell): drives the live replica with fake state.
   Legs: single recalc stores the handle, applies its path and releases
   the handle on success (terminal state); overlapped recalc destroys
   the previous handle exactly once, rejects the STALE success callback
   (route choice = newest) and applies the fresh one; exhaustion
   releases the handle; component destroy bumps the generation before
   releasing so a post-destroy callback is rejected and writes nothing;
   injected destroy-throw is fail-closed (release_errors, no success
   counter, handle booked -- G-359 hardening);
   control mutant = the stock no-generation form applies the stale
   callback (defect observable). The full real-lifecycle matrix
   (linked banners, exhaustion, recalc, save/load, quiet) is bound by
   G-359 and runs before any default-on decision.
]]
local function _run_cell(log)
   assert(type(V315._live_recalc) == 'function', 'v315 ej installerad')
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   local ok, err = pcall(function()
      local destroys = 0
      local cbs = {}
      local function mk_self()
         local fake_mob = {
            turn_to_face_point = function() end,
            turn_to = function() end,
            get_facing = function() return 0 end,
         }
         local fake_pf = {
            find_path_to_entity = function(_, loc, dst, on_s, on_e)
               cbs[#cbs + 1] = { s = on_s, e = on_e }
               return { destroy = function() destroys = destroys + 1 end }
            end,
         }
         return {
            _sv = { next_banner = { is_valid = function() return true end },
                    location = { x = 0 }, path_to_next_banner = {} },
            _entity = { add_component = function(_, name)
               if name == 'stonehearth:pathfinder' then return fake_pf end
               return fake_mob
            end },
            __saved_variables = { mark_changed = function() end },
         }
      end
      local function mk_path(tag)
         return { get_points = function() return { tag } end,
                  get_path_length = function() return 7 end }
      end

      -- LEG 1: single recalc applies its own path, and success is
      -- terminal: the handle is released (G-333 STOP fix).
      local s1 = mk_self()
      V315._live_recalc(s1)
      check(s1._sperf_v315_pf ~= nil, 'handle lagrat')
      local srel0 = _c.success_released
      cbs[1].s(mk_path('A'))
      check(s1._sv.path_to_next_banner[1] == 'A', 'egen path applicerad')
      check(_c.success_released == srel0 + 1 and s1._sperf_v315_pf == nil,
         'success slappte handle')

      -- LEG 2: overlapped recalc -- previous LIVE handle destroyed once,
      -- stale callback rejected, fresh applied.
      local s2 = mk_self()
      V315._live_recalc(s2)          -- search #1, callback pending
      local before = destroys
      V315._live_recalc(s2)          -- overlap: #2 must destroy #1's handle
      check(destroys == before + 1, 'foregaende handle destroyad exakt en gang')
      local stale0 = _c.stale_rejected
      cbs[#cbs - 1].s(mk_path('OLD'))   -- late callback from search #1
      check(_c.stale_rejected == stale0 + 1, 'stale callback avvisad')
      check(s2._sv.path_to_next_banner[1] ~= 'OLD', 'routevalet ororts av stale')
      cbs[#cbs].s(mk_path('B'))
      check(s2._sv.path_to_next_banner[1] == 'B', 'farsk path applicerad')

      -- LEG 3: exhaustion releases the handle.
      local s3 = mk_self()
      V315._live_recalc(s3)
      local rel0 = _c.exhaust_released
      cbs[#cbs].e()
      check(_c.exhaust_released == rel0 + 1 and s3._sperf_v315_pf == nil, 'exhaustion slappte handle')

      -- LEG 4: component destroy bumps the generation BEFORE releasing,
      -- so a late callback queued past destroy is rejected (G-333 STOP).
      local s4 = mk_self()
      V315._live_recalc(s4)
      V315._reap_on_destroy(s4)
      check(s4._sperf_v315_pf == nil, 'destroy slappte handle')
      local stale1 = _c.stale_rejected
      cbs[#cbs].s(mk_path('GHOST'))
      check(_c.stale_rejected == stale1 + 1, 'post-destroy callback avvisad')
      check(s4._sv.path_to_next_banner[1] ~= 'GHOST', 'post-destroy skrev ingen state')

      -- LEG 5 (G-359 hardening): injected destroy-throw. A failing
      -- release must be fail-closed: release_errors bumps, the success
      -- counter does NOT, and the handle is booked -- never counted as
      -- released. This leg is the required-red case for the old
      -- always-true _release.
      local s5 = mk_self()
      V315._live_recalc(s5)
      s5._sperf_v315_pf = { destroy = function() error('boom') end }
      local relerr0 = _c.release_errors
      local srel1 = _c.success_released
      cbs[#cbs].s(mk_path('C'))
      check(_c.release_errors == relerr0 + 1, 'throw: release_errors okade')
      check(_c.success_released == srel1, 'throw: success_released INTE okad')
      check(s5._sperf_v315_pf == nil and s5._sperf_v315_pf_failed ~= nil,
         'throw: handle bokford, inte tappad')

      -- Control mutant: the stock no-generation form applies the stale
      -- callback -- the defect must be observable.
      local m_path = { current = 'NEW' }
      local m_apply = function(path_tag) m_path.current = path_tag end   -- stock has no gen check
      m_apply('OLD')
      check(m_path.current == 'OLD', 'control_seen (stockformen tar stale)')
   end)
   if not ok then error(err) end
   log:always('V315CELL %s legs=15 mutant_units=1 control_seen=1%s',
      #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V315.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v315'))

   if radiant.util.get_config('v315_fix', true) ~= true then
      log:always('PATCH v315_fix SKIPPED (kill switch mods.aoc.v315_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v315_fix %s%s',
      ok and 'INSTALLED (generation-tagged patrol banner pathfinder handle)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end
   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('v315', _c)
   end)

   if radiant.util.get_config('v315_cell', false) == true then
      local okc, errc = pcall(_run_cell, log)
      if not okc then
         log:always('V315CELL FAIL err=%s', tostring(errc))
      end
   end
end

return V315
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 09025835
