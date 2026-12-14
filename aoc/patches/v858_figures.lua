--[[
   V-858 server half (gate v858_fix, default on, kill switch mods.aoc.v858_fix=false). A registry of the entities with an
   AI component (citizens, animals, monsters) for the client's off-screen figure skipping (patches/v858_offscreen.lua,
   the perf_offscreen_figures option). Nothing on the server changes behaviour.

   The registry is filled on the first request only (one pass over _radiant.sim.get_all_entities), so a game where the
   option stays off never pays for it; after that 'radiant:entity:post_create' adds new AI entities (the AI service adds
   their component in its own post_create listener, so an entity with ai_packs counts too). Destroyed entities drop out
   when the list is read. aoc:v858_figure_ids(since) returns the ids when the registry changed after version `since`.
]]

local V858 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v858'))
local _installed = false
local _ids, _version, _filled = {}, 0, false
local _c = { scans = 0, scanned = 0, added = 0, pruned = 0, requests = 0 }
V858.counters = _c

local function _is_figure(e)
   return e ~= nil and e:is_valid() and (e:get_component('stonehearth:ai') ~= nil
      or radiant.entities.get_entity_data(e, 'stonehearth:ai_packs', false) ~= nil)   -- false: no error row for an unloadable file
end
V858._is_figure = _is_figure

local function _add(e)
   local id = e:get_id()
   if not _ids[id] then
      _ids[id] = e
      _version = _version + 1
      _c.added = _c.added + 1
   end
end

local function _fill()
   _filled = true
   _c.scans = _c.scans + 1
   for _, e in pairs(_radiant.sim.get_all_entities()) do
      _c.scanned = _c.scanned + 1
      if _is_figure(e) then _add(e) end
   end
end

-- the ids as a comma-separated string when the registry changed after `since`, else only the version
function V858.figure_ids(since)
   _c.requests = _c.requests + 1
   if not _filled then _fill() end
   for id, e in pairs(_ids) do
      if not e:is_valid() then
         _ids[id] = nil
         _version = _version + 1
         _c.pruned = _c.pruned + 1
      end
   end
   if tonumber(since) == _version then return { version = _version, same_n = 1 } end
   local list = {}
   for id in pairs(_ids) do list[#list + 1] = tostring(id) end
   return { version = _version, same_n = 0, count = #list, ids = table.concat(list, ',') }
end

function V858._reset() _ids, _version, _filled = {}, 0, false end

function V858.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v858_fix', true) == false then
      log:always('PATCH v858_fix SKIPPED (kill switch mods.aoc.v858_fix=false)')
      return
   end
   require('lib.post_create').add('v858', function(ev)
      if _filled then
         local ok, fig = pcall(_is_figure, ev and ev.entity)
         if ok and fig then _add(ev.entity) end
      end
   end)
   pcall(function() require('lib.perf_counters').register('v858', _c) end)
   log:always('PATCH v858_fix INSTALLED (figure registry for the client option perf_offscreen_figures; filled on the first request)')
end

return V858
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1c2ae978
