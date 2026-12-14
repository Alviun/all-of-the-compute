--[[
   V-1225 Donation dialog portrait choice (server; MP runs the original body via lib.mp_gate).

   DonationDialogEncounter:start indexes the never-assigned global `portraits` when info.choose_ctx_portrait is a
   table (stock donation_dialog_encounter.lua:60, ACE ace_donation_dialog_encounter.lua:47), so the encounter raises
   before its bulletin is posted. The intended pick is an element of info.choose_ctx_portrait.

   Seam: the live class's start. With ACE, ACE's monkey patch has replaced stock's start on that class. Both known
   bodies are pinned; the matching one is replaced by its exact replica in which only that line reads
   info.choose_ctx_portrait. The rng call (one get_int(1, n)) is unchanged. Any other body is refused.
   Upvalues: rng as both files create it; LootTable and game_master_lib are the modules both files require
   (stonehearth.lib.*), resolved at install through radiant.mods.require, which returns the same tables ACE patches.

   Addendum 2026-12-11 (Hunter, on at 117 of 353 installs): Hunter mixes its own start into the class (an older ACE body
   with a reward list cut at ten rows), with the same `portraits` line. That copy is a listed body (lib/reseat.lua
   RS.BODIES, Hunter 2025-06-18) and has a third replica here, Hunter's body with only that line changed; its upvalue
   AceDonationDialogEncounter is the module Hunter's file requires (ACE's patch table; Hunter's file does not load
   without ACE). It is used when the slot holds Hunter's copy at install, and when Hunter mixes it in after this
   install (lib/reseat.lua RS.over). mods.aoc.reseat_fix=false refuses the copy as before.
]]

local MPGate = require 'lib.mp_gate'
local TIG = require 'patches.thought_icon_guard'
local RS = require 'lib.reseat'

local C = {}
local rng = _radiant.math.get_default_rng()
local LootTable, game_master_lib, AceDonationDialogEncounter

C.CLASS = 'stonehearth.services.server.game_master.controllers.encounters.donation_dialog_encounter'
C.PINS = {
   ace = { 'stonehearth_ace/monkey_patches/ace_donation_dialog_encounter.lua', 8, 90, '2c6cad6c:3751' },
   stock = { 'stonehearth/services/server/game_master/controllers/encounters/donation_dialog_encounter.lua', 26, 103, 'e4482c81:3221' },
}
C.shape = nil

