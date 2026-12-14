--[[
   V-312 mechanism harness (gate v312_cell, default OFF; NO fix -- the
   invalidator design is Codex's open decision per the Verified
   designgrans: TTL/topology alone is not lossless). The cell drives
   the REAL FindPathToReachableEntity class
   (find_path_to_reachable_entity.lua:20-112) with a seamed pathfinder
   and proves the mechanism mechanically:
     - exhaustion runs the full cleanup chain and rejects;
     - an IMMEDIATE same-pair restart is allowed with no backoff, no
       failed-target generation and no invalidator -- a second native
       search starts although nothing changed (the defect);
     - success protects the argument and publishes exactly one path;
     - destination destroy and stop_thinking both clean up completely.
   When Codex lands an invalidator design, its fix arms slot in here
   against the same seams.
]]

local V312 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v312'))
local _installed = false

local function _run_cell()
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   local FPRE = radiant.mods.require('stonehearth.ai.actions.find_path_to_reachable_entity')
   assert(type(FPRE) == 'table', 'FindPathToReachableEntity saknas')
   local d = debug.getinfo(FPRE.start_thinking, 'S')
   assert(d.short_src:find('find_path_to_reachable_entity', 1, true),
      'start_thinking flyttad: ' .. tostring(d.short_src))

   -- Real destination entity (exists() + pre_destroy must be real).
   local dest = radiant.entities.create_entity('stonehearth:resources:wood:oak_log')

   local pf = { created = 0, destroyed = 0 }
   local mk_entity = function()
      return {
         add_component = function(_, name)
            assert(name == 'stonehearth:pathfinder')
            return {
               find_path_to_entity = function(_, loc, dst, on_success, on_exhausted, flag)
                  pf.created = pf.created + 1
                  pf.on_success = on_success
                  pf.on_exhausted = on_exhausted
                  return { destroy = function() pf.destroyed = pf.destroyed + 1 end }
               end,
            }
         end,
      }
   end
   local function mk_ai()
      return {
         CURRENT = { location = { x = 1 } },
         rejects = 0, outputs = 0, protected = 0, unprotected = 0,
         unprotect_argument = function(self2) self2.unprotected = self2.unprotected + 1 end,
         protect_argument = function(self2) self2.protected = self2.protected + 1 end,
         reject = function(self2) self2.rejects = self2.rejects + 1 end,
         set_think_output = function(self2) self2.outputs = self2.outputs + 1 end,
      }
   end

   local ok, err = pcall(function()
      -- Arm 1: exhaustion -> full cleanup + reject.
      local ai1 = mk_ai()
      local inst = setmetatable({}, { __index = FPRE })
      inst:start_thinking(ai1, mk_entity(), { destination = dest })
      check(pf.created == 1, 'arm1: native sokning startad')
      pf.on_exhausted()
      check(pf.destroyed == 1 and inst._pathfinder == nil
         and inst._destination == nil and ai1.rejects == 1,
         'arm1b: exhaustion stadar helt och rejectar')

      -- Arm 2 (the defect): an IMMEDIATE same-pair restart is allowed
      -- -- a second native search starts with no invalidator, no
      -- backoff, no failed-target state anywhere on the instance.
      inst:stop_thinking(ai1, nil, nil)
      inst:start_thinking(ai1, mk_entity(), { destination = dest })
      check(pf.created == 2, 'arm2: omedelbar same-pair-retry startar ny native sokning (defekten)')
      local has_block = false
      for k in pairs(inst) do
         if tostring(k):find('fail') or tostring(k):find('block') then
            has_block = true
         end
      end
      check(has_block == false, 'arm2b: ingen failed-target-state existerar (ingen invalidator)')

      -- Arm 3: success -> protect + exactly one think output + cleanup.
      local fake_path = { get_start_point = function() return 'p' end }
      pf.on_success(fake_path)
      check(ai1.protected == 1 and ai1.outputs == 1 and inst._pathfinder == nil,
         'arm3: success skyddar argumentet och publicerar exakt en path')

      -- Arm 4: stop_thinking mid-search cleans up without reject.
      local ai4 = mk_ai()
      local inst4 = setmetatable({}, { __index = FPRE })
      inst4:start_thinking(ai4, mk_entity(), { destination = dest })
      local d0 = pf.destroyed
      inst4:stop_thinking(ai4, nil, nil)
      check(pf.destroyed == d0 + 1 and inst4._destination == nil
         and ai4.rejects == 0,
         'arm4: stop_thinking stadar utan reject')

      -- Arm 5: destination destroy mid-search -> cleanup + reject.
      local ai5 = mk_ai()
      local inst5 = setmetatable({}, { __index = FPRE })
      local dest5 = radiant.entities.create_entity('stonehearth:resources:wood:oak_log')
      inst5:start_thinking(ai5, mk_entity(), { destination = dest5 })
      radiant.entities.destroy_entity(dest5)
      check(inst5._destination == nil and ai5.rejects == 1,
         'arm5: destination-destroy stadar + rejectar')
   end)
   pcall(function() radiant.entities.destroy_entity(dest) end)
   if not ok then
      log:always('V312CELL FAIL err=%s', tostring(err))
      return
   end
   log:always('V312CELL %s arms=5 (mekanismen bevisad; fixarmar vantar Codex invalidatordesign)%s',
      #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V312.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v312_cell', false) ~= true then
      return
   end
   radiant.set_realtime_timer('sperf v312 cell', 50000, function()
      local okc, errc = pcall(_run_cell)
      if not okc then
         log:always('V312CELL FAIL err=%s', tostring(errc))
      end
   end)
end

return V312
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e1284518
