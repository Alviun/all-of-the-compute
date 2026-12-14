--[[
   V-1226 sentinel (route aoc:drive_v1226 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only). The baseline cell of every delivery boot arms it at world-ready and reads it after the bench.
   0.97.2 shipped a clean-up that set storage and item transforms to themselves and ran empty modifies on their
   destination regions; the base game's location traces fired although nothing moved, and DropCarryingInStorage /
   PickupItemFromStorage aborted ("destination moved", "storage container moved"), so haulers dropped what they
   carried. The sentinel holds the same consumers the base game uses on the town's public storage and items:
     arm    radiant.entities.trace_location on every public storage and up to ITEM_CAP items of each non-NPC player,
            and a trace on every storage's destination region; each fire is compared with the last seen value
            (parent, world location, facing / the region's content)
     read   fires where nothing changed (phantom) and fires with a real change (moved), per kind, with sample uris
     stop   every trace destroyed (owner-exact), the counts kept for a later read
   Judged by tools/cells/baseline.ps1: one phantom fire on storage, or more on items than the base game's own few
   (50 + a tenth of the real moves), fails the delivery boot; region fires are reported only, since stock stockpiles
   fire unchanged-content region traces many times a minute.
]]

local CELL = {}
local ITEM_CAP = 600
local REASON = 'aoc v1226 sentinel'
local S = nil

local function _loc_key(e)
   local mob = e:get_component('mob')
   if not mob then return 'nomob' end
   local p = mob:get_world_location()
   local parent = mob:get_parent()
   return string.format('%s|%s|%s', parent and parent:get_id() or 0,
      p and string.format('%.4f,%.4f,%.4f', p.x, p.y, p.z) or 'nil', tostring(mob:get_facing()))
end

-- a region is unchanged only when its content is: a stockpile keeps its area and bounds while cells change
local function _region_copy(boxed)
   local r = boxed and boxed:get()
   return r and r:duplicate() or nil
end

local function _region_same(a, b)
   if a == nil or b == nil then return a == b end
   local area = a:get_area()
   return area == b:get_area() and a:intersect_region(b):get_area() == area
end

local function _sample(list, e)
   if #list < 4 then list[#list + 1] = tostring(e:get_uri()) end
end

-- each callback counts into the round that armed it, and nothing after that round's stop
local function _watch_location(st, e, kind)
   local last = _loc_key(e)
   local t = radiant.entities.trace_location(e, REASON)
   t:on_changed(function()
      if st.stopped or not e:is_valid() then return end
      local now = _loc_key(e)
      if now == last then
         st.phantom[kind] = st.phantom[kind] + 1
         _sample(st.samples[kind], e)
      else
         st.moved[kind] = st.moved[kind] + 1
         last = now
      end
   end)
   st.traces[#st.traces + 1] = t
end

local function _watch_region(st, e)
   local dst = e:get_component('destination')
   local boxed = dst and dst:get_region()
   if not boxed then return end
   local last = _region_copy(boxed)
   local t = boxed:trace(REASON, _radiant.dm.TraceCategories.SYNC_TRACE)
   t:on_changed(function()
      if st.stopped or not e:is_valid() then return end
      local now = _region_copy(boxed)
      if _region_same(now, last) then
         st.phantom.region = st.phantom.region + 1
         _sample(st.samples.region, e)
      else
         st.moved.region = st.moved.region + 1
         last = now
      end
   end)
   st.traces[#st.traces + 1] = t
   st.regions = st.regions + 1
end

function CELL.arm()
   assert(S == nil or S.stopped, 'sentinel already armed')
   S = { traces = {}, storages = 0, items = 0, regions = 0, stopped = false,
         phantom = { storage = 0, item = 0, region = 0 }, moved = { storage = 0, item = 0, region = 0 },
         samples = { storage = {}, item = {}, region = {} } }
   for _, pop in pairs(stonehearth.population:get_all_populations() or {}) do
      if not pop:is_npc() then
         local inv = stonehearth.inventory:get_inventory(pop:get_player_id())
         if inv then
            for _, e in pairs(inv:get_all_public_storage() or {}) do
               if e:is_valid() then
                  _watch_location(S, e, 'storage')
                  _watch_region(S, e)
                  S.storages = S.storages + 1
               end
            end
            local n = 0
            for _, e in pairs(inv:get_all_items() or {}) do
               if n >= ITEM_CAP then break end
               if e:is_valid() and e:get_component('mob') then
                  _watch_location(S, e, 'item')
                  n = n + 1
               end
            end
            S.items = S.items + n
         end
      end
   end
   return { ok_n = 1, storages = S.storages, items = S.items, regions = S.regions, traces = #S.traces }
end

function CELL.read()
   if not S then return { ok_n = 0, err = 'not armed' } end
   return { ok_n = 1, storages = S.storages, items = S.items, regions = S.regions, stopped = S.stopped and 1 or 0,
            phantom_storage = S.phantom.storage, phantom_item = S.phantom.item, phantom_region = S.phantom.region,
            moved_storage = S.moved.storage, moved_item = S.moved.item, moved_region = S.moved.region,
            sample_storage = table.concat(S.samples.storage, ' '), sample_item = table.concat(S.samples.item, ' '),
            sample_region = table.concat(S.samples.region, ' ') }
end

function CELL.stop()
   if not S then return { ok_n = 0, err = 'not armed' } end
   local destroyed = 0
   for i, t in ipairs(S.traces) do
      if pcall(function() t:destroy() end) then destroyed = destroyed + 1 end
      S.traces[i] = nil
   end
   S.stopped = true
   local out = CELL.read()
   out.destroyed = destroyed
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[cmd]
   assert(type(f) == 'function' and cmd ~= 'drive', 'unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 98d410f3
