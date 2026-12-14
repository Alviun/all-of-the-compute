--[[
   V-498 probe (gate mods.aoc.v498_probe, default OFF; route aoc:drive_v498 via
   cell_dispatch_handler.lua, harness only). Membership-neutral, read-only.

   Stock Inventory:_remove_alternate_forms (inventory.lua:1046-1067) passes an
   ENTITY to remove_item (:1055/:1063) while remove_item indexes the numeric
   `_sv._items[item_id]` (:615-616), so the alternate entry would survive --
   but only when the alternate form is already registered when the helper runs
   (G-786: normal creation/admission/transfer never establishes that; a
   natural producer is still unbound). This wrapper classifies every call
   BEFORE the unchanged stock body runs: which form arrived and whether the
   other form is already contained (`root_hit` / `iconic_hit` = the case the
   defect needs). Hits are logged with the caller (bounded), nothing is
   repaired. `selftest` drives the wrapper against a fake inventory with a
   real formed item from the world as the positive control.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v498probe'))
local _installed = false
local _c = { calls = 0, root_hit = 0, iconic_hit = 0, root_clean = 0, iconic_clean = 0, no_forms = 0, other = 0, err = 0 }
local _hits = {}
local _EF = nil

local function _classify(self, item)
   local root, iconic = _EF.get_forms(item)
   if not root then return 'no_forms' end
   if item == root then
      if iconic and self:contains_item(iconic) then return 'root_hit' end
      return 'root_clean'
   elseif item == iconic then
      if self:contains_item(root) then return 'iconic_hit' end
      return 'iconic_clean'
   end
   return 'other'
end

local function _wrapped(old, self, item)
   _c.calls = _c.calls + 1
   local okc, kind = pcall(_classify, self, item)
   if okc then
      _c[kind] = (_c[kind] or 0) + 1
      if kind == 'root_hit' or kind == 'iconic_hit' then
         local uri, id = '?', -1
         pcall(function() uri = item:get_uri(); id = item:get_id() end)
         local caller = ''
         pcall(function()
            local tb = debug.traceback('', 3) or ''
            caller = (tb:gsub('\n', ' | ')):sub(1, 400)
         end)
         if #_hits < 10 then
            _hits[#_hits + 1] = { kind = kind, uri = uri, id = id, caller = caller }
            log:always('V498PROBE hit #%d kind=%s item=%s(%d) caller=%s', #_hits, kind, uri, id, caller)
         end
      end
   else
      _c.err = _c.err + 1
   end
   return old(self, item)   -- membership-neutral: the stock body runs unchanged
end

function CELL.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v498_probe', false) ~= true then
      log:always('PATCH v498_probe SKIPPED (default off)')
      return
   end
   local ok, err = pcall(function()
      local INV = radiant.mods.require('stonehearth.services.server.inventory.inventory')
      assert(type(INV) == 'table' and type(INV._remove_alternate_forms) == 'function', 'Inventory._remove_alternate_forms missing')
      assert(rawget(INV, '_aoc_v498') == nil, 'already probed')
      local d = debug.getinfo(INV._remove_alternate_forms, 'S')
      assert(d.short_src:find('inventory', 1, true) and d.linedefined == 1046 and d.lastlinedefined == 1067,
         '_remove_alternate_forms drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
      _EF = radiant.mods.require('stonehearth.lib.entity_forms.entity_forms_lib')
      assert(type(_EF) == 'table' and type(_EF.get_forms) == 'function', 'entity_forms_lib.get_forms missing')
      local old = INV._remove_alternate_forms
      INV._aoc_v498 = true
      INV._aoc_v498_old = old
      INV._remove_alternate_forms = function(self, item) return _wrapped(old, self, item) end
   end)
   log:always('PATCH v498_probe %s', ok and 'INSTALLED (read-only classification before stock _remove_alternate_forms; hits logged, nothing repaired)' or ('SKIPPED err=' .. tostring(err)))
end

function CELL.state()
   local hits = {}
   for i, h in ipairs(_hits) do hits[i] = h.kind .. ':' .. h.uri .. '(' .. h.id .. ')' end
   return { ok = true, ok_n = 1, installed = _installed, calls = _c.calls, root_hit = _c.root_hit, iconic_hit = _c.iconic_hit,
            root_clean = _c.root_clean, iconic_clean = _c.iconic_clean, no_forms = _c.no_forms, other = _c.other, err = _c.err,
            hits = table.concat(hits, ' | ') }
end

-- Positive control: a REAL formed item from the world (read-only) is offered to
-- the wrapper with a FAKE inventory whose contains_item reports the other form
-- as present; the counter must register the hit and the stock body must call
-- the fake's remove_item exactly once, with the ENTITY (the :1055/:1063 shape).
function CELL.selftest()
   local INV = radiant.mods.require('stonehearth.services.server.inventory.inventory')
   if rawget(INV, '_aoc_v498') ~= true then return { ok = false, ok_n = 0, err = 'probe not installed' } end
   local carrier, root, iconic, made = nil, nil, nil, nil
   pcall(function()
      local inv = stonehearth.inventory:get_inventory('player_1')
      for _, item in pairs(inv:get_all_items() or {}) do
         if item and item:is_valid() then
            local r, i = _EF.get_forms(item)
            if r and i then carrier, root, iconic = item, r, i; break end
         end
      end
   end)
   if not carrier then
      -- No formed item in the inventory (the harness village holds only logs):
      -- the control brings its own formed carrier and destroys it afterwards.
      -- The fake inventory never touches the world.
      pcall(function()
         made = radiant.entities.create_entity('stonehearth:furniture:comfy_bed')
         local r, i = _EF.get_forms(made)
         if r and i then carrier, root, iconic = made, r, i end
      end)
   end
   if not carrier then
      if made and made:is_valid() then pcall(radiant.entities.destroy_entity, made) end
      return { ok = false, ok_n = 0, err = 'no formed carrier (inventory scan and own comfy_bed both failed)' }
   end
   local fake = { removed = {}, contains = 0 }
   function fake:contains_item(e) self.contains = self.contains + 1; return true end
   function fake:remove_item(x, opts) self.removed[#self.removed + 1] = { arg_type = type(x), is_entity = (type(x) == 'userdata'), id = (type(x) == 'userdata' and x:get_id() or tostring(x)) } end
   local h0, i0 = _c.root_hit, _c.iconic_hit
   local okr, errr = pcall(function() INV._remove_alternate_forms(fake, root) end)
   local oki, erri = pcall(function() INV._remove_alternate_forms(fake, iconic) end)
   local out = { ok = okr and oki, ok_n = (okr and oki) and 1 or 0, err = tostring(errr or '') .. tostring(erri or ''),
                 carrier = carrier:get_uri(), root_id = root:get_id(), iconic_id = iconic:get_id(),
                 d_root_hit = _c.root_hit - h0, d_iconic_hit = _c.iconic_hit - i0,
                 fake_removes = #fake.removed, fake_remove_entity_args = 0, fake_contains_calls = fake.contains }
   for _, r in ipairs(fake.removed) do if r.is_entity then out.fake_remove_entity_args = out.fake_remove_entity_args + 1 end end
   out.carrier_source = made and 'created' or 'inventory'
   if made and made:is_valid() then pcall(radiant.entities.destroy_entity, made) end
   log:always('V498PROBE selftest ok=%s carrier=%s source=%s d_root_hit=%d d_iconic_hit=%d fake_removes=%d entity_args=%d',
      tostring(out.ok), out.carrier, out.carrier_source, out.d_root_hit, out.d_iconic_hit, out.fake_removes, out.fake_remove_entity_args)
   return out
end

function CELL.drive(cmd, arg)
   assert(cmd == 'state' or cmd == 'selftest', 'unknown command')
   return CELL[cmd](arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1a6d7415
