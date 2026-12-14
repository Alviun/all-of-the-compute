--[[
   V-484 CAPTURE cell on demand (route aoc:drive_v484 via call_handlers/cell_dispatch_handler.lua,
   gated by mods.aoc.drive_rpc; harness only; G-918: capture GO, not a fix). The reembark roster
   path is exercised on a DISPOSABLE npc player (stonehearth.player:add_player) -- never the village
   or the user's roster: the real generate_citizens_command builds that player's embark roster
   (both genders per index), a five-citizen reembark spec is copied from the generated entries
   (uri, gender, name, attributes, empty traits/customization) and the real ACE
   generate_citizens_for_reembark_command (:284-330) runs twice: once with each index's current
   gender, once all-female (the reported symptom: five random men). Per index the saved spec is
   bound to the server's generated entry (both gender ids, current_gender, the entity the spec
   gender maps to: uri/name/attributes) and to the returned final list (the entity the child view
   would receive). Mismatches are counted per stage; nothing is fixed.
     probe    build the disposable player + roster, run both reembark specs, return the binding
     cleanup  destroy the roster copies and pets, remove the disposable player

   Title-screen roster lane (G-923: the remaining saved-spec -> RPC -> CEF child -> Accept boundary;
   the driver runs on the real shell page, the server side is these read/write commands on the REAL
   player_1 flow the select_roster view drives):
     write_roster   build a five-citizen ALL-FEMALE starting roster from player_1's current generated
                    roster (the same shape ACE's server_construct_starting_roster writes: name, uri,
                    model_variant, customization, attributes, traits, current_job) and write it with
                    radiant.mods.write_object('starting_rosters/<id>') -- the exact object the view's
                    load-roster dialog lists; returns the spec summary and the id
     bind           after the view loaded the roster: per index player_1's generated entry (current
                    gender, both entity ids, the entity the spec gender maps to: id/uri/name) = what
                    the child rows should bind; the driver compares with the page rows
     town_citizens  after the embark: player_1's citizen ids/names/genders (the Accept boundary)
     remove_roster  radiant.mods.remove_object on the written id
]]

local CELL = {}
local PROBE = 'aoc_v484_probe'
local fx = {}

local function _name(e)
   local ok, n = pcall(function()
      local ui = e:get_component('stonehearth:unit_info')
      return ui and ui:get_custom_name() or ''
   end)
   return ok and tostring(n) or ''
end

local function _attr(e, name)
   local ok, v = pcall(function() return e:get_component('stonehearth:attributes'):get_attribute(name) end)
   return ok and v or nil
end

local function _spec_from(entry, gender)
   local e = entry[gender]
   return {
      uri = e:get_uri(),
      model_variant = gender,
      name = _name(e),
      attributes = { body = _attr(e, 'body') or 3, spirit = _attr(e, 'spirit') or 3, mind = _attr(e, 'mind') or 3 },
      traits = {},
      customization = {},
      population_override = '',
   }
end

