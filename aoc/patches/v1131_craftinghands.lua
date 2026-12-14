--[[
   V-1131 A crafter that reaches its workshop with something in its hands puts it down before the ingredients go on the
   bench (gate v1131_fix, default on; kill switch mods.aoc.v1131_fix=false; server, MPGate first; ACE only).

   From the voluntary diagnostics, 0.96.9 only (2 of 21 installs within ten hours, none in 206 sessions of 0.96.8):
   "v595_dropcap.lua:162: assertion failed!" and "ace_produce_crafted_items.lua:41: assertion failed!", always as a
   pair. Both are the shipped `assert(not radiant.entities.is_carrying(entity))` (ace_drop_crafting_ingredients.lua:71,
   whose replica V-595 runs, and ace_produce_crafted_items.lua:41). The chain that leads there, ACE's
   work_at_workshop_action.lua:66-80, empties the backpack and walks to the workshop; nothing in it empties the hands
   (collect_ingredient.lua:72 does, but it does not run when the ingredients are already in the crafting pack). Stock
   relies on the idle drop having emptied them. V-1108 (new in 0.96.9) holds that idle drop while a builder still has a
   place for the fixture it carries, so a crafter that also builds can start crafting with the fixture in its hands.
   The shipped body has by then taken the first ingredient off the crafter's list (:67), so the error also loses an
   ingredient, and the second assertion follows when the outputs are picked up.

   Fix: an outermost pass-through on the live DropCraftingIngredients.run. When the crafter carries anything as the run
   starts, the stock activity stonehearth:drop_carrying_now runs first (the remedy collect_ingredient.lua:72 uses), then
   the body below runs unchanged. Whatever was carried is put on the ground in front of the crafter, as the idle drop
   would have done; a held V-1108 fixture gives up its claim. The guard is not limited to V-1108's fixture: with the
   hands full the shipped body can only raise the assertion. Nothing is saved.
   MP, or a run that is neither ACE's pinned body nor V-595's wrapper over it: ACE unchanged.
]]

local MPGate = require 'lib.mp_gate'

local V1131 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1131'))
local _installed = false
local _c = { runs = 0, freed = 0, freed_held = 0, still_carrying = 0, mp = 0, delivered = 0, cell_freed = 0 }
V1131.counters = _c
V1131._cell_active = false
V1131.over = nil

local DROP_NOW = 'stonehearth:drop_carrying_now'

-- V-1108's claim on the carried fixture ends here: the builder no longer has it
local function _release_claim(entity, carried)
   local V1108 = require 'patches.v1108_furnish'
   local id = entity:get_id()
   local c = type(V1108) == 'table' and type(V1108._claim) == 'table' and V1108._claim[id] or nil
   if c and not c.running and c.item_id == carried:get_id() then
      V1108._claim[id] = nil
      return true
   end
   return false
end

function V1131._wrap(old)
   return function(self, ai, entity, args)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return old(self, ai, entity, args)
      end
      _c.runs = _c.runs + 1
      local carried = nil
      pcall(function() carried = radiant.entities.get_carrying(entity) end)
      if carried ~= nil then
         local held, name = false, '?'
         pcall(function()
            name = tostring(carried)
            held = _release_claim(entity, carried)
         end)
         -- not under pcall: the activity yields, and an interrupt during it unwinds like any other
         ai:execute(DROP_NOW)
         local left = nil
         pcall(function() left = radiant.entities.get_carrying(entity) end)
         if left ~= nil then
            _c.still_carrying = _c.still_carrying + 1
         elseif V1131._cell_active then
            _c.cell_freed = _c.cell_freed + 1
         else
            _c.freed = _c.freed + 1
            if held then _c.freed_held = _c.freed_held + 1 end
            if _c.delivered == 0 then
               _c.delivered = 1
               pcall(function()
                  log:always('V1131 DELIVERED #1 %s put down %s before placing crafting ingredients (held building fixture: %s; the shipped body raised "assertion failed" and lost an ingredient)', tostring(entity), name, tostring(held))
               end)
            end
         end
      end
      return old(self, ai, entity, args)
   end
end

-- the run this guard may sit on: V-595's wrapper over ACE's body, or ACE's body itself (V-595 switched off)
function V1131._shape(C, fn)
   local V595 = require 'patches.v595_dropcap'
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower()
   if rawget(C, '_aoc_v595') == true and src:sub(-#'patches/v595_dropcap.lua') == 'patches/v595_dropcap.lua' then
      return 'v595'
   end
   local p = V595.PINS.ace_run
   if src:sub(-#p[1]) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3] and V595.body_hash(fn) == p[4] then
      return 'ace'
   end
   return nil, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
end

local function _install()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
   local C = radiant.mods.require('stonehearth.ai.actions.drop_crafting_ingredients')
   assert(type(C) == 'table' and C.does == 'stonehearth:drop_crafting_ingredients', 'DropCraftingIngredients missing')
   assert(rawget(C, '_aoc_v1131') == nil, 'already patched')
   local old = rawget(C, 'run')
   assert(type(old) == 'function', 'run missing')
   local shape, where = V1131._shape(C, old)
   assert(shape, 'run is not ACE or V-595 over ACE: ' .. tostring(where))
   local D = radiant.mods.require('stonehearth.ai.actions.drop_carrying_now_action')
   assert(type(D) == 'table' and D.does == DROP_NOW, 'drop_carrying_now missing')
   V1131.over = shape
   rawset(C, '_aoc_v1131', true)
   rawset(C, 'run', V1131._wrap(old))
end

function V1131.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1131_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1131_fix', true) == false then
      log:always('PATCH v1131_fix SKIPPED (kill switch mods.aoc.v1131_fix=false)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v1131_fix SKIPPED (ACE not present)')
      return
   end
   local ok, err = pcall(_install)
   if ok then pcall(function() require('lib.perf_counters').register('v1131', _c) end) end
   log:always('PATCH v1131_fix %s', ok and ('INSTALLED (a crafter that reaches its workshop with something in its hands puts it down first; over ' .. tostring(V1131.over) .. '; MP keeps ACE)')
      or ('SKIPPED err=' .. tostring(err)))
end

return V1131
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f5caf195
