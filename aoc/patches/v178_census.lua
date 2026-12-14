--[[
   V-178 read-only census, server half (gate v178_census, default OFF; no product change, no receipt). The page half
   is aoc/ui/perf_probe/v178_census.js under the same gate.

   ACE's root UI asks for the whole merchant catalogue on every page's stonehearthReady (stonehearth_ace.js:403-407):
   MercantileService:get_all_mercantile_data_command (mercantile_service.lua:129-134) resolves the live categories
   table and every allowed merchant, each a deep copy carrying its full shop_info (:215-263). The first-party UI reads
   only category, is_exclusive, min_city_tier and required_stall of a merchant and shop_info.name
   (mercantile.js:397-409, 566-567, 630-631) plus the categories it copies whole (:588-604).

   Counted through one pass-through wrapper on get_all_mercantile_data_command (the current owner -- stock body or an
   AOC wrapper such as mass_seam_census -- called first-class, unchanged arguments, returns and errors): RPC calls,
   the handler's inclusive wall (us; includes response:resolve, timer cost included), the identity of the resolved
   tables. On request (measure(), from the cell; never on the RPC path) a canonical form of the same payload:
   compact JSON with sorted keys, integers plain, other numbers as %.6f, strings JSON-escaped, empty tables as {}
   -- the same canonical form the page half computes from what it received -- giving full and first-party
   projection byte counts, per-part counts and djb2 digests. Canonical bytes are NOT engine wire bytes.
   Nothing writes the service, its tables, the response or the event bus.
]]

local V178 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v178'))
local _installed = false

local PIN = { 'services/server/mercantile/mercantile_service.lua', 129, 134, '523255e0:271' }
V178.PIN = PIN

local _c = { calls = 0, handler_wall_us = 0, handler_max_us = 0, timed = 0, identity_changes = 0,
             entered = 0, exited = 0, measures = 0, err = 0 }
V178.counters = _c
local _st = { armed = false, owner = nil, last_categories = nil, last_merchants = nil }
V178._st = _st

function V178.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil, 'no dump' end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil, 'dump failed' end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil, 'unexpected size_t ' .. tostring(sizet) end
   local len = 0
   for k = sizet, 1, -1 do len = len * 256 + d:byte(12 + k) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil, 'empty body' end
   local h = 5381
   for k = 1, #body do
      h = (h * 33 + body:byte(k)) % 4294967296
   end
   return string.format('%08x:%d', h, #body)
end

local function _owner(fn, p)
   if type(fn) ~= 'function' then return nil, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   if src:find('aoc/patches/', 1, true) then return 'aoc' end
   local n = #p[1]
   if src:sub(-n) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3] and V178.body_hash(fn) == p[4] then
      return 'stock'
   end
   return nil, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(V178.body_hash(fn))
end
V178._owner = _owner

local function _now_us()
   local h = rawget(_G, '_host')
   if h and type(h.get_realtime_us) == 'function' then
      local ok, v = pcall(h.get_realtime_us, h)
      if ok and type(v) == 'number' then return v end
   end
   return nil
end

---------------------------------------------------------------------------------------------------------------------
-- canonical form (mirrored exactly by aoc/ui/perf_probe/v178_census.js)

local function _esc(s)
   return (s:gsub('[%c"\\]', function(ch)
      if ch == '"' then return '\\"' end
      if ch == '\\' then return '\\\\' end
      return string.format('\\u%04x', ch:byte())
   end))
end

local function _is_array(t)
   local n = 0
   for _ in pairs(t) do n = n + 1 end
   if n == 0 then return false end
   for i = 1, n do if t[i] == nil then return false end end
   return true
end

