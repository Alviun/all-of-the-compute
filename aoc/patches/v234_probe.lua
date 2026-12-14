--[[
   V-234 load-flush probe (harness only: gate mods.aoc.v234_probe = comma list of recipes,commands,subject; refused
   without mods.aoc.drive_rpc). Measures which remoted state makes the initial streamer flush long: the chosen fields
   are emptied right after the original load hook, before the flush, so the engine's own 'took N ms to flush
   streamer' row shows what they cost. It breaks the UI for those fields and must never run on a save that is saved
   afterwards (cell boots never save).
     recipes   JobInfoController:activate -> _sv.recipe_list = nil (stonehearth job_info_controller.lua:277 copy)
     commands  CommandsComponent:restore -> _sv.commands = {} (rebuilt from json at :20-44)
     subject   SubjectMatterComponent:activate -> _sv.table = {}
     journal   Personality:activate -> _sv._log = {} (a private field: if the flush does not move, private fields are not sent)
   No PATCH row when off, so the expected-installs baseline is untouched.
]]

local V234P = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v234_probe'))
local _installed = false
local _c = { recipes = 0, commands = 0, subject = 0, journal = 0, faults = 0 }
V234P.counters = _c

local TARGETS = {
   recipes = { path = 'stonehearth.services.server.job.job_info_controller', method = 'activate', field = 'recipe_list', value = function() return nil end },
   commands = { path = 'stonehearth.components.commands.commands_component', method = 'restore', field = 'commands', value = function() return {} end },
   subject = { path = 'stonehearth.components.subject_matter.subject_matter_component', method = 'activate', field = 'table', value = function() return {} end },
   -- control for the underscore rule: personality history sits in a private (underscore) field
   journal = { path = 'stonehearth.components.personality.personality_component', method = 'activate', field = '_log', value = function() return {} end },
}

local function _wrap(name, t)
   local cls = radiant.mods.require(t.path)
   assert(type(cls) == 'table', name .. ': class missing')
   local orig = cls[t.method]
   assert(type(orig) == 'function', name .. ': ' .. t.method .. ' missing')
   cls[t.method] = function(self, ...)
      local r = { orig(self, ...) }
      local ok = pcall(function()
         self._sv[t.field] = t.value()
         self.__saved_variables:mark_changed()
      end)
      if ok then _c[name] = _c[name] + 1 else _c.faults = _c.faults + 1 end
      return unpack(r)
   end
end

function V234P.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   local want = radiant.util.get_config('v234_probe', '')
   if type(want) ~= 'string' or want == '' then return end
   if radiant.util.get_config('drive_rpc', false) ~= true then
      log:always('V234PROBE refused (harness only: mods.aoc.drive_rpc is off)')
      return
   end
   local armed = {}
   for name in want:gmatch('[%w_]+') do
      local t = TARGETS[name]
      if t then
         local ok, err = pcall(_wrap, name, t)
         armed[#armed + 1] = name .. (ok and '' or ('!' .. tostring(err)))
      end
   end
   log:always('V234PROBE armed %s', table.concat(armed, ','))
   radiant.events.listen_once(radiant, 'radiant:game_loaded', function()
      log:always('V234PROBE emptied recipes=%d commands=%d subject=%d journal=%d faults=%d', _c.recipes, _c.commands, _c.subject, _c.journal, _c.faults)
   end)
end

return V234P
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c191799e
