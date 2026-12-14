-- V-488 page verdict (client): the page's reading of every pinned Selected-stage file goes to the guard. A fault is
-- answered, never thrown; the guard keeps the stage on until a complete, matching verdict arrives.
local V488CallHandler = class()

-- G-971: the page takes a token for the current generation before it reads; the verdict must carry it back.
function V488CallHandler:v488_page_token(session, response)
   local ok, r = pcall(function() return require('patches.v488_selectedstage').page_token() end)
   if ok and type(r) == 'table' then response:resolve(r) else response:resolve({ token = false, err = tostring(r) }) end
end

-- V-901: the datastore holding the guard's current generation; the page traces it and reads again when it grows.
function V488CallHandler:v488_page_generation(session, response)
   local ok, r = pcall(function() return require('patches.v488_selectedstage').page_generation() end)
   if ok and type(r) == 'table' then response:resolve(r) else response:resolve({ tracker = false, err = tostring(r) }) end
end

function V488CallHandler:v488_page_verdict(session, response, v)
   local ok, err = pcall(function()
      require('patches.v488_selectedstage').page_verdict(v)
   end)
   response:resolve({ accepted = ok, err = ok and '' or tostring(err) })
end

return V488CallHandler
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 195557e1
