--[[
   Stock PresenceClientService:is_non_npc indexes a missing player (player report 2026-09-20,
   release-949 x64, ACE + AOC):

      ...client/presence_client/presence_client_service.lua:273: attempt to index field '?' (a nil value)
        at is_non_npc
        at aoc/patches/v181_toast.lua:91 (_update)
        at ace_expendable_resources_renderer.lua:39

   THE DEFECT IS STOCK's, at presence_client_service.lua:267-274:

      function PresenceClientService:is_non_npc(player_id)
         if not self._presence_datastore then
            return false
         end
         local data = self._presence_datastore:get_data()
         return data.players[player_id].is_non_npc      -- <- no player -> nil index

   `data.players` only carries the player ids the presence datastore publishes. Stock ships
   has_player (:259-265) for exactly this question and uses it before is_non_npc in
   pathfinder_renderer.lua:86 and hilight_service.lua:163, but is_non_npc itself does not, and
   three first-party readers call it unguarded with an arbitrary entity's player id:
   ace_expendable_resources_renderer.lua:84 (ACE's own _update), zone_renderer.lua:227 and the
   stock renderer's own path. Any entity owned by a player id absent from the datastore (npc
   factions such as `animals`/`goblins`, a player who left, an early frame before the datastore
   is populated) throws while a toast or zone hud is being drawn.

   V-181's replica of ACE's _update copies ACE's line verbatim (v181_toast.lua:91 == ACE :84), so
   the report names our file; the throw is inside stock's body and happens identically without AOC
   through ACE's own _update. Guarding only our replica would leave ACE's and the two renderers'
   call sites throwing, so the guard goes where the defect is.

   Form: one wrapper on the live class's is_non_npc (client VM). It answers false when the player
   id has no entry (the same answer the field would have carried: absent presence data is not a
   non-npc player) and otherwise delegates to the captured stock body -- which keeps the datastore
   check, the get_data() call and the field read, so a real entry answers exactly as stock does.
   `has_player` is not reused (it calls get_data() a second time); the check is the one raw index
   stock is missing. Unknown body shape keeps stock with a SKIPPED row. Client-only: the service
   exists in the client VM, so there is no MPGate branch (the server never runs this file).

   With ACE 0.9.6.22 the live is_non_npc is ACE's own (ace_presence_client_service.lua:72-83), which answers false
   for a player without an entry: that body is left as it is and the row says so. The wrapper is for the game
   without ACE (and an ACE whose body is the stock one).

   Gate v181b_fix, default ON, kill switch mods.aoc.v181b_fix=false. One bounded
   `V181B DELIVERED #1` receipt the first time a real missing player is answered instead of thrown.
]]

local V181B = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v181b'))
local _installed = false
local _c = { calls = 0, missing_player = 0, no_datastore = 0, delivered = 0, errors = 0 }
V181B.counters = _c
-- Provenance: a cell drives the same wrapper; counted apart, never the receipt.
V181B._in_cell = false
V181B._cell_missing = 0

local FILE = 'presence_client_service'

local function _pin(cls, name, lo, hi)
   local fn = rawget(cls, name)
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.short_src):gsub('\\', '/')
   assert(src:find(FILE, 1, true) and d.linedefined == lo and d.lastlinedefined == hi,
      name .. ' drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   return fn
end

-- Wraps the live class; exposed for the offline suite.
function V181B._wrap(PCS, old)
   assert(type(PCS) == 'table', 'PresenceClientService missing')
   assert(rawget(PCS, '_aoc_v181b') == nil, 'already patched')
   PCS._aoc_v181b = true
   PCS._aoc_v181b_old = old

   PCS.is_non_npc = function(self, player_id)
      _c.calls = _c.calls + 1
      -- Stock's own first branch; without the datastore there is nothing to index.
      local ds = self._presence_datastore
      if not ds then
         _c.no_datastore = _c.no_datastore + 1
         return false
      end
      local ok, players = pcall(function()
         local data = ds:get_data()
         return data and data.players
      end)
      if not ok then
         _c.errors = _c.errors + 1
         return old(self, player_id)   -- an unexpected datastore shape stays stock's problem
      end
      if players == nil or players[player_id] == nil then
         -- The one raw index stock is missing: no entry means no non-npc player.
         if V181B._in_cell then
            V181B._cell_missing = V181B._cell_missing + 1
         else
            _c.missing_player = _c.missing_player + 1
            if _c.delivered == 0 then
               _c.delivered = 1
               log:always('V181B DELIVERED #1 is_non_npc answered false for player %s, which has no presence entry (stock indexed the missing entry and threw)', tostring(player_id))
            end
         end
         return false
      end
      return old(self, player_id)
   end
end

-- ACE's own guarded body in the slot (0.9.6.22)
V181B.ACE_BODY = { 'ace_presence_client_service', 72, 83 }
local function _is_ace_body(fn)
   if type(fn) ~= 'function' then return false end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.short_src):gsub('\\', '/')
   local p = V181B.ACE_BODY
   return src:find(p[1], 1, true) ~= nil and d.linedefined == p[2] and d.lastlinedefined == p[3]
end

local function _install()
   local PCS = radiant.mods.require('stonehearth.services.client.presence_client.presence_client_service')
   assert(type(PCS) == 'table', 'PresenceClientService missing')
   if _is_ace_body(rawget(PCS, 'is_non_npc')) then return 'ace' end
   -- has_player is pinned too: it is the shape this guard restores, and a drift there means the
   -- file changed under us even when is_non_npc still matches.
   _pin(PCS, 'has_player', 259, 265)
   local old = _pin(PCS, 'is_non_npc', 267, 274)
   V181B._wrap(PCS, old)
end

function V181B.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true
   if radiant.util.get_config('v181b_fix', true) == false then
      log:always('PATCH v181b_fix SKIPPED (kill switch mods.aoc.v181b_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v181b_fix SKIPPED err=%s', tostring(err))
      return
   end
   if err == 'ace' then
      log:always('PATCH v181b_fix SKIPPED (ACE 0.9.6.22 answers a player without a presence entry itself; only the game without ACE needs the fix)')
      return
   end
   log:always('PATCH v181b_fix INSTALLED (is_non_npc answers false for a player without a presence entry instead of indexing nil)')
   pcall(function()
      require('lib.perf_counters').register('v181b', _c)
   end)
end

return V181B
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file d46f8988
