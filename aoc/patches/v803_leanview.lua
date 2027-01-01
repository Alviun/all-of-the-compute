--[[
   V-803 The slice view and x-ray keep nothing per object while they are off (gate v803_fix, default on; kill switch
   mods.aoc.v803_fix=false; client).

   SubterraneanViewService follows every object in the world from the start of the game (_create_entity_traces, 328-364;
   ACE's body 61-98): a trace on its place, one on its parent and a visibility handle that says "visible". With both
   views off every answer is "visible", so none of it can change the picture, yet a town of 12 000 objects carries
   50 000-110 000 engine objects for it. The client's garbage collector walks them all in the one step it cannot
   divide, and that step is a dropped frame in the ordinary view.

   Fix, on the live service:
     * While both views are off no object is followed and none has a handle. No handle and a handle that says "visible"
       are the same to the renderer.
     * When a view is turned on the game's own pass (or V-1732's) asks every object as before. An object gets a handle
       only when it is to be hidden, and the game's own callbacks, taken from its own _create_entity_traces, start to
       follow what the pass asked: creatures at once, the rest after the pass, BUDGET_US a frame.
     * The world's list of children is followed from the first moment, so what is put down, picked up or destroyed
       meanwhile is answered as before.
     * When both are off again the handles and traces go back over a few frames, after V-1732 has shown the town.
   The class is not touched. Any surprise gives the service its own form back (V.disarm).
]]

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v803'))
local _installed = false
local _c = { ons = 0, offs = 0, frames = 0, followed = 0, released = 0, spared = 0, by_name = 0, errors = 0, faults = 0, disarms = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V.BUDGET_US = 6000   -- only while a switch is at work: 2 ms made a switch on a 2304 map take 4.4 s (the game itself 1.0)
V._deps = {
   body_hash = function(fn) return require('patches.thought_icon_guard').body_hash(fn) end,
   now_us = function() return require('lib.clock_us').now_us() end,
   trace = function(fn) return _radiant.client.trace_render_frame():on_frame_start('aoc lean view', fn) end,
   -- V-1732's pass still has objects to ask
   passing = function() local L = require('patches.v1732_slicewalk')._live; return L ~= nil and L.pass ~= nil end,
}
local STOCK = '/subterranean_view_service.lua'
local ACE = 'monkey_patches/ace_subterranean_view_service.lua'
V.PINS = {
   _create_entity_traces = { { ACE, 61, 98, '07e7665b:1854' }, { STOCK, 328, 364, '5db7f53f:1838' } },
   _destroy_entity_traces = { { STOCK, 377, 391, '35a47052:543' } },
   _destroy_all_entity_traces = { { STOCK, 366, 375, '323077ab:447' } },
   _update_visiblity = { { STOCK, 552, 568, 'ac2c10ba:568' } },
   _set_entity_visible = { { STOCK, 673, 679, 'c25efcf3:263' } },
   _get_visibility_handle = { { STOCK, 681, 694, '8bfd8036:476' } },
   is_visible = { { STOCK, 78, 82, '3c0fb326:246' } },
}

local function where(fn)
   if type(fn) ~= 'function' then return type(fn) end
   local d = debug.getinfo(fn, 'S')
   return tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower(), d.linedefined, d.lastlinedefined, V._deps.body_hash(fn)
end

local function pinned(C, name)
   local fn = rawget(C, name)
   local src, a, b, h = where(fn)
   for _, p in ipairs(V.PINS[name]) do
      if a == p[2] and b == p[3] and h == p[4] and src:sub(-#p[1]) == p[1] then return fn end
   end
   error(string.format('%s is not a pinned body: %s:%s-%s %s', name, src, tostring(a), tostring(b), tostring(h)), 0)
end

-- What the game's own _create_entity_traces hands to the world's list of children. Nothing is followed here.
local function callbacks_of(svc)
   local rec, list = {}, {}
   function list:on_added(fn) rec.added = fn; return self end
   function list:on_removed(fn) rec.removed = fn; return self end
   function list:push_object_state() return self end
   local kept = svc._entity_container_trace
   svc._get_root_entity_container = function() return { trace_children = function() return list end } end
   local ok, err = pcall(svc._create_entity_traces, svc)
   svc._get_root_entity_container = nil
   svc._entity_container_trace = kept
   assert(ok and type(rec.added) == 'function' and type(rec.removed) == 'function', 'no callbacks: ' .. tostring(err))
   return rec
end

function V.arm(svc)
   assert(type(svc) == 'table', 'subterranean view service missing')
   local C = getmetatable(svc)
   assert(type(C) == 'table' and rawequal(rawget(C, '__index'), C), 'the service has no plain class')
   local create
   for name in pairs(V.PINS) do
      local fn = pinned(C, name)
      if name == '_create_entity_traces' then create = fn end
      -- V-1732 stands on the instance for is_visible; everything else must be the class's own
      assert(name == 'is_visible' or rawget(svc, name) == nil, name .. ' is already replaced on the service')
   end
   assert(rawget(svc, '_get_root_entity_container') == nil, '_get_root_entity_container is already replaced on the service')
   assert(type(svc._entity_traces) == 'table' and type(svc._entity_visibility_handles) == 'table', 'no trace or handle table')

   local now = V._deps.now_us
   local own = callbacks_of(svc)
   -- on: a view is on. adding: the game's callback is at work on one object. wait: asked but not followed yet.
   local S = { svc = svc, on = false, wait = {}, first = { n = 0 }, rest = { n = 0 }, i = 1, j = 1 }
   local work, disarm

   local function active() return (svc.xray_mode or svc.clip_enabled) and true or false end
   local function stop()
      local t = S.trace
      S.trace = nil
      if t then t:destroy() end
   end
   local function forget() S.wait, S.first, S.rest, S.i, S.j, S.gone = {}, { n = 0 }, { n = 0 }, 1, 1, nil end
   local function skipped(err)
      _c.errors = _c.errors + 1
      if _c.errors <= 3 then log:always('V803 an object was skipped: %s', tostring(err)) end
   end

   local function follow(id, e)
      S.adding = id
      local ok, err = pcall(own.added, id, e)
      S.adding = nil
      S.wait[id] = nil
      if ok then _c.followed = _c.followed + 1 else skipped(err) end
   end
   local function release(id)
      local ok, err = pcall(C._destroy_entity_traces, svc, id)
      if ok then _c.released = _c.released + 1
      else
         svc._entity_traces[id], svc._entity_visibility_handles[id] = nil, nil
         skipped(err)
      end
   end

   -- one step of the work, budget in microseconds; true when nothing is left
   local function step(budget)
      local t0 = now()
      if S.on then
         while true do
            local id = S.first[S.i]
            if id ~= nil then S.first[S.i] = nil; S.i = S.i + 1
            elseif budget ~= math.huge and V._deps.passing() then return false
            else
               id = S.rest[S.j]
               if id == nil then return true end
               S.rest[S.j] = nil; S.j = S.j + 1
            end
            local e = S.wait[id]
            if e then
               if e:is_valid() and not svc._entity_traces[id] then follow(id, e) else S.wait[id] = nil end
               if now() - t0 >= budget then return false end
            end
         end
      end
      if budget ~= math.huge and V._deps.passing() then return false end
      while true do
         local list = S.gone
         if not list then
            list = {}
            for id in pairs(svc._entity_traces) do list[#list + 1] = id end
            for id in pairs(svc._entity_visibility_handles) do if not svc._entity_traces[id] then list[#list + 1] = id end end
            if #list == 0 then
               local t = svc._entity_container_trace
               svc._entity_container_trace = nil
               if t then t:destroy() end
               return true
            end
            S.gone, S.k = list, 0
         end
         while S.k < #list do
            S.k = S.k + 1
            release(list[S.k])
            if now() - t0 >= budget then return false end
         end
         S.gone = nil
      end
   end

   function work()
      if S.trace then return end
      local ok, t = pcall(V._deps.trace, function()
         _c.frames = _c.frames + 1
         local fine, done = pcall(step, V.BUDGET_US)
         if not fine then
            _c.faults = _c.faults + 1
            disarm(done)
         elseif done then stop() end
      end)
      if ok and t then S.trace = t
      else
         _c.faults = _c.faults + 1
         log:always('V803 no frame to be had, all at once: %s', tostring(t))
         step(math.huge)
      end
   end
   S.step = step

   local function turn_on()
      if S.on then return end
      forget()
      S.on = true
      _c.ons = _c.ons + 1
      if not svc._entity_container_trace then
         svc._entity_container_trace = svc:_get_root_entity_container():trace_children('subterranean view')
            :on_added(function(id, e)
                  -- while the views are off nothing new is followed
                  if S.on and e and e:is_valid() and not svc._entity_traces[id] then follow(id, e) end
               end)
            :on_removed(function(id)
                  S.wait[id] = nil
                  own.removed(id)
               end)
      end
   end
   local function turn_off()
      if S.on then _c.offs = _c.offs + 1 end
      S.on = false
      forget()
      if svc._entity_container_trace or next(svc._entity_traces) ~= nil or next(svc._entity_visibility_handles) ~= nil then work() end
   end

   local mine = {}
   function mine._create_entity_traces(self)
      -- the start of the game: the pass that follows it turns the view on or off
      if _c.delivered == 0 and not V._cell_active and not active() then
         _c.delivered = 1
         log:always('V803 DELIVERED #1 the slice view and x-ray are off and follow no object in the world')
      end
   end
   function mine._set_entity_visible(self, e, visible)
      local id = e:get_id()
      if S.on and S.adding ~= id and not S.wait[id] and not self._entity_traces[id] then
         S.wait[id] = e
         local list = e:get_component('sensor_list') and S.first or S.rest
         list.n = list.n + 1
         list[list.n] = id
         work()
      end
      if visible and not self._entity_visibility_handles[id] then
         _c.spared = _c.spared + 1
         return
      end
      return C._set_entity_visible(self, e, visible)
   end
   local old_all = svc._update_all_entities_visibility
   function mine._update_all_entities_visibility(self)
      if not self._finished_initialization then return old_all(self) end
      if active() then
         local ok, err = pcall(turn_on)
         if not ok then
            _c.faults = _c.faults + 1
            return disarm(err)
         end
      end
      local r = old_all(self)
      if not active() then turn_off() end
      return r
   end
   local old_is_visible = svc.is_visible
   function mine.is_visible(self, e)
      if not self._entity_visibility_handles[e:get_id()] and not V._deps.passing() then
         _c.by_name = _c.by_name + 1
         return true
      end
      return old_is_visible(self, e)
   end
   local old_destroy = svc.destroy
   function mine.destroy(self, ...)
      stop()
      S.on = false
      local r = old_destroy(self, ...)
      for id in pairs(self._entity_visibility_handles) do release(id) end
      return r
   end

   -- The game's own form again: every object followed, whatever the views say.
   function disarm(why)
      stop()
      _c.disarms = _c.disarms + 1
      log:always('V803 the game\'s own form is back: %s', tostring(why))
      for name, fn in pairs(mine) do
         if rawequal(rawget(svc, name), fn) then svc[name] = S.before[name] end
      end
      S.on = false
      C._destroy_all_entity_traces(svc)
      for id in pairs(svc._entity_visibility_handles) do release(id) end
      if svc._finished_initialization then
         create(svc)
         svc:_update_all_entities_visibility()
      end
   end
   S.disarm = disarm

   S.before = {}
   for name, fn in pairs(mine) do S.before[name] = rawget(svc, name); svc[name] = fn end
   if svc._entity_container_trace then
      -- armed after the start of the game: its own traces go the ordinary way
      if active() then S.on = true else turn_off() end
   end
   return S
end

function V.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('v803_fix', true) == false then
      log:always('PATCH v803_fix SKIPPED (kill switch mods.aoc.v803_fix=false)')
      return
   end
   local ok, err = pcall(function() V._live = V.arm(stonehearth.subterranean_view) end)
   if ok then pcall(function() require('lib.perf_counters').register('v803', _c) end) end
   log:always('PATCH v803_fix %s', ok and 'INSTALLED (the slice view and x-ray keep nothing per object while they are off; client-local)'
      or ('SKIPPED (' .. tostring(err) .. ')'))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 83b65c29
