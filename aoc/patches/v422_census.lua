--[[
   V-422 crafting-progress census (gate v422_census, default OFF;
   G-583's read-only piggyback rider for the next natural run).

   Live-class wrappers on stonehearth.components.workshop
   .crafting_progress AFTER ACE's monkey patch has merged (ACE
   replaces create/crafting_started and adds set_workshop_modifier;
   instances resolve in the base class, so the base class is the
   seam). Measured surfaces, all pass-through:

     controllers    create/activate/user-destroy counts
     active windows crafting_started..(_destroy_timer|user destroy)
                    wall seconds with a live progress timer
     increments     _increment_progress calls and wall (the 5 s
                    calendar-interval dispatch payload); stock calls
                    __saved_variables:mark_changed() exactly once per
                    increment, so mark_changed == inc_calls by shape

   The destroy leg follows the G-582 ownership law: it wraps the RAW
   __user_destroy slot and writes back with rawset -- assigning to
   the `destroy` key would be renamed by ACE unclasslib's
   class_mt.__newindex and clobber the generated chain.
]]

local V422 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v422census'))
local _installed = false

local _c = { creates = 0, activates = 0, destroys = 0,
             starts = 0, stops = 0,
             windows_opened = 0, windows_closed = 0, active_s = 0,
             inc_calls = 0, inc_wall_s = 0, err = 0 }
V422.counters = _c

local _clock = nil

local function _close_window(self)
   local t0 = rawget(self, '_sperf_v422_t0')
   if t0 ~= nil then
      rawset(self, '_sperf_v422_t0', nil)
      local dt = _clock() - t0
      if dt >= 0 then
         _c.active_s = _c.active_s + dt
      end
      _c.windows_closed = _c.windows_closed + 1
   end
end

local function _install()
   local ok = pcall(function()
      local SP = require 'lib.sub_profiler'
      local now = SP.pick_clock()
      if now then _clock = now end
   end)
   if not ok then _clock = nil end
   assert(_clock, 'no raw clock')

   local CP = radiant.mods.require('stonehearth.components.workshop.crafting_progress')
   assert(type(CP) == 'table', 'CraftingProgress saknas')
   assert(rawget(CP, '_sperf_v422') == nil, 'already censused')
   assert(type(CP.create) == 'function'
      and type(CP.activate) == 'function'
      and type(CP.crafting_started) == 'function'
      and type(CP.crafting_stopped) == 'function'
      and type(CP._destroy_timer) == 'function'
      and type(CP._increment_progress) == 'function', 'progressytor saknas')
   -- ACE merge proof: the live class must carry ACE's additions, or
   -- the timing wrap would land pre-merge and be replaced.
   assert(type(CP.is_active) == 'function'
      and type(CP.set_workshop_modifier) == 'function',
      'ACE-merge ej pa plats')
   -- R23a lesson: CraftingProgress carries no __user_destroy slot
   -- (no post-creation destroy assignment ever triggered the rename),
   -- so the dispatch slot is whichever of the two actually exists.
   -- rawset below bypasses any __newindex rename either way.
   local dslot = '__user_destroy'
   local old_udestroy = rawget(CP, dslot)
   if old_udestroy == nil then
      dslot = 'destroy'
      old_udestroy = rawget(CP, dslot)
   end
   assert(type(old_udestroy) == 'function', 'destroy-slot saknas')
   CP._sperf_v422 = true

   local old_create = CP.create
   CP.create = function(self, ...)
      _c.creates = _c.creates + 1
      return old_create(self, ...)
   end

   local old_activate = CP.activate
   CP.activate = function(self, ...)
      _c.activates = _c.activates + 1
      return old_activate(self, ...)
   end

   local old_started = CP.crafting_started
   CP.crafting_started = function(self, ...)
      _c.starts = _c.starts + 1
      local r = old_started(self, ...)
      -- Stock start destroyed any prior timer via _destroy_timer (the
      -- wrap below closed that window); a fresh timer exists now.
      local okw = pcall(function()
         if self._progress_update_timer ~= nil
               and rawget(self, '_sperf_v422_t0') == nil then
            rawset(self, '_sperf_v422_t0', _clock())
            _c.windows_opened = _c.windows_opened + 1
         end
      end)
      if not okw then _c.err = _c.err + 1 end
      return r
   end

   local old_stopped = CP.crafting_stopped
   CP.crafting_stopped = function(self, ...)
      _c.stops = _c.stops + 1
      return old_stopped(self, ...)
   end

   local old_dtimer = CP._destroy_timer
   CP._destroy_timer = function(self, ...)
      local okw = pcall(function()
         if self._progress_update_timer ~= nil then
            _close_window(self)
         end
      end)
      if not okw then _c.err = _c.err + 1 end
      return old_dtimer(self, ...)
   end

   local udestroy_wrap = function(self, ...)
      _c.destroys = _c.destroys + 1
      -- Stock user destroy tears the timer down inline (not via
      -- _destroy_timer), so the window closes here.
      local okw = pcall(function() _close_window(self) end)
      if not okw then _c.err = _c.err + 1 end
      return old_udestroy(self, ...)
   end
   rawset(CP, dslot, udestroy_wrap)

   local old_inc = CP._increment_progress
   CP._increment_progress = function(self, ...)
      _c.inc_calls = _c.inc_calls + 1
      local t0 = _clock()
      local r = old_inc(self, ...)
      local dt = _clock() - t0
      if dt >= 0 then _c.inc_wall_s = _c.inc_wall_s + dt end
      return r
   end

   log:always('PATCH v422_census INSTALLED (progress-controller-fonster + incrementvagg; pass-through)')
   log:always('V422CENSUS SUMMARY creates=0 activates=0 destroys=0 starts=0 stops=0 windows_opened=0 windows_closed=0 active_s=0 inc_calls=0 inc_wall_ms=0 err=0')
   radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
      log:always('V422CENSUS FINAL creates=%d activates=%d destroys=%d starts=%d stops=%d windows_opened=%d windows_closed=%d active_s=%d inc_calls=%d inc_wall_ms=%d err=%d',
         _c.creates, _c.activates, _c.destroys, _c.starts, _c.stops,
         _c.windows_opened, _c.windows_closed,
         math.floor(_c.active_s + 0.5),
         _c.inc_calls, math.floor(_c.inc_wall_s * 1000 + 0.5), _c.err)
   end)
end

function V422.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v422_census', false) ~= true then
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v422_census SKIPPED err=' .. tostring(err))
   end
end

return V422
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 0ac76042
