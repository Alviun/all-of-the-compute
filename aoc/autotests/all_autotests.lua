--[[
   Batch index: every AOC autotest table merged into one script so a single
   boot runs the whole suite (--mods.aoc.aoc_autotest_script=/aoc/autotests/
   all_autotests.lua). Name collisions are a hard error at load time.
]]

local parts = {
   '/aoc/autotests/v313_autotests.lua',
   '/aoc/autotests/lifecycle_autotests.lua',
}

local all = {}
for _, path in ipairs(parts) do
   local t = radiant.mods.load_script(path)
   assert(type(t) == 'table', 'autotest module did not return a table: ' .. path)
   for name, fn in pairs(t) do
      assert(all[name] == nil, 'duplicate autotest name: ' .. tostring(name))
      all[name] = fn
   end
end

return all
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7b6a507c
