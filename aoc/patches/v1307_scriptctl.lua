--[[
   V-1307 (gate v1307_fix, default on; server VM; MP delegates to stock).

   1. radiant.mods.load_script(s) answers from a Lua table after its first call for s. The engine's require_script
      (stonehearthd FUN_180c71c30) already keeps every loaded script in its own map and hands out the stored object on
      every later call, after normalizing the path; this cache returns that same object without the normalizing and
      the map lookup. A nil or a raised error is never cached, so those calls go to the engine as before.
   2. radiant.create_controller(name, ...) without the argument table and the shift loop (table.maxn on every turn)
      for up to four arguments after the name. controller:create gets exactly the values stock's
      unpack(args, 1, table.maxn(args)) gives: the arguments up to the last one that is not nil. More arguments, or an
      unexpected shape, use stock's own body. Everything else is stock's order: datastore, controller, lifetime
      tracking, initialize, lock, create, activate, post_activate.

   Installs only on the stock functions (source and first line, and the body hash of create_controller).
]]

local MPGate = require 'lib.mp_gate'
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1307'))

local V = {}
local _installed = false
local _c = { script_hits = 0, script_misses = 0, ctl_lean = 0, ctl_stock = 0, delegated_mp = 0 }
V.counters = _c
V._cell_active = false
local _seen_script, _seen_ctl = false, false

-- release-949 radiant/modules/commons.lua; the hash is read as V-131's pins are (dump minus the chunk name)
local CTL_PIN = { 'radiant/modules/commons.lua', 268, 309, 'bd0701af:1136' }
V.CTL_PIN = CTL_PIN

local function _src(fn)
   local d = debug.getinfo(fn, 'S')
   return (tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower()), d.linedefined, d.lastlinedefined
end

function V.body_hash(fn)
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil end
   local len = 0
   for k = sizet, 1, -1 do len = len * 256 + d:byte(12 + k) end
   local body = d:sub(12 + sizet + len + 1)
   local h = 5381
   for k = 1, #body do h = (h * 33 + body:byte(k)) % 4294967296 end
   return string.format('%08x:%d', h, #body)
end

local function _receipt(which)
   if V._cell_active then return end
   if which == 'script' and not _seen_script then
      _seen_script = true
      pcall(log.always, log, 'V1307 DELIVERED #1 a script was handed out from the Lua cache without the engine path lookup')
   elseif which == 'ctl' and not _seen_ctl then
      _seen_ctl = true
      pcall(log.always, log, 'V1307 DELIVERED #1 a controller was created without the argument table and shift loop')
   end
end

-- 1. load_script --------------------------------------------------------------------------------------------------
function V._make_load_script(orig)
   local cache = {}
   V._script_cache = cache
   return function(s)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return orig(s)
      end
      local v = cache[s]
      if v ~= nil then
         _c.script_hits = _c.script_hits + 1
         _receipt('script')
         return v
      end
      v = orig(s)
      if v ~= nil and type(s) == 'string' then
         cache[s] = v
      end
      _c.script_misses = _c.script_misses + 1
      return v
   end
end

-- 2. create_controller --------------------------------------------------------------------------------------------
function V._make_create_controller(orig, Persistence, DestroyedController)
   -- the rest of stock's body once the datastore and the controller exist; `create` is a function that makes the
   -- create call with the right arguments
   local function _finish(controller, create, ...)
      local tracking_level = DestroyedController.__get_tracking_level()
      if tracking_level == 'all' or tracking_level == 'create' then
         DestroyedController.__on_controller_created(controller)
      end
      if controller.initialize then
         controller:initialize()
      end
      Persistence.lock_data_store(controller)
      if controller.create then
         create(controller, ...)
      end
      if controller.activate then
         controller:activate()
      end
      if controller.post_activate then
         controller:post_activate()
      end
      return controller
   end
   local function _create(controller, ...) controller:create(...) end

   return function(...)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return orig(...)
      end
      -- n: the last argument that is not nil (stock's table.maxn of { ... }); count: the values create receives
      local n = select('#', ...)
      while n >= 2 and select(n, ...) == nil do
         n = n - 1
      end
      local count = n - 1
      if count > 4 then
         _c.ctl_stock = _c.ctl_stock + 1
         return orig(...)
      end
      _c.ctl_lean = _c.ctl_lean + 1
      _receipt('ctl')
      local name, a, b, c, d = ...
      local datastore = radiant.create_datastore()
      local controller = datastore:create_controller(name)
      if not controller then
         return
      end
      if count <= 0 then
         return _finish(controller, _create)
      elseif count == 1 then
         return _finish(controller, _create, a)
      elseif count == 2 then
         return _finish(controller, _create, a, b)
      elseif count == 3 then
         return _finish(controller, _create, a, b, c)
      end
      return _finish(controller, _create, a, b, c, d)
   end
end

local function _install()
   local mods = radiant.mods
   local ls = rawget(mods, 'load_script')
   assert(type(ls) == 'function', 'radiant.mods.load_script missing')
   local src, first = _src(ls)
   assert(src:find('radiant/modules/mods.lua', 1, true) and first == 10, 'load_script is not the stock function: ' .. src .. ':' .. tostring(first))

   local cc = rawget(radiant, 'create_controller')
   assert(type(cc) == 'function', 'radiant.create_controller missing')
   local csrc, cfirst, clast = _src(cc)
   assert(csrc:find(CTL_PIN[1], 1, true) and cfirst == CTL_PIN[2] and clast == CTL_PIN[3],
      'create_controller is not the stock function: ' .. csrc .. ':' .. tostring(cfirst) .. '-' .. tostring(clast))
   local h = V.body_hash(cc)
   assert(h == CTL_PIN[4], 'create_controller body differs: read ' .. tostring(h) .. ' pinned ' .. CTL_PIN[4])
   -- the two modules stock's body holds as upvalues; the engine's require hands out one instance per name
   local Persistence = require 'radiant.lib.persistence'
   local DestroyedController = require 'radiant.controllers.destroyed_controller'
   assert(rawequal(Persistence, require 'radiant.lib.persistence') and rawequal(DestroyedController, require 'radiant.controllers.destroyed_controller'),
      'require does not hand out one instance per module')
   assert(type(Persistence.lock_data_store) == 'function' and type(DestroyedController.__get_tracking_level) == 'function'
      and type(DestroyedController.__on_controller_created) == 'function', 'persistence or lifetime tracking shape differs')

   V._orig_load_script, V._orig_create_controller = ls, cc
   mods.load_script = V._make_load_script(ls)
   radiant.create_controller = V._make_create_controller(cc, Persistence, DestroyedController)
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1307_fix', true) == false then
      log:always('PATCH v1307_fix SKIPPED (kill switch mods.aoc.v1307_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v1307_fix %s', ok and 'INSTALLED (load_script answers from a Lua cache of the engine\'s own stored scripts; create_controller passes up to four arguments without a table; MP delegates to stock)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5c2e4c07
