--[[
   V-762 research (server route aoc:drive_v1762 via call_handlers/cell_dispatch_handler.lua, pseudo-id 1762; gated by
   mods.aoc.drive_rpc; harness only). Read only: nothing is wrapped, written or destroyed.

   The post-ready assert in cells_fix_20261012_125449 is node.lua:363 (assert(self._sv.ctx)) reached from a wait
   encounter's timer: WaitEncounter:_timer_callback -> ctx.arc:trigger_next_encounter -> Arc:_trigger_edge -> get_ctx
   on the ARC, so arc._sv.ctx was nil when a timer bound to one of its encounters fired. Campaign:destroy_campaign
   (campaign.lua:133-154) nils arc._sv.ctx after destroying only the arc's recorded child_nodes trees.

   'sweep' walks every timer the calendar's time tracker holds (buckets and the in-flight list) and, for each timer whose
   callback is a controller binding with an encounter context (obj._sv.ctx.arc), reports whether that arc still has its
   context. A dangling binding found at world-ready means the assert was already scheduled by the saved state.
   'clock' returns the calendar's elapsed time.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1762_cell'))

local function _now()
   local ok, v = pcall(function() return stonehearth.calendar:get_elapsed_time() end)
   return ok and v or -1
end

-- The object's saved table and whether the read itself worked (G-1136: a failed read is never a negative answer).
local function _sv_of(obj)
   local ok, sv = pcall(function() return rawget(obj, '_sv') or obj._sv end)
   if not ok then return nil, false end
   return sv, true
end

local function _each_timer(fn)
   local tt = stonehearth.calendar and stonehearth.calendar._sv and stonehearth.calendar._sv._time_tracker
   local sv = tt and _sv_of(tt)
   if not sv then return false end
   for _, bucket in pairs(rawget(sv, '_buckets') or {}) do
      for _, t in pairs(bucket) do fn(t) end
   end
   for _, t in pairs(rawget(sv, '_next_timers') or {}) do fn(t) end
   return true
end

local function _str(v)
   if v == nil then return 'nil' end
   return tostring(v)
end

function CELL.sweep(arg)
   -- G-1135: a negative census is only as complete as its reads, so failed reads, nil contexts and callbacks that are
   -- not readable bindings are counted, never dropped
   local out = { ok_n = 0, err = '', now = _now(), timers = 0, bindings = 0, encounter_timers = 0, dangling = 0,
                 dangling_list = '', live_list = '', readfail = 0, native_handles = 0, no_sv = 0, opaque_fn = 0, no_fn = 0,
                 nil_ctx = 0, ctx_without_arc = 0, arc_unreadable = 0 }
   local ok, err = pcall(function()
      local dangling, live = {}, {}
      out.tracker_n = _each_timer(function(t)
         out.timers = out.timers + 1
         -- a native (non-persistent) timer handle has no readable Lua state here: counted, not inspected
         if type(t) == 'userdata' then out.native_handles = out.native_handles + 1; return end
         local tsv, okT = _sv_of(t)
         if not okT then out.readfail = out.readfail + 1; return end
         if type(tsv) ~= 'table' then out.no_sv = out.no_sv + 1; return end
         local fn = rawget(tsv, '_fn')
         if fn == nil then out.no_fn = out.no_fn + 1; return end
         if type(fn) ~= 'table' or fn.type ~= 'binding' or fn.obj == nil then out.opaque_fn = out.opaque_fn + 1; return end
         out.bindings = out.bindings + 1
         local okC, row = pcall(function()
            local osv, okO = _sv_of(fn.obj)
            if not okO then error('binding object unreadable') end
            local ctx = osv and osv.ctx
            if ctx == nil then out.nil_ctx = out.nil_ctx + 1; return nil end
            local arc = ctx.arc
            if arc == nil then out.ctx_without_arc = out.ctx_without_arc + 1; return nil end
            local asv, okA = _sv_of(arc)
            -- an arc whose state cannot be read is unknown, never dead
            if not okA or type(asv) ~= 'table' then out.arc_unreadable = out.arc_unreadable + 1; return nil end
            return {
               dangling = asv.ctx == nil,
               text = string.format('%s/%s enc=%s arc=%s type=%s expire=%s',
                  _str(ctx.player_id), _str(fn.fn), _str(ctx.encounter_name), _str(asv and (asv.node_name or asv.name)),
                  _str(ctx.arc_type), _str(rawget(tsv, '_expire_time'))),
            }
         end)
         if not okC then out.readfail = out.readfail + 1 end
         if okC and row then
            out.encounter_timers = out.encounter_timers + 1
            if row.dangling then
               out.dangling = out.dangling + 1
               if #dangling < 8 then dangling[#dangling + 1] = row.text end
            elseif #live < 8 then
               live[#live + 1] = row.text
            end
         end
      end) and 1 or 0
      out.dangling_list = table.concat(dangling, ' ; ')
      out.live_list = table.concat(live, ' ; ')
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V762SWEEP ok=%d tracker=%s now=%s timers=%s bindings=%s encounter_timers=%s dangling=%s [%s] live=[%s] readfail=%s native_handles=%s arc_unreadable=%s no_sv=%s no_fn=%s opaque_fn=%s nil_ctx=%s ctx_without_arc=%s err=%s',
      out.ok_n, _str(out.tracker_n), _str(out.now), _str(out.timers), _str(out.bindings), _str(out.encounter_timers),
      _str(out.dangling), out.dangling_list, out.live_list, _str(out.readfail), _str(out.native_handles),
      _str(out.arc_unreadable), _str(out.no_sv), _str(out.no_fn),
      _str(out.opaque_fn), _str(out.nil_ctx), _str(out.ctx_without_arc), out.err)
   return out
end

function CELL.clock(arg)
   return { ok_n = 1, now = _now() }
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v1762_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e0ea5510
