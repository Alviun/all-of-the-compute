--[[
   V-602 (gate v602_fix, default ON since 2026-09-18 under the C-720 fix-closure rule after the batch239 fix +
   control pair; kill switch mods.aoc.v602_fix=false; blue contract 2026-09-11 incl. the late-MP addendum;
   Codex reviews afterwards): stock CreateEntity
   (ai/actions/create_entity_action.lua) pools cached proxy entities by URI only (:27, :38, :99-105), while
   RunToLocation (run_to_location_action.lua:25-41) creates the same transient URI in two contracts: an EXACT
   destination (destination_region and adjacent_region both set to its zero-point _origin_region) and the default
   adjacency (neither set). Radiant applies those regions only at creation, so a pooled exact proxy handed to an
   adjacency request (or the reverse) carries the wrong destination contract.

   Fix (Codex's exact fix): a NEW private two-mode pool used only for the exact transient URI with certified plain
   option shapes -- cached=true, keys limited to cached/debug_text/destination_region/adjacent_region, exact mode when
   both regions are identical to the certified RunToLocation._origin_region object, adjacent mode when both are
   absent. Every other request (unknown option, copy/ownership override, other URI, older active actions without our
   mode) runs the captured original with its own URI-only pool, which is never read, cleared or adopted. The typed
   path keeps every native step of the shipped body (assert, create_entity with the same options, turn_to, add_child,
   think output) and only changes where the proxy is taken from and returned to; the return path is paired through
   _destroy_proxy_entity with the per-action private mode, and the mode is cleared after a terminal cleanup left no
   entity. Invalid pooled entities are skipped as stock. Legacy self._use_cached is forced false on typed actions, so
   if MP latches after construction the captured original cleanup destroys that native proxy instead of pooling it;
   a throwing native destroy keeps the handle, the mode and the legacy flag and propagates. MPGate.latched() is the
   first branch of both wrappers; the idle SP pools stay dormant once MP latched and are never handed out.

   Certification: the seven CreateEntity bodies and RunToLocation.start_thinking pinned by file + span + body hash
   (stock 3F174D5C... / 69B1550A...), the compound factory's _base_action and its _origin_region object present.
   Receipt: one bounded `V602 DELIVERED #1` the first time a typed lookup is served while the shipped URI-only pool
   (shadowed while no untyped request has touched it) would certainly have handed out a proxy of the other contract;
   cell-driven cases go to cell_changed via V602._cell_active.
]]

local MPGate = require 'lib.mp_gate'

local V602 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v602'))
local _installed = false
local _c = { thinks = 0, delegated_mp = 0, untyped = 0, typed_exact = 0, typed_adjacent = 0, reused = 0, created = 0,
   invalid_skipped = 0, returned = 0, cleanup_delegated_mp = 0, cleanup_untyped = 0, shadow_changed = 0,
   cell_changed = 0, delivered = 0 }
V602.counters = _c
V602._cell_active = false

local TRANSIENT = 'stonehearth:object:transient'
local CE_FILE, RTL_FILE = 'create_entity_action.lua', 'run_to_location_action.lua'
local PINS = {
   start_thinking = { CE_FILE, 29, 68, '505cd8fb:1392' },
   stop_thinking = { CE_FILE, 70, 76, '7afcc2cf:165' },
   run = { CE_FILE, 78, 80, '3b68ff20:179' },
   start = { CE_FILE, 82, 85, '686870d2:104' },
   stop = { CE_FILE, 87, 89, 'b16d5001:112' },
   destroy = { CE_FILE, 91, 93, 'eb951315:112' },
   _destroy_proxy_entity = { CE_FILE, 95, 112, '9b485624:538' },
   rtl_start_thinking = { RTL_FILE, 25, 41, '102838a4:474' },
}
local ALLOWED = { cached = true, debug_text = true, destination_region = true, adjacent_region = true }
local ORIGIN = nil                              -- the certified RunToLocation._origin_region object
local _pool = { exact = {}, adjacent = {} }     -- private typed pools: mode -> { [id] = entity }
local _shadow = {}                              -- id -> mode of every proxy resting in a typed pool

-- Lua 5.1 dump layout: 12-byte header, then the top-level prototype whose first field is the source string
-- (size_t length + bytes); nested protos carry an empty source. Skipping that string makes the checksum
-- independent of the load path while it still covers code, constants, line info, upvalue names and nested closures.
function V602.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil, 'no dump' end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil, 'dump failed' end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil, 'unexpected size_t ' .. tostring(sizet) end
   local len = 0
   for i = sizet, 1, -1 do len = len * 256 + d:byte(12 + i) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil, 'empty body' end
   local h = 5381
   for i = 1, #body do
      h = (h * 33 + body:byte(i)) % 4294967296
   end
   return string.format('%08x:%d', h, #body)
end

local function _basename(short_src)
   local s = tostring(short_src):gsub('\\', '/')
   return s:match('([^/]+)%.lua$') or s
end

local function _pin(fn, name)
   local p = PINS[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(_basename(d.short_src) .. '.lua' == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3],
      name .. ' drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = V602.body_hash(fn)
   assert(h == p[4], name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. p[4])
   return fn
end

-- 'exact' | 'adjacent' for a certified request, nil for everything the original must keep.
function V602._mode_of(args)
   if type(args) ~= 'table' or args.uri ~= TRANSIENT then return nil end
   local o = args.options
   if type(o) ~= 'table' or o.cached ~= true then return nil end
   for k in pairs(o) do
      if not ALLOWED[k] then return nil end
   end
   local d, a = o.destination_region, o.adjacent_region
   if d == nil and a == nil then return 'adjacent' end
   if ORIGIN ~= nil and d == ORIGIN and a == ORIGIN then return 'exact' end
   return nil
end

function V602._pool_sizes()
   local e, a = 0, 0
   for _ in pairs(_pool.exact) do e = e + 1 end
   for _ in pairs(_pool.adjacent) do a = a + 1 end
   return e, a
end

local function _shadow_would_mismatch(mode)
   -- the shipped URI-only pool equals the shadow only while no untyped request has used it
   if _c.untyped > 0 or _c.delegated_mp > 0 then return false end
   local same, other = 0, 0
   for _, m in pairs(_shadow) do
      if m == mode then same = same + 1 else other = other + 1 end
   end
   return same == 0 and other > 0
end

-- Wraps the live CreateEntity class; exposed for the offline test. `origin` is the certified region object.
function V602._wrap(CE, origin)
   assert(type(CE) == 'table', 'CreateEntity class missing')
   assert(rawget(CE, '_aoc_v602') == nil, 'already patched')
   assert(origin ~= nil, 'RunToLocation._origin_region missing')
   local old_start = _pin(CE.start_thinking, 'start_thinking')
   local old_cleanup = _pin(CE._destroy_proxy_entity, '_destroy_proxy_entity')
   _pin(CE.stop_thinking, 'stop_thinking')
   _pin(CE.run, 'run')
   _pin(CE.start, 'start')
   _pin(CE.stop, 'stop')
   _pin(CE.destroy, 'destroy')
   ORIGIN = origin
   CE._aoc_v602 = true

   CE.start_thinking = function(self, ai, entity, args)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old_start(self, ai, entity, args)
      end
      local mode = V602._mode_of(args)
      if not mode then
         _c.untyped = _c.untyped + 1
         return old_start(self, ai, entity, args)
      end
      _c.thinks = _c.thinks + 1
      _c['typed_' .. mode] = _c['typed_' .. mode] + 1
      -- if we already have a proxy entity, someone has screwed us by making us
      -- thinking twice without an intervening call to stop_thinking()
      assert(not self._new_entity)

      self._using_proxy_entity = false
      self._use_cached = false               -- legacy flag off: a captured-original cleanup destroys, never pools
      self._aoc_v602_mode = mode
      local mismatch = _shadow_would_mismatch(mode)

      local entities = _pool[mode]
      while not self._new_entity and not radiant.empty(entities) do
         ai:get_log():detail('using cached entity for %s', args.uri)
         local id, cached = next(entities)
         -- Autotests can blow up everything; who knows what else!
         if cached:is_valid() then
            self._new_entity = cached
            _c.reused = _c.reused + 1
         else
            _c.invalid_skipped = _c.invalid_skipped + 1
         end
         entities[id] = nil
         _shadow[id] = nil
      end

      if not self._new_entity then
         self._new_entity = radiant.entities.create_entity(args.uri, args.options)
         _c.created = _c.created + 1
      end

      -- copy_adjacent_from is outside the certified option shapes, so the shipped propagate step never applies here

      radiant.entities.turn_to(self._new_entity, args.rotation)

      -- Do not use radiant.terrain.place_entity here. That may move the entity to a 'standable'
      -- location which may not be the exact location desired.
      radiant.entities.add_child(radiant._root_entity, self._new_entity, args.location)

      ai:set_think_output({ entity = self._new_entity })

      if mismatch then
         if V602._cell_active then
            _c.cell_changed = _c.cell_changed + 1
         else
            _c.shadow_changed = _c.shadow_changed + 1
            if _c.delivered == 0 then
               _c.delivered = 1
               log:always('V602 DELIVERED #1 a %s-contract proxy request was served from its own pool; the shipped URI-only pool held only proxies created under the other destination contract and would have handed one of those out',
                  mode)
            end
         end
      end
   end

   CE._destroy_proxy_entity = function(self)
      if MPGate.latched() then
         _c.cleanup_delegated_mp = _c.cleanup_delegated_mp + 1
         return old_cleanup(self)   -- legacy false on typed actions: the native proxy is destroyed, never pooled
      end
      local mode = self._aoc_v602_mode
      if not mode then
         if self._new_entity then _c.cleanup_untyped = _c.cleanup_untyped + 1 end
         return old_cleanup(self)
      end
      if self._new_entity then
         local e = self._new_entity
         local id = e:get_id()
         _pool[mode][id] = e
         _shadow[id] = mode
         _c.returned = _c.returned + 1
         self._new_entity = nil
         self._using_proxy_entity = false
      end
      if self._new_entity == nil then
         self._aoc_v602_mode = nil
      end
   end
end

local function _install()
   local CE = radiant.mods.require('stonehearth.ai.actions.create_entity_action')
   local F = radiant.mods.require('stonehearth.ai.actions.run_to_location_action')
   assert(type(F) == 'table' and type(F._base_action) == 'table', 'RunToLocation compound factory shape differs')
   _pin(F._base_action.start_thinking, 'rtl_start_thinking')
   V602._wrap(CE, F._base_action._origin_region)
end

function V602.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v602_fix', true) == false then
      log:always('PATCH v602_fix SKIPPED (kill switch mods.aoc.v602_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v602_fix %s', ok and 'INSTALLED (private exact/adjacent proxy pools for the certified transient contracts; the shipped URI-only pool untouched for every other request; MP delegates to stock)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v602', _c) end)
   end
end

return V602
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 0e94ec8a
