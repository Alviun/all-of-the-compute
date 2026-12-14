--[[
   V356CEILCELL (gate v356_ceil, default OFF) -- the pre-registered
   isolated ceiling for V-356's minimal record-reuse seam, per the
   V356_V406 dossier's binding test order (step 1): stock's two-field
   record rebuild vs the minimal old-record-reuse form, same outer
   table publication and same pairs order, at 1/10/42/72 targets,
   >= 10000 calls per leg, in A/B/A/B squares. Pure synthetic tables
   and a score stub -- no world state, no observer touched. Reports
   body_us, records created and reused per leg; the BOM verdict
   (net under 0.25 ms/s scaled to the natural carrier) is computed
   offline against the census rebuild rate.
]]

local V356 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v356c'))
local _installed = false

local SIZES = { 1, 10, 42, 72 }
local CALLS = 10000
local SQUARES = 3

local _clock = nil
pcall(function()
   local SP = require 'lib.sub_profiler'
   local now = SP.pick_clock()
   if now then _clock = function() return now() * 1000000 end end
end)

-- Deterministic score stub: varies per (target, call) so neither form
-- can constant-fold, identical work in both forms.
local function _score(id, call)
   return (id * 31 + call) % 97
end

local function _make_targets(n)
   local t = {}
   for i = 1, n do
      t[i] = { id = i }
   end
   return t
end

-- Stock form: fresh outer, fresh {target, score} record per target.
local function _leg_stock(targets, calls)
   local outer = {}
   local created = 0
   local t0 = _clock()
   for c = 1, calls do
      local new_outer = {}
      for _, tgt in pairs(targets) do
         new_outer[tgt.id] = { target = tgt, score = _score(tgt.id, c) }
         created = created + 1
      end
      outer = new_outer
   end
   return (_clock() - t0), created, 0, outer
end

-- Reuse form: fresh outer published, previous inner records reused by
-- id when present (dossier steps 1-5).
local function _leg_reuse(targets, calls)
   local outer = {}
   local created, reused = 0, 0
   local t0 = _clock()
   for c = 1, calls do
      local old = outer
      local new_outer = {}
      for _, tgt in pairs(targets) do
         local r = old[tgt.id]
         if r then
            r.target = tgt
            r.score = _score(tgt.id, c)
            reused = reused + 1
         else
            r = { target = tgt, score = _score(tgt.id, c) }
            created = created + 1
         end
         new_outer[tgt.id] = r
      end
      outer = new_outer
   end
   return (_clock() - t0), created, reused, outer
end

local function _run()
   assert(_clock, 'ingen klocka')
   for _, n in ipairs(SIZES) do
      local targets = _make_targets(n)
      for q = 1, SQUARES do
         -- A/B/A/B inside each square.
         local legs = {
            { 'A', _leg_stock }, { 'B', _leg_reuse },
            { 'A', _leg_stock }, { 'B', _leg_reuse },
         }
         for i, leg in ipairs(legs) do
            local us, created, reused = leg[2](targets, CALLS)
            log:always('V356CEIL size=%d square=%d leg=%s%d body_us=%d calls=%d created=%d reused=%d',
               n, q, leg[1], i, us, CALLS, created, reused)
         end
      end
   end
   log:always('V356CEIL FINAL sizes=4 squares=%d calls_per_leg=%d', SQUARES, CALLS)
end

function V356.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v356_ceil', false) ~= true then
      return
   end
   -- Deterministic CPU cell: run inline at world_ready (cells armed
   -- before the world boundary are lost; see cell scheduling canon).
   radiant.events.listen_once(radiant, 'aoc:benchmark:world_ready', function()
      local ok, err = pcall(_run)
      log:always('PATCH v356_ceilcell %s',
         ok and 'DONE (ceiling A/B/A/B klar)' or ('FAIL err=' .. tostring(err)))
   end)
   log:always('PATCH v356_ceilcell ARMED (waiting for world_ready)')
end

return V356
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 19cbfa41
