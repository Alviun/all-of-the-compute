--[[
   V-712 a destroyed sensor AI injector revokes the AI it injected into entities that are still in its sensor (default ON
   since its fix/control cells; kill switch mods.aoc.v712_fix=false; SP only via lib.mp_gate).

   Defect (CR-9, tools/cells/v712.ps1, cells_fix_20261022_175229). Stock SensorAiInjector
   (components/sensor_ai_injector/sensor_ai_injector_component.lua) injects its json "ai" into every AI entity its
   sensor adds (:34-41) and revokes it only in on_removed_from_sensor (:43-50); its destroy (:29-32) only destroys the
   contents trace. Measured on a stock snare trap with a citizen 4 blocks away: after the trap is destroyed, or its
   sensor_ai_injector component removed, the citizen still holds both injected actions (reference count 1) 30 s later
   and the injector's own entry for it is still present -- the native trace delivers no removal on its own teardown.
   A destroyed trap leaves its two actions on every AI entity within 32 blocks (15-21 in the harness village).

   Fix. Before the stock destroy body, every entry still in the injector's _injected_ais table is revoked exactly as
   on_removed_from_sensor does it (injected_ai:destroy(), then the entry is cleared), in the table's own order. An
   entry whose revoke throws keeps its slot (no false release) and the error is logged once; the stock destroy still
   runs. Injectors whose recipients already left the sensor have nothing to revoke. AiInjector:destroy already skips
   an invalid recipient (ai_injector.lua:101-105).
   Admission: the stock destroy (unclasslib slot __user_destroy) at its pinned span and body hash. MP: MPGate.latched() first.
   Receipt: one bounded `V712 DELIVERED #1` the first time, outside a cell, a destroy revoked an injected AI.
]]

local MPGate = require 'lib.mp_gate'

local V712 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v712'))
local _installed = false
local _c = { destroys = 0, revoked = 0, revoke_faults = 0, delegated_mp = 0, delivered = 0 }
V712.counters = _c
V712._cell_active = false

local CLS = 'stonehearth.components.sensor_ai_injector.sensor_ai_injector_component'
local FILE = 'stonehearth/components/sensor_ai_injector/sensor_ai_injector_component.lua'
V712.PIN = { 29, 32, '3b76cdd6:132' }

function V712.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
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

local function _receipt(n)
   if V712._cell_active or _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function() log:always('V712 DELIVERED #1 a destroyed sensor AI injector revoked %d injected AI%s', n, n == 1 and '' or 's') end)
end

-- Wraps the live class; exposed for the offline suite.
function V712._wrap(C, orig)
   assert(rawget(C, '_aoc_v712') == nil, 'already patched')
   C.__user_destroy = function(self, ...)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return orig(self, ...)
      end
      _c.destroys = _c.destroys + 1
      local tab = rawget(self, '_injected_ais')
      local n = 0
      if type(tab) == 'table' then
         local ids = {}
         for id in pairs(tab) do ids[#ids + 1] = id end
         for _, id in ipairs(ids) do
            local injected = tab[id]
            if injected then
               local ok, err = pcall(function() injected:destroy() end)
               if ok then
                  tab[id] = nil
                  n = n + 1
               else
                  _c.revoke_faults = _c.revoke_faults + 1
                  if _c.revoke_faults == 1 then log:always('V712 revoke fault: %s', tostring(err)) end
               end
            end
         end
      end
      _c.revoked = _c.revoked + n
      if n > 0 then _receipt(n) end
      return orig(self, ...)
   end
   rawset(C, '_aoc_v712', { original = orig, mod = V712 })
end

local function _install()
   if radiant.util.get_config('v712_fix', true) == false then
      log:always('PATCH v712_fix SKIPPED (kill switch mods.aoc.v712_fix=false)')
      return
   end
   local C = radiant.mods.require(CLS)
   assert(type(C) == 'table', 'SensorAiInjector missing')
   if rawget(C, '_aoc_v712') ~= nil then return end
   local orig = rawget(C, '__user_destroy')
   local d = type(orig) == 'function' and debug.getinfo(orig, 'S')
   local src = d and tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower() or ''
   if not (d and src:sub(-#FILE) == FILE and d.linedefined == V712.PIN[1] and d.lastlinedefined == V712.PIN[2]
           and V712.body_hash(orig) == V712.PIN[3]) then
      log:always('PATCH v712_fix SKIPPED (SensorAiInjector:destroy drifted from stock)')
      return
   end
   V712._wrap(C, orig)
   _installed = true
   log:always('PATCH v712_fix INSTALLED (a destroyed sensor AI injector revokes the AI it injected into entities still in its sensor)')
end

function V712.install(ctx)
   if _installed or ctx ~= 'server' then return end
   local ok, err = pcall(_install)
   if not ok then
      pcall(function()
         local C = radiant.mods.require(CLS)
         local reg = type(C) == 'table' and rawget(C, '_aoc_v712')
         if type(reg) == 'table' and reg.mod == V712 then C.__user_destroy = reg.original; rawset(C, '_aoc_v712', nil) end
      end)
      log:always('PATCH v712_fix SKIPPED (fault: %s)', tostring(err))
   end
end

return V712
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file d13bf9e4
