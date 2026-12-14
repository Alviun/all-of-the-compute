--[[
   V-119 Settings Apply, server side. Two separately switchable parts:

     mods.aoc.v119_title_routing  -- default ON, kill switch =false: a title criterion change no longer re-selects
                                     another player's titles
     mods.aoc.v119_server_noop    -- opt-in, default off: AceClientState:set_gameplay_settings (unchanged since G-847)
     (the client Apply-diff, ui/perf_probe/v119_apply_diff.js, is parked and off)

   Title part. ACE's handler (settings_call_handler.lua:42-44) drops the session and broadcasts the criterion on
   global `radiant`. Every TitlesComponent listens (titles_component.lua:20), and _select_new_title (:163-191) uses the
   BROADCAST criterion for its entity, whoever owns it. Every OK in the settings screen sends the call, changed or
   not (settings.js:640-661), so in multiplayer one player's OK re-selects every other player's titles with the
   sender's criterion.

   Mechanism. Stock's listener, its event, its payload and its teardown are untouched, and this part owns no
   listener (G-847's four defects were listener ownership and the Apply order; neither exists here). Two wrappers:
     - the handler keeps the sender's player id in M._sender while the stock body runs -- its trigger is the
       synchronous one (radiant/modules/entities.lua:132-133 relies on the same) -- and clears it on every exit path;
     - _select_new_title, called with a criterion inside such a broadcast for an entity that belongs to ANOTHER
       player kingdom (not the sender, not an NPC faction), returns without re-selecting: that player's titles stay
       on the criterion they were selected with.
   Everything else runs the stock body: the sender's own entities, NPC factions' entities, a newly earned title (no
   criterion), a broadcast fired by anyone but the handler (no sender), an unknown sender or owner. A world with one
   player kingdom is never filtered.

   Multiplayer gate: both wrappers take lib.mp_gate's first branch like every server fix. With the default
   mods.aoc.mp_all_fixes the gate never latches (lib/mp_gate.lua:34-51), so the filter is active in a multiplayer
   session, which is where it acts; with mp_all_fixes=false the latch hands both bodies to stock.

   Server no-op (G-846 #3: bound to the approved forms only): a mod subtree
   is diff-ELIGIBLE only when the mod is in the locked ACE schema
   (data/gameplay_settings/gameplay_settings.json, loaded at install),
   every field key is a schema field of that mod, and every field is a
   table whose keys are the schema's own metadata keys plus `value`/`name`
   (the client adds `name` at settings.js:1197). Eligible subtrees are
   compared DEEPLY against the stored ones -- every field, metadata
   included, both directions so a removed field counts. Identical eligible
   subtrees are dropped. EVERYTHING else -- foreign mods, unknown fields,
   unknown metadata keys, non-table shapes -- is forwarded to the UNCHANGED
   stock body verbatim, identical or not. All eligible identical and
   nothing to forward => nothing is called: no overwrite, no event.

   Composition: V-121 wraps settings_call_handler host_only handlers and the bulk command; the title handler is not
   host_only and the server no-op sits one layer below the handler, so the parts compose in either order. V-126
   replaces _get_highest_renown_title only.

   Offline: tools/tests/v119_settings_apply.test.lua on the game's own Lua VM.
]]

local M = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v119'))

local _c = {
   -- server no-op
   bulk_calls = 0, bulk_stock = 0, bulk_noop = 0, bulk_partial = 0,
   mods_identical = 0, mods_changed = 0, unknown_shape = 0, depth_exceeded = 0,
   foreign_forwarded = 0, unknown_field_forwarded = 0,
   -- title part
   handler_calls = 0, unknown_sender = 0, passed = 0, filtered = 0, cell_filtered = 0, delivered = 0,
   err = 0,
}
M.counters = _c

M.DEPTH_CAP = 32
M.SCHEMA_PATH = '/stonehearth_ace/data/gameplay_settings/gameplay_settings.json'
-- Keys a stored/received field may carry beyond the schema's own metadata:
-- `value` (the setting) and `name` (added by the client at settings.js:1197).
M.EXTRA_FIELD_KEYS = { value = true, name = true }
-- The locked schema, loaded at install (offline tests set it directly).
M._schema = nil

-- Exact span of the body the server no-op wraps (G-845 pin).
M.SPANS = {
   set_gameplay_settings = { file = 'ace_client_state.lua', from = 47, to = 75 },
}
-- The two ACE bodies the title part wraps: { file tail, first line, last line, 'hash:len' }.
M.PIN_HANDLER = { 'stonehearth_ace/call_handlers/settings_call_handler.lua', 42, 44, '6bc7e404:294' }
M.PIN_SELECT = { 'stonehearth_ace/components/titles/titles_component.lua', 163, 191, '66647228:1264' }

M._deps = { mpg = nil }
M._gates = { noop = false, title = false }
-- The player whose settings call is being broadcast right now; nil outside the handler.
M._sender = nil
-- Raised by the harness around its own calls: such traffic is booked apart and spends no receipt.
M._cell_active = false
local _installed = false
local _title_on = false

local function _mp()
   local mpg = M._deps.mpg
   return mpg ~= nil and mpg.latched()
end

-- ---------------------------------------------------------------- pins
local function _span_of(fn)
   local d = debug.getinfo(fn, 'S')
   if type(d) ~= 'table' then return nil end
   return (tostring(d.source or ''):gsub('\\', '/')), d.linedefined, d.lastlinedefined
end

local function _pinned(fn, pin)
   if type(fn) ~= 'function' then return false, 'not a function' end
   local src, a, b = _span_of(fn)
   if not src then return false, 'no debug info' end
   if not src:find('/' .. pin.file, 1, true) then
      return false, string.format('%s foreign: %s', pin.file, src)
   end
   if a ~= pin.from or b ~= pin.to then
      return false, string.format('%s moved: %s@%d-%d (want %d-%d)', pin.file, src, a, b, pin.from, pin.to)
   end
   return true
end
M._pinned = _pinned

local function _body_pinned(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end
M._body_pinned = _body_pinned

-- ---------------------------------------------------------- deep equal
-- Order-independent structural equality over plain tables. Both directions
-- are walked so a key present on one side only is a difference. Depth is
-- capped; exceeding it is reported as "different", never as "equal".
local function _deep_equal(a, b, depth)
   if a == b then return true end
   local ta, tb = type(a), type(b)
   if ta ~= tb then return false end
   if ta ~= 'table' then return false end
   depth = depth or 0
   if depth >= M.DEPTH_CAP then
      _c.depth_exceeded = _c.depth_exceeded + 1
      return false
   end
   for k, va in pairs(a) do
      if not _deep_equal(va, b[k], depth + 1) then return false end
   end
   for k in pairs(b) do
      if a[k] == nil then return false end
   end
   return true
end
M.deep_equal = _deep_equal

-- ------------------------------------------------- server no-op seam
-- Is this received subtree one of the forms the contract approved?
-- mod in the locked schema, every field a schema field, every field a
-- table whose keys are that field's schema metadata keys plus value/name.
function M.eligible_subtree(schema, mod, mod_settings)
   if type(schema) ~= 'table' or type(mod_settings) ~= 'table' then return false, 'shape' end
   local spec = schema[mod]
   if type(spec) ~= 'table' then return false, 'foreign_mod' end
   for field, entry in pairs(mod_settings) do
      local fspec = spec[field]
      if type(fspec) ~= 'table' then return false, 'unknown_field' end
      if type(entry) ~= 'table' then return false, 'shape' end
      for k in pairs(entry) do
         if fspec[k] == nil and not M.EXTRA_FIELD_KEYS[k] then return false, 'unknown_field' end
      end
   end
   return true
end

-- Classify an incoming bulk against the stored settings.
--   'stock'   -> unknown top-level shape; caller passes the ORIGINAL to stock
--   'noop'    -> every subtree eligible and identical; caller does nothing
--   'partial' -> a NEW table holding the changed eligible subtrees AND every
--                non-eligible subtree verbatim (foreign/unknown always reach
--                stock, identical or not)
function M.filter_changed(existing, incoming, schema)
   schema = schema or M._schema
   if type(incoming) ~= 'table' or type(existing) ~= 'table' or type(schema) ~= 'table' then
      _c.unknown_shape = _c.unknown_shape + 1
      return 'stock', nil
   end
   local forward, any = {}, false
   for mod, mod_settings in pairs(incoming) do
      local ok, why = M.eligible_subtree(schema, mod, mod_settings)
      if not ok then
         if why == 'foreign_mod' then _c.foreign_forwarded = _c.foreign_forwarded + 1
         elseif why == 'unknown_field' then _c.unknown_field_forwarded = _c.unknown_field_forwarded + 1
         else _c.unknown_shape = _c.unknown_shape + 1 end
         forward[mod] = mod_settings
         any = true
      elseif _deep_equal(existing[mod], mod_settings) then
         _c.mods_identical = _c.mods_identical + 1
      else
         _c.mods_changed = _c.mods_changed + 1
         forward[mod] = mod_settings
         any = true
      end
   end
   if not any then return 'noop', nil end
   return 'partial', forward
end

function M.wrap_set_gameplay_settings(old)
   return function(self, settings)
      if _mp() then return old(self, settings) end
      _c.bulk_calls = _c.bulk_calls + 1
      local okAll, existing = pcall(function() return self:get_all_gameplay_settings() end)
      if not okAll then
         _c.err = _c.err + 1
         _c.bulk_stock = _c.bulk_stock + 1
         return old(self, settings)
      end
      local mode, payload = M.filter_changed(existing, settings)
      if mode == 'noop' then
         _c.bulk_noop = _c.bulk_noop + 1
         if _c.bulk_noop == 1 then
            log:always('V119 NOOP #1 identical gameplay settings bulk left stored subtrees and event untouched (player=%s)',
               tostring(self._sv and self._sv._player_id))
         end
         return
      end
      if mode == 'partial' then
         _c.bulk_partial = _c.bulk_partial + 1
         return old(self, payload)
      end
      _c.bulk_stock = _c.bulk_stock + 1
      return old(self, settings)
   end
end

-- ------------------------------------------------------------ title part
local function _player_of(session) return session.player_id end

-- Does the entity of this TitlesComponent belong to another player kingdom than the sender? Also returns the owner.
function M._other_player(inst, sender)
   local owner = inst._entity:get_player_id()
   if type(owner) ~= 'string' or owner == '' or owner == sender then return false, owner end
   local pop = stonehearth.population:get_population(owner)
   if not pop then return false, owner end
   return pop:is_npc() ~= true, owner
end

function M.wrap_title_handler(old)
   return function(self, session, response, criteria_change, ...)
      if _mp() then return old(self, session, response, criteria_change, ...) end
      local okp, pid = pcall(_player_of, session)
      if not okp or type(pid) ~= 'string' or pid == '' then
         -- unknown sender: the stock broadcast, nothing filtered, never a guessed player
         _c.unknown_sender = _c.unknown_sender + 1
         return old(self, session, response, criteria_change, ...)
      end
      _c.handler_calls = _c.handler_calls + 1
      local outer = M._sender
      M._sender = pid
      local r = { pcall(old, self, session, response, criteria_change, ...) }
      M._sender = outer
      if not r[1] then
         _c.err = _c.err + 1
         error(r[2], 0)
      end
      return unpack(r, 2, table.maxn(r))
   end
end

function M.wrap_select_new_title(old)
   return function(self, criteria_change, title, ...)
      if _mp() then return old(self, criteria_change, title, ...) end
      local sender = M._sender
      if sender == nil or criteria_change == nil then return old(self, criteria_change, title, ...) end
      local okq, other, owner = pcall(M._other_player, self, sender)
      if not okq then
         _c.err = _c.err + 1
         return old(self, criteria_change, title, ...)
      end
      if not other then
         _c.passed = _c.passed + 1
         return old(self, criteria_change, title, ...)
      end
      if M._cell_active then
         _c.cell_filtered = _c.cell_filtered + 1
         return
      end
      _c.filtered = _c.filtered + 1
      if _c.delivered == 0 then
         _c.delivered = 1
         log:always('V119 DELIVERED #1 the settings of %s left the titles of %s on their own criterion', tostring(sender), tostring(owner))
      end
   end
end

function M.state()
   return { installed = _title_on and 1 or 0, handler_calls = _c.handler_calls, unknown_sender = _c.unknown_sender, passed = _c.passed,
            filtered = _c.filtered, cell_filtered = _c.cell_filtered, delivered = _c.delivered, err = _c.err,
            latched = _mp() and 1 or 0 }
end

-- ------------------------------------------------------------- install
local function _install_noop()
   assert(type(M._schema) == 'table' and type(M._schema.stonehearth_ace) == 'table',
      'the gameplay settings schema is missing: the diff cannot be bound')
   local CS = radiant.mods.require('stonehearth.services.server.client_state.client_state')
   assert(type(CS) == 'table', 'ClientState missing')
   assert(rawget(CS, '_aoc_v119_noop') == nil, 'already patched')
   local live = CS.set_gameplay_settings
   local okp, why = _pinned(live, M.SPANS.set_gameplay_settings)
   assert(okp, 'set_gameplay_settings: ' .. tostring(why))
   assert(type(CS.get_all_gameplay_settings) == 'function', 'get_all_gameplay_settings missing')
   CS._aoc_v119_old_set_gameplay_settings = live
   CS.set_gameplay_settings = M.wrap_set_gameplay_settings(live)
   CS._aoc_v119_noop = true
end

local function _install_title()
   local SCH = radiant.mods.require('stonehearth_ace.call_handlers.settings_call_handler')
   assert(type(SCH) == 'table', 'SettingsCallHandler missing')
   local TC = radiant.mods.require('stonehearth_ace.components.titles.titles_component')
   assert(type(TC) == 'table', 'TitlesComponent missing')
   assert(rawget(SCH, '_aoc_v119_title') == nil and rawget(TC, '_aoc_v119_title') == nil, 'already patched')
   local h = rawget(SCH, 'title_selection_criteria_changed')
   local okh, whyh = _body_pinned(h, M.PIN_HANDLER)
   assert(okh, 'title handler is not the pinned ACE body: ' .. tostring(whyh))
   local sel = rawget(TC, '_select_new_title')
   local oks, whys = _body_pinned(sel, M.PIN_SELECT)
   assert(oks, '_select_new_title is not the pinned ACE body: ' .. tostring(whys))
   -- nothing changes until both pins held
   SCH._aoc_v119_old_title_handler = h
   SCH.title_selection_criteria_changed = M.wrap_title_handler(h)
   TC._aoc_v119_old_select_new_title = sel
   TC._select_new_title = M.wrap_select_new_title(sel)
   SCH._aoc_v119_title, TC._aoc_v119_title = true, true
end

function M.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if not rawget(_G, 'stonehearth_ace') then
      log:always('PATCH v119 SKIPPED (ACE not present)')
      return
   end
   M._gates.noop = radiant.util.get_config('v119_server_noop', false) == true
   M._gates.title = radiant.util.get_config('v119_title_routing', true) ~= false
   M._deps.mpg = require 'lib.mp_gate'

   if M._gates.noop then
      -- The locked schema bounds the server diff to the approved forms.
      local okS, schema = pcall(radiant.resources.load_json, M.SCHEMA_PATH)
      M._schema = (okS and type(schema) == 'table') and schema or nil
      local ok, err = pcall(_install_noop)
      log:always('PATCH v119_server_noop %s', ok
         and 'INSTALLED (identical mod subtrees dropped before the stock bulk body; all identical = no overwrite, no event; SP-only)'
         or ('SKIPPED err=' .. tostring(err)))
      if not ok then _c.err = _c.err + 1 end
   else
      log:always('PATCH v119_server_noop SKIPPED (default off)')
   end

   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v119_title_routing SKIPPED (patches disabled -- baseline mode)')
   elseif not M._gates.title then
      log:always('PATCH v119_title_routing SKIPPED (kill switch mods.aoc.v119_title_routing=false)')
   else
      local ok, err = pcall(_install_title)
      _title_on = ok
      log:always('PATCH v119_title_routing %s', ok
         and 'INSTALLED (a title criterion change re-selects no other player\'s titles; active in multiplayer unless mp_all_fixes=false)'
         or ('SKIPPED err=' .. tostring(err)))
      if not ok then _c.err = _c.err + 1 end
   end

   pcall(function() require('lib.perf_counters').register('v119', _c) end)
end

function M.report()
   log:always('V119 counters bulk=%d stock=%d noop=%d partial=%d identical=%d changed=%d unknown=%d | handler=%d unknown_sender=%d passed=%d filtered=%d cell_filtered=%d delivered=%d | err=%d',
      _c.bulk_calls, _c.bulk_stock, _c.bulk_noop, _c.bulk_partial, _c.mods_identical, _c.mods_changed, _c.unknown_shape,
      _c.handler_calls, _c.unknown_sender, _c.passed, _c.filtered, _c.cell_filtered, _c.delivered, _c.err)
end

return M
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 4e5e4885
