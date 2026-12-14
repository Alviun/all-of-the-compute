--[[
   V-114 census (gate mods.aoc.v114_census, default OFF). READ-ONLY: every wrapped original runs untouched, exactly
   once, with its own arguments, returns and errors.

   ACE _check_for_channel_merge (ace_hydrology_service.lua:400-422) walks every link (channel_manager.lua:818-829) and
   asks can_merge_water_bodies (hydrology_service.lua:734-760) for each link with channels; a candidate that is not a
   bounded merge reaches _can_equalize_water_levels (:630-682), which takes both bodies' top-layer areas (:667-668)
   once it passes its empty/elevation/layer gates (:634-663); every merge restarts the walk. Recorded per pass:
     links       links visited by the pass's own walks (restarts included; walks nested in a callback excluded)
     candidates  can_merge_water_bodies calls; equalize: _can_equalize_water_levels calls
     reach       equalize calls that pass the gates, decided by a read-only replica of :631-663 run first
                 (get_component, never add_component; an unreadable body or the original's assert case is 'unknown')
     unique_seg  distinct bodies whose area is taken within one pass segment (a segment ends at each merge)
     would_hit   area takes of a body already taken in the same segment: what a per-pass memo would serve
     merges      merges inside passes (= restarts); stable: passes without a merge; digest: merge pair order
     *_us        wall of passes and of equalize calls; area_us: wall of the census's own sampled get_area pairs
                 (every Nth reach, mods.aoc.v114_census_sample, default 1; 0 = never), compared with the segment's
                 first measurement of the same body (memo_mismatch must stay 0)
   The two area takes per reach are 2*reach; the finding's stop clause compares 2*reach with unique_seg.

   Admission: ACE 0.9.6.22; the five slots at their pinned spans and compiled-body hashes; not with v580_census or
   mass_census (they wrap the same slots).
]]

local V114 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v114census'))
local _installed = false
local _c = { passes = 0, stable = 0, links = 0, links_max = 0, walks = 0, candidates = 0, equalize = 0, reach = 0,
             reach_unknown = 0, unique_seg = 0, would_hit = 0, bodies_pass = 0, merges = 0, digest = 0,
             pass_us = 0, pass_us_max = 0, equalize_us = 0, area_us = 0, area_measured = 0, memo_mismatch = 0,
             unclosed = 0, err = 0 }
V114.counters = _c

local ACE_VERSION_LOCK = '0.9.6.22/0.9.6.22b'   -- lib/ace_version.lua decides
local HSF = 'stonehearth/services/server/hydrology/hydrology_service.lua'
local CMF = 'stonehearth/services/server/hydrology/channel_manager.lua'
local AHS = 'stonehearth_ace/monkey_patches/ace_hydrology_service.lua'
local HS_PINS = {
   _check_for_channel_merge = { AHS, 400, 422, '318532c2:983' },
   can_merge_water_bodies = { HSF, 734, 760, 'fae7eccc:628' },
   _can_equalize_water_levels = { HSF, 630, 682, 'd1529afe:1749' },
   merge_water_bodies = { HSF, 572, 591, 'ae202306:727' },
}
local CM_PINS = { each_link = { CMF, 818, 829, 'd800a730:593' } }
V114.HS_PINS, V114.CM_PINS = HS_PINS, CM_PINS

-- Same digest as V-617: the compiled body after the dump header and source name.
function V114.body_hash(fn)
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

local function _pin(fn, name, p)
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   assert(_ends_with_path(src, p[1]) and d.linedefined == p[2] and d.lastlinedefined == p[3],
      name .. ' drifted: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = V114.body_hash(fn)
   assert(h == p[4], name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. p[4])
end

-- V-701: walls come from the certified host clock (lib.host_clock); radiant.get_realtime is frame-cached and timed
-- synchronous passes as 0. Without a certified clock, or once it fails, nothing is added and the report prints -1 walls;
-- the reads never throw, so the wrapped originals always run.
local Clock = require 'lib.host_clock'
local function _now() return Clock.now_us() end
local function _us(t0) return Clock.elapsed_us(t0) or 0 end

-- pass state
local _in_pass = false
local _walk = 0          -- each_link nesting inside the pass
local _seg = nil         -- segment memo: water component -> census-measured area (or true when not measured)
local _bodies = nil      -- bodies whose area this pass took
local _pass_links, _pass_merges = 0, 0
local _sample, _tick = 1, 0
V114._set_sample = function(n) _sample = n end

-- hydrology_service.lua:631-663 as a read-only predicate: true when the call reaches the area lines.
local function _reaches(e1, e2)
   local w1 = e1:get_component('stonehearth:water')
   local w2 = e2:get_component('stonehearth:water')
   if not w1 or not w2 then return nil end
   if w1:is_empty() or w2:is_empty() then return false end
   local delta = math.abs(w1:get_water_level() - w2:get_water_level())
   if delta > stonehearth.constants.hydrology.MERGE_ELEVATION_THRESHOLD then return false end
   if not (delta < 1) then return nil end
   local l1, l2 = w1:get_top_layer_elevation(), w2:get_top_layer_elevation()
   if l1 > l2 then
      if not w1:can_lower_layer() or not w1:wetting_layer_is_empty() then return false end
   elseif l2 > l1 then
      if not w2:can_lower_layer() or not w2:wetting_layer_is_empty() then return false end
   end
   return true, w1, w2
end

local function _measure(w)
   local t0 = _now()
   local a = w._sv._top_layer:get():get_area()
   _c.area_us = _c.area_us + _us(t0)
   _c.area_measured = _c.area_measured + 1
   return a
end

local function _note_area(w, measure)
   _bodies[w] = true
   local seen = _seg[w]
   if seen == nil then
      _c.unique_seg = _c.unique_seg + 1
      _seg[w] = measure and _measure(w) or true
   else
      _c.would_hit = _c.would_hit + 1
      if measure then
         local a = _measure(w)
         if seen == true then
            _seg[w] = a
         elseif a ~= seen then
            _c.memo_mismatch = _c.memo_mismatch + 1
         end
      end
   end
end

local function _before_equalize(e1, e2)
   _c.equalize = _c.equalize + 1
   local reach, w1, w2 = _reaches(e1, e2)
   if reach == nil then
      _c.reach_unknown = _c.reach_unknown + 1
   elseif reach then
      _c.reach = _c.reach + 1
      _tick = _tick + 1
      local measure = _sample > 0 and (_tick % _sample == 0)
      _note_area(w1, measure)
      _note_area(w2, measure)
   end
end

local function _end_equalize(t0, ...)
   _c.equalize_us = _c.equalize_us + _us(t0)
   return ...
end

local function _end_pass(t0, ...)
   local us = _us(t0)
   _c.passes = _c.passes + 1
   _c.pass_us = _c.pass_us + us
   if us > _c.pass_us_max then _c.pass_us_max = us end
   _c.links = _c.links + _pass_links
   if _pass_links > _c.links_max then _c.links_max = _pass_links end
   if _pass_merges == 0 then _c.stable = _c.stable + 1 end
   local nb = 0
   for _ in pairs(_bodies) do nb = nb + 1 end
   _c.bodies_pass = _c.bodies_pass + nb
   _in_pass, _walk, _seg, _bodies = false, 0, nil, nil
   return ...
end

local function _wrap(HS, CM)
   local old_pass = HS._check_for_channel_merge
   HS._check_for_channel_merge = function(self, ...)
      if _in_pass then
         -- the previous pass left through an error: close its books, keep its partial counts
         _c.unclosed = _c.unclosed + 1
      end
      _in_pass, _walk = true, 0
      _seg, _bodies = {}, {}
      _pass_links, _pass_merges = 0, 0
      return _end_pass(_now(), old_pass(self, ...))
   end

   local old_each = CM.each_link
   local function _leave_walk(...)
      _walk = _walk - 1
      return ...
   end
   CM.each_link = function(self, callback_fn)
      if not _in_pass or _walk > 0 or type(callback_fn) ~= 'function' then return old_each(self, callback_fn) end
      _c.walks = _c.walks + 1
      _walk = _walk + 1
      return _leave_walk(old_each(self, function(link)
         _pass_links = _pass_links + 1
         return callback_fn(link)
      end))
   end

   local old_can = HS.can_merge_water_bodies
   HS.can_merge_water_bodies = function(self, ...)
      if _in_pass then _c.candidates = _c.candidates + 1 end
      return old_can(self, ...)
   end

   local old_eq = HS._can_equalize_water_levels
   HS._can_equalize_water_levels = function(self, e1, e2)
      if not _in_pass then return old_eq(self, e1, e2) end
      if not pcall(_before_equalize, e1, e2) then _c.err = _c.err + 1 end
      return _end_equalize(_now(), old_eq(self, e1, e2))
   end

   local old_merge = HS.merge_water_bodies
   HS.merge_water_bodies = function(self, e1, e2, ...)
      if not _in_pass then return old_merge(self, e1, e2, ...) end
      _c.merges = _c.merges + 1
      _pass_merges = _pass_merges + 1
      pcall(function()
         local a = tonumber(e1 and e1:get_id()) or 0
         local b = tonumber(e2 and e2:get_id()) or 0
         _c.digest = (_c.digest * 31 + a * 7 + b) % 2147483647
      end)
      _seg = {}   -- a merge changes bodies and top layers: the memo ends before and after it
      local function after(...)
         _seg = {}
         return ...
      end
      return after(old_merge(self, e1, e2, ...))
   end
end

-- deps = { hydrology_class, channel_class, version }
function V114.arm(deps)
   local HS, CM = deps.hydrology_class, deps.channel_class
   assert(require('lib.ace_version').known(deps.version, 'v114_census'), 'ACE ' .. tostring(deps.version) .. ' != locked ' .. ACE_VERSION_LOCK)
   assert(type(HS) == 'table' and type(CM) == 'table', 'hydrology classes missing')
   assert(rawget(CM, '_sperf_v114') == nil, 'v580 hydrology census wrappers present')
   assert(rawget(HS, '_aoc_v114census') == nil, 'already installed')
   for name, p in pairs(HS_PINS) do _pin(rawget(HS, name), name, p) end
   for name, p in pairs(CM_PINS) do _pin(rawget(CM, name), name, p) end
   _wrap(HS, CM)
   HS._aoc_v114census = true
end

function V114.report()
   local ratio = _c.unique_seg > 0 and (2 * _c.reach / _c.unique_seg) or 0
   local timed = Clock.available()
   local function w(v) return timed and v or -1 end
   log:always('V114CENSUS passes=%d stable=%d links=%d links_max=%d walks=%d candidates=%d equalize=%d reach=%d unknown=%d unique_seg=%d would_hit=%d 2reach/unique=%.3f bodies_pass=%d merges=%d digest=%d pass_us=%d pass_us_max=%d equalize_us=%d area_us=%d area_measured=%d memo_mismatch=%d unclosed=%d err=%d timing=%s clock_res_us=%s',
      _c.passes, _c.stable, _c.links, _c.links_max, _c.walks, _c.candidates, _c.equalize, _c.reach, _c.reach_unknown,
      _c.unique_seg, _c.would_hit, ratio, _c.bodies_pass, _c.merges, _c.digest, w(_c.pass_us), w(_c.pass_us_max),
      w(_c.equalize_us), w(_c.area_us), _c.area_measured, _c.memo_mismatch, _c.unclosed, _c.err,
      timed and 'host_us' or 'unavailable', tostring(Clock.resolution_us()))
end

function V114.snapshot()
   local out = {}
   for k, v in pairs(_c) do out[k] = v end
   return out
end

function V114.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v114_census', false) ~= true then
      log:always('PATCH v114_census SKIPPED (gate off; census-only)')
      return
   end
   if radiant.util.get_config('v580_census', false) == true or radiant.util.get_config('mass_census', false) == true then
      log:always('PATCH v114_census SKIPPED (v580_census/mass_census requested: they wrap the same hydrology slots)')
      return
   end
   _sample = tonumber(radiant.util.get_config('v114_census_sample', 1)) or 1
   Clock.certify()   -- before instrumentation; an uncertified clock leaves the walls unavailable, never 0
   local ok, err = pcall(function()
      assert(rawget(_G, 'stonehearth_ace'), 'ACE not present (vanilla mode)')
      local info = radiant.resources.load_json('/stonehearth_ace/version.json')
      V114.arm({
         hydrology_class = radiant.mods.require('stonehearth.services.server.hydrology.hydrology_service'),
         channel_class = radiant.mods.require('stonehearth.services.server.hydrology.channel_manager'),
         version = info and tostring(info.version),
      })
   end)
   log:always('PATCH v114_census %s', ok and 'INSTALLED (merge-pass links, candidates, area reach, memo would-hit, merges; originals untouched)' or ('SKIPPED err=' .. tostring(err)))
   if not ok then return end
   pcall(function() require('lib.perf_counters').register('v114census', _c) end)
   local ticks, done, interval = 0, false, nil
   interval = radiant.set_realtime_interval('aoc v114 census summary', 5000, function()
      if done then return end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if finished or ticks % 12 == 0 then pcall(V114.report) end
      if finished then
         done = true
         if interval then interval:destroy(); interval = nil end
      end
   end)
end

return V114
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 16294265
