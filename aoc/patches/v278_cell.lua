--[[
   V278CELL (gate v278_cell, default OFF): the Verified disposable
   fixture for V-278 -- _get_surrounding_items returns an ENTITY-ID-
   keyed map (appeal_component.lua:480-512, result[id]=item at
   :496/:504) while _check_and_reveal_preferences iterates it with
   ipairs (:465), so the preference-reveal/thought loop never sees a
   sparse high-ID map. Read-only proof on a disposable citizen; the
   behavioral fix stays a product decision (contract).

   Arms:
     1. sparse: ID-keyed map -> stock loop reveals NOTHING and
        _thought_provoking_item_uri stays nil (the live bug, must-alarm
        direction: a fixed loop would alarm here).
     2. dense: same item as a plain array -> the loop DOES reveal and
        set the thought uri (proves the probe alarms when reachable).
     3. instrumented reveal count separates the two arms exactly.
]]

local V278 = {}
local Point3 = _radiant.csg.Point3

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v278'))
local _installed = false

function V278.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v278_cell', false) ~= true then
      return
   end

   -- G-533: this cell had an install-phase 75 s timer, so it never
   -- fired. The first repair moved that timer to world-ready and
   -- logged ARMED/FIRED -- and the run produced ARMED with no FIRED
   -- across five further minutes, so a timer armed at world-ready is
   -- dead too. That is exactly what the project's own negative
   -- experiment 4 already recorded; the ARMED/FIRED pair is what made
   -- the repeat visible instead of silent.
   --
   -- The cell now runs INLINE at world-ready, the only scheduling form
   -- proven to work in this phase. Its entity work happens there.
   --
   -- It is NOT retired, because arm 2 is the positive control for the
   -- live census: it shows a reachable (dense) map really does make
   -- the stock loop reveal, so an `ipairs_items=0` reading is the
   -- defect and not a measurement artefact.
   local fired = false
   local function arm()
      if fired then return end
      fired = true
      log:always('V278CELL RUNNING (inline at world ready)')
      do
      local fails = {}
      local function check(cond, name)
         if not cond then fails[#fails + 1] = name end
      end
      local cit = nil
      local ok, err = pcall(function()
         local AC = radiant.mods.require('stonehearth.components.appeal.appeal_component')
         assert(type(AC) == 'table', 'AppealComponent saknas')
         local dc = debug.getinfo(AC._check_and_reveal_preferences, 'S')
         assert(dc.short_src:find('appeal_component', 1, true)
            and dc.linedefined == 458 and dc.lastlinedefined == 478,
            'kroppsdrift: ' .. tostring(dc.short_src) .. ':' .. tostring(dc.linedefined))

         local pop = stonehearth.population:get_population('player_1')
         cit = pop:create_new_citizen()
         assert(cit, 'ingen medborgare')
         radiant.terrain.place_entity(cit, radiant.terrain.get_point_on_terrain(Point3(30, 0, 30)))
         local ac = cit:get_component('stonehearth:appeal')
         assert(ac, 'appeal-komponent saknas')

         -- Ensure a known preference entry exists for a probe uri.
         local uri = 'stonehearth:decoration:wooden_wall_lantern'
         local prefs = ac._sv.item_preferences
         assert(type(prefs) == 'table', 'item_preferences saknas')
         local pref_value = nil
         for _, v in pairs(prefs) do
            pref_value = v
            break
         end
         if pref_value == nil then
            fails[#fails + 1] = 'inga befintliga preferenser att lana varde av'
            return
         end
         prefs[uri] = pref_value

         local reveals = 0
         local old_reveal = ac._reveal_item_preference
         ac._reveal_item_preference = function(self, u)
            reveals = reveals + 1
            return old_reveal(self, u)
         end

         local fake = { get_uri = function() return uri end }

         -- Arm 1: sparse ID-keyed map (exactly what
         -- _get_surrounding_items returns).
         ac._thought_provoking_item_uri = nil
         ac:_check_and_reveal_preferences({ [9999991] = fake })
         check(reveals == 0 and ac._thought_provoking_item_uri == nil,
            string.format('arm1 sparse: stock ser INGET (reveals=%d thought=%s)',
               reveals, tostring(ac._thought_provoking_item_uri)))

         -- Arm 2: dense array control -- the same loop works.
         ac:_check_and_reveal_preferences({ fake })
         check(reveals == 1, 'arm2 dense: reveal traffas (' .. reveals .. ')')
         check(ac._thought_provoking_item_uri == uri
               or ac._thought_provoking_item_uri == nil,
            'arm2: thought-uri ar proben eller DISLIKE-nil')

         ac._reveal_item_preference = nil   -- back to class body
         prefs[uri] = nil
      end)
      if cit then
         pcall(radiant.entities.destroy_entity, cit)
      end
      if not ok then
         log:always('V278CELL FAIL err=%s', tostring(err))
      else
         log:always('V278CELL %s arms=3%s',
            #fails == 0 and 'PASS' or 'FAIL',
            #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
      end
      end
   end
   radiant.events.listen_once(radiant, 'radiant:new_game', arm)
   radiant.events.listen_once(radiant, 'radiant:game_loaded', arm)
end

return V278
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9a233ba8
