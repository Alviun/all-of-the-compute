--[[
   V-1421 old-save census (gate v1421_census, default off; server; test module; observation only).

   V-1421 stopped buildings from leaving their ladder requests (stonehearth:build:ladder_builder:destructor) behind, but
   the requests already in a save stay: a request and its (destroyed) builder point at each other, so both are written
   to every save (5 918 requests in Cyber's 105-citizen save, 4 133 in Ottoman's). Before any clean-up is designed, this
   census sees every request and builder:
     restore   every controller a load brings back (the loader calls restore on the class at call time, also one AOC
               adds: V-1364); the request class has none of its own, so the census adds one that only records
     activate  every controller made after the load (radiant.create_controller), and the builder's own activate
   and, on read(), classifies them:
     requests: builder nil / builder not a table / builder a destroyed stub (a datastore destroyed before the save comes
               back as radiant's DestroyedController: rawget __lifetime_tracking.is_destroyed) / builder without a valid
               ladder / builder with a valid ladder, whether that builder lists the request in its ladder_handles, and
               whether the ladder manager knows the builder
     builders: ladder valid or not, known to the ladder manager or not, handles, a destination proxy or not
   Nothing is changed: an existing restore or activate runs first with its own arguments and result.
]]

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1421c'))
local _installed = false
local REQ = setmetatable({}, { __mode = 'k' })
local BLD = setmetatable({}, { __mode = 'k' })
local _c = { req_seen = 0, bld_seen = 0, req_restored = 0, req_activated = 0, bld_restored = 0, bld_activated = 0 }
V.counters = _c

local function _valid_entity(e)
   return e ~= nil and type(e) ~= 'table' and type(e.is_valid) == 'function' and e:is_valid()
end

local function _stub(b)
   local t = type(b) == 'table' and rawget(b, '__lifetime_tracking')
   return type(t) == 'table' and t.is_destroyed == true
end

local function _lists(b, r)
   local sv = rawget(b, '_sv')
   local hs = type(sv) == 'table' and sv.ladder_handles
   if type(hs) ~= 'table' then return false end
   for _, h in pairs(hs) do if h == r then return true end end
   return false
end

local function _manager_holds(b)
   local sv = rawget(b, '_sv')
   if type(sv) ~= 'table' then return false end
   local m, base = sv.manager, sv.base
   local msv = type(m) == 'table' and rawget(m, '_sv')
   local map = type(msv) == 'table' and msv.ladder_builders
   if type(map) ~= 'table' or base == nil then return false end
   local ok, key = pcall(function() return base:key_value() end)
   return ok and map[key] == b
end

function V.read()
   local out = { req = 0, req_no_builder = 0, req_builder_not_table = 0, req_builder_stub = 0, req_builder_no_ladder = 0,
                 req_builder_ladder = 0, req_listed = 0, req_not_listed = 0, req_builder_known = 0,
                 req_restored = _c.req_restored, req_activated = _c.req_activated,
                 bld = 0, bld_ladder = 0, bld_no_ladder = 0, bld_known = 0, bld_unknown = 0, bld_proxy = 0, bld_handles = 0,
                 bld_restored = _c.bld_restored, bld_activated = _c.bld_activated,
                 seen_req = _c.req_seen, seen_bld = _c.bld_seen,
                 req_had_restore = _c.req_had_restore or -1, req_had_activate = _c.req_had_activate or -1 }
   for r in pairs(REQ) do
      out.req = out.req + 1
      local sv = rawget(r, '_sv')
      local b = type(sv) == 'table' and sv.ladder_builder or nil
      if b == nil then
         out.req_no_builder = out.req_no_builder + 1
      elseif type(b) ~= 'table' then
         out.req_builder_not_table = out.req_builder_not_table + 1
      elseif _stub(b) then
         out.req_builder_stub = out.req_builder_stub + 1
      else
         local bsv = rawget(b, '_sv')
         if type(bsv) == 'table' and _valid_entity(bsv.ladder) then out.req_builder_ladder = out.req_builder_ladder + 1
         else out.req_builder_no_ladder = out.req_builder_no_ladder + 1 end
         if _lists(b, r) then out.req_listed = out.req_listed + 1 else out.req_not_listed = out.req_not_listed + 1 end
         if _manager_holds(b) then out.req_builder_known = out.req_builder_known + 1 end
      end
   end
   for b in pairs(BLD) do
      out.bld = out.bld + 1
      local bsv = rawget(b, '_sv')
      if type(bsv) == 'table' and _valid_entity(bsv.ladder) then out.bld_ladder = out.bld_ladder + 1 else out.bld_no_ladder = out.bld_no_ladder + 1 end
      if _manager_holds(b) then out.bld_known = out.bld_known + 1 else out.bld_unknown = out.bld_unknown + 1 end
      if type(bsv) == 'table' and bsv.ladder_dst_proxy ~= nil then out.bld_proxy = out.bld_proxy + 1 end
      if type(bsv) == 'table' and type(bsv.ladder_handles) == 'table' then out.bld_handles = out.bld_handles + #bsv.ladder_handles end
   end
   return out
end

-- an existing method runs first with its arguments and result; then the instance is recorded once
local function _record(cls, name, set, seen_key, how_key)
   local orig = cls[name]
   cls[name] = function(self, ...)
      local r = {}
      if type(orig) == 'function' then r = { orig(self, ...) } end
      _c[how_key] = _c[how_key] + 1
      if not set[self] then set[self] = true; _c[seen_key] = _c[seen_key] + 1 end
      return unpack(r)
   end
   return orig ~= nil
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1421_census', false) ~= true then return end
   local ok, err = pcall(function()
      -- the classes the loader builds the controllers from: the manifest lists them under "controllers", which
      -- load_script does not resolve (nil, 2026-12-02); the module path is the same table (V-573 patches the builder so)
      local R = radiant.mods.require('stonehearth.services.server.build.ladder_builder_destructor')
      local B = radiant.mods.require('stonehearth.services.server.build.ladder_builder')
      assert(type(R) == 'table', 'request class is ' .. type(R))
      assert(type(B) == 'table' and type(B.activate) == 'function' and type(B.restore) == 'function', 'builder class shape: ' .. type(B))
      _c.req_had_restore = _record(R, 'restore', REQ, 'req_seen', 'req_restored') and 1 or 0
      _c.req_had_activate = _record(R, 'activate', REQ, 'req_seen', 'req_activated') and 1 or 0
      _record(B, 'restore', BLD, 'bld_seen', 'bld_restored')
      _record(B, 'activate', BLD, 'bld_seen', 'bld_activated')
   end)
   log:always('PATCH v1421_census %s', ok and 'INSTALLED (ladder requests and builders recorded as they are restored or activated; read only)' or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 0c4f70bb
