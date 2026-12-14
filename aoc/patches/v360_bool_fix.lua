--[[
   V-360 boolean read-back (gate mods.aoc.v360_bool_fix, default on per C-720 / Codex G-1050, kill switch false;
   remoted, player-visible output; SP-only through lib.mp_gate). Server half of
   ui/perf_probe/v360_bool_fix.js; endpoint aoc:v360_bool_read (call_handlers/
   v360_bool_call_handler.lua).

   In a degraded session the native encoder drops every boolean of remoted JSON and the page
   sees null. The client sends, per object generation, the traced component uri, the entity
   id and component key that hold it, and the exact paths of the holes. This module answers
   from the authoritative datastore only:
     - entity = radiant.entities.get_entity(e), valid, get_id() == e;
     - comp = entity:get_component(c) must be a Lua component; its __saved_variables:get_id()
       must equal the uri id (the remoted object is exactly this datastore);
     - each path is walked in __saved_variables:get_data() through plain tables only (a
       controller would have been remoted as a uri, so a path cannot pass through one);
       only a boolean leaf is answered, everything else is '?' (unknown).
   The reply is ONE json_full string: the engine's encoder never sees the booleans. Nothing is
   written, nothing is cached, nothing is defaulted. MP latched -> 's':'mp' before any read.
]]

local V360Bool = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v360bool'))
local JSON = require 'lib.json_full'
local RF = require 'lib.runtime_fault'

local _installed = false
V360Bool._active = false
local MPG = nil

local _c = { requests = 0, items = 0, paths = 0, known = 0, unknown = 0, mp = 0, off = 0, bounds = 0, item_faults = 0 }
V360Bool.counters = _c

-- Mirrors the client's bounds; a request beyond them is refused whole.
local B = { MAX_ITEMS = 32, MAX_PATHS_ITEM = 128, MAX_PATHS_REQ = 1024, MAX_DEPTH = 24, MAX_KEY = 200 }
V360Bool.BOUNDS = B

local URI_PATTERN = '^object://game/(%d+)$'
local UNKNOWN = '?'

-- Seams (real by default; the offline test injects stand-ins).
-- MPG is required at install, before _active can become true.
V360Bool._deps = {
   latched = function() return MPG ~= nil and MPG.latched() end,
   active = function() return V360Bool._active end,
   get_entity = function(id) return radiant.entities.get_entity(id) end,
   diag = function() return radiant.util.get_config('v360_bool_diag', false) == true end,
}

local function _enc(t)
   local s = JSON.encode(t)
   if s == nil then
      return '{"s":"fault","v":1}'
   end
   return s
end

-- A controller (or anything holding saved variables) is remoted as its uri, never inline.
local function _plain(t)
   return type(t) == 'table' and rawget(t, '__saved_variables') == nil and rawget(t, '_sv') == nil
end

-- One step of a client path: numbers are JSON array indices (0-based, Lua sequences are
-- 1-based); strings are object keys, where a numeric-looking key may be a Lua number key.
-- Returns value, ok (ok=false means the step itself is not answerable).
local function _step(node, step)
   if type(step) == 'number' then
      if step < 0 or step ~= math.floor(step) then
         return nil, false
      end
      return rawget(node, step + 1), true
   end
   if type(step) ~= 'string' or #step > B.MAX_KEY then
      return nil, false
   end
   local v = rawget(node, step)
   if step:match('^%-?%d+$') then
      local w = rawget(node, tonumber(step))
      if v ~= nil and w ~= nil then
         return nil, false   -- both spellings present: the remoted key is ambiguous
      end
      if v == nil then
         v = w
      end
   end
   return v, true
end

local function _read_path(data, path)
   if type(path) ~= 'table' or #path == 0 or #path > B.MAX_DEPTH then
      return nil
   end
   local node = data
   for i = 1, #path do
      if not _plain(node) then
         return nil
      end
      local v, ok = _step(node, path[i])
      if not ok then
         return nil
      end
      node = v
   end
   if type(node) == 'boolean' then
      return node
   end
   return nil
end
V360Bool._read_path = _read_path

-- Resolves one item; never throws past its caller's pcall. `out.r` is aligned with item.p.
local function _read_item(item, deps, out)
   local u, e, c, p = item.u, item.e, item.c, item.p
   local uid = tonumber(u:match(URI_PATTERN) or '')
   if uid == nil or type(e) ~= 'number' or type(c) ~= 'string' or c == '' then
      out.s = 'bad_item'
      return
   end
   local entity = deps.get_entity(e)
   if entity == nil or not entity:is_valid() then
      out.s = 'no_entity'
      return
   end
   if entity:get_id() ~= e then
      out.s = 'entity_mismatch'
      return
   end
   local comp = entity:get_component(c)
   if type(comp) ~= 'table' then
      out.s = 'not_lua_component'
      return
   end
   local ds = comp.__saved_variables
   if ds == nil then
      out.s = 'no_datastore'
      return
   end
   if ds:get_id() ~= uid then
      out.s = 'id_mismatch'
      return
   end
   local data = ds:get_data()
   if type(data) ~= 'table' then
      out.s = 'no_data'
      return
   end
   for i = 1, #p do
      local v = _read_path(data, p[i])
      if v ~= nil then
         out.r[i] = v
         _c.known = _c.known + 1
      else
         _c.unknown = _c.unknown + 1
      end
   end
   out.s = 'ok'
