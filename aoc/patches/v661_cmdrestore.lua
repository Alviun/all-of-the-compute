--[[
   V-661 A restored base command keeps its saved enable state (gate v661_fix, default on; kill switch
   mods.aoc.v661_fix=false; server; MP runs stock via lib.mp_gate).

   CommandsComponent:restore (commands_component.lua:20-44) saves the old command table, empties it and re-adds the
   entity's base commands from fresh JSON (:22-24). For every saved command it then calls add_command(uri) (:32), which
   returns nil for a command that already exists (:65-70) -- every base command -- so the saved enabled, locked_value,
   previous_value and event_data of base commands are dropped and the JSON default comes back. Carrier (G1093): the
   titan gong's base command summon_titan_from_gong, set disabled by TownCallHandler while a titanstorm is active, is
   enabled again after a load (its tooltip and button; the server's weather guard still refuses a second titan).

   Fix: the restore body line for line, except that a saved command which :22-24 re-added gets its saved enabled,
   locked_value and previous_value on the fresh row, followed by the stock description update. Its event data is
   taken from the save only where the fresh definition has none: 24 stock and ACE command files define event_data,
   and for those the fresh definition stays, as in stock. Dynamic commands, removed commands, the order and the final
   mark are stock. A saved table that is not a plain table of tables runs the original before anything changes.

   A harness fixture carries the saved marker _sv._aoc_v661_cell: its rows are booked apart and never spend the
   bounded `V661 DELIVERED #1`.
]]

local MPGate = require 'lib.mp_gate'

local V661 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v661'))
local _installed = false
local _wrapped = false
local _c = { restores = 0, kept = 0, differ = 0, cell_kept = 0, cell_differ = 0, stock = 0, mp = 0, delivered = 0 }
V661.counters = _c

local CLASS = 'stonehearth.components.commands.commands_component'
local SRC = 'stonehearth/components/commands/commands_component.lua'
local PINS = {
   restore = { SRC, 20, 44, 'a494e55b:952' },
   _add_base_commands = { SRC, 46, 53, 'e064a881:473' },
   add_command = { SRC, 65, 83, 'bec9cfb1:799' },
   set_command_event_data = { SRC, 89, 98, 'cf339965:426' },
   _update_description = { SRC, 170, 178, '38691113:274' },
}

local function _matches(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

local function _plain(old)
   if old == nil then return true end
   if type(old) ~= 'table' then return false end
   for uri, data in pairs(old) do
      if type(uri) ~= 'string' or type(data) ~= 'table' then return false end
   end
   return true
end

local function _book(cell, differs, uri, enabled)
   if cell then
      _c.cell_kept = _c.cell_kept + 1
      if differs then _c.cell_differ = _c.cell_differ + 1 end
      return
   end
   _c.kept = _c.kept + 1
   if not differs then return end
   _c.differ = _c.differ + 1
   if _c.delivered == 0 then
      _c.delivered = 1
      pcall(function()
         log:always('V661 DELIVERED #1 base command %s kept its saved state (enabled=%s) through a load', tostring(uri), tostring(enabled))
      end)
   end
end

function V661._wrap(orig)
   return function(self)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self)
      end
      if not _plain(self._sv.commands) then
         _c.stock = _c.stock + 1
         return orig(self)
      end
      _c.restores = _c.restores + 1
      local cell = self._sv._aoc_v661_cell == true
      -- commands_component.lua:21-43; only a command that :24 re-added is handled differently
      -- validate saved commands and make sure they still exist
      local old_commands = self._sv.commands
      self._sv.commands = {}
      self:_add_base_commands()
      if old_commands then
         for uri, data in pairs(old_commands) do
            -- Patch up command data using newly fetched json. Move over old values.
            local enabled = data.enabled
            local event_data = data.event_data
            local locked_value = data.locked_value
            local previous_value = data.previous_value
            local readded = self._sv.commands[uri]
            if readded then
               local differs = enabled ~= readded.enabled or locked_value ~= nil or previous_value ~= nil
               readded.enabled = enabled
               readded.locked_value = locked_value
               readded.previous_value = previous_value
               self:_update_description(readded)
               -- event data the fresh definition does not define can only have been set at run time
               if event_data ~= nil and readded.event_data == nil then
                  self:set_command_event_data(uri, event_data)
                  differs = true
               end
               _book(cell, differs, uri, enabled)
            else
               local command = self:add_command(uri)
               if command then
                  command.enabled = enabled
                  command.locked_value = locked_value
                  command.previous_value = previous_value
                  self:_update_description(command)
                  self:set_command_event_data(uri, event_data)
               end
            end
         end
         old_commands = nil
      end
      self.__saved_variables:mark_changed()
   end
end

function V661._install(C)
   assert(type(C) == 'table', 'CommandsComponent missing')
   assert(rawget(C, '_aoc_v661') == nil, 'already patched')
   for name, pin in pairs(PINS) do
      local ok, why = _matches(rawget(C, name), pin)
      assert(ok, name .. ' is not the pinned stock body: ' .. tostring(why))
   end
   local orig = rawget(C, 'restore')
   C._aoc_v661 = true
   C.restore = V661._wrap(orig)
end

function V661.state()
   return { installed = _wrapped and 1 or 0, restores = _c.restores, kept = _c.kept, differ = _c.differ,
            cell_kept = _c.cell_kept, cell_differ = _c.cell_differ, stock = _c.stock, mp = _c.mp, delivered = _c.delivered }
end

function V661.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v661_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v661_fix', true) == false then
      log:always('PATCH v661_fix SKIPPED (kill switch mods.aoc.v661_fix=false)')
      return
   end
   local ok, err = pcall(function() V661._install(radiant.mods.require(CLASS)) end)
   _wrapped = ok
   log:always('PATCH v661_fix %s', ok and 'INSTALLED (a re-added base command keeps its saved enable state through a load; MP runs stock)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V661
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c94298dd
