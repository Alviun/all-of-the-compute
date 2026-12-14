--[[
   V-588 (P8, blue; client-local, default on since its fix/control cells (C720), kill switch mods.aoc.v588_fix=false): ACE's box-move tool
   (call_handlers/resource_call_handler.lua, client endpoints box_move :15-39 and move_item :168-182, manifest
   8512-8518) starts the chain with move_item(1) but listens only for its failure, and every move_item starts the next
   index without forwarding that call's result. A completed chain therefore resolves only the last move_item RPC: the
   box_move response (the JS tool deferred, ACE stonehearth_client.js:1264-1277) never resolves, so the tool neither
   re-arms nor plays its sound, and a cancel on the second or a later item never reaches it (the tip stays up).

   Fix: pinned replicas of both bodies with exactly the terminal forwarding: box_move's move_item(1) done -> its own
   response:resolve(result); each recursive move_item(index + 1) done -> its own response:resolve(result) and fail ->
   its own response:reject(result). Unchanged: the outer 'canceled' / 'no entities' / 'no region' rejections, the
   'move_item failed' placement rejection, the empty-index true, the selector setup, the RPCs, the item order and the
   number of moves. Every closure owns exactly the response it was created with; nothing intercepts _radiant.call.

   Shared list: the two ACE bodies share one reassigned file-local upvalue (boxed_entities, :13). The game sandbox
   has no debug.getupvalue/setupvalue (radiant/lib/check_sandbox.lua:18,23), so the original cell cannot be reached;
   the two replicas share one module-local cell instead and are published together after every guard, marker last.
   The install refuses while any selection tool is active, so no chain an original started can be adopted. The
   originals stay referenced (V588.orig_box_move / orig_move_item) and are never called.

   Client-local: the endpoints run in each client's own VM, so there is no MPGate branch (CLAUDE.md fix-closure
   rule 6); no multiplayer parity is claimed. Nothing is saved.

   Receipt: one bounded `V588 DELIVERED #1` the first time, outside a cell, a forwarded result gives the box response
   a terminal the original would have left pending (the box resolve, or a later item's rejection forwarded through
   move_item(1)). Chains under V588._cell_active or over an entity in V588.cell_ids book cell counters instead.
]]

local V588 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v588'))
local Color4 = _radiant.csg.Color4
local _installed = false
local _c = { box_calls = 0, box_terminals = 0, box_resolved = 0, box_canceled = 0, box_no_entities = 0,
             box_no_region = 0, move_calls = 0, move_terminals = 0, move_ends = 0, move_failed = 0,
             fwd_resolve = 0, fwd_reject = 0, cell_forwards = 0, delivered = 0 }
V588.counters = _c
V588._cell_active = false
V588.cell_ids = {}   -- fixture entity ids a cell created: their chains never consume the receipt

local CLASS = 'stonehearth_ace.call_handlers.resource_call_handler'
local RCH = 'call_handlers/resource_call_handler.lua'
local PINS = {
   box_move = { RCH, 15, 39, 'ae375fdb:2128' },
   move_item = { RCH, 168, 182, '1c350563:854' },
   box_get_commandable_entities = { RCH, 131, 166, 'fa72e4d1:1810' },
}
V588.PINS = PINS

function V588.body_hash(fn)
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

