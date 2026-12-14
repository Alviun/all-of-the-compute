--[[
   V-511 (gate v511_fix, default ON, SP-only via lib.mp_gate; kill switch mods.aoc.v511_fix=false). Repair contract
   G1093 (2026-10-10); replaces the earlier board-lookup guard.

   ACE's Buff:_create_buff (monkey_patches/ace_buff.lua:106-108) posts the buff's sticky bulletin on every
   _create_buff, and stock Buff.post_activate runs _create_buff on RESTORE as well (buff.lua:85-91). ACE's
   _create_bulletin (:136-152) then overwrites `_sv.added_bulletin` with a new board entry: the saved bulletin keeps
   standing without the reference, and a warning the player closed comes back on every load. Sunstroke and frostbite
   carry the JSON.

   What a load does with a saved reference is decided from the saved objects alone (type, rawget and the two known
   classes; no board lookup and no call on the saved bulletin):
     OWN      a complete ACE buff bulletin (the Bulletin class, plain saved variables, id, creation time, sticky, the
              close callback, the buff's current type and title) whose callback owner is this buff and whose zoom and
              i18n entity are this buff's entity. ACE assigns the reference only after the whole publication chain
              returned, so it witnesses a past publication, not that the bulletin still stands on the board. The
              reference is kept and nothing is posted.
     FOREIGN  the same complete form owned by ANOTHER buff (another uri or another entity). Policy (Alviun, G-1080):
              the reference is dropped without touching that bulletin and this buff is quarantined for its lifetime
              (no post on this or a later load). Done in activate, before stock's possible destroy (:63) could
              destroy the other owner's bulletin.
     UNKNOWN  anything else, a board id replacement or a mere entity difference included: the reference stays,
              nothing is posted, nothing is claimed.
   Without a saved reference a valid witness means "published or quarantined in this buff's lifetime" and the load
   posts nothing; without a witness (a buff that never published, a save from before this fix) ACE publishes as shipped.

   Witness: _sv._aoc_v511_w = { v = 1, uri, entity, posted = true } or { ..., quarantine = true }; valid only with this
   version, this buff's uri and entity and a literal true. Written after ACE's whole publication returned, with a
   recognised OWN reference, or with the quarantine. The earlier _aoc_v511_dismissed flag is not a witness.

   Two slots, installed together or not at all, after V-634 (which pins the stock activate):
     Buff.activate          restore only: classifies a saved reference and commits the witness or the quarantine
                            with one mark_changed before the captured activate. While that call or the captured
                            activate runs, a nested activate of the same buff returns nil and a nested
                            _create_bulletin posts nothing. A mark_changed that raises propagates unchanged and the
                            next activate repeats it once. A buff whose saved state changed under the call, or that
                            was destroyed under it, is left as it is (no captured activate).
     Buff._create_bulletin  the captured ACE body behind the rules above; a fresh buff posts exactly as ACE.
   Not covered: a publication that raises after the board took the bulletin and before ACE stored the reference
   (ACE's own partial post) leaves that bulletin without a reference, as shipped.
]]

local V630 = require 'patches.v630_legacylist'   -- body_hash only

local V511 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v511'))
local _installed = false
local _waited = false
local _c = { posts = 0, legacy_posts = 0, kept = 0, cell_kept = 0, witness_kept = 0, cell_witness_kept = 0,
             quarantine_kept = 0, unknown_kept = 0, foreign_quarantined = 0, witnesses = 0, nested_activate = 0,
             debt_no_post = 0, dirty_throws = 0, dirty_retries = 0, retry_spent = 0, invalid = 0, destroyed = 0,
             delivered = 0 }
V511.counters = _c
V511._in_cell = false

local WITNESS = '_aoc_v511_w'
local W_VERSION = 1
local BUFF_PATH = 'stonehearth.components.buffs.buff'
local BULLETIN_PATH = 'stonehearth.services.server.bulletin_board.bulletin'
-- { file, first line, last line, body hash }: Stonehearth release-949 and ACE 0.9.6.22
local PINS = {
   restore = { 'buff.lua', 39, 59, 'd0689b81:755' },
   activate = { 'buff.lua', 61, 83, '23381fff:1110' },
   post_activate = { 'buff.lua', 85, 91, '55824806:165' },
   stock_create_buff = { 'buff.lua', 93, 111, '15423f6e:710' },
   ace_create_buff = { 'ace_buff.lua', 66, 114, '01fa1117:2214' },
   ace_create_bulletin = { 'ace_buff.lua', 136, 152, 'a1d99e9b:925' },
   bulletin_create = { 'bulletin.lua', 20, 23, '0b8a65ff:245' },
   bulletin_set_sticky = { 'bulletin.lua', 64, 68, '7b70777c:214' },
   bulletin_add_i18n_data = { 'bulletin.lua', 80, 88, '07d9b1c7:304' },
   bulletin_set_callback_instance = { 'bulletin.lua', 199, 205, '33892503:347' },
}
V511.PINS = PINS

-- The two live classes, set by _wrap; classification compares metatables with them.
local _Buff, _Bulletin = nil, nil
-- Per-buff state of the activate transaction (runtime only): sv, uri, entity, ref, class, phase, active, retried.
-- An own bulletin points back at its buff, so a finished transaction leaves no entry and a refused one drops what
-- it captured: a value that reaches its key would keep the weak entry for the session.
local STATE = setmetatable({}, { __mode = 'k' })
V511._state = STATE

local function _basename(short_src)
   local s = tostring(short_src):gsub('\\', '/')
   return s:match('([^/]+)%.lua$') or s
end

local function _pin(fn, name)
   local p = PINS[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(_basename(d.short_src) .. '.lua' == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3],
      name .. ' drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = V630.body_hash(fn)
   assert(h == p[4], name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. p[4])
   return fn
end

local function _plain(t)
   return type(t) == 'table' and getmetatable(t) == nil
end

-- Identity first, then the engine's own equality, then the ids; a value that is no entity is never the same.
local function _same_entity(a, b)
   if a == nil or b == nil then return false end
   if rawequal(a, b) then return true end
   local ok, eq = pcall(function() return a == b end)
   if ok and eq == true then return true end
   local oka, ia = pcall(function() return a:get_id() end)
   local okb, ib = pcall(function() return b:get_id() end)
   return oka and okb and ia ~= nil and ia == ib
end

local function _new_witness(sv, kind)
   return { v = W_VERSION, uri = sv.uri, entity = sv._entity,
            posted = (kind == 'posted') or nil, quarantine = (kind == 'quarantine') or nil }
end

-- 'posted' | 'quarantine' | nil for the witness in these saved variables.
local function _witness(sv)
   local w = rawget(sv, WITNESS)
   if not _plain(w) or w.v ~= W_VERSION or type(w.uri) ~= 'string' or w.uri ~= sv.uri then return nil end
   if not _same_entity(w.entity, sv._entity) then return nil end
   if w.quarantine == true then return 'quarantine' end
   if w.posted == true then return 'posted' end
   return nil
end
V511._witness = _witness

-- 'own' | 'foreign' | 'unknown' (and why) for a saved reference; reads the saved objects only.
function V511._classify(self, sv, ref, info)
   if type(ref) ~= 'table' or _Bulletin == nil or getmetatable(ref) ~= _Bulletin then return 'unknown', 'not a bulletin' end
   local bsv = rawget(ref, '_sv')
   if not _plain(bsv) then return 'unknown', 'bulletin state' end
   if type(rawget(bsv, 'id')) ~= 'number' or type(rawget(bsv, 'creation_time')) ~= 'number' then return 'unknown', 'id' end
   if rawget(bsv, 'sticky') ~= true or type(rawget(bsv, 'type')) ~= 'string' then return 'unknown', 'sticky or type' end
   local data, i18n = rawget(bsv, 'data'), rawget(bsv, 'i18n_data')
   if not _plain(data) or not _plain(i18n) then return 'unknown', 'payload' end
   if rawget(data, 'notification_closed_callback') ~= '_on_closed' or rawget(data, 'title') == nil then return 'unknown', 'payload' end
   local owner = rawget(bsv, 'callback_instance')
   if type(owner) ~= 'table' or getmetatable(owner) ~= _Buff then return 'unknown', 'owner' end
   local osv = rawget(owner, '_sv')
   if not _plain(osv) or type(osv.uri) ~= 'string' then return 'unknown', 'owner state' end
   if rawequal(owner, self) then
      -- ours when it is the bulletin this buff publishes now, about this buff's entity
      if not _plain(info) then return 'unknown', 'no bulletin data' end
      if rawget(bsv, 'type') ~= (info.type or 'alert') or rawget(data, 'title') ~= info.title then return 'unknown', 'payload differs' end
      if not _same_entity(rawget(data, 'zoom_to_entity'), sv._entity) or not _same_entity(rawget(i18n, 'entity'), sv._entity) then
         return 'unknown', 'entity differs'
      end
      return 'own', ''
   end
   -- another instance is another owner only when its buff or its entity is positively another one
   if rawequal(osv, sv) or (osv.uri == sv.uri and _same_entity(osv._entity, sv._entity)) then return 'unknown', 'same buff, other instance' end
   return 'foreign', ''
end

local function _is_cell(sv)
   return V511._in_cell or rawget(sv, '_aoc_v511_cell') == true
end

-- A restore that posted nothing where ACE posted again: booked, and one bounded receipt per VM outside a cell.
local function _kept(sv, how)
   if _is_cell(sv) then
      if how == 'reference' then _c.cell_kept = _c.cell_kept + 1 else _c.cell_witness_kept = _c.cell_witness_kept + 1 end
      return
   end
   if how == 'reference' then _c.kept = _c.kept + 1 else _c.witness_kept = _c.witness_kept + 1 end
   if _c.delivered == 0 then
      _c.delivered = 1
      log:always('V511 DELIVERED #1 restored buff %s posted no second sticky bulletin (%s; ACE posted a new one on every load and dropped the saved reference)',
         tostring(sv.uri), how == 'reference' and 'its saved bulletin is kept' or 'it was published before the save')
   end
end

local function _finish(self, st, ok, ...)
   st.active = false
   st.phase = 'DONE'
   STATE[self] = nil
   if not ok then error((...), 0) end
   return ...
end

-- A transaction that ends without the captured activate keeps its phase (nothing is posted for this buff) only.
local function _refuse(st, phase)
   st.active = false
   st.phase = phase
   st.sv, st.entity, st.ref = nil, nil, nil
end

-- The two bodies over the captured originals; exposed through _wrap for the offline test.
local function _make(old_activate, old_create, MPG)
   local function activate(self, ...)
      if MPG.latched() then return old_activate(self, ...) end   -- SP-only
      if rawget(self, '_is_restore') ~= true then return old_activate(self, ...) end
      local st = STATE[self]
      if st ~= nil and st.active then
         -- re-entered from this buff's own mark_changed or captured activate: deferred, nothing runs
         _c.nested_activate = _c.nested_activate + 1
         return nil
      end
      local sv = rawget(self, '_sv')
      if not _plain(sv) then return old_activate(self, ...) end
      if st ~= nil and (st.phase == 'DETACHED_UNCOMMITTED' or st.phase == 'WITNESS_UNCOMMITTED') then
         -- an earlier mark_changed raised: one repeat, never a second
         if st.retried then
            _c.retry_spent = _c.retry_spent + 1
            return nil
         end
         st.retried = true
         _c.dirty_retries = _c.dirty_retries + 1
      else
         STATE[self] = nil
         local ref = rawget(sv, 'added_bulletin')
         if ref == nil then return old_activate(self, ...) end
         local json = rawget(self, '_json')
         local class = V511._classify(self, sv, ref, type(json) == 'table' and json.bulletin or nil)
         if class == 'unknown' then return old_activate(self, ...) end
         if class == 'own' and _witness(sv) == 'posted' then return old_activate(self, ...) end
         st = { sv = sv, uri = sv.uri, entity = sv._entity, ref = ref, class = class, active = false, retried = false }
         -- raw writes before the first outside call
         if class == 'foreign' then
            rawset(sv, WITNESS, _new_witness(sv, 'quarantine'))
            rawset(sv, 'added_bulletin', nil)
            st.phase = 'DETACHED_UNCOMMITTED'
         else
            rawset(sv, WITNESS, _new_witness(sv, 'posted'))
            st.phase = 'WITNESS_UNCOMMITTED'
         end
         STATE[self] = st
      end
      st.active = true
      -- V301-EXEMPT: rethrown unchanged; the uncommitted state stays for the one repeat above.
      local okd, errd = pcall(function() self.__saved_variables:mark_changed() end)
      if not okd then
         st.active = false
         _c.dirty_throws = _c.dirty_throws + 1
         error(errd, 0)
      end
      -- compare-and-continue: the same saved variables, buff and entity, and exactly what was written above
      local cur = rawget(self, '_sv')
      local same = rawequal(cur, st.sv) and cur.uri == st.uri and rawequal(cur._entity, st.entity)
      if same and st.class == 'foreign' then
         same = rawget(cur, 'added_bulletin') == nil and _witness(cur) == 'quarantine'
      elseif same then
         same = rawequal(rawget(cur, 'added_bulletin'), st.ref) and _witness(cur) == 'posted'
      end
      if not same then
         _refuse(st, 'INVALID')
         _c.invalid = _c.invalid + 1
         return nil
      end
      if rawget(self, '__destroyed') then
         _refuse(st, 'DESTROYED')
         _c.destroyed = _c.destroyed + 1
         return nil
      end
      if st.class == 'foreign' then
         _c.foreign_quarantined = _c.foreign_quarantined + 1
      else
         _c.witnesses = _c.witnesses + 1
      end
      st.phase = 'COMMITTED'
      -- V301-EXEMPT: the captured activate runs once with the guard still up; its error is rethrown unchanged.
      return _finish(self, st, pcall(old_activate, self, ...))
   end

   local function create_bulletin(self, bulletin_info)
      if MPG.latched() then return old_create(self, bulletin_info) end   -- SP-only
      local sv = rawget(self, '_sv')
      if not _plain(sv) then return old_create(self, bulletin_info) end
      local st = STATE[self]
      if st ~= nil then
         -- under this buff's own activate, or with its transaction not completed: nothing is published
         _c.debt_no_post = _c.debt_no_post + 1
         return
      end
      if rawget(self, '_is_restore') == true then
         local ref = rawget(sv, 'added_bulletin')
         if ref ~= nil then
            -- a saved reference is never overwritten
            if V511._classify(self, sv, ref, bulletin_info) == 'own' then
               _kept(sv, 'reference')
            else
               _c.unknown_kept = _c.unknown_kept + 1
            end
            return
         end
         local w = _witness(sv)
         if w == 'posted' then
            _kept(sv, 'witness')
            return
         elseif w == 'quarantine' then
            _c.quarantine_kept = _c.quarantine_kept + 1
            return
         end
         _c.legacy_posts = _c.legacy_posts + 1
      end
      old_create(self, bulletin_info)
      _c.posts = _c.posts + 1
      -- the witness only after ACE's whole publication returned and stored its reference
      if rawequal(rawget(self, '_sv'), sv) and rawget(sv, 'added_bulletin') ~= nil then
         rawset(sv, WITNESS, _new_witness(sv, 'posted'))
         self.__saved_variables:mark_changed()
      end
   end

   return activate, create_bulletin
end

-- Pins the chain and installs both slots, or neither; exposed for the offline test.
function V511._wrap(Buff, Bulletin, MPG)
   assert(type(Buff) == 'table' and type(Bulletin) == 'table', 'Buff or Bulletin missing')
   assert(rawget(Buff, '_aoc_v511') == nil, 'already patched')
   local old_create = _pin(Buff._create_bulletin, 'ace_create_bulletin')
   local old_activate = Buff.activate
   if rawget(Buff, '_aoc_v634') == true then
      -- V-634 owns the outer activate; its captured originals are the stock bodies
      local o = rawget(Buff, '_aoc_v634_old')
      assert(type(o) == 'table' and type(old_activate) == 'function'
         and _basename(debug.getinfo(old_activate, 'S').short_src) == 'v634_soulfireduration', 'activate is not V-634 over stock')
      _pin(o.activate, 'activate')
      _pin(o.post_activate, 'post_activate')
   else
      _pin(old_activate, 'activate')
      _pin(Buff.post_activate, 'post_activate')
   end
   _pin(Buff.restore, 'restore')
   _pin(Buff._create_buff, 'ace_create_buff')
   _pin(Buff._ace_old__create_buff, 'stock_create_buff')
   _pin(Bulletin.create, 'bulletin_create')
   _pin(Bulletin.set_sticky, 'bulletin_set_sticky')
   _pin(Bulletin.add_i18n_data, 'bulletin_add_i18n_data')
   _pin(Bulletin.set_callback_instance, 'bulletin_set_callback_instance')

   local new_activate, new_create = _make(old_activate, old_create, MPG)
   _Buff, _Bulletin = Buff, Bulletin
   Buff._aoc_v511 = true
   Buff._aoc_v511_old = { activate = old_activate, create_bulletin = old_create }
   -- V301-EXEMPT: both slots or neither; the fault is rethrown after the originals are back.
   local ok, err = pcall(function()
      Buff.activate = new_activate
      Buff._create_bulletin = new_create
      assert(rawget(Buff, 'activate') == new_activate and rawget(Buff, '_create_bulletin') == new_create, 'a slot did not take')
   end)
   if not ok then
      if rawget(Buff, 'activate') == new_activate then Buff.activate = old_activate end
      if rawget(Buff, '_create_bulletin') == new_create then Buff._create_bulletin = old_create end
      Buff._aoc_v511, Buff._aoc_v511_old = nil, nil
      _Buff, _Bulletin = nil, nil
      error(err, 0)
   end
   return true
end

function V511.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   if radiant.util.get_config('v511_fix', true) ~= true then
      _installed = true
      log:always('PATCH v511_fix SKIPPED (kill switch mods.aoc.v511_fix=false)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      _installed = true
      log:always('PATCH v511_fix SKIPPED (ACE not present; stock buffs post no bulletin)')
      return
   end
   -- V-634 pins the stock Buff.activate, so this module wraps the slot after it. The server list names this module
   -- at its old place and again after V634Fix; the first call waits while V-634 is still to come.
   if not _waited and radiant.util.get_config('v634_fix', true) ~= false then
      local okB, B = pcall(function() return radiant.mods.require(BUFF_PATH) end)
      if okB and type(B) == 'table' and rawget(B, '_aoc_v634') == nil then
         _waited = true
         return
      end
   end
   _installed = true
   local ok, err = pcall(function()
      V511._wrap(radiant.mods.require(BUFF_PATH), radiant.mods.require(BULLETIN_PATH), require 'lib.mp_gate')
   end)
   if not ok then
      log:always('PATCH v511_fix SKIPPED err=%s', tostring(err))
      return
   end
   log:always('PATCH v511_fix INSTALLED (a restored buff keeps its saved sticky bulletin and posts no second one; a published or closed warning is not posted again by a load; a reference to another buff\'s bulletin is dropped untouched; unknown saved state is left alone; fresh buffs post as ACE)')
   pcall(function() require('lib.perf_counters').register('v511', _c) end)
end

return V511
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 949610c0