local function _canon(v, out, depth)
   local t = type(v)
   if t == 'nil' then out[#out + 1] = 'null'
   elseif t == 'boolean' then out[#out + 1] = v and 'true' or 'false'
   elseif t == 'number' then
      -- '%d' goes through a 32-bit long on Windows; '%.0f' is exact for every integer below 1e15
      if v == 0 then out[#out + 1] = '0'
      elseif v == math.floor(v) and v > -1e15 and v < 1e15 then out[#out + 1] = string.format('%.0f', v)
      else out[#out + 1] = string.format('%.6f', v) end
   elseif t == 'string' then out[#out + 1] = '"' .. _esc(v) .. '"'
   elseif t == 'table' then
      assert(depth < 32, 'canonical depth exceeded')
      if _is_array(v) then
         out[#out + 1] = '['
         for i = 1, #v do
            if i > 1 then out[#out + 1] = ',' end
            _canon(v[i], out, depth + 1)
         end
         out[#out + 1] = ']'
      else
         local keys = {}
         for k in pairs(v) do keys[#keys + 1] = tostring(k) end
         table.sort(keys)
         local lookup = {}
         for k, x in pairs(v) do lookup[tostring(k)] = x end
         out[#out + 1] = '{'
         for i, k in ipairs(keys) do
            if i > 1 then out[#out + 1] = ',' end
            out[#out + 1] = '"' .. _esc(k) .. '":'
            _canon(lookup[k], out, depth + 1)
         end
         out[#out + 1] = '}'
      end
   else
      out[#out + 1] = '"<' .. t .. '>"'
   end
end

function V178.canonical(v)
   local out = {}
   _canon(v, out, 0)
   return table.concat(out)
end

function V178.digest(s)
   local h = 5381
   for k = 1, #s do h = (h * 33 + s:byte(k)) % 4294967296 end
   return string.format('%08x', h)
end

-- The first-party projection: categories whole, merchants reduced to the fields the shipped UI reads.
function V178.project(categories, merchants)
   local pm = {}
   for key, m in pairs(merchants or {}) do
      local p = { category = m.category, is_exclusive = m.is_exclusive, min_city_tier = m.min_city_tier,
                  required_stall = m.required_stall }
      if type(m.shop_info) == 'table' then p.shop_info = { name = m.shop_info.name } end
      pm[key] = p
   end
   return { categories = categories, merchants = pm }
end

-- Byte counts, part sizes and digests of the live payload, computed on request only.
function V178.measure(svc)
   _c.measures = _c.measures + 1
   local categories, merchants = svc._categories, svc._all_merchants
   local m = { ready = (categories ~= nil and merchants ~= nil) and 1 or 0 }
   if m.ready == 0 then return m end
   local full = V178.canonical({ categories = categories, merchants = merchants })
   local proj = V178.canonical(V178.project(categories, merchants))
   local cats = V178.canonical(categories)
   local shops = 0
   local merchants_n, exclusives, with_shop = 0, 0, 0
   for _, x in pairs(merchants) do
      merchants_n = merchants_n + 1
      if x.is_exclusive then exclusives = exclusives + 1 end
      if type(x.shop_info) == 'table' then
         with_shop = with_shop + 1
         shops = shops + #V178.canonical(x.shop_info)
      end
   end
   local categories_n = 0
   for _ in pairs(categories) do categories_n = categories_n + 1 end
   m.full_bytes, m.proj_bytes, m.categories_bytes, m.shop_info_bytes = #full, #proj, #cats, shops
   m.full_digest, m.proj_digest = V178.digest(full), V178.digest(proj)
   m.merchants, m.exclusives, m.with_shop_info, m.categories = merchants_n, exclusives, with_shop, categories_n
   return m
end

---------------------------------------------------------------------------------------------------------------------

local function _post(self, t0, ...)
   local t1 = t0 and _now_us() or nil
   _c.exited = _c.exited + 1
   local ok = pcall(function()
      _c.calls = _c.calls + 1
      if t1 then
         local us = t1 - t0
         _c.timed = _c.timed + 1
         _c.handler_wall_us = _c.handler_wall_us + us
         if us > _c.handler_max_us then _c.handler_max_us = us end
      end
      local cats, merch = rawget(self, '_categories'), rawget(self, '_all_merchants')
      if not rawequal(cats, _st.last_categories) or not rawequal(merch, _st.last_merchants) then
         _c.identity_changes = _c.identity_changes + 1
         _st.last_categories, _st.last_merchants = cats, merch
      end
   end)
   if not ok then _c.err = _c.err + 1 end
   return ...
end

function V178.arm(MS)
   assert(type(MS) == 'table', 'MercantileService missing')
   assert(rawget(MS, '_aoc_v178') == nil, 'already installed')
   local f = MS.get_all_mercantile_data_command
   local o, w = _owner(f, PIN)
   assert(o, 'get_all_mercantile_data_command foreign: ' .. tostring(w))
   rawset(MS, '_aoc_v178', true)
   MS.get_all_mercantile_data_command = function(self, session, response, ...)
      _c.entered = _c.entered + 1
      return _post(self, _now_us(), f(self, session, response, ...))
   end
   _st.owner = o
   _st.armed = true
   return o
end

function V178.is_armed() return _st.armed end
function V178.unreturned() return _c.entered - _c.exited end

local function _summary(tag)
   log:always('V178CENSUS %s calls=%d handler_wall_us=%d max_us=%d timed=%d identity_changes=%d unreturned=%d measures=%d err=%d',
      tag, _c.calls, _c.handler_wall_us, _c.handler_max_us, _c.timed, _c.identity_changes, V178.unreturned(), _c.measures, _c.err)
end
V178._summary = _summary

function V178.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v178_census', false) ~= true then
      log:always('PATCH v178_census SKIPPED (default off; census only)')
      return
   end
   local owner = nil
   local ok, err = pcall(function()
      local MS = radiant.mods.require('stonehearth_ace.services.server.mercantile.mercantile_service')
      owner = V178.arm(MS)
   end)
   log:always('PATCH v178_census %s', ok and ('INSTALLED (read-only: merchant-catalogue RPC calls, handler wall, payload identity; canonical bytes on request; owner=' .. tostring(owner) .. ')')
      or ('SKIPPED err=' .. tostring(err)))
   if not ok then return end
   pcall(function() require('lib.perf_counters').register('v178', _c) end)
   local done, interval = false, nil
   interval = radiant.set_realtime_interval('aoc v178 census summary', 60000, function()
      if done then return end
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      _summary(finished and 'FINAL' or 'SUMMARY')
      if finished then
         done = true
         if interval then interval:destroy(); interval = nil end
      end
   end)
end

return V178
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 245e0874
