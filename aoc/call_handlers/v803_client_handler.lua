--[[
   V-803 harness endpoint (client; gated by mods.aoc.drive_rpc, read-only). The client VM's GC atomic phase walks every
   userdata in luaC_separateudata, so its cost follows the number of live userdata. tools/lua_udata_census.py counts
   them per metatable from outside the process; this endpoint names the metatables: it builds one instance of each
   known class and returns tostring(getmetatable(obj)) (luabind instances of one class share its metatable).
]]

local V803ClientHandler = class()

local function mt_of(make)
   local ok, obj = pcall(make)
   if not ok or obj == nil then
      return 'err:' .. tostring(obj)
   end
   local mt = getmetatable(obj)
   return mt and tostring(mt) or 'none'
end

function V803ClientHandler:v803_metatables(session, response)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:resolve({ ok_n = 0, err = 'drive_rpc off' })
      return
   end
   local csg = _radiant.csg
   local out = { ok_n = 1 }
   local probes = {
      Point3 = function() return csg.Point3(0, 0, 0) end,
      Point3f = function() return csg.Point3f and csg.Point3f(0, 0, 0) end,
      Point2 = function() return csg.Point2(0, 0) end,
      Point2f = function() return csg.Point2f and csg.Point2f(0, 0) end,
      Cube3 = function() return csg.Cube3(csg.Point3(0, 0, 0), csg.Point3(1, 1, 1)) end,
      Cube3f = function() return csg.Cube3f and csg.Cube3f(csg.Point3f(0, 0, 0), csg.Point3f(1, 1, 1)) end,
      Rect2 = function() return csg.Rect2 and csg.Rect2(csg.Point2(0, 0), csg.Point2(1, 1)) end,
      Region3 = function() return csg.Region3() end,
      Region3f = function() return csg.Region3f and csg.Region3f() end,
      Region2 = function() return csg.Region2() end,
      Color4 = function() return csg.Color4(0, 0, 0, 0) end,
      Color3 = function() return csg.Color3 and csg.Color3(0, 0, 0) end,
      Quaternion = function() return csg.Quaternion and csg.Quaternion() end,
      Ray3 = function() return csg.Ray3 and csg.Ray3(csg.Point3f(0, 0, 0), csg.Point3f(0, 1, 0)) end,
      Transform = function() return csg.Transform and csg.Transform() end,
      RootEntity = function() return radiant.entities.get_root_entity and radiant.entities.get_root_entity() end,
      RenderRootNode = function() return rawget(_G, 'RenderRootNode') end,
      Promise = function() return _radiant.call('stonehearth:get_clock_object') end,
      Vector = function() return csg.Point3(1, 2, 3) - csg.Point3(0, 0, 0) end,
   }
   for name, make in pairs(probes) do
      out[name] = mt_of(make)
   end
   -- one live render entity, its node and one of its components, when the root entity has a render entity
   pcall(function()
      local root = radiant.entities.get_root_entity()
      local re = root and _radiant.client.get_render_entity(root)
      if re then
         out.RenderEntity = tostring(getmetatable(re))
         local node = re.get_node and re:get_node()
         if node then out.H3DNode = tostring(getmetatable(node)) end
      end
      if root then
         local mob = root:get_component('mob')
         if mob then out.MobComponent = tostring(getmetatable(mob)) end
      end
   end)
   response:resolve(out)
end

-- One full collection of the client VM (harness only; freezes the client for its duration): an external type census
-- right after it counts the live userdata, one a few seconds later adds the garbage created meanwhile.
function V803ClientHandler:v803_full_gc(session, response)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:resolve({ ok_n = 0, err = 'drive_rpc off' })
      return
   end
   local kb0 = collectgarbage('count')
   local t0 = _host:get_realtime_us()
   collectgarbage('collect')
   response:resolve({ ok_n = 1, kb_before = math.floor(kb0), kb_after = math.floor(collectgarbage('count')),
                      ms = math.floor((_host:get_realtime_us() - t0) / 1000) })
end

