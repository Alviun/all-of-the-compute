--[[
   V-518 (P6; G-913 source pre-GO; gate mods.aoc.v518_fix, default ON since 2026-10-02 -- C-720 rule 1 after the fix +
   control load pair cells_fix_20261002_083548 / cells_control_20261002_083851; kill switch mods.aoc.v518_fix=false):
   ACE's DonationDialogEncounter:start (ace_donation_dialog_encounter.lua:74-77) binds a NON-saved
   _active_duration_listener to the bulletin's 'stonehearth:bulletin:on_remove_bulletin_timer'. Nothing restores
   it: after a load the persistent bulletin timer still fires (ace_bulletin.lua:25-30 triggers the event, then
   stock removes the bulletin), but no listener calls _destroy_bulletin, so the timed donation never reaches its
   out edge (5h Ent tree cleanup, 6h Amberstones reputation) and the arc waits forever.

   Fix, at the persistent expiry producer only (no readiness guess, watcher, timer or new deadline):
     expiry     Bulletin:_on_remove_bulletin_timer, BEFORE the ACE body triggers the async event: when the bulletin's
                persisted callback_instance is a live instance of the exact Donation class that still owns this
                bulletin, has a supported ctx and an initialized journal, and has NO listener, bind the missing
                listener once (listen_once, the same event) into the original _active_duration_listener slot, so
                ACE's destroy still releases it. A registration that throws leaves the owner UNCERTAIN (never
                registered again) and is reported; the original expiry always runs. The rebound callback is a no-op
                once MP latched (the restored stock path had no listener) or when the owner/bulletin was replaced.
     terminal   _destroy_bulletin under a persisted journal `_sv._aoc_v518_terminal` ({} or {id, state}): the
                bulletin id is written (state inflight) before the original runs, so a duplicate or re-entrant
                call for the same bulletin never triggers the next edge twice; success -> done, a throw ->
                uncertain (re-raised, never replayed). A persistence fault in the preflight mark_changed aborts
                before any mutation. No journal (an object created before the patch) -> the whole original.
     initialize the captured original, then the journal declared as {} so Persistence keeps it (a save omits the
                empty table; restore keeps the declared default).
   MPGate.latched() is the first branch of every wrapper (delegates to the captured original). Bodies are pinned
   (span + string.dump hash); any drift keeps stock with one SKIPPED row.

   Receipt: one bounded `V518 DELIVERED #1` the first time a rebound listener's terminal completed. A donation
   created by the cell carries `cell = true` in its journal (it survives the save), so cell traffic never books it.

   Addendum 2026-12-11 (Hunter, on at 117 of 353 installs): Hunter mixes its own start into the class, an older ACE body
   that sets the bulletin's active duration but never binds the expiry listener, so with Hunter every timed donation
   (Hunter's own weekly hunt reward, 2 days, among them) leaves the board unclaimed without reaching its out edge, also
   without a load. That copy is a listed body (lib/reseat.lua RS.BODIES: file, span and string.dump hash of Hunter
   2025-06-18) and is accepted in place of ACE's start; nothing else changes: the expiry finds no listener and binds it
   as for a restored donation, so the arc goes on along the encounter's own out edge, the same edge a claimed reward
   takes. The fix wraps no start, so Hunter patching after AOC changes nothing here. mods.aoc.reseat_fix=false refuses
   the copy as before.
]]

local RS = require 'lib.reseat'

local V518 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v518'))
local MPGate = require 'lib.mp_gate'
local RF = require 'lib.runtime_fault'

local EVENT = 'stonehearth:bulletin:on_remove_bulletin_timer'
local JOURNAL = '_aoc_v518_terminal'
local UNCERTAIN = '_aoc_v518_bind_uncertain'

local BULLETIN = 'stonehearth.services.server.bulletin_board.bulletin'
local DONATION = 'stonehearth.services.server.game_master.controllers.encounters.donation_dialog_encounter'
-- debug.getinfo spans and V546.body_hash values (whole-file compile of the release-949 / ACE 0.9.6.22 sources)
local PINS = {
   expiry = { 'ace_bulletin.lua', 25, 30, '58f3f0f7:284' },
   stock_expiry = { 'bulletin.lua', 150, 155, '30a1d618:303' },
   initialize = { 'donation_dialog_encounter.lua', 12, 19, 'f84779f1:274' },
   terminal = { 'donation_dialog_encounter.lua', 154, 163, 'ad498d19:479' },
   start = { 'ace_donation_dialog_encounter.lua', 8, 90, '2c6cad6c:3751' },
   destroy = { 'ace_donation_dialog_encounter.lua', 117, 124, '03c1668c:216' },
}

