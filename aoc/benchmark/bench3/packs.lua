--[[
   Benchmark v3 pack list. A pack is a module returning function(Core) that registers its scenarios; packs load
   once per VM, in this order, the first time the bench3 RPC is used. Scenario order inside the run is the
   registration order, so the list below fixes the run order too.
]]

local Packs = {}

-- sync packs first; the scripted mini-village (ticks, runs the game loop) last on the server
Packs.server = {
   'benchmark.bench3.packs.calibration',
   'benchmark.bench3.packs.world',
   'benchmark.bench3.packs.simulation',
   'benchmark.bench3.packs.minivillage',
}

Packs.client = {
   'benchmark.bench3.packs.calibration',
   'benchmark.bench3.packs.client',
}

local _loaded = {}

function Packs.load(Core, vm)
   if _loaded[vm] then return _loaded[vm] end
   local report = { loaded = {}, failed = {} }
   for _, mod in ipairs(Packs[vm] or {}) do
      -- a plain call in a closure: env.lua resolves the owning mod from this frame
      local ok, err = pcall(function()
         local reg = require(mod)
         assert(type(reg) == 'function', mod .. ' does not return a register function')
         reg(Core, vm)
      end)
      if ok then report.loaded[#report.loaded + 1] = mod else report.failed[#report.failed + 1] = mod .. ': ' .. tostring(err) end
   end
   _loaded[vm] = report
   return report
end

return Packs
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1c5c5a25
