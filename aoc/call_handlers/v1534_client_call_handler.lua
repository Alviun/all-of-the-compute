--[[
   V-1534 move orders for every hearthling: the Move cursor (client). The game's own selector for a soldier's Move
   (combat_commands_service.lua:271-320, the same ghost banner, cursors and location filter), and one more target: the
   player's own safety point (the town banner, safety standards) shows the defend cursor and sends the hearthling to
   hold there. A location is the game's move order, a downed friend the game's rescue.
     aoc:v1534_civ_move(entity)   resolves when the server accepted the order (then the page opens the cursor again),
                                  rejects when the player cancels or the server refuses; the cursor is always put away
]]

local Handler = class()

-- the game's location filter (combat_commands_service.lua:7-18)
local function _location_filter(result, selector)
   local normal = result.normal:to_int()
   local location = result.brick:to_int()
   if normal.y ~= 1 then
      return stonehearth.selection.FILTER_IGNORE
   end
   if not radiant.terrain.is_standable(location) then
      return stonehearth.selection.FILTER_IGNORE
   end
   return true
end

local function _is_banner(target, player_id)
   return radiant.entities.get_player_id(target) == player_id
      and radiant.entities.get_entity_data(target, 'stonehearth:safety_point') ~= nil
end

function Handler:v1534_civ_move(session, response, entity)
   if not (entity and entity:is_valid()) then
      response:reject('no hearthling')
      return
   end
   local player_id = radiant.entities.get_player_id(entity)
   if player_id ~= _radiant.client.get_player_id() then
      response:reject('not yours')
      return
   end

   -- The selector calls the entity filter with the query result only (entity_or_location_selector.lua:243 fn(qr); the
   -- game's own filter names a second parameter it never gets), so the cursor is set through this upvalue; the
   -- selector shows the entity cursor after the filter (:311-315).
   local selector
   local function cursor(uri)
      if selector then selector:set_entity_cursor(uri) end
   end
   local entity_filter = function(result)
      local target = result.entity
      if not target or radiant.entities.get_player_id(target) ~= player_id then
         return stonehearth.selection.FILTER_IGNORE
      end
      if radiant.entities.has_buff(target, 'stonehearth:buffs:incapacitated') then
         cursor('stonehearth:cursors:rescue_cursor')
         return true
      end
      if _is_banner(target, player_id) then
         cursor('stonehearth:cursors:defend_cursor')
         return true
      end
      return stonehearth.selection.FILTER_IGNORE
   end

   -- the answer follows the server's: an accepted order resolves, a refused one rejects (Codex G-1421)
   local function answer(selector, d)
      d:done(function() response:resolve({}) end)
       :fail(function(e) response:reject(e or 'refused') end)
       :always(function() selector:destroy() end)
   end

   local done_fn = function(selector, target, location, rotation)
      if target then
         if _is_banner(target, player_id) then
            answer(selector, _radiant.call('aoc:v1534_hold', entity, target))
         else
            answer(selector, _radiant.call('aoc:v1534_rescue', entity, target))
         end
      else
         -- AOC's answered entry: the game's own call gives the order without answering (Codex G-1423)
         answer(selector, _radiant.call('aoc:v1534_move', entity, { location = location, rotation = rotation },
               { banner = 'stonehearth:individual_command_marker', banner_variant = nil }))
      end
   end

   selector = stonehearth.selection:select_entity_or_location()
   selector
      :use_ghost_entity_cursor('stonehearth:individual_command_marker', nil)
      :set_location_cursor('stonehearth:cursors:move_cursor')
      :set_location_filter_fn(_location_filter)
      :set_entity_filter_fn(entity_filter)
      :set_entity_cursor('stonehearth:cursors:rescue_cursor')
      :done(done_fn)
      :fail(function(sel)
            sel:destroy()
            response:reject('no location, user may have cancelled command')
         end)
      :go()
   radiant.entities.set_player_id(selector:get_cursor_entity(), player_id)
end

return Handler
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ef5713fb