local _installed = false
local _c = { rebound = 0, rebind_faults = 0, rebind_refused = 0, fired = 0, fired_mp = 0, fired_stale = 0,
             terminal = 0, terminal_dup = 0, terminal_uncertain = 0, terminal_delegated = 0,
             delivered = 0, cell_delivered = 0, err = 0 }
V518.counters = _c
-- Seams (real by default; the offline cell injects fakes).
V518._deps = {
   latched = function() return MPGate.latched() end,
   listen_once = function(obj, event, fn) return radiant.events.listen_once(obj, event, fn) end,
}

-- A plain initialized journal: {} or a finite nonnegative integer id with a known state; `cell` is an optional
-- provenance flag written by the cell.
local function _journal(o)
   local sv = type(o) == 'table' and o._sv
   local t = sv and sv[JOURNAL]
   if type(t) ~= 'table' or getmetatable(t) ~= nil then return nil end
   if t.cell ~= nil and t.cell ~= true then return nil end
   if t.id == nil then
      if t.state ~= nil then return nil end
      return t
   end
   if type(t.id) ~= 'number' or t.id < 0 or t.id % 1 ~= 0 then return nil end
   if t.state ~= 'inflight' and t.state ~= 'done' and t.state ~= 'uncertain' then return nil end
   return t
end
V518._journal = _journal

local function _supported_ctx(ctx)
   return type(ctx) == 'table' and ctx.arc ~= nil and ctx.encounter ~= nil and ctx.encounter_name ~= nil
end

function V518._on_rebound_expiry(owner, bulletin)
   if V518._deps.latched() then
      _c.fired_mp = _c.fired_mp + 1   -- the restored stock path had no listener
      return
   end
   if rawget(owner, '__destroyed') or not rawequal(owner._sv.bulletin, bulletin) then
      _c.fired_stale = _c.fired_stale + 1
      return
   end
   _c.fired = _c.fired + 1
   owner:_destroy_bulletin()
   local j = _journal(owner)
   if j and j.state == 'done' then
      if j.cell then
         _c.cell_delivered = _c.cell_delivered + 1
      elseif _c.delivered == 0 then
         _c.delivered = 1
         log:always('V518 DELIVERED #1 a timed donation without its expiry listener (lost in a load, or never bound by another mod\'s start) expired and reached its out edge through the rebound listener (bulletin %s)', tostring(j.id))
      end
   end
end

-- Binds the missing listener for `bulletin`'s Donation owner when every admission condition holds.
function V518._rebind(bulletin, D)
   local owner = bulletin._sv and bulletin._sv.callback_instance
   if type(owner) ~= 'table' or not rawequal(getmetatable(owner), D) then return end
   if rawget(owner, '__destroyed') or not rawequal(owner._sv.bulletin, bulletin) then return end
   if not _journal(owner) or not _supported_ctx(owner._sv.ctx) then return end
   if owner._active_duration_listener ~= nil then return end   -- a fresh listener exists: never replaced
   if rawget(owner, UNCERTAIN) then
      _c.rebind_refused = _c.rebind_refused + 1   -- a registration that threw is never retried
      return
   end
   rawset(owner, UNCERTAIN, true)
   local ok, h = pcall(V518._deps.listen_once, bulletin, EVENT, function()
      return V518._on_rebound_expiry(owner, bulletin)
   end)
   if not ok then
      _c.rebind_faults = _c.rebind_faults + 1
      RF.once('v518.listen', h)
      return
   end
   owner._active_duration_listener = h
   rawset(owner, UNCERTAIN, nil)
   _c.rebound = _c.rebound + 1
end