-- Which tables hold the client's userdata: a walk over every table reachable from package.loaded, _G and the big
-- service tables (plus the registry when the sandbox offers debug.getregistry), counting userdata keys and values by
-- their luabind class (class_info(obj).name, as radiant.util.typename reads it; every luabind class shares one
-- metatable, so a metatable comparison counts all of them, CR-45/G-1184) and, for the largest class, per root path
-- (first three segments). Closure upvalues and coroutine stacks are not reachable this way.
function V803ClientHandler:v803_point3_census(session, response)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:resolve({ ok_n = 0, err = 'drive_rpc off' })
      return
   end
   local ci = rawget(_G, 'class_info')
   local function cname(v)
      local ok, info = pcall(ci, v)
      return ok and info and tostring(info.name) or '?'
   end
   local roots = {}
   for name, m in pairs(package.loaded) do
      if type(m) == 'table' and m ~= _G then roots[#roots + 1] = { 'pkg:' .. tostring(name), m } end
   end
   for _, g in ipairs({ 'stonehearth', 'stonehearth_ace', 'radiant' }) do
      local t = rawget(_G, g)
      if type(t) == 'table' then
         for k, v in pairs(t) do
            if type(v) == 'table' then roots[#roots + 1] = { g .. '.' .. tostring(k), v } end
         end
      end
   end
   roots[#roots + 1] = { '_G', _G }
   local okr, reg = pcall(function() return debug and debug.getregistry and debug.getregistry() end)
   if okr and type(reg) == 'table' then roots[#roots + 1] = { 'REGISTRY', reg } end
   table.sort(roots, function(a, b) return a[1] < b[1] end)

   local seen, useen = {}, {}
   local per = {}             -- class -> path -> slots
   local by_class = {}        -- class -> unique objects
   local total, uniq, tables, cap = 0, 0, 0, 4000000
   local t0 = _host:get_realtime_us()
   local function bump(u, path)
      local c = cname(u)
      local pc = per[c]
      if not pc then pc = {}; per[c] = pc end
      pc[path] = (pc[path] or 0) + 1
      total = total + 1
      if not useen[u] then
         useen[u] = true
         uniq = uniq + 1
         by_class[c] = (by_class[c] or 0) + 1
      end
   end
   for _, r in ipairs(roots) do
      if tables >= cap then break end
      local stack, paths = { r[2] }, { r[1] }
      while #stack > 0 and tables < cap do
         local t, p = stack[#stack], paths[#paths]
         stack[#stack], paths[#paths] = nil, nil
         if not seen[t] then
            seen[t] = true
            tables = tables + 1
            local depth = select(2, p:gsub('%.', ''))
            for k, v in next, t do
               if type(v) == 'userdata' then
                  bump(v, p)
               elseif type(v) == 'table' and not seen[v] then
                  stack[#stack + 1] = v
                  paths[#paths + 1] = depth < 3 and (p .. '.' .. tostring(k):sub(1, 40)) or p
               end
               if type(k) == 'userdata' then
                  bump(k, p .. '<key>')
               elseif type(k) == 'table' and not seen[k] then
                  stack[#stack + 1] = k
                  paths[#paths + 1] = depth < 3 and (p .. '.<tkey>') or p
               end
            end
         end
      end
   end
   local classes = {}
   for c, n in pairs(by_class) do classes[#classes + 1] = { c, n } end
   table.sort(classes, function(a, b) return a[2] > b[2] end)
   local ctop = {}
   for i = 1, math.min(15, #classes) do ctop[#ctop + 1] = classes[i][1] .. '=' .. classes[i][2] end
   -- holders by path for the three largest classes
   local htop = {}
   for i = 1, math.min(3, #classes) do
      local c = classes[i][1]
      local list = {}
      for path, n in pairs(per[c] or {}) do list[#list + 1] = { path, n } end
      table.sort(list, function(a, b) return a[2] > b[2] end)
      local top = {}
      for j = 1, math.min(15, #list) do top[#top + 1] = list[j][1] .. '=' .. list[j][2] end
      htop[#htop + 1] = c .. ': ' .. table.concat(top, ' | ')
   end
   response:resolve({ ok_n = 1, found = total, unique = uniq, tables = tables, roots = #roots,
                      registry = (okr and type(reg) == 'table') and 1 or 0, class_info_n = ci and 1 or 0,
                      ms = math.floor((_host:get_realtime_us() - t0) / 1000), classes = table.concat(ctop, ' '),
                      top = table.concat(htop, ' || ') })
end

return V803ClientHandler
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 130bdbe2
