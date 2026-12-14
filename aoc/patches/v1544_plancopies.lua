--[[
   V-1544 (kill switch v1544_fix, default on; client-local: every client has its own copies, so a multiplayer session
   runs it too). The building plan's hidden copies of fixtures no longer pose their still default every frame.

   Every building keeps a client-only plan: ClientBuilding makes one client entity per placed fixture from the
   fixture's own uri (stonehearth/components/building2/client_building.lua:262-270) and hangs it under the plan's
   widgets, which are visible only in the build mode (:118-131, :155). Such a copy carries its fixture's effect_list,
   so its default effect (a door's closed.json, a shelf's idle.json, both one looping animation of one still pose)
   runs on it, and the client poses every entity with an animation in its list on every frame, hidden or not
   (0x180bc1200 -> 0x180bc52d0; V-776). V-776 takes the still default off real fixtures on the server; it never sees
   these copies. Ottoman 2026-12-10 (cells_fix_20261210_125728): 190 plan copies, every one with only its default,
   211 models posed with nothing in view and 17 after the copies' defaults were taken off; 349 to 144 posed with the
   save's own camera, about 5 240 to 3 120 posed bones.

   Method: a wrapper on FixtureWidget:create (pinned on stock fixture_widget.lua:22-26) records each copy. A poll
   every POLL_MS takes a recorded copy's default effect off its list with effect_list:load_from_json({ default = '' })
   once its list has held exactly that default for more than SETTLE_POLLS polls (the pose is on the bones by then),
   and only when V-776's judgement calls the default still: the entity's own JSON names it, it has one animation track
   and nothing else, and every frame equals the first. The bones keep the pose, so a copy looks the same in the build
   mode. Giving a client-made entity a new effect (V-776's hold effect) hits the client store's assertion
   (store.cpp:584, cells_fix_20261210_124659), so nothing is added; the default only leaves. Switched off, every copy
   gets its default named again, which starts it at once (V-776 c300). The copies are never saved.
]]

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1544'))

V.POLL_MS = 5000
V.SETTLE_POLLS = 1
V.PIN = { file = 'fixture_widget', lo = 22, hi = 26 }

local _installed, _on = false, false
local _pending = {}   -- id -> { e = copy, seen = polls its list held only its default }
local _done = {}      -- id -> { e = copy, default = effect name } (default taken off)
local _verdict = {}   -- uri .. '|' .. animation table -> V-776's judgement or false
local _c = { creates = 0, judged = 0, not_still = 0, unset = 0, restored = 0, gone = 0, faults = 0, delivered = 0,
             cell_unset = 0 }
V.counters = _c
V._cell_active = false

V._deps = {
   judge = function(uri, e) return require('patches.v776_stillpose').judge(uri, e) end,
   -- the client's radiant.entities (client_entities.lua) has no get_animation_table: render_info is read directly,
   -- as the server's helper does (radiant/modules/entities.lua:776-783)
   animation_table = function(e)
      local ri = e:get_component('render_info')
      return ri and ri:get_animation_table() or nil
   end,
   interval = function(name, ms, fn) return radiant.set_realtime_interval(name, ms, fn) end,
   live_class = function() return radiant.mods.require('stonehearth.services.client.widget.fixture_widget') end,
}

local function _valid(e) return e ~= nil and e:is_valid() end

-- true when the list holds exactly one effect and it has this name
local function _sole(el, name)
   if el:num_effects() ~= 1 then return false end
   for _, eff in el:each_effect() do
      return eff:get_name() == name
   end
   return false
end

local function _still(e)
   local uri = e:get_uri()
   local key = tostring(uri) .. '|' .. tostring(V._deps.animation_table(e))
   local v = _verdict[key]
   if v == nil then
      local ok, r = pcall(V._deps.judge, uri, e)
      if not ok then _c.faults = _c.faults + 1 end
      v = ok and r or false
      _verdict[key] = v
      _c.judged = _c.judged + 1
   end
   return v
end

-- after stock's create: the copy is recorded; the poll decides
function V.on_create(widget)
   local e = widget and widget._entity
   if not _valid(e) then return end
   _c.creates = _c.creates + 1
   _pending[e:get_id()] = { e = e, seen = 0 }
end

local function _unset(id, p, v)
   local el = p.e:get_component('effect_list')
   el:load_from_json({ default = '' })
   if el:num_effects() ~= 0 then
      -- a list this module does not know: its default goes back and the copy is left alone
      el:load_from_json({ default = v.default })
      _c.faults = _c.faults + 1
      return
   end
   _done[id] = { e = p.e, default = v.default }
   if V._cell_active then
      _c.cell_unset = _c.cell_unset + 1
   else
      _c.unset = _c.unset + 1
      if _c.delivered == 0 then
         _c.delivered = 1
         pcall(function()
            log:always('V1544 DELIVERED #1 a building plan\'s hidden copy of a fixture no longer poses its still default every frame')
         end)
      end
   end
end

function V.poll()
   if not _on then return end
   for id, p in pairs(_pending) do
      if not _valid(p.e) then
         _pending[id] = nil
         _c.gone = _c.gone + 1
      else
         local ok, err = pcall(function()
            local v = _still(p.e)
            if not v then
               _pending[id] = nil
               _c.not_still = _c.not_still + 1
               return
            end
            local el = p.e:get_component('effect_list')
            if el and _sole(el, v.default) then
               p.seen = p.seen + 1
               if p.seen > V.SETTLE_POLLS then
                  _pending[id] = nil
                  _unset(id, p, v)
               end
            else
               p.seen = 0
            end
         end)
         if not ok then
            _pending[id] = nil
            _c.faults = _c.faults + 1
            if _c.faults <= 3 then log:always('V1544 copy %s left alone: %s', tostring(id), tostring(err)) end
         end
      end
   end
   for id, d in pairs(_done) do
      if not _valid(d.e) then _done[id] = nil end
   end
end

-- off: every copy gets its default back (naming it starts it at once) and is recorded again for a later on
function V.set(on)
   _on = on and true or false
   if _on then return end
   for id, d in pairs(_done) do
      if _valid(d.e) then
         if pcall(function() d.e:get_component('effect_list'):load_from_json({ default = d.default }) end) then
            _c.restored = _c.restored + 1
            _pending[id] = { e = d.e, seen = 0 }
         else
            _c.faults = _c.faults + 1
         end
      end
      _done[id] = nil
   end
end

function V.active() return _on end
function V.pending_count() local n = 0; for _ in pairs(_pending) do n = n + 1 end; return n end
function V.done_count() local n = 0; for _ in pairs(_done) do n = n + 1 end; return n end
-- harness: one copy whose default was taken off, its uri matching `pattern` and `accept(e)` true when given (the cell
-- aims the camera at it)
function V.first_done(pattern, accept)
   for _, d in pairs(_done) do
      if _valid(d.e) and (not pattern or tostring(d.e:get_uri()):find(pattern)) and (not accept or accept(d.e)) then return d.e end
   end
end

function V._reset()
   _installed, _on, _pending, _done, _verdict = false, false, {}, {}, {}
   for k in pairs(_c) do _c[k] = 0 end
end

local function _pin(fn)
   assert(type(fn) == 'function', 'FixtureWidget.create missing')
   local d = debug.getinfo(fn, 'S')
   assert(tostring(d.short_src):find(V.PIN.file, 1, true) and d.linedefined == V.PIN.lo and d.lastlinedefined == V.PIN.hi,
      'FixtureWidget.create drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   return fn
end

local function _install()
   local C = V._deps.live_class()
   assert(type(C) == 'table', 'FixtureWidget missing')
   assert(rawget(C, '_aoc_v1544') == nil, 'already patched')
   assert(type(V._deps.judge) == 'function' and type(require('patches.v776_stillpose').judge) == 'function', 'V-776 judgement missing')
   -- V-776's judgement in this client's own instance of its module reads the table the same way (V-776 itself is
   -- installed on the server only and is not touched there)
   local V776 = require('patches.v776_stillpose')
   V776._deps.animation_table = function(e) return V._deps.animation_table(e) end
   local old = _pin(C.create)
   C._aoc_v1544 = true
   C.create = function(self, ...)
      local r = old(self, ...)
      pcall(V.on_create, self)
      return r
   end
   V._deps.interval('aoc v1544 poll', V.POLL_MS, function() pcall(V.poll) end)
end

function V.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('v1544_fix', true) == false then
      log:always('PATCH v1544_fix SKIPPED (kill switch mods.aoc.v1544_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if ok then
      _on = true
      pcall(function() require('lib.perf_counters').register('v1544', _c) end)
   end
   log:always('PATCH v1544_fix %s', ok and 'INSTALLED (the building plan\'s hidden copies of fixtures drop their still default effect; client-local)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7ee00f81
