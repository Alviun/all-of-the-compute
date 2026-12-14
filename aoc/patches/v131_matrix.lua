--[[
   V131MATRIX (gate v131_matrix, default OFF): the Roadmap fixture for
   V-131 -- a synthetic upgrade pack driven through the REAL
   FindEquipmentUpgrade think body (stonehearth.ai.actions.
   upgrade_equipment.find_equipment_upgrade_action, requirable class;
   ACE's monkey patch composes on top and is left untouched).

   Legs:
     1. Disposable citizen promoted to footman; three iconic wooden
        swords placed on open ground -> the equipment tracker carries
        them as upgrade candidates.
     2. Drive start_thinking with a recording fake ai: require _ready,
        exactly ONE set_think_output, and the chosen item equal to the
        parity pick (own iteration of the same tracker with the same
        predicate order -- the eventindex-shadow: an index would choose
        the same item).
     3. Repeated wakes (_on_job_changed x3): no extra outputs, scans
        counted (the fullscan carrier made visible per wake).
     4. stop_thinking -> every listener destroyed (fields nil).
     5. Cleanup destroys the synthetic entities.
]]

local V131M = {}
local Point3 = _radiant.csg.Point3

local _installed = false

function V131M.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v131m'))
   if radiant.util.get_config('v131_matrix', false) ~= true then
      return
   end

   radiant.set_realtime_timer('sperf v131 matrix', 80000, function()
      local fails = {}
      local function check(cond, name)
         if not cond then fails[#fails + 1] = name end
      end
      local ok, err = pcall(function()
         local FEU = radiant.mods.require('stonehearth.ai.actions.upgrade_equipment.find_equipment_upgrade_action')
         assert(type(FEU) == 'table', 'FindEquipmentUpgrade saknas')
         assert(type(FEU.start_thinking) == 'function'
            and type(FEU._check_all_tracker_equipment) == 'function'
            and type(FEU._check_equipment_piece) == 'function',
            'kroppsdrift i FindEquipmentUpgrade')

         local g = radiant.terrain.get_point_on_terrain(Point3(26, 0, 26))

         -- Disposable footman.
         local pop = stonehearth.population:get_population('player_1')
         local cit = pop:create_new_citizen()
         assert(cit, 'ingen medborgare')
         radiant.terrain.place_entity(cit, g)
         cit:add_component('stonehearth:job'):promote_to('stonehearth:jobs:footman')
         -- Run-1/2 lesson: starting gear blocks upgrades. Run-4 lesson:
         -- promote may equip gear asynchronously, so the strip moved to
         -- step 2 (a 4 s later timer) to run after injection settles.
         -- Run-5/6 lesson: ACE weapons carry NO equipment_piece.roles
         -- (verified: wooden_sword json + ace mainhand mixin), so
         -- suitable_for_roles(:95) is false for every weapon and the
         -- role gate can only pass for role-tagged gear. The padded
         -- vest carries roles=["footman_job"], which the citizen's
         -- live role list includes. Job-equipment scan first, vest as
         -- the verified fallback.
         -- Run-7 lesson: the job-equipment scan picked the roles-less
         -- wooden sword right back. The vest is the verified probe --
         -- roles=["footman_job"] matches the live role list exactly.
         local probe_uri = 'stonehearth:armor:cloth_padded_vest'
         log:always('V131PROBE uri=%s', probe_uri)

         -- Synthetic pack: three swords whose iconic forms land in the
         -- equipment tracker. Run-3 lesson (outputs=0): ground placement
         -- alone never enters the player inventory -- the tracker only
         -- sees items registered via Inventory:add_item (:551-555
         -- resolves the in-world form itself).
         local inv = stonehearth.inventory:get_inventory('player_1')
         assert(inv, 'player_1-inventory saknas')
         local swords = {}
         for i = 1, 3 do
            local root = radiant.entities.create_entity(probe_uri, { owner = 'player_1' })
            local iconic = root:get_component('stonehearth:entity_forms')
               and root:get_component('stonehearth:entity_forms'):get_iconic_entity()
            local placed = iconic or root
            radiant.entities.set_player_id(placed, 'player_1')
            radiant.terrain.place_entity(placed, g + Point3(i + 1, 0, 1))
            inv:add_item(placed)
            swords[#swords + 1] = { root = root, placed = placed }
         end

         -- Step 2: strip, diagnose and drive after equipment injection
         -- has settled.
         radiant.set_realtime_timer('sperf v131 matrix step2', 4000, function()
         local ok2, err2 = pcall(function()
         pcall(function()
            local eq = cit:get_component('stonehearth:equipment')
            local items = eq:get_all_items()
            local uris = {}
            for _, it in pairs(items or {}) do
               local u = it:get_uri()
               if u then uris[#uris + 1] = u end
            end
            for _, u in ipairs(uris) do
               local old = eq:unequip_item(u)
               if old then
                  pcall(radiant.entities.destroy_entity, old)
               end
            end
         end)

         -- Diagnosis line: what does the tracker actually hold, and how
         -- far does the first sword get through the vanilla gate chain
         -- (_check_equipment_piece :54-82)?
         pcall(function()
            local tracker = inv:add_item_tracker('stonehearth:equipment_tracker')
            local n = 0
            local first = nil
            for id, piece in tracker:get_tracking_data():each() do
               n = n + 1
               if first == nil then first = piece end
            end
            local pip = first and first:get_component('stonehearth:iconic_form')
            local eqp = pip and pip:get_root_entity():get_component('stonehearth:equipment_piece')
            local lease = first and stonehearth.ai:can_acquire_ai_lease(first, cit) or false
            local upg = eqp and eqp:is_upgrade_for(cit) or false
            log:always('V131DIAG tracker_n=%d iconic=%s eqpiece=%s lease=%s upgrade=%s',
               n, tostring(pip ~= nil), tostring(eqp ~= nil),
               tostring(lease), tostring(upg))
            -- Gate-level breakdown of ACE is_upgrade_for
            -- (ace_equipment_piece_component.lua:12-52) plus what the
            -- citizen still has equipped after the strip.
            if eqp then
               local job = cit:get_component('stonehearth:job')
               local slot = eqp:get_slot()
               local suitable = job and eqp:suitable_for_roles(job:get_roles()) or false
               local lvl_ok = job and (eqp:get_required_job_level(job:get_job_uri()) <= job:get_current_job_level())
               local this_value = job and eqp:get_value(job)
               local eq = cit:get_component('stonehearth:equipment')
               local left = {}
               for _, it in pairs(eq:get_all_items() or {}) do
                  left[#left + 1] = tostring(it:get_uri())
               end
               local in_slot = slot and eq:get_item_in_slot(slot)
               local cur_value = in_slot and in_slot:is_valid()
                  and in_slot:get_component('stonehearth:equipment_piece'):get_value(job)
               local roles = {}
               for r in pairs(job and job:get_roles() or {}) do
                  roles[#roles + 1] = tostring(r)
               end
               log:always('V131DIAG2 slot=%s suitable=%s lvl_ok=%s value=%s in_slot=%s cur_value=%s equipped_left=%d [%s] roles=[%s]',
                  tostring(slot), tostring(suitable), tostring(lvl_ok),
                  tostring(this_value),
                  tostring(in_slot and in_slot:get_uri() or nil), tostring(cur_value),
                  #left, table.concat(left, ' '), table.concat(roles, ' '))
            end
         end)

         -- Give the tracker a moment is not possible synchronously;
         -- inventory add hooks run on placement, so proceed directly.
         local outputs = {}
         local scans = 0
         local old_check_all = FEU._check_all_tracker_equipment
         FEU._check_all_tracker_equipment = function(self, ...)
            scans = scans + 1
            return old_check_all(self, ...)
         end

         local inst = setmetatable({}, { __index = FEU })
         local fake_ai = {
            set_think_output = function(_, o) outputs[#outputs + 1] = o end,
         }
         inst:start_thinking(fake_ai, cit, {})

         check(#outputs == 1, 'exakt en think-output (' .. tostring(#outputs) .. ')')
         local chosen = outputs[1] and outputs[1].item

         -- Eventindex-shadow parity: iterate the same tracker with the
         -- same predicate order; the first hit must be the chosen item.
         local expected = nil
         if inst._tracker then
            for id, piece in inst._tracker:get_tracking_data():each() do
               if expected == nil and piece and piece:is_valid() then
                  local okP = pcall(function()
                     local pip = piece:get_component('stonehearth:iconic_form')
                     if pip then
                        local eq = pip:get_root_entity():get_component('stonehearth:equipment_piece')
                        if eq and stonehearth.ai:can_acquire_ai_lease(piece, cit)
                              and eq:is_upgrade_for(cit) then
                           expected = piece
                        end
                     end
                  end)
                  if not okP then expected = nil end
               end
            end
         end
         check(chosen ~= nil and expected ~= nil and chosen:get_id() == expected:get_id(),
            'parity: indexvalet == skannervalet')

         -- Repeated wakes: fullscans counted, no duplicate outputs.
         local scans0 = scans
         inst:_on_job_changed()
         inst:_on_job_changed()
         inst:_on_job_changed()
         check(scans == scans0 + 3, 'tre wakes = tre fullskanningar (carriern)')
         check(#outputs == 1, 'inga dubbelutgangar efter wakes')

         -- stop_thinking tears every listener down.
         inst:stop_thinking(fake_ai, cit)
         check(inst._added_listener == nil and inst._job_changed_listener == nil
            and inst._job_level_changed_listener == nil
            and inst._role_changed_listener == nil,
            'stop: alla lyssnare rivna (inkl ACE-rollyssnaren)')

         FEU._check_all_tracker_equipment = old_check_all

         -- Cleanup.
         for _, s in ipairs(swords) do
            pcall(radiant.entities.destroy_entity, s.placed)
            if s.root ~= s.placed then
               pcall(radiant.entities.destroy_entity, s.root)
            end
         end
         pcall(radiant.entities.destroy_entity, cit)

         log:always('V131MATRIX %s outputs=%d scans=%d%s',
            #fails == 0 and 'PASS' or 'FAIL', #outputs, scans,
            #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
         end)
         if not ok2 then
            log:always('V131MATRIX FAIL err=%s', tostring(err2))
         end
         end)
      end)
      if not ok then
         log:always('V131MATRIX FAIL err=%s', tostring(err))
      end
   end)
end

return V131M
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f6f60589