-- Installs the three wrappers on the live Bulletin (B) and Donation (D) classes whose bodies passed the pins.
function V518._install_on(B, D)
   assert(rawget(D, '_aoc_v518') == nil, 'already patched')
   local prev_expiry = B._on_remove_bulletin_timer
   local prev_init = D.initialize
   local prev_term = D._destroy_bulletin
   assert(type(prev_expiry) == 'function' and type(prev_init) == 'function' and type(prev_term) == 'function', 'bodies missing')
   D._aoc_v518 = true
   D.initialize = function(self, ...)
      if V518._deps.latched() then return prev_init(self, ...) end
      prev_init(self, ...)
      self._sv[JOURNAL] = {}
   end
   D._destroy_bulletin = function(self, ...)
      if V518._deps.latched() then return prev_term(self, ...) end
      local j = _journal(self)
      if not j then
         _c.terminal_delegated = _c.terminal_delegated + 1
         return prev_term(self, ...)
      end
      local b = self._sv.bulletin
      if not b then
         if j.id ~= nil then
            _c.terminal_dup = _c.terminal_dup + 1   -- this donation's terminal already ran
            return
         end
         _c.terminal_delegated = _c.terminal_delegated + 1
         return prev_term(self, ...)
      end
      local id = b:get_id()
      if j.id == id then
         _c.terminal_dup = _c.terminal_dup + 1
         return
      end
      self.__saved_variables:mark_changed()   -- preflight: a persistence fault aborts before any mutation
      if not rawequal(self._sv.bulletin, b) then return end
      j.id, j.state = id, 'inflight'
      local args = { n = select('#', ...), ... }
      local ok, r = xpcall(function() return prev_term(self, unpack(args, 1, args.n)) end,
         function(e) return debug.traceback(tostring(e), 2) end)
      if not ok then
         j.state = 'uncertain'
         _c.terminal_uncertain = _c.terminal_uncertain + 1
         error(r, 0)
      end
      j.state = 'done'
      _c.terminal = _c.terminal + 1
      return r
   end
   B._on_remove_bulletin_timer = function(self, ...)
      if V518._deps.latched() then return prev_expiry(self, ...) end
      local ok, err = pcall(V518._rebind, self, D)
      if not ok then
         _c.err = _c.err + 1
         RF.once('v518.rebind', err)
      end
      return prev_expiry(self, ...)
   end
end

local function _basename(short_src)
   local s = tostring(short_src):gsub('\\', '/')
   return (s:match('([^/]+)%.lua$') or s) .. '.lua'
end

function V518.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil, 'no dump' end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil, 'dump failed' end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil, 'unexpected size_t ' .. tostring(sizet) end
   local len = 0
   for i = sizet, 1, -1 do len = len * 256 + d:byte(12 + i) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil, 'empty body' end
   local h = 5381
   for i = 1, #body do
      h = (h * 33 + body:byte(i)) % 4294967296
   end
   return string.format('%08x:%d', h, #body)
end

local function _pin(fn, name)
   local p = PINS[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(_basename(d.short_src) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3],
      name .. ' drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = V518.body_hash(fn)
   assert(h == p[4], name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. p[4])
end

local function _install()
   local B = radiant.mods.require(BULLETIN)
   local D = radiant.mods.require(DONATION)
   assert(type(B) == 'table' and type(D) == 'table', 'Bulletin/Donation missing')
   _pin(B._on_remove_bulletin_timer, 'expiry')
   _pin(rawget(B, '_ace_old__on_remove_bulletin_timer'), 'stock_expiry')
   _pin(D.initialize, 'initialize')
   _pin(D._destroy_bulletin, 'terminal')
   -- ACE's start, or Hunter's listed copy of it (no listener bound: the expiry binds it)
   local copy = RS.known_copy(D.start)
   if not (copy and copy.mod == 'hunter') then _pin(D.start, 'start') end
   V518.start_owner = copy and copy.mod or 'ace'
   -- unclasslib keeps a user destroy as __user_destroy; ACE's mixin lands there and releases the listener slot
   _pin(rawget(D, '__user_destroy'), 'destroy')
   V518._install_on(B, D)
end

function V518.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v518_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v518_fix', true) == false then
      log:always('PATCH v518_fix SKIPPED (kill switch mods.aoc.v518_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v518_fix %s', ok and ('INSTALLED (timed donation expiry rebinds its missing listener after a load; terminal journal; MP delegates to stock'
      .. (V518.start_owner == 'hunter' and '; start is the listed copy of hunter, which binds none' or '') .. ')') or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v518', _c) end)
   end
end

return V518
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f9a53cf2
