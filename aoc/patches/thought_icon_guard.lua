--[[
   Missing-alias thought bubble icon guard (client-local, gate mods.aoc.thought_icon_guard, default ON; kill switch
   mods.aoc.thought_icon_guard=false). Unblocks the post-ready error gate on saves whose composition lost an alias.

   ThoughtBubbleRenderer:_show_new_bubble (thought_bubble_renderer.lua:45-72) passes thought.entity, an entity URI,
   to radiant.entities.get_entity_data, which loads it with errors enabled. A URI whose alias the composition no
   longer has (Ottoman: 'archipelago_biome:construction:bead_door', kept in the hearthlings' saved conversation
   subjects) throws a native exception there: one client error block per such bubble, after the bubble effect has
   started and before the shading trace exists, so stock already shows that bubble without an icon.

   Seam: the pinned stock _show_new_bubble only. A string URI is probed with the silent form
   radiant.resources.load_json(uri, true, false) under pcall (G-365: no log, no throw). A URI that resolves, and every
   non-string or empty entity, goes to stock unchanged. A URI that does not resolve goes to stock with a shallow copy
   whose entity is nil: same id, effect, priority and image, no icon lookup, and the shading trace stock would create.
   The datastore's thought table is never written.
   Scope of a miss: a nil answer is cached for the session (an alias the composition lacks stays missing); a probe that
   THROWS counts as a miss for that bubble only and is probed again next time. A transient native failure that answers
   nil for a resolvable URI therefore drops its icon for the rest of the session, where stock would have retried (and
   thrown on the same failure). Only an error in the wrapper's own bookkeeping (outside the probe) falls back to stock.
]]

local TIG = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('thought_icon_guard'))

local CLASS_PATH = 'stonehearth.renderers.thought_bubble.thought_bubble_renderer'
TIG.PIN = { 'stonehearth/renderers/thought_bubble/thought_bubble_renderer.lua', 45, 72, 'cc13397c:1462' }

local _installed = false
TIG.CELL_URI = 'aoc:cells:thought_icon_guard:missing'   -- an alias that never exists; see aoc/patches/v176_cell.lua

local _c = { calls = 0, entity_calls = 0, probes = 0, missing = 0, guarded = 0, cell_guarded = 0, probe_faults = 0, delivered = 0 }
local _resolves = {}   -- uri -> true/false, probed once per session (finite URI set)
TIG.counters = _c
TIG._cell_active = false

local _body_dump   -- V-1391: resolved on the first pin, not on every one
function TIG.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil end
   _body_dump = _body_dump or require('lib.body_dump')
   local ok, d = pcall(_body_dump.dump, fn)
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

local function _matches(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = TIG.body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end
TIG._matches = _matches

-- Silent probe (G-365). Returns true when the URI loads, false when it answers nil, nil when the probe itself threw.
function TIG.probe(uri)
   local ok, res = pcall(radiant.resources.load_json, uri, true, false)
   if not ok then
      -- A throwing silent form is a miss for this bubble only; count it so a changed engine contract is visible.
      _c.probe_faults = _c.probe_faults + 1
      return nil
   end
   return res ~= nil
end

function TIG._resolves(uri)
   local r = _resolves[uri]
   if r == nil then
      _c.probes = _c.probes + 1
      r = TIG.probe(uri)
      if r == nil then return false end   -- not cached: the next bubble probes again
      _resolves[uri] = r
      if not r then _c.missing = _c.missing + 1 end
   end
   return r
end

function TIG.make_wrapper(orig)
   return function(self, thought, ...)
      _c.calls = _c.calls + 1
      local uri = type(thought) == 'table' and thought.entity
      if type(uri) ~= 'string' or #uri == 0 then
         return orig(self, thought, ...)
      end
      _c.entity_calls = _c.entity_calls + 1
      local ok, resolves = pcall(TIG._resolves, uri)
      if not ok or resolves then
         return orig(self, thought, ...)
      end
      local copy = {}
      for k, v in pairs(thought) do copy[k] = v end
      copy.entity = nil
      _c.guarded = _c.guarded + 1
      if uri == TIG.CELL_URI then
         -- Harness carrier (aoc:drive_v176 bubble): booked as a cell row, never as the product receipt.
         _c.cell_guarded = _c.cell_guarded + 1
         pcall(function() log:always('THOUGHTICON CELL guarded uri=%s n=%d', uri, _c.cell_guarded) end)
      elseif _c.delivered == 0 and not TIG._cell_active then
         _c.delivered = 1   -- one bounded receipt: the first bubble whose icon URI no longer resolves
         pcall(function() log:always('THOUGHTICON DELIVERED #1 bubble shown without icon for unresolvable %s (no error block)', uri) end)
      end
      return orig(self, copy, ...)
   end
end

function TIG.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH thought_icon_guard SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('thought_icon_guard', true) == false then
      log:always('PATCH thought_icon_guard SKIPPED (kill switch mods.aoc.thought_icon_guard=false)')
      return
   end
   local ok, err = pcall(function()
      local C = radiant.mods.require(CLASS_PATH)
      assert(type(C) == 'table', 'ThoughtBubbleRenderer missing')
      assert(rawget(C, '_aoc_tig') == nil, 'already patched')
      local orig = rawget(C, '_show_new_bubble')
      local okp, why = _matches(orig, TIG.PIN)
      assert(okp, '_show_new_bubble is not the pinned stock body: ' .. tostring(why))
      assert(type(radiant.resources) == 'table' and type(radiant.resources.load_json) == 'function', 'resources.load_json missing')
      TIG.orig = orig
      TIG.wrapper = TIG.make_wrapper(orig)
      C._show_new_bubble = TIG.wrapper
      C._aoc_tig = true
   end)
   log:always('PATCH thought_icon_guard %s', ok and 'INSTALLED (bubbles whose icon URI no longer resolves show without icon; client-local)'
      or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('thought_icon_guard', _c) end)
   end
end

function TIG._reset_for_test()
   _installed = false
   for k in pairs(_c) do _c[k] = 0 end
   for k in pairs(_resolves) do _resolves[k] = nil end
   TIG._cell_active = false
end

return TIG
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file d9aaf9e2
