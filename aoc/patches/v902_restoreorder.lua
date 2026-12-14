--[[
   V-902 (gate v902_fix, default on; kill switch mods.aoc.v902_fix=false; SP only via lib.mp_gate; Codex G-1242,
   Alviun 2026-10-30 "ja dem 2 ska in med"). Stock AttributesComponent:restore (attributes_component.lua:92-125) calls
   _recalculate for every attribute in json order, and every _recalculate cascades through
   _recalculate_dependencies (:519-544) into each dependent, recursively: a derived attribute is evaluated again for
   every recalculated input, and its own dependents again each time.

   Fix: while one restore runs, the cascade only records which dependents are dirty; when stock's restore body has
   returned, every dirty dependent is evaluated once, in dependency order, with stock's own per-dependent body
   (equation, the json min/max clamp unless only_clamp_initial_value, the value, then _recalculate, whose cascade
   marks its own dependents for later in the same order). Modifiers are not saved, so at restore every value is a pure
   function of its inputs; the final _sv and the set of cached attribute-change events equal stock's for an acyclic
   graph. A cycle, a fault in the restore body or an unknown shape runs stock's cascades. Both pinned bodies (restore,
   _recalculate_dependencies) are checked by span and string.dump hash; the live _recalculate (V-565's) is used as is.

   V-1245 (gate v1245_fix, default on, inside V-902): stock's cascade also repairs a derived attribute saved without a
   value when one of its inputs is restored before it; deferred, the restore body reached such an attribute first and
   its _recalculate raised (player diagnostics 3e361c63, v565_visibleclamp.lua:157 through this restore). A dependent
   whose value is nil is therefore evaluated when its input cascades, as stock would, and still flushed in order.

   V-1265 (gate v1265_fix, default on, inside V-902): V-1245 evaluates only the direct dependents of the cascading
   input. Stock's cascade is recursive: body -> stamina -> max_health repairs a max_health saved without a value even
   though stamina has one; deferred, stamina was only marked and the restore body reached max_health first (the same
   diagnostics group again on 0.97.6). A component whose saved data holds any attribute without a value now takes
   stock's restore with stock's own cascades, so its result and any error are the game's own.

   Census (gate v902_census, default off; both legs): counts _recalculate calls during restores and, at
   radiant:game_loaded, a digest of every restored component's attribute values (value, effective, user visible).
]]

local MPGate = require 'lib.mp_gate'
local ErrCtx = require 'lib.err_ctx'

local V902 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v902'))
local _installed = false
local _c = { restores = 0, deferred = 0, flushed = 0, evaluated = 0, cycles = 0, faults = 0, delivered = 0, healed = 0, healed_delivered = 0,
             stock_valueless = 0, valueless_delivered = 0 }
V902.counters = _c
V902.census = { on = false, recalcs = 0, restores = 0, entities = 0, attrs = 0, digest = '', done = false }

local SRC = 'components/attributes/attributes_component.lua'
local PINS = {
   restore = { 92, 125, '63a33062:1593' },
   _recalculate_dependencies = { 519, 544, '4d641c48:980' },
}
V902.PINS = PINS

