--[[
   V-1362 cell (tools/cells/v1362.ps1; route aoc:drive_v1960 command 'v1362' with { op = ... }; the dispatcher refuses
   it without mods.aoc.drive_rpc, and this test module is not read in a player's game). Server.
     census   every node V-1362 registered (their activate ran): how many, how many hold a raw _info table, how many
              lost their file (json_path, no _info), by kind (encounter, arc, campaign, other), and a summary of the
              game master tree that a save and load must keep: the json_path multiset as a count and a length sum,
              the child node entries, encounter scripts and contexts; the module's state
     set      { on = true|false }: V-1362 strips on the next save or not (the size comparison saves once each way)
]]

local CELL = {}

local function _mod()
   local V = require 'patches.v1362_nodeinfo'   -- not a tail call: env.lua resolves the mod from this frame
   return V
end

local function _count(t)
   local n = 0
   if type(t) == 'table' then for _ in pairs(t) do n = n + 1 end end
   return n
end

function CELL.census()
   local V = _mod()
   local out = { ok_n = 1, nodes = 0, with_info = 0, lost_file = 0, encounters = 0, arcs = 0, campaigns = 0, other = 0,
                 paths = 0, path_len = 0, child_entries = 0, scripts = 0, ctx = 0, info_keys = 0, stash_now = 0 }
   for ctrl in pairs(V.nodes()) do
      local sv = rawget(ctrl, '_sv')
      if type(sv) == 'table' then
         out.nodes = out.nodes + 1
         local info, path = rawget(sv, '_info'), rawget(sv, 'json_path')
         if type(info) == 'table' then
            out.with_info = out.with_info + 1
            out.info_keys = out.info_keys + _count(info)
         elseif type(path) == 'string' then
            out.lost_file = out.lost_file + 1
         end
         if getmetatable(sv) == V.MT then out.stash_now = out.stash_now + 1 end
         if type(path) == 'string' then
            out.paths = out.paths + 1
            out.path_len = out.path_len + #path
         end
         if rawget(sv, 'running_encounters') ~= nil then out.arcs = out.arcs + 1
         elseif rawget(sv, '_nodelists') ~= nil then out.campaigns = out.campaigns + 1
         elseif rawget(sv, 'script') ~= nil then out.encounters = out.encounters + 1
         else out.other = out.other + 1 end
         out.child_entries = out.child_entries + _count(rawget(sv, 'child_nodes'))
         if type(rawget(sv, 'script')) == 'table' and next(rawget(sv, 'script')) ~= nil then out.scripts = out.scripts + 1 end
         if rawget(sv, 'ctx') ~= nil then out.ctx = out.ctx + 1 end
      end
   end
   local st = V.state()
   for _, k in ipairs({ 'on', 'pending', 'classes', 'registered', 'saves', 'stripped', 'nodes', 'restored', 'written',
                        'skip_mt', 'skip_loader', 'skip_idle', 'skip_mp', 'faults', 'strip_ms', 'restore_ms' }) do
      out['m_' .. k] = st[k]
   end
   out.now = radiant.gamestate.now()
   return out
end

-- independent of the module (so it also runs with every AOC fix off): the game master service's tree. A controller (a
-- table with a metatable and an _sv) is entered through its _sv only; plain tables are walked; never into _info, ctx,
-- the encounter scripts or a datastore handle. A node is a controller with a json_path and a load_json.
function CELL.walk()
   local out = { ok_n = 1, nodes = 0, with_info = 0, lost_file = 0, paths = 0, path_len = 0, child_entries = 0,
                 scripts = 0, ctx = 0, info_keys = 0, tables = 0, capped = 0, controllers = 0 }
   local svc = rawget(_G, 'stonehearth') and stonehearth.game_master
   if type(svc) ~= 'table' then out.err = 'no game master service'; return out end
   local seen, stack = { [svc] = true }, {}
   local SKIP = { _info = true, ctx = true, script = true, __saved_variables = true }
   local function push(v, k)
      if type(v) == 'table' and not seen[v] and not SKIP[k] then
         seen[v] = true
         stack[#stack + 1] = v
      end
   end
   local svs = rawget(svc, '_sv')
   if type(svs) == 'table' then push(svs, '_sv') end
   while #stack > 0 do
      local t = table.remove(stack)
      out.tables = out.tables + 1
      if out.tables > 500000 then out.capped = 1; break end
      local sv = rawget(t, '_sv')
      if getmetatable(t) ~= nil and type(sv) == 'table' then out.controllers = out.controllers + 1 end
      if type(sv) == 'table' and type(rawget(sv, 'json_path')) == 'string' and type(t.load_json) == 'function' then
         out.nodes = out.nodes + 1
         out.paths = out.paths + 1
         out.path_len = out.path_len + #rawget(sv, 'json_path')
         local info = rawget(sv, '_info')
         if type(info) == 'table' then
            out.with_info = out.with_info + 1
            out.info_keys = out.info_keys + _count(info)
         else
            out.lost_file = out.lost_file + 1
         end
         out.child_entries = out.child_entries + _count(rawget(sv, 'child_nodes'))
         if type(rawget(sv, 'script')) == 'table' and next(rawget(sv, 'script')) ~= nil then out.scripts = out.scripts + 1 end
         if rawget(sv, 'ctx') ~= nil then out.ctx = out.ctx + 1 end
      end
      if getmetatable(t) ~= nil then
         if type(sv) == 'table' then push(sv, '_sv') end   -- a controller: its saved data only
      else
         for k, v in pairs(t) do push(v, k) end
      end
   end
   out.now = radiant.gamestate.now()
   return out
end

function CELL.set(arg)
   local V = _mod()
   V.set(arg and arg.on == true)
   return { ok_n = 1, on = V.is_on() and 1 or 0 }
end

function CELL.drive(arg)
   local op = tostring(arg and arg.op or '')
   local f = CELL[op]
   assert(type(f) == 'function' and op ~= 'drive' and op:sub(1, 1) ~= '_', 'v1362_cell: unknown op ' .. op)
   local r = f(arg)
   r.op = op
   return r
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 901f5ead