local function _pin(fn, name)
   local p = PINS[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower()
   assert(src:sub(-#p[1]) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3],
      name .. ' drifted: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = V588.body_hash(fn)
   assert(h == p[4], name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. p[4])
end

-- true when the chain belongs to a cell (flag up, or one of its entities is a cell fixture)
local function _is_cell(entities)
   if V588._cell_active then return true end
   if next(V588.cell_ids) == nil or type(entities) ~= 'table' then return false end
   for _, e in pairs(entities) do
      local ok, id = pcall(function() return e:get_id() end)
      if ok and id ~= nil and V588.cell_ids[id] then return true end
   end
   return false
end

-- Books a forwarded terminal after the response accepted it. `top` marks the box-level outcome the original left
-- pending; only that one may emit the receipt.
local function _forwarded(top, entities, what)
   if _is_cell(entities) then
      _c.cell_forwards = _c.cell_forwards + 1
      return
   end
   if top and _c.delivered == 0 then
      _c.delivered = 1
      local n = 0
      if type(entities) == 'table' then n = #entities end
      log:always('V588 DELIVERED #1 box move %s reached the tool response (%d item(s) in the box)', what, n)
   end
end

-- The shared list (ACE :13 boxed_entities); written only by the box replica, read only by the move replica.
local _boxed = {}

-- ACE resource_call_handler.lua:15-39; the only change is the done forward on move_item(1).
function V588.box_move(self, session, response)
   _c.box_calls = _c.box_calls + 1
   stonehearth.selection:select_xz_region(stonehearth.constants.xz_region_reasons.BOX_MOVE)
      :set_max_size(50)
      :require_supported(false)
      :use_outline_marquee(Color4(0, 255, 0, 32), Color4(0, 255, 0, 255))
      :set_cursor('stonehearth:cursors:move_cursor')
      :allow_unselectable_support_entities(true)
      :done(function(selector, box)
            _radiant.call('stonehearth_ace:box_get_commandable_entities', box, {'stonehearth:commands:move_item'}, true)
               :done(function(result)
                  local entities = result.entities
                  _boxed = entities
                  _radiant.call('stonehearth_ace:move_item', 1)
                     :done(function(r)
                        response:resolve(r)
                        _c.box_terminals = _c.box_terminals + 1
                        _c.box_resolved = _c.box_resolved + 1
                        _forwarded(true, entities, 'completion')
                     end)
                     :fail(function(result)
                        response:reject('canceled')
                        _c.box_terminals = _c.box_terminals + 1
                        _c.box_canceled = _c.box_canceled + 1
                     end)
               end)
               :fail(function(result)
                  response:reject('no entities')
                  _c.box_terminals = _c.box_terminals + 1
                  _c.box_no_entities = _c.box_no_entities + 1
               end)
         end)
      :fail(function(selector)
            response:reject('no region')
            _c.box_terminals = _c.box_terminals + 1
            _c.box_no_region = _c.box_no_region + 1
         end)
      :go()
end

-- ACE resource_call_handler.lua:168-182; the recursive call now forwards its done and fail to this response.
function V588.move_item(self, session, response, index)
   _c.move_calls = _c.move_calls + 1
   local entity = _boxed[index]

   if entity then
      _radiant.call('stonehearth:choose_place_item_location', entity)
         :done(function(result)
            _radiant.call('stonehearth_ace:move_item', index + 1)
               :done(function(r)
                  response:resolve(r)
                  _c.move_terminals = _c.move_terminals + 1
                  _c.fwd_resolve = _c.fwd_resolve + 1
                  _forwarded(false, _boxed, 'completion')
               end)
               :fail(function(r)
                  response:reject(r)
                  _c.move_terminals = _c.move_terminals + 1
                  _c.fwd_reject = _c.fwd_reject + 1
                  -- move_item(1) rejecting is what turns the box response into 'canceled'
                  _forwarded(index == 1, _boxed, 'cancellation from a later item')
               end)
         end)
         :fail(function(result)
            response:reject('move_item failed')
            _c.move_terminals = _c.move_terminals + 1
            _c.move_failed = _c.move_failed + 1
         end)
   else
      response:resolve(true)
      _c.move_terminals = _c.move_terminals + 1
      _c.move_ends = _c.move_ends + 1
   end
end

-- pending responses the replicas created and have not finished (0 after every chain ended)
function V588.pending()
   return _c.box_calls - _c.box_terminals, _c.move_calls - _c.move_terminals
end

local function _install()
   local H = radiant.mods.require(CLASS)
   assert(type(H) == 'table', 'ResourceCallHandler missing')
   assert(rawget(H, '_aoc_v588') == nil, 'already patched')
   local box, move = rawget(H, 'box_move'), rawget(H, 'move_item')
   _pin(box, 'box_move')
   _pin(move, 'move_item')
   _pin(rawget(H, 'box_get_commandable_entities'), 'box_get_commandable_entities')
   assert(Color4 ~= nil, 'Color4 missing')
   assert(type(_radiant.call) == 'function', '_radiant.call missing')
   local sel = stonehearth and stonehearth.selection
   assert(sel ~= nil and type(sel.is_tool_active) == 'function' and type(sel.select_xz_region) == 'function',
      'client selection service missing')
   local consts = stonehearth.constants and stonehearth.constants.xz_region_reasons
   assert(consts ~= nil and consts.BOX_MOVE ~= nil, 'BOX_MOVE reason missing')
   -- No adoption: a box chain started by an original reads the original's private list.
   assert(sel:is_tool_active() == false, 'a selection tool is already active')

   -- Nothing published until every guard held; both replicas together, the marker last.
   V588.orig_box_move, V588.orig_move_item = box, move
   H.box_move = V588.box_move
   H.move_item = V588.move_item
   H._aoc_v588 = true
end

function V588.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   local master = radiant.util.get_config('patches_enabled', true)
   if master == false then
      log:always('PATCH v588_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v588_fix', true) == false then
      log:always('PATCH v588_fix SKIPPED (kill switch mods.aoc.v588_fix=false)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v588_fix SKIPPED (ACE not present)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v588_fix %s', ok and 'INSTALLED (box move forwards each move_item result to its own response; the box tool resolves on completion and rejects on any later cancel; client-local)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v588', _c) end)
   end
end

return V588
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 6726c4ae
