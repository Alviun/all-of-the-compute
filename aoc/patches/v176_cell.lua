--[[
   V-176 repaired-copy comparison cell (route aoc:drive_v176, gated by mods.aoc.drive_rpc; harness only, server; G-1113).
   Read-only except the bubble pair: counts the loaded world at the paused world-ready boundary so the original and the
   repaired copy can be compared before free simulation changes anything.
     counts   every entity from _radiant.sim.get_all_entities(), entities by player, build2 buildings and ladder
              entities (the island itself is never instantiated, G-1087, so it is not counted here; owners3 on the
              saved output binds its absence). With arg.max_id (the save's highest object id) the population is split:
              saved_n/saved_hash cover entities whose id is <= max_id (loaded from the file, hash over sorted id:uri),
              born_n/born_by_uri cover entities created after load (spawns before the pause took effect)
     bubble   thought-bubble icon guard carrier: adds one bubble whose entity URI is the guard's cell URI (an alias that
              never exists) to the first valid player_1 citizen, so the real client renderer receives it; run it only
              after any save of this world
     unbubble destroys that bubble
]]

local CELL = {}
local CELL_URI = 'aoc:cells:thought_icon_guard:missing'
local _bubble = nil

local function _djb2(s, h)
   h = h or 5381
   for k = 1, #s do h = (h * 33 + s:byte(k)) % 4294967296 end
   return h
end

