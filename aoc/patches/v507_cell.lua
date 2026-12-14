--[[
   V-507 carrier cell on demand (route aoc:drive_v507 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only). G-932's named carrier: a REAL running encounter of the harness village's game
   master is recorded (campaign subtype, arc, name, the saved json_path), the world is saved explicitly and the
   fixture's OWN COPY of that save gets the json_path byte-patched to an equally long, non-existent path
   (tools/cells/v507save.ps1) -- what a removed mod leaves behind. On the load of the copy Node:load_json finds
   nothing (_sv._info = nil, node.lua:357-363); ACE's AceEncounter:activate (ace_encounter.lua:13-23) registers music
   for the restored encounter with a parent BEFORE stock Encounter:post_activate (:47-58) reaps it, so
   get_encounter_music runs on _info = nil: the guard (patches/v507_musicguard.lua) returns nil with one
   `V507 DELIVERED #1` (no cell flag is set here), ACE's body raises at ace_encounter.lua:56. carrier_setup only READS
   the tree; carrier_find reads it again after the load; nothing here drives the product.
     carrier_setup   record the first eligible running encounter (json_path string, script ctx with parent_node,
                     loaded _info); the same-length missing path
     carrier_pause / carrier_resume / carrier_state
     carrier_find    after the load: the guard's counters, the game master's music map, whether the recorded
                     encounter is still listed and what its node says (record-only facts; the receipt is the oracle)
     carrier_cleanup forget the record (the encounter belongs to the game; nothing to destroy)
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v507_cell'))

local cr = {}

local function _gm()
   return stonehearth.game_master:get_game_master('player_1')
end

local function _counters(out)
   local V = require 'patches.v507_musicguard'
   local c = type(V) == 'table' and V.counters or nil
   if not c then
      out.v507_module_n = 0
      return
   end
   out.v507_module_n = 1
   for k, v in pairs(c) do out['v507_' .. k] = v end
end

local function _node_name(node)
   local ok, n = pcall(function() return node:get_node_name() end)
   if ok and n then return tostring(n) end
   local ok2, n2 = pcall(function() return node._sv.name end)
   return (ok2 and n2) and tostring(n2) or '?'
end

local function _ds_id(node)
   local ok, id = pcall(function() return node.__saved_variables:get_id() end)
   return ok and tonumber(id) or -1
end

-- Walk gm -> campaign manager -> running campaigns -> arcs (child_nodes) -> running_encounters; fn returns true to stop.
local function _each_running(fn)
   local gm = _gm()
   local mgr = gm and gm._sv and gm._sv._campaign_mgr
   local running = (mgr and mgr._sv and mgr._sv.running_campaigns) or {}
   for subtype, campaign in pairs(running) do
      local arcs = (campaign and campaign._sv and campaign._sv.child_nodes) or {}
      for _, arc in ipairs(arcs) do
         local encs = (arc and arc._sv and arc._sv.running_encounters) or {}
         for name, enc in pairs(encs) do
            if fn(subtype, campaign, arc, name, enc) then return true end
         end
      end
   end
   return false
end

function CELL.carrier_setup(arg)
   local out = { ok_n = 0, running = 0, candidates = 0 }
   local ok, err = pcall(function()
      assert(cr.name == nil, 'carrier already recorded; carrier_cleanup first')
      local gm = _gm()
      assert(gm, 'no game master for player_1')
      -- The harness village never went through camp placement (game_creation_service.lua:654, ACE :273 is where
      -- GameMaster:start runs), so its game master has no campaign manager and no encounter ever runs. Start it here
      -- exactly as camp placement does (GameMaster:start refuses a second start): the campaigns elect by their
      -- can_start rules and their trigger arcs start the first wait encounters synchronously. Only this cell's
      -- explicit save keeps the change; the benchmark save is never written.
      out.gm_started_n = 0
      if gm._sv and gm._sv._campaign_mgr == nil then
         gm:start()
         out.gm_started_n = (gm._sv._campaign_mgr ~= nil) and 1 or 0
         log:always('V507 cell started the game master for player_1 (campaign_mgr=%s)', tostring(gm._sv._campaign_mgr ~= nil))
      end
      local want = arg and arg.name
      -- A time-of-day wait fires within seconds at harness speed (~440 game s per real s; batch195b: the trader's
      -- "wait for afternoon" was gone before the save). Prefer requirement-gated waits the harness village cannot
      -- satisfy within a boot (city tier, mason level, the titan start event); the first eligible node is the fallback.
      local prefer = (arg and arg.prefer) or { 'wait_for_tier_2', 'wait_for_tier', 'wait_for_mason_level_2', 'wait_for_start_event' }
      local listing = {}
      local eligible_nodes = {}
      _each_running(function(subtype, campaign, arc, name, enc)
         out.running = out.running + 1
         local sv = enc and enc._sv or {}
         local ctx = sv.ctx
         local eligible = type(sv.json_path) == 'string' and #sv.json_path >= 8 and ctx ~= nil and ctx.parent_node ~= nil and sv._info ~= nil
         listing[#listing + 1] = string.format('%s/%s/%s%s', tostring(subtype), _node_name(arc), tostring(name), eligible and '' or '(x)')
         if eligible then
            out.candidates = out.candidates + 1
            eligible_nodes[#eligible_nodes + 1] = { subtype = subtype, arc = arc, name = name, enc = enc, sv = sv }
         end
         return false
      end)
      out.listing = table.concat(listing, ' | ')
      local pick, rule
      if want then
         for _, c in ipairs(eligible_nodes) do if tostring(c.name) == tostring(want) then pick = c; rule = 'arg.name'; break end end
      else
         for _, p in ipairs(prefer) do
            for _, c in ipairs(eligible_nodes) do if tostring(c.name) == p then pick = c; rule = 'prefer:' .. p; break end end
            if pick then break end
         end
         if not pick and eligible_nodes[1] then pick = eligible_nodes[1]; rule = 'first_eligible' end
      end
      out.pick_rule = rule or ''
      if pick then
         local sv = pick.sv
         cr.subtype = tostring(pick.subtype)
         cr.arc_name = _node_name(pick.arc)
         cr.name = tostring(pick.name)
         cr.json_path = sv.json_path
         cr.ds_id = _ds_id(pick.enc)
         cr.unique_id = sv.unique_id
         cr.has_music_n = (sv._info.encounter_music ~= nil) and 1 or 0
         cr.enc_type = tostring(sv._info.encounter_type or '')
      end
      assert(cr.name, 'no eligible running encounter (running=' .. out.running .. ')')
      -- the missing path: same length, last character changed -- a resource nothing resolves
      local last = cr.json_path:sub(-1)
      cr.missing_path = cr.json_path:sub(1, -2) .. (last == 'z' and 'q' or 'z')
      out.subtype = cr.subtype
      out.arc = cr.arc_name
      out.name = cr.name
      out.json_path = cr.json_path
      out.missing_path = cr.missing_path
      out.path_len = #cr.json_path
      out.ds_id = cr.ds_id
      out.unique_id = tostring(cr.unique_id or '')
      out.has_music_n = cr.has_music_n
      out.enc_type = cr.enc_type
      _counters(out)
      out.elapsed = stonehearth.calendar:get_elapsed_time()
      log:always('V507CELL carrier recorded encounter %s (arc %s, campaign %s) json_path=%s', cr.name, cr.arc_name, cr.subtype, cr.json_path)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.carrier_pause(arg)
   local out = { ok_n = 0 }
   pcall(function() cr.speed0 = stonehearth.game_speed:get_game_speed() end)
   local okP = pcall(function() stonehearth.game_speed:set_game_speed(0, true) end)
   out.paused_n = okP and 1 or 0
   out.ok_n = 1
   return out
end

function CELL.carrier_resume(arg)
   local out = { ok_n = 0 }
   local okP = pcall(function() stonehearth.game_speed:set_game_speed(cr.speed0 or 1, true) end)
   out.resumed_n = okP and 1 or 0
   out.ok_n = 1
   return out
end

-- The recorded encounter as the tree lists it now (record-only facts).
local function _find_facts(out, subtype, arc_name, name)
   out.still_running_n = 0
   _each_running(function(st, campaign, arc, n, enc)
      if tostring(st) == subtype and _node_name(arc) == arc_name and tostring(n) == name then
         out.still_running_n = 1
         local sv = enc and enc._sv or {}
         out.info_n = (sv._info ~= nil) and 1 or 0
         out.ctx_n = (sv.ctx ~= nil) and 1 or 0
         out.parent_n = (sv.ctx and sv.ctx.parent_node ~= nil) and 1 or 0
         out.json_path_now = tostring(sv.json_path or '')
         local okj, deleted = pcall(function() return enc:is_json_deleted() end)
         out.json_deleted_n = (okj and deleted) and 1 or 0
         out.ds_id = _ds_id(enc)
         return true
      end
      return false
   end)
end

function CELL.carrier_state(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      _find_facts(out, cr.subtype, cr.arc_name, cr.name)
      _counters(out)
      out.elapsed = stonehearth.calendar:get_elapsed_time()
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- After the load of the patched copy: arg = { subtype, arc, name, unique_id } from the sidecar.
function CELL.carrier_find(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(arg and arg.name, 'no encounter name')
      cr.subtype = tostring(arg.subtype or '')
      cr.arc_name = tostring(arg.arc or '')
      cr.name = tostring(arg.name)
      local gm = _gm()
      out.gm_n = gm and 1 or 0
      _find_facts(out, cr.subtype, cr.arc_name, cr.name)
      -- the music the restore registered under the encounter's unique id (ACE's map is not saved)
      local uid = tostring(arg.unique_id or '')
      local okm, reg = pcall(function() return gm._encounter_music_map and gm._encounter_music_map[uid] end)
      out.music_registered_n = (okm and reg) and 1 or 0
      local okc, cur = pcall(function() return gm._sv.encounter_music end)
      out.gm_music_n = (okc and cur) and 1 or 0
      _counters(out)
      out.elapsed = stonehearth.calendar:get_elapsed_time()
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.carrier_cleanup(arg)
   cr = {}
   return { ok_n = 1 }
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v507_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 06658580
