--[[
   V-862 quiet_flies cell on demand (route aoc:drive_v862 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only). Real rotten food on real terrain, the real effect_list and the installed module:
     setup     places a rotten jerky and a rotten basket next to the landing location; records the effect names their
               effect lists carry (the form the module must match)
     on        the module's set(true); names afterwards (fix: the quiet copy instead of the stock effect)
     save      fires radiant:save the way the native save routine does (synchronously, before serializing); names
               inside the event's aftermath (stock) and after the next game loop (quiet again, read by `state`)
     state     the names now
     off       set(false); names (stock)
     cleanup   destroys the placed items and leaves the module at the player's option
   A control leg runs with v862_fix=false: the module is not installed, so `on` reports installed_n=0 and the stock
   effect stays.
]]

local CELL = {}
local Point3 = _radiant.csg.Point3
local ITEMS = { 'stonehearth:food:rotten:jerky', 'stonehearth:food:rotten:basket' }
local fx = nil

local function _names(e)
   local out = {}
   local el = e and e:is_valid() and e:get_component('effect_list')
   if el then
      for _, eff in el:each_effect() do out[#out + 1] = tostring(eff:get_name()) end
   end
   return table.concat(out, ',')
end

local function _all()
   local out = {}
   for i, e in ipairs(fx.items) do out['item' .. i] = _names(e) end
   return out
end

-- a plain require inside a closure, not a tail call: env.lua resolves the owning mod from this frame
local function _module()
   local ok, M = pcall(function()
      local m = require('patches.v862_quietflies')
      return m
   end)
   return ok and M or nil
end

function CELL.setup()
   assert(not fx, 'already set up')
   fx = { items = {} }
   local o = stonehearth.town:get_town('player_1'):get_landing_location()
   for i, uri in ipairs(ITEMS) do
      local e = radiant.entities.create_entity(uri, { owner = 'player_1' })
      local p = radiant.terrain.get_point_on_terrain(Point3(o.x + 3 + i, o.y, o.z + 3))
      radiant.terrain.place_entity(e, p)
      fx.items[i] = e
   end
   local out = _all()
   out.count = #fx.items
   return out
end

-- the module polls the player's option every 10 s; while the cell runs that read answers "on", so a poll cannot undo
-- the cell's switch between two arms
function CELL.on()
   local M = _module()
   local out = { installed_n = (M and M.counters and M.counters.polls > 0) and 1 or 0 }
   if M and out.installed_n == 1 then
      fx.option0 = fx.option0 or M._deps.option
      M._deps.option = function() return true end
      M.set(true)
   end
   for k, v in pairs(_all()) do out[k] = v end
   return out
end

function CELL.save()
   radiant.events.trigger(radiant, 'radiant:save')
   return _all()
end

function CELL.state() return _all() end

local function _restore_option(M)
   if M and fx and fx.option0 then
      M._deps.option = fx.option0
      fx.option0 = nil
   end
end

function CELL.off()
   local M = _module()
   if M and M.counters and M.counters.polls > 0 then
      _restore_option(M)
      M.set(false)
   end
   return _all()
end

function CELL.cleanup()
   if not fx then return { cleaned = 0 } end
   local M = _module()
   _restore_option(M)
   for _, e in ipairs(fx.items) do pcall(radiant.entities.destroy_entity, e) end
   fx = nil
   if M and M.poll then pcall(M.poll) end
   return { cleaned = 1 }
end

-- V-924 save/load leg (tools\cells\lib\v924sl_*.ps1), the player's option on through the real config (quiet_flies=true):
--   sl_setup  places the two rotten items for good (no fx state, they go into the save) and returns their ids and names
--   sl_names  after the load: the names on those ids and the module's counters
function CELL.sl_setup()
   local o = stonehearth.town:get_town('player_1'):get_landing_location()
   local out = { ids = {}, names = {} }
   for i, uri in ipairs(ITEMS) do
      local e = radiant.entities.create_entity(uri, { owner = 'player_1' })
      local p = radiant.terrain.get_point_on_terrain(Point3(o.x + 3 + i, o.y, o.z + 5))
      radiant.terrain.place_entity(e, p)
      out.ids[i] = e:get_id()
   end
   return out
end

function CELL.sl_names(arg)
   local out = { names = {}, valid = 0 }
   for i, id in ipairs(arg and arg.ids or {}) do
      local e = radiant.entities.get_entity(id)
      if e and e:is_valid() then out.valid = out.valid + 1 end
      out.names[i] = _names(e)
   end
   local M = _module()
   local c = M and M.counters or {}
   out.on = (M and M.counters and M.counters.polls > 0) and 1 or 0
   out.post_load_scans, out.to_quiet, out.scans = c.post_load_scans or 0, c.to_quiet or 0, c.scans or 0
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v862_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file d237bebd