local function _pinned(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('\\', '/')
   if src:sub(-#SRC) ~= SRC or d.linedefined ~= pin[1] or d.lastlinedefined ~= pin[2] then
      return false, tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
   end
   local h, why = require('patches.v630_legacylist').body_hash(fn)
   if h ~= pin[3] then return false, 'body ' .. tostring(h or why) end
   return true
end

-- dependency order over self._sv._dependencies (name -> list of dependents); nil when the graph has a cycle
local function _order(deps)
   local indeg, nodes, out = {}, {}, {}
   for name, list in pairs(deps) do
      if not indeg[name] then indeg[name] = 0; nodes[#nodes + 1] = name end
      for _, v in pairs(list) do
         if not indeg[v] then indeg[v] = 0; nodes[#nodes + 1] = v end
      end
   end
   for _, list in pairs(deps) do
      local seen = {}
      for _, v in pairs(list) do
         if not seen[v] then seen[v] = true; indeg[v] = indeg[v] + 1 end
      end
   end
   table.sort(nodes)
   local ready = {}
   for _, n in ipairs(nodes) do if indeg[n] == 0 then ready[#ready + 1] = n end end
   local i = 1
   while i <= #ready do
      local n = ready[i]
      i = i + 1
      out[#out + 1] = n
      local seen = {}
      for _, v in pairs(deps[n] or {}) do
         if not seen[v] then
            seen[v] = true
            indeg[v] = indeg[v] - 1
            if indeg[v] == 0 then ready[#ready + 1] = v end
         end
      end
   end
   if #out ~= #nodes then return nil end
   return out
end
V902._order = _order

-- stock's per-dependent body (attributes_component.lua:521-541) for one dependent
local function _evaluate_dependent(self, v)
   local value = self:_evaluate_equation(self._sv._attribute_data[v].equation)
   local json_data = self._json and self._json[v]
   if json_data then
      local min = json_data.min
      local max = json_data.max
      if not json_data.only_clamp_initial_value then
         if min then value = math.max(json_data.min, value) end
         if max then value = math.min(json_data.max, value) end
      end
   end
   self._sv._attribute_data[v].value = value
   self:_recalculate(v)
end

-- V-1265: true when the saved data holds an attribute without a value
function V902.has_valueless(sv)
   local data = sv._attribute_data
   if type(data) ~= 'table' then return false end
   for _, ad in pairs(data) do
      if type(ad) == 'table' and ad.value == nil then return true end
   end
   return false
end

function V902.flush(self, order)
   local dirty = rawget(self, '_aoc_v902_dirty')
   for _, v in ipairs(order) do
      if dirty[v] and self._sv._attribute_data[v] then
         dirty[v] = nil
         _c.evaluated = _c.evaluated + 1
         _evaluate_dependent(self, v)
      end
   end
end

local function _install()
   local C = radiant.mods.require('stonehearth.components.attributes.attributes_component')
   assert(type(C) == 'table', 'AttributesComponent missing')
   assert(rawget(C, '_aoc_v902') == nil, 'already applied')
   for slot, pin in pairs(PINS) do
      local ok, why = _pinned(rawget(C, slot), pin)
      assert(ok, slot .. ' differs: ' .. tostring(why))
   end
   local restore, cascade = rawget(C, 'restore'), rawget(C, '_recalculate_dependencies')
   rawset(C, '_aoc_v902', { restore = restore, _recalculate_dependencies = cascade })
   rawset(C, '_recalculate_dependencies', function(self, name)
      local dirty = rawget(self, '_aoc_v902_dirty')
      if not dirty then return cascade(self, name) end
      local list = self._sv._dependencies[name]
      if list then
         for _, v in pairs(list) do
            -- V-1245: a dependent saved without a value is evaluated now, as stock's cascade would; deferred, the restore
            -- body could reach it first and its _recalculate would do arithmetic on nil. It is still flushed in order.
            local ad = V902._heal_nil and self._sv._attribute_data[v]
            if ad and ad.value == nil and ad.equation ~= nil then
               _c.healed = _c.healed + 1
               _evaluate_dependent(self, v)
               if _c.healed_delivered == 0 and not V902._cell_active then
                  _c.healed_delivered = 1
                  log:always('V1245 DELIVERED #1 a restored derived attribute without a saved value was evaluated before its own recalculation')
               end
            end
            dirty[v] = true
         end
         _c.deferred = _c.deferred + 1
         local src = rawget(self, '_aoc_v902_sources')
         src[#src + 1] = name
      end
   end)
   rawset(C, 'restore', function(self, ...)
      if MPGate.latched() then return restore(self, ...) end
      local sv = rawget(self, '_sv')
      if not (sv and type(sv._dependencies) == 'table') then return restore(self, ...) end
      if V902._stock_valueless and V902.has_valueless(sv) then
         _c.stock_valueless = _c.stock_valueless + 1
         if _c.valueless_delivered == 0 and not V902._cell_active then
            _c.valueless_delivered = 1
            log:always('V1265 DELIVERED #1 a component saved with an attribute without a value was restored by the game\'s own cascades')
         end
         return restore(self, ...)
      end
      _c.restores = _c.restores + 1
      self._aoc_v902_dirty, self._aoc_v902_sources = {}, {}
      local ok, err = pcall(restore, self, ...)
      local okF, errF = true, nil
      if ok then
         -- the order is taken after the body: a changed or new derived attribute adds its edges during the restore
         local order = _order(sv._dependencies)
         if order then
            okF, errF = pcall(V902.flush, self, order)
         else
            _c.cycles = _c.cycles + 1
            okF, errF = false, 'dependency cycle'
         end
      end
      local sources = rawget(self, '_aoc_v902_sources')
      self._aoc_v902_dirty, self._aoc_v902_sources = nil, nil
      if ok and okF then
         _c.flushed = _c.flushed + 1
         if _c.delivered == 0 and _c.evaluated > 0 then
            _c.delivered = 1
            log:always('V902 DELIVERED #1 attribute restores evaluate each dirty derived attribute once, in dependency order')
         end
         return
      end
      -- a fault: stock's cascades for every recorded source, then the original error
      _c.faults = _c.faults + 1
      for _, name in ipairs(sources or {}) do pcall(cascade, self, name) end
      local kind = ErrCtx.kind(rawget(self, '_entity'))
      if _c.faults == 1 then
         log:always('V902 ERROR in a deferred restore of %s (stock cascades run): %s', kind, tostring(ok and errF or err))
      end
      if not ok then
         -- V-1267: the game's own error again, with what kind of entity was being restored (the uri, never a name)
         if type(err) == 'string' and not string.find(err, ' of ' .. kind .. ']', 1, true) then
            err = err .. ' [restoring the attributes of ' .. kind .. ']'
         end
         error(err, 0)
      end
   end)
end

-- census (both legs): _recalculate calls during restores and a digest of the restored values at game_loaded
local function _install_census()
   local C = radiant.mods.require('stonehearth.components.attributes.attributes_component')
   local live = rawget(C, '_recalculate')
   local seen = setmetatable({}, { __mode = 'k' })
   local cen = V902.census
   cen.on = true
   rawset(C, '_recalculate', function(self, ...)
      if rawget(self, '_restoring') then
         cen.recalcs = cen.recalcs + 1
         if not seen[self] then seen[self] = true; cen.restores = cen.restores + 1 end
      end
      return live(self, ...)
   end)
   radiant.events.listen_once(radiant, 'radiant:game_loaded', function()
      local rows = {}
      for comp in pairs(seen) do
         local e = rawget(comp, '_entity')
         local data = comp._sv and comp._sv._attribute_data
         if e and e:is_valid() and type(data) == 'table' then
            local names = {}
            for n in pairs(data) do names[#names + 1] = n end
            table.sort(names)
            local parts = { tostring(e:get_id()) }
            for _, n in ipairs(names) do
               local a = data[n]
               parts[#parts + 1] = string.format('%s=%.17g/%.17g/%.17g', n, tonumber(a.value) or -1, tonumber(a.effective_value) or -1,
                  tonumber(a.user_visible_value) or -1)
               cen.attrs = cen.attrs + 1
            end
            rows[#rows + 1] = table.concat(parts, ';')
         end
      end
      table.sort(rows)
      local h = 5381
      for _, r in ipairs(rows) do
         for i = 1, #r do h = (h * 33 + r:byte(i)) % 4294967296 end
      end
      cen.entities = #rows
      cen.digest = string.format('%08x', h)
      cen.done = true
      log:always('V902CENSUS loaded entities=%d attrs=%d recalcs=%d restores=%d digest=%s', cen.entities, cen.attrs, cen.recalcs, cen.restores, cen.digest)
   end)
end

function V902.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v902_census', false) == true then
      local okC, errC = pcall(_install_census)
      log:always('PATCH v902_census %s', okC and 'INSTALLED (restore recalculation counts and a loaded-value digest)' or ('SKIPPED err=' .. tostring(errC)))
   end
   if radiant.util.get_config('v902_fix', true) == false then
      log:always('PATCH v902_fix SKIPPED (kill switch mods.aoc.v902_fix=false)')
      log:always('PATCH v1245_fix SKIPPED (it runs inside v902_fix, which is off)')
      log:always('PATCH v1265_fix SKIPPED (it runs inside v902_fix, which is off)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v902_fix SKIPPED err=%s', tostring(err))
      log:always('PATCH v1245_fix SKIPPED (it runs inside v902_fix, which did not install)')
      log:always('PATCH v1265_fix SKIPPED (it runs inside v902_fix, which did not install)')
      return
   end
   V902._stock_valueless = radiant.util.get_config('v1265_fix', true) ~= false
   if V902._stock_valueless then
      log:always('PATCH v1265_fix INSTALLED (a component saved with an attribute without a value is restored by the game\'s own cascades)')
   else
      log:always('PATCH v1265_fix SKIPPED (kill switch mods.aoc.v1265_fix=false)')
   end
   V902._heal_nil = radiant.util.get_config('v1245_fix', true) ~= false
   if V902._heal_nil then
      log:always('PATCH v1245_fix INSTALLED (a derived attribute restored without a value is evaluated when its input cascades, as stock does)')
   else
      log:always('PATCH v1245_fix SKIPPED (kill switch mods.aoc.v1245_fix=false)')
   end
   pcall(function() require('lib.perf_counters').register('v902', _c) end)
   log:always('PATCH v902_fix INSTALLED (attribute restores evaluate each dirty derived attribute once in dependency order; cycles and faults run stock; MP original)')
end

return V902
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e0997548
