--[[
   AI work per kind of figure (gate mods.aoc.ai_kind_census, default off; server; observation only; harness).

   The server runs one AI thread per figure (stock ai_component.lua:512-642, V-943's replica when that fix is on). A CPU
   sampler sees the thread's Lua stack but not whose thread it is, so the server profile can say "the figures' AI is a
   third of the work" and not whose AI. With this census on, every thread main is called through a three-line function
   compiled from a source text and under a chunk name that both carry the figure's owner and uri
   ("aoc_ai_kind/<owner>/<uri>"), so the sampler's Lua stacks name the kind whichever of the two the Lua host uses.
   The function calls the thread main and hands its result back (not a tail call: the frame must stay on the stack).

   Seam: an outermost wrapper on AIComponent.start. From the start of that call until the body has set its thread
   main, the component's `_thread` field is a forwarding stand-in whose set_thread_main passes the named function to
   the real thread and then puts the real thread back; every other method and value goes to the real thread
   unchanged. The thread is started by the body on the real thread, as stock.
   Rows: `AIKIND SUMMARY` and one `AIKIND KIND` row per kind (threads started), every 60 s. MP latched: nothing wrapped.
]]

local MPGate = require 'lib.mp_gate'

local K = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('ai_kind_census'))
local _installed = false
local _c = { starts = 0, named = 0, faults = 0, kinds = 0, mp = 0 }
K.counters = _c
local _n = {}         -- kind -> threads started
local _factory = {}   -- kind -> compiled chunk: main -> named function
K.MAX_ROWS = 80

local function _clean(s)
   return (tostring(s):gsub('[^%w_%-]', '.'))
end

-- "<owner>/<uri>" with every character a file name cannot carry replaced by a dot
function K.kind_of(entity)
   local uri, owner = '?', ''
   pcall(function() uri = entity:get_uri() end)
   pcall(function() owner = radiant.entities.get_player_id(entity) or '' end)
   if owner == '' or owner == nil then owner = 'none' end
   return _clean(owner) .. '/' .. _clean(uri)
end

-- The kind is in the source text too: the game's loadstring names a chunk after its text, not after the chunk name
-- given (2026-11-14: the sampler recorded "local main = ..." for every kind), and the sampler reads the first 200
-- characters of that name.
function K.source_of(kind)
   return '--aoc_ai_kind/' .. kind .. '\nlocal main = ...\nreturn function(...)\n   local r = main(...)\n   return r\nend'
end

function K.named(kind, main)
   local f = _factory[kind]
   if not f then
      f = assert(loadstring(K.source_of(kind), '@aoc_ai_kind/' .. kind .. '.lua'))
      _factory[kind] = f
      _c.kinds = _c.kinds + 1
   end
   return f(main)
end

function K._wrap_start(old)
   return function(self, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return old(self, ...)
      end
      _c.starts = _c.starts + 1
      local real = self._thread
      local kind = nil
      pcall(function() kind = K.kind_of(self._entity) end)
      if real == nil or kind == nil then
         _c.faults = _c.faults + 1
         return old(self, ...)
      end
      local stand_in
      stand_in = setmetatable({}, { __index = function(_, key)
         local v = real[key]
         if type(v) ~= 'function' then return v end
         if key == 'set_thread_main' then
            return function(_, main)
               _c.named = _c.named + 1
               _n[kind] = (_n[kind] or 0) + 1
               local r = v(real, K.named(kind, main))
               -- The real thread goes back NOW: the body's next call is thread:start(), which runs the thread main
               -- at once, and the main builds its execution frame from this field (ai_component.lua:474). With the
               -- stand-in still there every figure's AI died on its first line (2026-11-14: a town with 0 thinks).
               if rawequal(self._thread, stand_in) then self._thread = real end
               return r
            end
         end
         return function(_, ...) return v(real, ...) end
      end })
      self._thread = stand_in
      local r = old(self, ...)
      if rawequal(self._thread, stand_in) then self._thread = real end
      return r
   end
end

function K.report()
   local list = {}
   for kind, n in pairs(_n) do list[#list + 1] = { kind, n } end
   table.sort(list, function(a, b) if a[2] ~= b[2] then return a[2] > b[2] end return a[1] < b[1] end)
   log:always('AIKIND SUMMARY starts=%d named=%d kinds=%d faults=%d mp=%d', _c.starts, _c.named, #list, _c.faults, _c.mp)
   for i = 1, math.min(#list, K.MAX_ROWS) do
      log:always('AIKIND KIND n=%d %s', list[i][2], list[i][1])
   end
end

local function _install()
   assert(not MPGate.latched(), 'multiplayer latched')
   local AI = radiant.mods.require('stonehearth.components.ai.ai_component')
   assert(type(AI) == 'table', 'AIComponent missing')
   assert(rawget(AI, '_aoc_ai_kind') == nil, 'already patched')
   local old = rawget(AI, 'start')
   assert(type(old) == 'function', 'start missing')
   assert(type(loadstring) == 'function', 'loadstring missing')
   rawset(AI, '_aoc_ai_kind', true)
   rawset(AI, 'start', K._wrap_start(old))
   radiant.set_realtime_interval('aoc ai kind census', 60000, function() pcall(K.report) end)
end

function K.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('ai_kind_census', false) ~= true then
      log:always('PATCH ai_kind_census SKIPPED (default off)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH ai_kind_census %s', ok and 'INSTALLED (read-only: every AI thread main runs under a function named after its figure\'s owner and uri)' or ('SKIPPED err=' .. tostring(err)))
end

return K
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5aa9e6df
