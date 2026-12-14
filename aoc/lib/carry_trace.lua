--[[
   A protected call whose error keeps the place it was raised.

   An AOC wrapper that must undo something after the call it wraps (a swapped function, a scope) calls through
   pcall and raises the caught error again with error(err, 0). In Lua 5.1 that puts the wrapper's own `error` frame
   on top of the engine's stack, so the player diagnostics list another mod's or the game's error as AOC's
   (2026-12-11: ACE loot data under V-1394, ACE's PopulationFaction:activate under V-530). Here a string error gets
   the traceback from the point it was raised appended ("stack traceback:"), unless it already carries one; the
   diagnostics receiver reads the first named frame of that traceback as the owner (aoc-diag worker innerFrames).
   Other error values pass unchanged. The message text before the traceback is the original.

   CT.call(fn, ...) -> { n = count, true, results... } or { n = 2, false, err }
]]

local CT = {}

local function _pack(...) return { n = select('#', ...), ... } end

function CT.call(fn, ...)
   local args, inner = _pack(...), nil
   local r = _pack(xpcall(function() return fn(unpack(args, 1, args.n)) end, function(e)
      if type(e) == 'string' and not e:find('stack traceback:', 1, true)
            and type(debug) == 'table' and type(debug.traceback) == 'function' then
         -- level 3: past xpcall's call of this handler, the frame that failed comes first
         local ok, tb = pcall(debug.traceback, '', 3)
         if ok and type(tb) == 'string' then inner = tb end
      end
      return e
   end))
   if not r[1] and inner and type(r[2]) == 'string' then
      r[2] = r[2] .. inner
   end
   return r
end

return CT
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 71f5b64b
