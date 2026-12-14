--[[
   V-1385: one listener on radiant:entity:post_create for AOC's modules (kill switch mods.aoc.v1385_fix=false: each
   handler gets a listener of its own again). The engine's event manager makes two C closures and a protected call
   for every listener it calls, and nine AOC modules listened to every entity created: Ottoman's load, 181 000 calls
   more than one listener needs (13 MB of the load's garbage); in play, nine calls per entity created.

   Handlers run in the order they were added, as their own listeners ran relative to each other; a failing handler
   does not stop the others, and the first error is raised afterwards so the engine still logs it. One handler per
   name: adding a name again replaces its handler in place. The listener is registered on the radiant.events table of
   the first add, and once more if that table is replaced (the offline tests swap it).
]]

local H = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1385'))

local _fns, _names, _n = {}, {}, 0
local _slot = {}              -- name -> position
local _events = nil           -- the radiant.events table the listener is on
local _c = { handlers = 0, calls = 0, errors = 0, own = 0, delivered = 0 }
H.counters = _c
H._cell_active = false

local function _dispatch(ev)
   _c.calls = _c.calls + 1
   local fns, n = _fns, _n
   local first_err = nil
   for i = 1, n do
      local ok, err = pcall(fns[i], ev)
      if not ok and first_err == nil then first_err = err end
   end
   if _c.delivered == 0 and n > 1 and not H._cell_active then
      _c.delivered = 1
      log:always('V1385 DELIVERED #1 an entity creation reached %d AOC handlers through one listener', n)
   end
   if first_err ~= nil then
      _c.errors = _c.errors + 1
      error(first_err, 0)
   end
end

-- nil when on, else the reason it is off
local function _off_reason()
   -- get_config names the mod from its caller's frame: called here, never tail-called
   local p = radiant.util.get_config('patches_enabled', true)
   if p == false then return 'patches disabled -- baseline mode' end
   local f = radiant.util.get_config('v1385_fix', true)
   if f == false then return 'kill switch mods.aoc.v1385_fix=false' end
   return nil
end

-- Adds `fn` as `name`'s post_create handler. Without the hub it is a listener of its own, returned as the engine
-- returns it; with the hub nothing is returned (the handler lives as long as the server).
function H.add(name, fn)
   assert(type(name) == 'string' and type(fn) == 'function', 'post_create.add(name, fn)')
   local off = _off_reason()
   if off then
      if _c.own == 0 then log:always('PATCH v1385_fix SKIPPED (%s)', off) end
      _c.own = _c.own + 1
      local h = radiant.events.listen(radiant, 'radiant:entity:post_create', fn)
      return h
   end
   local i = _slot[name]
   if i then
      _fns[i] = fn
   else
      _n = _n + 1
      _fns[_n], _names[_n], _slot[name] = fn, name, _n
      _c.handlers = _n
   end
   if _events ~= radiant.events then
      _events = radiant.events
      radiant.events.listen(radiant, 'radiant:entity:post_create', _dispatch)
      log:always('PATCH v1385_fix INSTALLED (AOC\'s entity-creation handlers share one listener)')
   end
end

function H.names()
   local out = {}
   for i = 1, _n do out[i] = _names[i] end
   return out
end

return H
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 586a950e
