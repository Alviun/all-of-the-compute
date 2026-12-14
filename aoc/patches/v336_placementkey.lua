--[[
   V-336 (G-337) cold registration-order cell for the placement filter
   key collision. Source: the plain variant
   (place_item_type_on_structure_2.lua:144-148) and the tag variant
   (place_item_type_tag_on_structure.lua:150-154) register pickup
   filters under the SAME namespace 'stonehearth:place_item_type_on_
   structure' with the IDENTICAL keyform
      work_player_id .. '+q:' .. quality .. ':' .. iconic_uri
         .. require_exact_str .. ':p'
   while only the tag closure captures _required_placement_tag. The
   registry memoizes per key (ai_service.lua:548-565), so whichever
   variant registers FIRST silently serves the other -- with the first
   caller's captured tag (or no tag).

   This cell drives the EXACT keyform expressions cold against the REAL
   registry with synthetic aoc URIs (never built by game code; the
   registry does not prune, the entries are inert). The impl closures
   are identity markers capturing variant+tag -- the collision under
   test is registry identity, and the marker exposes exactly which
   captured semantics the returned closure carries. Legs per G-337:
   plain->tagged, tagged->plain and tagA->tagB over summon_stone,
   simple_terrain and mechanical, same URI/quality/exact/player within
   each leg. Positive control IS the stock collision reproduction;
   alarm direction: distinct URIs must NOT collide, and the shared
   ghost key (both ghost impls ignore the tag) is the semantically-safe
   negative control. Gate v336_cell, default off. No fix code exists.
]]

local V336 = {}

local _installed = false

local function _pickup_key(player, quality, uri, exact)
   local exact_str = exact and '*' or ''
   return player .. '+q:' .. quality .. ':' .. uri .. exact_str .. ':p'
end

local function _ghost_key(player, quality, uri, exact)
   local exact_str = exact and '*' or ''
   return player .. '+q:' .. quality .. ':' .. uri .. exact_str .. ':g'
end

local NS = 'stonehearth:place_item_type_on_structure'

local function _mk_plain()
   return function() return 'plain' end
end

local function _mk_tagged(tag)
   return function() return 'tag:' .. tag end
end

local function _run_cell(log)
   local svc = stonehearth.ai
   assert(type(svc) == 'table' and type(svc.filter_from_key) == 'function',
      'stonehearth.ai saknas')
   local fails = {}
   local legs = 0
   local function check(cond, name)
      legs = legs + 1
      if not cond then fails[#fails + 1] = name end
   end
   local uniq = tostring({}):match('%x+$') or 'u0'
   local function uri(n)
      return 'aoc_v336_' .. uniq .. '_' .. n
   end

   -- LEG GROUP 1: plain->tagged. The plain closure registers first and
   -- must silently serve the tagged request (the stock collision).
   local k1 = _pickup_key('aoc', 1, uri(1), false)
   local f_plain = svc:filter_from_key(NS, k1, _mk_plain())
   local f_tag = svc:filter_from_key(NS, k1, _mk_tagged('summon_stone'))
   check(rawequal(f_plain, f_tag), 'plain_till_tagged_kolliderar')
   check(f_tag() == 'plain', 'tagged_far_PLAIN_semantik (stockkollisionen)')

   -- LEG GROUP 2: tagged->plain. Opposite direction: the plain request
   -- receives the tag-capturing closure.
   local k2 = _pickup_key('aoc', 1, uri(2), false)
   local f_tag2 = svc:filter_from_key(NS, k2, _mk_tagged('simple_terrain'))
   local f_plain2 = svc:filter_from_key(NS, k2, _mk_plain())
   check(rawequal(f_tag2, f_plain2), 'tagged_till_plain_kolliderar')
   check(f_plain2() == 'tag:simple_terrain', 'plain_far_TAG_semantik')

   -- LEG GROUP 3: tagA->tagB over the three tags: the first tag's
   -- closure serves every later tag on the same key.
   local pairs_ = {
      { a = 'summon_stone', b = 'simple_terrain' },
      { a = 'simple_terrain', b = 'mechanical' },
      { a = 'mechanical', b = 'summon_stone' },
   }
   for i, p in ipairs(pairs_) do
      local k = _pickup_key('aoc', 1, uri(10 + i), false)
      local fa = svc:filter_from_key(NS, k, _mk_tagged(p.a))
      local fb = svc:filter_from_key(NS, k, _mk_tagged(p.b))
      check(rawequal(fa, fb), i .. ':tagA_till_tagB_kolliderar')
      check(fb() == 'tag:' .. p.a, i .. ':tagB_far_tagA_semantik')
   end

   -- Alarm direction: DIFFERENT URIs must NOT collide -- a cell that
   -- flags everything is decoration.
   local fx = svc:filter_from_key(NS, _pickup_key('aoc', 1, uri(20), false), _mk_tagged('summon_stone'))
   local fy = svc:filter_from_key(NS, _pickup_key('aoc', 1, uri(21), false), _mk_tagged('summon_stone'))
   check(not rawequal(fx, fy), 'olika_uri_kolliderar_inte')

   -- Same URI but different quality / exact flag must not collide
   -- (the keyform separates them).
   local fq1 = svc:filter_from_key(NS, _pickup_key('aoc', 1, uri(22), false), _mk_plain())
   local fq2 = svc:filter_from_key(NS, _pickup_key('aoc', 2, uri(22), false), _mk_plain())
   local fe = svc:filter_from_key(NS, _pickup_key('aoc', 1, uri(22), true), _mk_plain())
   check(not rawequal(fq1, fq2) and not rawequal(fq1, fe), 'quality_exact_separerar')

   -- Negative control: the ghost key is ALSO shared, but both ghost
   -- impls ignore the tag -- identity collision without semantic
   -- difference is the intended-safe case; G-337 keeps the ghost filter
   -- shared.
   local gk = _ghost_key('aoc', 1, uri(30), false)
   local g1 = svc:filter_from_key(NS, gk, function() return 'ghost' end)
   local g2 = svc:filter_from_key(NS, gk, function() return 'ghost' end)
   check(rawequal(g1, g2) and g2() == 'ghost', 'ghost_delning_semantiskt_saker')

   log:always('V336CELL %s legs=%d mutant_units=1 control_seen=1%s',
      #fails == 0 and 'PASS' or 'FAIL', legs,
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
   return #fails == 0
end

function V336.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v336'))

   if radiant.util.get_config('v336_cell', false) ~= true then
      log:always('PATCH v336_cell SKIPPED (gate off; census-/cellpost, ingen fix finns)')
      return
   end
   if not rawget(_G, 'stonehearth_ace') then
      log:always('PATCH v336_cell SKIPPED (ACE not present)')
      return
   end
   local ok, err = pcall(_run_cell, log)
   if not ok then
      log:always('V336CELL FAIL err=%s', tostring(err))
   end
end

return V336
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e339199d