-- Binds one reembark run: per index the spec vs the server entry vs the returned final list.
local function _run(GC, pop, spec)
   local before = {}
   for i, entry in ipairs(pop:get_generated_citizens()) do
      before[i] = { male = entry.male and entry.male:get_id() or -1, female = entry.female and entry.female:get_id() or -1, current = tostring(entry.current_gender) }
   end
   local response = {}
   function response:resolve(r) self.result = r end
   function response:reject(r) self.rejected = r end
   local ok, err = pcall(function() GC:generate_citizens_for_reembark_command({ player_id = PROBE }, response, spec) end)
   local out = { ok = ok and 1 or 0, err = ok and '' or tostring(err), rejected = response.rejected and tostring(response.rejected) or '', n_spec = #spec.citizens, n_generated = #pop:get_generated_citizens(), mismatch_server = 0, mismatch_final = 0, mismatch_gender = 0, replaced = 0, rows = {} }
   local final = response.result and response.result.citizens or {}
   out.n_final = #final
   for i, cs in ipairs(spec.citizens) do
      local entry = pop:get_generated_citizens()[i]
      local row = { i = i, spec_uri = cs.uri, spec_gender = cs.model_variant, spec_name = cs.name }
      if entry then
         row.current = tostring(entry.current_gender)
         local e = entry[cs.model_variant]
         row.server_uri = e and e:get_uri() or ''
         row.server_name = e and _name(e) or ''
         row.server_body = e and _attr(e, 'body') or -1
         row.server_id = e and e:get_id() or -1
         row.replaced = (before[i] and before[i][cs.model_variant] ~= row.server_id) and 1 or 0
         out.replaced = out.replaced + row.replaced
         if row.current ~= cs.model_variant then out.mismatch_gender = out.mismatch_gender + 1 end
         if row.server_uri ~= cs.uri or row.server_name ~= cs.name or row.server_body ~= cs.attributes.body then out.mismatch_server = out.mismatch_server + 1 end
         local f = final[i]
         row.final_id = f and f:get_id() or -1
         row.final_uri = f and f:get_uri() or ''
         row.final_name = f and _name(f) or ''
         if row.final_id ~= row.server_id or row.final_uri ~= cs.uri or row.final_name ~= cs.name then out.mismatch_final = out.mismatch_final + 1 end
      else
         row.missing_entry = 1
         out.mismatch_server = out.mismatch_server + 1
      end
      out.rows[#out.rows + 1] = string.format('%d:%s/%s/%s->cur=%s srv=%s/%s/%s rep=%d fin=%s/%s', i, tostring(cs.model_variant), tostring(cs.uri):gsub('^stonehearth[_a-z]*:', ''), tostring(cs.name), tostring(row.current), tostring(row.server_uri):gsub('^stonehearth[_a-z]*:', ''), tostring(row.server_name), tostring(row.server_body), row.replaced or 0, tostring(row.final_uri):gsub('^stonehearth[_a-z]*:', ''), tostring(row.final_name))
   end
   out.binding = table.concat(out.rows, ' | ')
   out.rows = nil
   return out
end

function CELL.probe()
   local ok, r = pcall(function()
      local out = {}
      local GC = stonehearth.game_creation
      assert(GC and type(GC.generate_citizens_for_reembark_command) == 'function', 'game_creation reembark command missing')
      local d = debug.getinfo(GC.generate_citizens_for_reembark_command, 'S')
      out.reembark_src = tostring(d.short_src):gsub('\\', '/'):match('([^/]+)%.lua$') .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
      local kingdom = stonehearth.population:get_population('player_1'):get_kingdom()
      out.kingdom = tostring(kingdom)
      assert(stonehearth.population:get_population(PROBE) == nil, 'probe player already exists')
      stonehearth.player:add_player(PROBE, kingdom, { is_npc = true })
      fx.player = true
      local pop = stonehearth.population:get_population(PROBE)
      assert(pop, 'no probe population')
      fx.pop = pop
      local response = {}
      function response:resolve(res) self.result = res end
      GC:generate_citizens_command({ player_id = PROBE }, response, true)
      local gen = pop:get_generated_citizens()
      out.n_generated = #gen
      assert(#gen >= 5, 'roster smaller than five')
      -- spec 1: each index's current gender (the saved file's own genders)
      local spec1 = { citizens = {} }
      for i = 1, 5 do spec1.citizens[i] = _spec_from(gen[i], gen[i].current_gender) end
      out.run1 = _run(GC, pop, spec1)
      -- spec 2: all female (the reported roster)
      local spec2 = { citizens = {} }
      for i = 1, 5 do spec2.citizens[i] = _spec_from(pop:get_generated_citizens()[i], 'female') end
      out.run2 = _run(GC, pop, spec2)
      return out
   end)
   if not ok then return { ok = false, ok_n = 0, err = tostring(r) } end
   r.ok = true; r.ok_n = 1
   return r
end

function CELL.cleanup()
   local out = { destroyed = 0 }
   pcall(function()
      local GC = stonehearth.game_creation
      local pets = GC._reembark_pets and GC._reembark_pets[PROBE]
      for _, pet in ipairs(pets or {}) do pcall(radiant.entities.destroy_entity, pet); out.destroyed = out.destroyed + 1 end
      if GC._reembark_pets then GC._reembark_pets[PROBE] = nil end
      if fx.pop then
         for _, entry in pairs(fx.pop:get_generated_citizens() or {}) do
            for k, e in pairs(entry) do
               if k ~= 'current_gender' and type(e) == 'userdata' then pcall(radiant.entities.destroy_entity, e); out.destroyed = out.destroyed + 1 end
            end
         end
         pcall(function() fx.pop:unset_generated_citizens() end)
      end
      if fx.player then
         pcall(function() stonehearth.player:remove_player(PROBE) end)
         pcall(function() stonehearth.population:remove_population(PROBE) end)
         out.player_removed = stonehearth.population:get_population(PROBE) == nil and 1 or 0
      end
   end)
   fx = {}
   out.ok = true; out.ok_n = 1
   return out
end

-- ---- title-screen roster lane (real player_1 flow)
local PLAYER = 'player_1'

local function _gender_of(e)
   local ok, g = pcall(function() return e:get_component('render_info'):get_model_variant() end)
   g = ok and tostring(g or '') or ''
   if g == '' then g = tostring(stonehearth.constants.population.DEFAULT_GENDER) end
   return g
end

-- The roster is saved through ACE's own handler (call_handlers/new_game_call_handler.lua:63-72 ->
-- server_construct_starting_roster :74-120 -> radiant.mods.write_object in ACE's namespace): radiant.mods.write_object
-- from this mod lands in aoc's saved_objects, invisible to get_starting_rosters_command (lane run 5). The write is
-- asynchronous (_radiant.call); the driver lists the rosters by name afterwards and gets the game's own key (a uuid).
function CELL.write_roster(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      local pop = stonehearth.population:get_population(PLAYER)
      assert(pop, 'no player_1 population (the roster view has not generated yet?)')
      local gen = pop:get_generated_citizens()
      assert(gen and #gen >= 5, 'generated roster smaller than five')
      local nonce = tostring(arg and arg.nonce or 'n0'):gsub('[^%w_]', '')
      -- arg.tag distinguishes the two disposable rosters of the A/B lane (both removed by the lane)
      local tag = tostring(arg and arg.tag or ''):gsub('[^%w_]', '')
      local roster_name = 'AOC V484 ' .. nonce .. (tag ~= '' and (' ' .. tag) or '')
      local citizens, summary = {}, {}
      for i = 1, 5 do
         local e = gen[i].female
         assert(e and e:is_valid(), 'no female entity at index ' .. i)
         citizens[i] = e
         summary[#summary + 1] = string.format('%d:%s/%s/id=%d/cur=%s', i, tostring(e:get_uri()):gsub('^stonehearth[_a-z]*:', ''), _name(e), e:get_id(), tostring(gen[i].current_gender))
      end
      local H = radiant.mods.require('stonehearth_ace.call_handlers.new_game_call_handler')
      assert(type(H) == 'table', 'ACE new_game_call_handler missing')
      local handler = H()
      fx.roster_state = 'pending'
      local response = {}
      function response:resolve(r) fx.roster_state = 'saved' end
      function response:reject(r) fx.roster_state = 'rejected: ' .. tostring(r) end
      handler:save_starting_roster_command({ player_id = PLAYER }, response, roster_name, citizens)
      fx.roster_name = roster_name
      out.roster_name = roster_name
      out.roster_state = fx.roster_state
      out.spec = table.concat(summary, ' | ')
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.roster_state(arg)
   return { ok_n = 1, roster_state = tostring(fx.roster_state or 'none'), roster_name = tostring(fx.roster_name or '') }
end

local function _traits(e)
   local names = {}
   pcall(function()
      local tc = e:get_component('stonehearth:traits')
      for uri, _ in pairs(tc and tc:get_traits() or {}) do names[#names + 1] = tostring(uri):gsub('^stonehearth[_a-z]*:traits:', '') end
   end)
   table.sort(names)
   return table.concat(names, '+')
end

-- Per index: the generated entry (current gender, both ids) and the current entity's name/uri/attributes/traits (C-671
-- item 3: the server side of the same generation, read right after the reembark command resolved).
function CELL.bind(arg)
   local out = { ok_n = 0, rows = 0, female_count = 0 }
   local ok, err = pcall(function()
      local pop = stonehearth.population:get_population(PLAYER)
      assert(pop, 'no player_1 population')
      local gen = pop:get_generated_citizens()
      local parts, full = {}, {}
      for i, entry in ipairs(gen) do
         out.rows = out.rows + 1
         local cur = tostring(entry.current_gender)
         local e = entry[cur] or entry.female or entry.male
         if cur == 'female' then out.female_count = out.female_count + 1 end
         parts[#parts + 1] = string.format('%d:cur=%s id=%d/%s/%s male=%d female=%d', i, cur, e and e:get_id() or -1, e and tostring(e:get_uri()):gsub('^stonehearth[_a-z]*:', '') or '', e and _name(e) or '', entry.male and entry.male:get_id() or -1, entry.female and entry.female:get_id() or -1)
         if e then
            full[#full + 1] = string.format('%d;%d;%s;%s;%s;%s;%s;%s;%s', i, e:get_id(), cur, tostring(e:get_uri()), _name(e), tostring(_attr(e, 'mind') or -1), tostring(_attr(e, 'body') or -1), tostring(_attr(e, 'spirit') or -1), _traits(e))
         end
      end
      out.binding = table.concat(parts, ' | ')
      out.full = table.concat(full, '#')   -- idx;id;gender;uri;name;mind;body;spirit;traits per slot
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.town_citizens(arg)
   local out = { ok_n = 0, count = 0, female_count = 0 }
   local ok, err = pcall(function()
      local pop = stonehearth.population:get_population(PLAYER)
      assert(pop, 'no player_1 population')
      local parts = {}
      for _, c in pop:get_citizens():each() do
         if c and c:is_valid() then
            out.count = out.count + 1
            local g = _gender_of(c)
            if g == 'female' then out.female_count = out.female_count + 1 end
            parts[#parts + 1] = string.format('id=%d/%s/%s/%s', c:get_id(), tostring(c:get_uri()):gsub('^stonehearth[_a-z]*:', ''), _name(c), g)
         end
      end
      out.citizens = table.concat(parts, ' | ')
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- Removal through ACE's own delete command (ACE namespace); arg.key is the game's key from get_starting_rosters_command.
function CELL.remove_roster(arg)
   local out = { ok_n = 0 }
   local key = arg and arg.key
   local ok, err = pcall(function()
      assert(key and key ~= '', 'no roster key')
      local H = radiant.mods.require('stonehearth_ace.call_handlers.new_game_call_handler')
      local handler = H()
      local response = {}
      function response:resolve(r) out.removed_n = 1 end
      function response:reject(r) out.removed_n = 0; out.reject = tostring(r) end
      handler:delete_starting_roster_command({ player_id = PLAYER }, response, tostring(key))
      out.removed_n = out.removed_n or 1
      fx.roster_name = nil
      fx.roster_state = nil
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v484_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ed3de3ac