end

-- Shape and size of the whole request; false refuses it before any read.
-- The engine's call dispatcher turns an RPC argument string that names an object ('object://game/N') into that
-- object (live 2026-10-07: u arrived as userdata), so u is accepted as the uri string or as the datastore itself and
-- normalized to the uri string; the datastore id check in _read_item stays the identity proof.
local function _uri_of(u)
   if type(u) == 'string' then return u end
   if type(u) ~= 'userdata' then return nil end
   local ok, id = pcall(function() return u:get_id() end)
   if ok and type(id) == 'number' then return 'object://game/' .. string.format('%d', id) end
   return nil
end

-- Returns ok plus, on a refusal, a short reason naming the shape that arrived (logged in the 'bounds' reply).
local function _valid(items)
   if type(items) ~= 'table' then
      return false, 'items type=' .. type(items)
   end
   if #items == 0 or #items > B.MAX_ITEMS then
      local k1 = next(items)
      return false, 'items n=' .. #items .. ' first_key=' .. tostring(k1) .. ' first_key_type=' .. type(k1)
   end
   local total = 0
   for i = 1, #items do
      local it = items[i]
      if type(it) ~= 'table' or (type(it.u) ~= 'string' and type(it.u) ~= 'userdata') or type(it.p) ~= 'table' then
         return false, 'item ' .. i .. ' type=' .. type(it) .. ' u=' .. type(type(it) == 'table' and it.u or nil) .. ' p=' .. type(type(it) == 'table' and it.p or nil)
      end
      local n = #it.p
      if n == 0 or n > B.MAX_PATHS_ITEM then
         return false, 'item ' .. i .. ' paths n=' .. n
      end
      total = total + n
   end
   if total > B.MAX_PATHS_REQ then
      return false, 'paths total=' .. total
   end
   return true
end

-- Endpoint body: returns the reply as one JSON string.
function V360Bool.read_json(items, deps)
   deps = deps or V360Bool._deps
   if deps.latched() then
      _c.mp = _c.mp + 1
      return _enc({ v = 1, s = 'mp' })
   end
   if not deps.active() then
      _c.off = _c.off + 1
      return _enc({ v = 1, s = 'off' })
   end
   _c.requests = _c.requests + 1
   local okV, whyV = _valid(items)
   if not okV then
      _c.bounds = _c.bounds + 1
      if _c.bounds <= 3 then log:always('V360BOOL bounds #%d %s', _c.bounds, tostring(whyV)) end
      return _enc({ v = 1, s = 'bounds' })
   end
   local out = {}
   for i = 1, #items do
      local item = items[i]
      local r = {}
      for k = 1, #item.p do
         r[k] = UNKNOWN
      end
      -- a private copy: the uri normalized to its string, never the engine-converted argument mutated
      item = { u = _uri_of(item.u) or '', e = item.e, c = item.c, p = item.p }
      local res = { u = item.u, s = 'fault', r = r }
      _c.items = _c.items + 1
      _c.paths = _c.paths + #item.p
      local ok, err = pcall(_read_item, item, deps, res)
      if not ok then
         _c.item_faults = _c.item_faults + 1
         RF.once('v360_bool.read_item', err)
         res.s = 'fault'
         for k = 1, #item.p do
            r[k] = UNKNOWN
         end
      end
      out[i] = res
   end
   return _enc({ v = 1, s = 'ok', diag = deps.diag() == true, items = out })
end

function V360Bool.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v360_bool_fix', true) == false then
      log:always('PATCH v360_bool_fix SKIPPED (kill switch mods.aoc.v360_bool_fix=false)')
      return
   end
   MPG = require 'lib.mp_gate'
   if MPG.latched() then
      log:always('PATCH v360_bool_fix SKIPPED (gate off: multiplayer session, sp-only)')
      return
   end
   V360Bool._active = true
   log:always('PATCH v360_bool_fix INSTALLED (read-only boolean read-back for traced Lua entity components; id-verified datastore, exact paths, json_full string reply)')
   pcall(function() require('lib.perf_counters').register('v360_bool', _c) end)
end

return V360Bool
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b8ebe09e
