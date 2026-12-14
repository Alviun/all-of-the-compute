--[[
   Final-review lead L5 census (harness only; gate mods.aoc.l5_weak_census, default off; server).
   The Lua GC's atomic step (lua-5.1.5 atomic(), FUN_18000bc30) ran about once a second for about 30 ms in the
   Ottoman capture of 2026-12-09 and preceded most of the server's loops over 60 ms. Its work grows with every
   userdata in the VM (luaC_separateudata walks them all), every weak table (cleartable) and every table written during
   the cycle. This module answers what of that a mod holds:
     hook()    wraps the global setmetatable before the rest of the mod loads and keeps every table given a weak
               metatable (__mode) in a weak-keyed list with the creating source line. Modules that kept their own
               local copy of setmetatable before this point (radiant, stock, ACE) are not seen this way.
     census()  the Lua heap, two full collections timed, every hooked weak table by size and source, and a walk over
               every table reachable from package.loaded, _G, the service tables and the registry: userdata by luabind
               class, the paths that hold the three largest classes, and the weak tables the walk meets. Closure
               upvalues and coroutine stacks are not reachable from Lua (no debug.getupvalue in this VM).
   Read-only apart from the two full collections. Never loaded in play.
]]

local M = {}

local _weak = setmetatable({}, { __mode = 'k' })   -- weak table -> creating source
local _made = {}                                    -- source -> weak tables made
local _hooked = false

function M.hook()
   if _hooked then return end
   _hooked = true
   local orig = setmetatable
   local getinfo = debug.getinfo
   rawset(_G, 'setmetatable', function(t, mt)
      local r = orig(t, mt)
      if type(mt) == 'table' and type(t) == 'table' then
         local mode = rawget(mt, '__mode')
         if type(mode) == 'string' then
            local ok, d = pcall(getinfo, 3, 'Sl')   -- 1 pcall, 2 this wrapper, 3 the caller of setmetatable
            local src = (ok and d) and ((tostring(d.short_src or '?'):gsub('^.*/mods/', '')) .. ':' .. tostring(d.currentline)) or '?'
            _weak[t] = src .. ' [' .. mode .. ']'
            _made[src] = (_made[src] or 0) + 1
         end
      end
      return r
   end)
end

local function now_us() return _host:get_realtime_us() end

local function size_of(t, cap)
   local n, nu = 0, 0
   for k, v in next, t do
      n = n + 1
      if type(k) == 'userdata' or type(v) == 'userdata' then nu = nu + 1 end
      if n >= cap then break end
   end
   return n, nu
end