-- Replica of stock DonationDialogEncounter:start (donation_dialog_encounter.lua:26-103); only the portrait line differs.
function C._make_stock(orig)
   return function(self, ctx, info)
      if MPGate.latched() then return orig(self, ctx, info) end
      self._sv.player_id = ctx.player_id
      self._sv.ctx = ctx

      game_master_lib.compile_bulletin_nodes(info.nodes, ctx)
      self._sv._i18n_data = info.i18n_data

      --Get the drop items
      local reward_items = {}
      if info.loot_table then
         self._sv.items = LootTable(info.loot_table)
                           :roll_loot()
         for uri, quantity in pairs(self._sv.items) do
            local display_name = nil
            local catalog_data = stonehearth.catalog:get_catalog_data(uri)
            if catalog_data then
               display_name = catalog_data.display_name
            end
            table.insert(reward_items, {count = quantity, display_name = display_name })
         end
      else
         self._sv.items = {}
      end

      --If gold amount was specified in the json or from a previous encounter, add that as well
      local gold = info.donation_gold or ctx.donation_gold
      if gold then
         self._sv.gold = gold
         table.insert(reward_items, {count = gold, display_name = 'i18n(stonehearth:entities.loot.gold.label)'})
      end

      if info.choose_ctx_portrait then
         local chosen_portrait = nil
         if type(info.choose_ctx_portrait) == 'table' then
            chosen_portrait = info.choose_ctx_portrait[rng:get_int(1, #info.choose_ctx_portrait)]
         end
         ctx.dialog_tree_ctx_portrait = chosen_portrait
      end

      if info.use_ctx_portrait and ctx.dialog_tree_ctx_portrait then
         local ctx_portrait = ctx.dialog_tree_ctx_portrait
         for _, node in pairs(info.nodes) do
            if node.bulletin.portrait then --only sub it in if there's a portrait defined
               node.bulletin.portrait = ctx_portrait
            end
         end
      end


      --Compose the bulletin
      local bulletin_data = info.nodes.simple_message.bulletin
      bulletin_data.demands = reward_items

      self._sv.bulletin = stonehearth.bulletin_board:post_bulletin(self._sv.player_id)
                                          :set_ui_view('StonehearthDialogTreeBulletinDialog')
                                          :set_callback_instance(self)
                                          :set_type('quest')
                                          :set_sticky(false)
                                          :set_keep_open(false)
                                          :set_close_on_handle(true)

      --TODO: on Tuesday, test this!
      if(info.expiration_timeout) then
         self._sv.bulletin:set_active_duration(info.expiration_timeout)
      end

      if self._sv._i18n_data then
         for i18n_var_name, i18n_var_path in pairs(self._sv._i18n_data) do
            local i18n_var = ctx:get(i18n_var_path)
            if i18n_var then
               self._sv.bulletin:add_i18n_data(i18n_var_name, i18n_var)
            end
         end
      end

      self._sv.bulletin:set_data(bulletin_data)
      self.__saved_variables:mark_changed()
   end
end

-- Replica of AceDonationDialogEncounter:start (ace_donation_dialog_encounter.lua:8-90); only the portrait line differs.
function C._make_ace(orig)
   return function(self, ctx, info)
      if MPGate.latched() then return orig(self, ctx, info) end
      self._sv.player_id = ctx.player_id
      self._sv.ctx = ctx

      game_master_lib.compile_bulletin_nodes(info.nodes, ctx)
      self._sv._i18n_data = info.i18n_data

      --Get the drop items
      local reward_items = {}
      if info.loot_table then
         self._sv.items = LootTable(info.loot_table)
                           :roll_loot()
         for uri, detail in pairs(self._sv.items) do
            local display_name = nil
            local catalog_data = stonehearth.catalog:get_catalog_data(uri)
            if catalog_data then
               display_name = catalog_data.display_name
            end

            local count = 0
            for quality, quantity in pairs(detail) do
               count = count + quantity
            end
            table.insert(reward_items, {count = count, display_name = display_name })
         end
      else
         self._sv.items = {}
      end

      --If gold amount was specified in the json or from a previous encounter, add that as well
      local gold = info.donation_gold or ctx.donation_gold
      if gold then
         self._sv.gold = gold
         table.insert(reward_items, {count = gold, display_name = 'i18n(stonehearth:entities.loot.gold.label)'})
      end

      if info.choose_ctx_portrait then
         local chosen_portrait = nil
         if type(info.choose_ctx_portrait) == 'table' then
            chosen_portrait = info.choose_ctx_portrait[rng:get_int(1, #info.choose_ctx_portrait)]
         end
         ctx.dialog_tree_ctx_portrait = chosen_portrait
      end

      if info.use_ctx_portrait and ctx.dialog_tree_ctx_portrait then
         local ctx_portrait = ctx.dialog_tree_ctx_portrait
         for _, node in pairs(info.nodes) do
            if node.bulletin.portrait then --only sub it in if there's a portrait defined
               node.bulletin.portrait = ctx_portrait
            end
         end
      end


      --Compose the bulletin
      local bulletin_data = info.nodes.simple_message.bulletin
      bulletin_data.demands = reward_items

      self._sv.bulletin = stonehearth.bulletin_board:post_bulletin(self._sv.player_id)
                                          :set_ui_view('StonehearthDialogTreeBulletinDialog')
                                          :set_callback_instance(self)
                                          :set_type(info.bulletin_type or 'quest')
                                          :set_sticky(true)
                                          :set_keep_open(false)
                                          :set_close_on_handle(true)

      if(info.expiration_timeout) then
         self._sv.bulletin:set_active_duration(info.expiration_timeout)
         self._active_duration_listener = radiant.events.listen_once(self._sv.bulletin, 'stonehearth:bulletin:on_remove_bulletin_timer', self, self._destroy_bulletin)
      end

      if self._sv._i18n_data then
         for i18n_var_name, i18n_var_path in pairs(self._sv._i18n_data) do
            local i18n_var = ctx:get(i18n_var_path)
            if i18n_var then
               self._sv.bulletin:add_i18n_data(i18n_var_name, i18n_var)
            end
         end
      end

      self._sv.bulletin:set_data(bulletin_data)
      self.__saved_variables:mark_changed()
   end
end

-- Replica of HunterDonationDialogEncounter:start (hunter_donation_dialog_encounter.lua:7-127, Hunter 2025-06-18);
-- only the portrait line differs.
function C._make_hunter(orig)
   return function(self, ctx, info)
      if MPGate.latched() then return orig(self, ctx, info) end
      self._sv.player_id = ctx.player_id
      self._sv.ctx = ctx

      game_master_lib.compile_bulletin_nodes(info.nodes, ctx)
      self._sv._i18n_data = info.i18n_data

      --Get the drop items
      local reward_items = {}
      if AceDonationDialogEncounter then
         if info.loot_table then
            self._sv.items = LootTable(info.loot_table)
                              :roll_loot()

            local large_loot = nil
            if radiant.size(self._sv.items) > 11 then
               large_loot = true
            end

            for uri, detail in pairs(self._sv.items) do
               if large_loot and radiant.size(reward_items) == 10 then
                  table.insert(reward_items, {count = nil, display_name = 'i18n(hunter:data.gm.campaigns.hunting.weekly_hunt.common.large_reward)' })
                  break
               end

               local display_name = nil
               local catalog_data = stonehearth.catalog:get_catalog_data(uri)
               if catalog_data then
                  display_name = catalog_data.display_name
               end

               local count = 0
               for quality, quantity in pairs(detail) do
                  count = count + quantity
               end
               table.insert(reward_items, {count = count, display_name = display_name })
            end
         else
            self._sv.items = {}
         end
      else
         if info.loot_table then
            self._sv.items = LootTable(info.loot_table)
                              :roll_loot()

            local large_loot = nil
            if radiant.size(self._sv.items) > 11 then
               large_loot = true
            end

            for uri, quantity in pairs(self._sv.items) do
               if large_loot and radiant.size(reward_items) == 10 then
                  table.insert(reward_items, {count = nil, display_name = 'i18n(hunter:data.gm.campaigns.hunting.weekly_hunt.common.large_reward)' })
                  break
               end
               local display_name = nil
               local catalog_data = stonehearth.catalog:get_catalog_data(uri)
               if catalog_data then
                  display_name = catalog_data.display_name
               end
               table.insert(reward_items, {count = quantity, display_name = display_name })
            end
         else
            self._sv.items = {}
         end
      end

      --If gold amount was specified in the json or from a previous encounter, add that as well
      local gold = info.donation_gold or ctx.donation_gold
      if gold then
         self._sv.gold = gold
         table.insert(reward_items, {count = gold, display_name = 'i18n(stonehearth:entities.loot.gold.label)'})
      end

      if info.choose_ctx_portrait then
         local chosen_portrait = nil
         if type(info.choose_ctx_portrait) == 'table' then
            chosen_portrait = info.choose_ctx_portrait[rng:get_int(1, #info.choose_ctx_portrait)]
         end
         ctx.dialog_tree_ctx_portrait = chosen_portrait
      end

      if info.use_ctx_portrait and ctx.dialog_tree_ctx_portrait then
         local ctx_portrait = ctx.dialog_tree_ctx_portrait
         for _, node in pairs(info.nodes) do
            if node.bulletin.portrait then --only sub it in if there's a portrait defined
               node.bulletin.portrait = ctx_portrait
            end
         end
      end


      --Compose the bulletin
      local bulletin_data = info.nodes.simple_message.bulletin
      bulletin_data.demands = reward_items

      self._sv.bulletin = stonehearth.bulletin_board:post_bulletin(self._sv.player_id)
                                          :set_ui_view('StonehearthDialogTreeBulletinDialog')
                                          :set_callback_instance(self)
                                          :set_type('quest')
                                          :set_sticky(false)
                                          :set_keep_open(false)
                                          :set_close_on_handle(true)

      --TODO: on Tuesday, test this!
      if(info.expiration_timeout) then
         self._sv.bulletin:set_active_duration(info.expiration_timeout)
      end

      if self._sv._i18n_data then
         for i18n_var_name, i18n_var_path in pairs(self._sv._i18n_data) do
            local i18n_var = ctx:get(i18n_var_path)
            if i18n_var then
               self._sv.bulletin:add_i18n_data(i18n_var_name, i18n_var)
            end
         end
      end

      self._sv.bulletin:set_data(bulletin_data)
      self.__saved_variables:mark_changed()
   end
end

-- Hunter's listed copy of start, or nil (none, another body, or mods.aoc.reseat_fix=false)
local function _hunter_copy(fn)
   local copy = RS.known_copy(fn)
   if copy and copy.mod == 'hunter' then return copy end
   return nil
end

-- Hunter's replica over its listed copy; raises for any other function (lib/reseat.lua RS.over then reports the slot)
function C._wrap_hunter(fn)
   assert(_hunter_copy(fn), 'start is not Hunter\'s listed copy')
   C.orig = fn
   C.shape = 'hunter'
   return C._make_hunter(fn)
end

-- Replaces cls.start with the replica of whichever pinned or listed body it holds; returns 'ace', 'stock' or 'hunter'.
-- Raises otherwise, leaving the class untouched. log_fn (optional) takes the row written when Hunter's copy arrives
-- after this install and gets the replica again.
function C.install(cls, log_fn)
   assert(type(cls) == 'table', 'DonationDialogEncounter missing')
   assert(rawget(cls, '_aoc_v1225') == nil, 'already patched')
   local orig = rawget(cls, 'start')
   local shape, why = nil, {}
   for name, pin in pairs(C.PINS) do
      local ok, w = TIG._matches(orig, pin)
      if ok then shape = name else why[#why + 1] = tostring(w) end
   end
   if not shape and _hunter_copy(orig) then shape = 'hunter' end
   assert(shape, 'start is not a pinned body: ' .. table.concat(why, '; '))
   local lt = radiant.mods.require('stonehearth.lib.loot_table.loot_table')
   local gml = radiant.mods.require('stonehearth.lib.game_master.game_master_lib')
   assert(lt ~= nil, 'loot_table missing')
   assert(type(gml) == 'table' and type(gml.compile_bulletin_nodes) == 'function', 'game_master_lib missing')
   LootTable, game_master_lib = lt, gml
   -- the module Hunter's file requires for its branch (ACE's patch table; absent without ACE)
   local okA, ace = pcall(function() return radiant.mods.require('stonehearth_ace.monkey_patches.ace_donation_dialog_encounter') end)
   AceDonationDialogEncounter = okA and ace or nil
   C.orig = orig
   if shape == 'hunter' then
      cls.start = C._make_hunter(orig)
   else
      cls.start = (shape == 'ace' and C._make_ace or C._make_stock)(orig)
   end
   cls._aoc_v1225 = true
   C.shape = shape
   -- Hunter mixing its copy in after this install gets the Hunter replica, once
   RS.over('v1225_fix', cls, 'start', C._wrap_hunter, cls.start, log_fn)
   return shape
end

return C
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a83c5deb