function CELL.counts(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local max_id = type(arg) == 'table' and tonumber(arg.max_id) or nil
      local all = _radiant.sim.get_all_entities()
      local total, valid, buildings, ladders, players = 0, 0, 0, 0, {}
      local saved, born, born_uri = {}, 0, {}
      for _, e in pairs(all) do
         total = total + 1
         if e and e:is_valid() then
            valid = valid + 1
            local pid = radiant.entities.get_player_id(e) or ''
            players[pid] = (players[pid] or 0) + 1
            if e:get_component('stonehearth:build2:building') then buildings = buildings + 1 end
            local uri = e:get_uri() or ''
            if uri:find('ladder', 1, true) then ladders = ladders + 1 end
            if max_id then
               local id = e:get_id()
               if id <= max_id then
                  saved[#saved + 1] = id
               else
                  born = born + 1
                  born_uri[uri] = (born_uri[uri] or 0) + 1
               end
            end
         end
      end
      local parts = {}
      for pid, n in pairs(players) do parts[#parts + 1] = pid .. '=' .. n end
      table.sort(parts)
      out.total = total
      out.valid = valid
      out.buildings = buildings
      out.ladders = ladders
      out.by_player = table.concat(parts, ' ')
      if max_id then
         table.sort(saved)
         local h = 5381
         for i = 1, #saved do
            local e = all[saved[i]] or radiant.entities.get_entity(saved[i])
            h = _djb2(saved[i] .. ':' .. ((e and e:is_valid() and e:get_uri()) or '?') .. ';', h)
         end
         local bparts = {}
         for uri, n in pairs(born_uri) do bparts[#bparts + 1] = uri .. '=' .. n end
         table.sort(bparts)
         out.max_id = max_id
         out.saved_n = #saved
         out.saved_hash = string.format('%08x', h)
         if arg.dump then
            -- The sorted saved ids, 400 per row, so two loads can be diffed id by id offline.
            local lg = require('lib.quiet_log').wrap(radiant.log.create_logger('v176cell'))
            local rows = math.ceil(#saved / 400)
            for r = 1, rows do
               local first = (r - 1) * 400 + 1
               lg:always('V176IDS tag=%s part=%d/%d ids=%s', tostring(arg.dump), r, rows,
                  table.concat(saved, ',', first, math.min(first + 399, #saved)))
            end
            out.dump_rows = rows
         end
         out.born_n = born
         out.born_by_uri = table.concat(bparts, ' ')
      end
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.bubble()
   local out = { ok_n = 0, err = '', uri = CELL_URI }
   local ok, err = pcall(function()
      assert(_bubble == nil, 'bubble already placed')
      local pop = stonehearth.population:get_population('player_1')
      assert(pop, 'no player_1 population')
      local target
      for _, c in pop:get_citizens():each() do
         if c and c:is_valid() then target = c; break end
      end
      assert(target, 'no valid player_1 citizen')
      _bubble = target:add_component('stonehearth:thought_bubble')
         :add_bubble(stonehearth.constants.thought_bubble.effects.THOUGHT, 1000, nil, CELL_URI)
      out.citizen = target:get_id()
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.unbubble()
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      if _bubble then _bubble:destroy() end
      _bubble = nil
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- Read-only census of the native Lua API surface (G-1115: is there any seam that reaches a datastore by id or
-- enumerates the store?): the sorted keys and value types of _radiant, _radiant.sim, _radiant.res, _host and their
-- metatables' __index tables, plus a datastore's own methods. Logged as V176API rows; nothing is called.
function CELL.api()
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local lg = require('lib.quiet_log').wrap(radiant.log.create_logger('v176cell'))
      local function keys(name, t)
         local seen, parts = {}, {}
         local function add(tbl, tag)
            if type(tbl) ~= 'table' then return end
            for k, v in pairs(tbl) do
               local key = tostring(k)
               if not seen[key] then seen[key] = true; parts[#parts + 1] = key .. ':' .. type(v) .. tag end
            end
         end
         add(t, '')
         local okm, mt = pcall(getmetatable, t)
         if okm and type(mt) == 'table' then add(rawget(mt, '__index'), '(mt)'); add(mt, '(meta)') end
         table.sort(parts)
         lg:always('V176API %s n=%d %s', name, #parts, table.concat(parts, ' '))
         return #parts
      end
      local n = 0
      n = n + keys('_radiant', rawget(_G, '_radiant'))
      n = n + keys('_radiant.sim', _radiant.sim)
      n = n + keys('_radiant.res', _radiant.res)
      -- the data-model / object-model / lua namespaces (enum_objects, remove_object, object_monitor live somewhere)
      for _, ns in ipairs({ 'dm', 'om', 'lua', 'core' }) do
         local okn, tbl = pcall(function() return _radiant[ns] end)
         if okn and tbl ~= nil then n = n + keys('_radiant.' .. ns, tbl) end
      end
      n = n + keys('_host', rawget(_G, '_host'))
      local okd, ds = pcall(function() return radiant.create_datastore() end)
      if okd and ds then
         n = n + keys('datastore', ds)
         pcall(function() ds:destroy() end)
      end
      out.keys = n
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- Read-only probe of the store's id-based serialization (G-1115 seam; _radiant.sim.save_object is what stonehearth's
-- build_undo_manager uses): each given id is serialized and described (type, length, first bytes), then a timed sweep
-- over [from, from + n) counts ids that answer. Nothing is loaded or written; _radiant.sim.load_object is never called.
function CELL.objprobe(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local lg = require('lib.quiet_log').wrap(radiant.log.create_logger('v176cell'))
      local so = _radiant.sim.save_object
      assert(type(so) == 'function', 'save_object missing')
      local parts = {}
      for _, id in ipairs(type(arg) == 'table' and arg.ids or {}) do
         local okc, st = pcall(so, id)
         local desc
         if not okc then
            desc = 'err:' .. tostring(st):sub(1, 100)
         elseif type(st) == 'string' then
            local hex = {}
            for k = 1, math.min(32, #st) do hex[#hex + 1] = string.format('%02x', st:byte(k)) end
            desc = 'string:' .. #st .. ':' .. table.concat(hex)
         else
            desc = type(st) .. ':' .. tostring(st):sub(1, 80)
         end
         parts[#parts + 1] = tostring(id) .. '=' .. desc
      end
      lg:always('V176OBJ ids %s', table.concat(parts, ' | '))
      local from, n = tonumber(arg and arg.from) or 1, tonumber(arg and arg.n) or 0
      local hits, errs, bytes = 0, 0, 0
      local t0 = _host:get_realtime_us()
      for id = from, from + n - 1 do
         local okc, st = pcall(so, id)
         if not okc then
            errs = errs + 1
         elseif st ~= nil then
            -- save_object answers a SaveState for ANY id; its tostring carries the serialized size, and an id that is
            -- not in the store serializes to 0 bytes
            local okt, s = pcall(tostring, st)
            local size = okt and tonumber(tostring(s):match('size:(%d+)')) or nil
            if size == nil then
               errs = errs + 1
            elseif size > 0 then
               hits = hits + 1
               bytes = bytes + size
            end
         end
      end
      out.sweep_from, out.sweep_n, out.sweep_hits, out.sweep_errs, out.sweep_bytes = from, n, hits, errs, bytes
      out.sweep_us = _host:get_realtime_us() - t0
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- Read-only census of the SaveState userdata save_object returns (G-1115 seam): luabind class_info of one state (class
-- name, methods, attributes), the metatable keys, and what each zero-argument getter-like method returns for it
-- (type and a short preview). Also the luabind signature text of create_save_state / load_object when the binding
-- exposes it. Nothing is loaded or written; load_object is never called.
function CELL.ssapi(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local lg = require('lib.quiet_log').wrap(radiant.log.create_logger('v176cell'))
      local id = tonumber(arg and arg.id) or 644783
      local ss = _radiant.sim.save_object(id)
      assert(ss ~= nil, 'no state for ' .. tostring(id))
      local ci = rawget(_G, 'class_info')
      local parts = {}
      if type(ci) == 'function' then
         local okc, raw = pcall(ci, ss)
         -- class_info answers a luabind object (not a table) whose tostring raises: read its three fields under pcall
         local info = nil
         if okc and raw ~= nil then
            local okf, t = pcall(function() return { name = raw.name, methods = raw.methods, attributes = raw.attributes } end)
            if okf then info = t end
         end
         if info then
            parts[#parts + 1] = 'name=' .. tostring(info.name)
            local m = {}
            for k in pairs(info.methods or {}) do m[#m + 1] = tostring(k) end
            table.sort(m)
            parts[#parts + 1] = 'methods=' .. table.concat(m, ',')
            local a = {}
            for k in pairs(info.attributes or {}) do a[#a + 1] = tostring(info.attributes[k]) end
            table.sort(a)
            parts[#parts + 1] = 'attributes=' .. table.concat(a, ',')
            -- probe every method that takes no argument and looks like a reader; any error is recorded, not raised
            for _, name in ipairs(m) do
               if name:match('^get') or name:match('^to_') or name:match('^as_') or name == 'size' or name == 'bytes' or name == 'data' then
                  local okm, v = pcall(function() return ss[name](ss) end)
                  -- tostring on a luabind object without a tostring operator raises; every preview is guarded
                  local okp, prev = pcall(function()
                     if not okm then return 'err:' .. tostring(v):sub(1, 80) end
                     if type(v) == 'string' then return 'string:' .. #v .. ':' .. (v:sub(1, 24):gsub('[^%w%p ]', '.')) end
                     return type(v) .. ':' .. tostring(v):sub(1, 60)
                  end)
                  parts[#parts + 1] = name .. '()=' .. (okp and prev or (type(v) .. ':<no tostring>'))
               end
            end
         else
            parts[#parts + 1] = 'class_info unreadable (call ok=' .. tostring(okc) .. ')'
         end
      else
         parts[#parts + 1] = 'class_info missing'
      end
      parts[#parts + 1] = 'tostring=' .. tostring(ss)
      lg:always('V176SS id=%d %s', id, table.concat(parts, ' | '))
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- Read-only class-method inventory (V-176 engine-seam search, Alviun 2026-10-23 "fortsätt leta motorsöm"): luabind
-- class_info of one instance of every reachable data-model class (a fresh DataStore and what its own zero-argument
-- getters return, an Entity, a component, a SaveState of that datastore's own id) and of every class object in the
-- _radiant.dm/om/sim namespaces; plus the presence of the method names found as strings in stonehearthd.dll. Nothing
-- is loaded, written or swept; load_object is never called; save_object is called only on the fresh datastore's id.
local function _methods(obj)
   local ci = rawget(_G, 'class_info')
   if type(ci) ~= 'function' then return 'class_info missing' end
   local okc, raw = pcall(ci, obj)
   if not okc or raw == nil then return 'class_info failed' end
   local okf, info = pcall(function() return { name = raw.name, methods = raw.methods, attributes = raw.attributes } end)
   if not okf or not info then return 'class_info unreadable' end
   local m = {}
   for k in pairs(info.methods or {}) do m[#m + 1] = tostring(k) end
   table.sort(m)
   local a = {}
   pcall(function() for k in pairs(info.attributes or {}) do a[#a + 1] = tostring(info.attributes[k]) end end)
   table.sort(a)
   return 'name=' .. tostring(info.name) .. ' methods=' .. table.concat(m, ',') .. (#a > 0 and (' attributes=' .. table.concat(a, ',')) or '')
end

function CELL.classes()
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local lg = require('lib.quiet_log').wrap(radiant.log.create_logger('v176cell'))
      local function row(tag, obj) lg:always('V176CLS %s %s', tag, _methods(obj)) end
      local ds = radiant.create_datastore({ probe = 1 })
      row('datastore', ds)
      -- what the datastore's own zero-argument getters return (a Store or a controller would be a new class to list)
      local okm, raw = pcall(function() return rawget(_G, 'class_info')(ds).methods end)
      if okm and raw then
         for name in pairs(raw) do
            name = tostring(name)
            if name:match('^get_') then
               local okg, v = pcall(function() return ds[name](ds) end)
               if okg and type(v) == 'userdata' then row('datastore.' .. name .. '()', v)
               else lg:always('V176CLS datastore.%s() -> %s', name, okg and type(v) or ('err:' .. tostring(v):sub(1, 60))) end
            end
         end
      end
      local okid, id = pcall(function() return ds:get_id() end)
      if okid and type(id) == 'number' then
         local okss, ss = pcall(_radiant.sim.save_object, id)
         if okss and ss ~= nil then row('savestate(fresh datastore)', ss) end
      end
      pcall(function()
         local e = radiant.entities.create_entity('stonehearth:object:transient', { owner = 'player_1' })
         row('entity', e)
         row('component(mob)', e:get_component('mob'))
         radiant.entities.destroy_entity(e)
      end)
      for _, ns in ipairs({ 'dm', 'om', 'sim' }) do
         local okn, tbl = pcall(function() return _radiant[ns] end)
         if okn and type(tbl) == 'table' then
            for k, v in pairs(tbl) do
               if type(v) == 'userdata' then row('_radiant.' .. ns .. '.' .. tostring(k), v) end
            end
         end
      end
      for _, name in ipairs({ 'get_data_object_id', 'get_store_id', 'object_commands', 'push_object_state', 'restore_data_store',
                              'lua_data_object', 'store_trace', 'trace_object', 'get_object', 'fetch_object', 'find_object' }) do
         local hits = {}
         if okm and raw and raw[name] ~= nil then hits[#hits + 1] = 'datastore' end
         for _, ns in ipairs({ 'dm', 'om', 'sim', 'client', 'res' }) do
            local okn, has = pcall(function() return _radiant[ns] and _radiant[ns][name] ~= nil end)
            if okn and has then hits[#hits + 1] = '_radiant.' .. ns end
         end
         lg:always('V176CLS name %s found=%s', name, #hits > 0 and table.concat(hits, ',') or 'none')
      end
      pcall(function() ds:destroy() end)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v176_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ed800581