function M.census()
   local out = { ok_n = 1, err = '' }
   local ok, err = pcall(function()
      -- the heap and two full collections first, before the walk allocates its own tables
      out.heap_kb_before = math.floor(collectgarbage('count'))
      local t0 = now_us()
      collectgarbage('collect')
      local t1 = now_us()
      collectgarbage('collect')
      local t2 = now_us()
      out.full_gc_ms_1 = math.floor((t1 - t0) / 1000)
      out.full_gc_ms_2 = math.floor((t2 - t1) / 1000)
      out.heap_kb_after = math.floor(collectgarbage('count'))

      -- weak tables made through the hook
      local list, n_weak, entries, ud_slots = {}, 0, 0, 0
      for t, src in pairs(_weak) do
         n_weak = n_weak + 1
         local n, nu = size_of(t, 2000000)
         entries = entries + n
         ud_slots = ud_slots + nu
         list[#list + 1] = { src, n, nu }
      end
      table.sort(list, function(a, b) return a[2] > b[2] end)
      local top = {}
      for i = 1, math.min(15, #list) do top[#top + 1] = string.format('%s=%d(ud %d)', list[i][1], list[i][2], list[i][3]) end
      out.hook_on = _hooked and 1 or 0
      out.hook_weak_tables, out.hook_weak_entries, out.hook_weak_ud = n_weak, entries, ud_slots
      out.hook_top = table.concat(top, ' | ')
      local made = {}
      for src, n in pairs(_made) do made[#made + 1] = { src, n } end
      table.sort(made, function(a, b) return a[2] > b[2] end)
      local mtop = {}
      for i = 1, math.min(10, #made) do mtop[#mtop + 1] = made[i][1] .. '=' .. made[i][2] end
      out.hook_made_top = table.concat(mtop, ' | ')

      -- the reachable walk
      local ci = rawget(_G, 'class_info')
      local function cname(v)
         local okc, info = pcall(ci, v)
         return okc and info and tostring(info.name) or '?'
      end
      -- modules first (sorted), then the service tables, _G and the registry: a table is counted under the first root
      -- that reaches it, so a module's own tables carry the module's name
      local roots = {}
      for name, m in pairs(package.loaded) do
         if type(m) == 'table' and m ~= _G and m ~= package then roots[#roots + 1] = { 'pkg:' .. tostring(name), m } end
      end
      table.sort(roots, function(a, b) return a[1] < b[1] end)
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
      local seen, useen, per, by_class, mts = {}, {}, {}, {}, {}
      local slots, uniq, tables, cap = 0, 0, 0, 6000000
      local wk = {}   -- weak tables the walk meets: path -> { mode, entries, ud }
      local w0 = now_us()
      local function bump(u, path)
         local c = cname(u)
         local pc = per[c]
         if not pc then pc = {}; per[c] = pc end
         pc[path] = (pc[path] or 0) + 1
         slots = slots + 1
         if not useen[u] then
            useen[u] = true
            uniq = uniq + 1
            by_class[c] = (by_class[c] or 0) + 1
            -- the class's metatable address, so tools/gc_census_native.py's count per metatable gets a name
            if mts[c] == nil then
               local okm, mt = pcall(getmetatable, u)
               mts[c] = okm and mt ~= nil and tostring(mt) or false
            end
         end
      end
      for _, r in ipairs(roots) do
         if tables >= cap then break end
         local stack, paths, depths = { r[2] }, { r[1] }, { 0 }
         while #stack > 0 and tables < cap do
            local t, p, depth = stack[#stack], paths[#paths], depths[#depths]
            stack[#stack], paths[#paths], depths[#depths] = nil, nil, nil
            if not seen[t] then
               seen[t] = true
               tables = tables + 1
               local mt = getmetatable(t)
               local mode = type(mt) == 'table' and rawget(mt, '__mode') or nil
               if type(mode) == 'string' then
                  local n, nu = size_of(t, 2000000)
                  local w = wk[p]
                  if not w then w = { mode, 0, 0, 0 }; wk[p] = w end
                  w[2], w[3], w[4] = w[2] + 1, w[3] + n, w[4] + nu
               end
               for k, v in next, t do
                  if type(v) == 'userdata' then
                     bump(v, p)
                  elseif type(v) == 'table' and not seen[v] then
                     stack[#stack + 1] = v
                     paths[#paths + 1] = depth < 3 and (p .. '.' .. tostring(k):sub(1, 40)) or p
                     depths[#depths + 1] = depth + 1
                  end
                  if type(k) == 'userdata' then
                     bump(k, p .. '<key>')
                  elseif type(k) == 'table' and not seen[k] then
                     stack[#stack + 1] = k
                     paths[#paths + 1] = depth < 3 and (p .. '.<tkey>') or p
                     depths[#depths + 1] = depth + 1
                  end
               end
            end
         end
      end
      out.walk_ms = math.floor((now_us() - w0) / 1000)
      out.walk_tables, out.walk_ud_slots, out.walk_ud_unique = tables, slots, uniq
      out.walk_capped = (tables >= cap) and 1 or 0
      out.registry = (okr and type(reg) == 'table') and 1 or 0
      local classes = {}
      for c, n in pairs(by_class) do classes[#classes + 1] = { c, n } end
      table.sort(classes, function(a, b) return a[2] > b[2] end)
      local ctop = {}
      for i = 1, math.min(12, #classes) do ctop[#ctop + 1] = classes[i][1] .. '=' .. classes[i][2] end
      out.classes = table.concat(ctop, ' ')
      local mlist = {}
      for i = 1, math.min(40, #classes) do
         local m = mts[classes[i][1]]
         if m then mlist[#mlist + 1] = classes[i][1] .. '=' .. (tostring(m):match('([%x]+)$') or '?') end
      end
      out.mt_map = table.concat(mlist, ' ')
      -- any lua_State of this VM leads to its global_State (tools/gc_census_native.py)
      out.lstate = tostring(coroutine.create(function() end))
      -- the global table's address, to compare with a raw userdata's env
      out.g_addr = tostring(_G):match('([%x]+)$')
      for i = 1, math.min(3, #classes) do
         local c = classes[i][1]
         local l = {}
         for path, n in pairs(per[c] or {}) do l[#l + 1] = { path, n } end
         table.sort(l, function(a, b) return a[2] > b[2] end)
         local tp = {}
         for j = 1, math.min(10, #l) do tp[#tp + 1] = l[j][1] .. '=' .. l[j][2] end
         out['holders_' .. i] = c .. ': ' .. table.concat(tp, ' | ')
      end
      local wl = {}
      for p, w in pairs(wk) do wl[#wl + 1] = { p, w } end
      table.sort(wl, function(a, b) return a[2][3] > b[2][3] end)
      local wtop, wsum, wn = {}, 0, 0
      for _, x in ipairs(wl) do wsum = wsum + x[2][3]; wn = wn + x[2][2] end
      for i = 1, math.min(15, #wl) do
         wtop[#wtop + 1] = string.format('%s[%s] x%d=%d(ud %d)', wl[i][1], wl[i][2][1], wl[i][2][2], wl[i][2][3], wl[i][2][4])
      end
      out.walk_weak_tables, out.walk_weak_entries = wn, wsum
      out.walk_weak_top = table.concat(wtop, ' | ')
   end)
   if not ok then out.ok_n = 0; out.err = tostring(err):gsub('[\r\n]+', ' '):sub(-200) end
   return out
end

return M
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1030e679
