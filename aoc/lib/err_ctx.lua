--[[
   Context for an error AOC raises or raises again in its own code (V-1267): what kind of entity it concerns, as the
   entity's uri (the game's or a mod's own identifier, for example stonehearth:female_1), and an attribute or key
   name. Never a name the player gave: a uri and an attribute name come from the game's and the mods' data files.
   Both are cut to a fixed alphabet and length, so the text is safe in a log row and in the voluntary diagnostics.
]]

local EC = {}

local MAX_KIND = 60
local MAX_WORD = 40

local function _cut(s, max)
   s = string.gsub(s, '[^%w_:%.%-/]', '')
   if #s > max then s = string.sub(s, 1, max) end
   return s
end

-- the entity's uri, '?' when it cannot be read
function EC.kind(entity)
   local ok, uri = pcall(function() return entity:get_uri() end)
   if not ok or type(uri) ~= 'string' then return '?' end
   uri = _cut(uri, MAX_KIND)
   return uri ~= '' and uri or '?'
end

-- an attribute or key name from a data file, '?' when it is not a string
function EC.word(s)
   if type(s) ~= 'string' then return '?' end
   s = _cut(s, MAX_WORD)
   return s ~= '' and s or '?'
end

return EC
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 8eb1073c
