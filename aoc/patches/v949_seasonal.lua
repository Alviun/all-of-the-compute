--[[
   V-949 (gate v949_fix, default on; kill switch mods.aoc.v949_fix=false): the player chooses, per world, how each ACE
   seasonal event behaves: Follow ACE (default), Allow year-round, or Block new starts. Candledark, Frostfeast and
   Firstbloom only. The choice is saved with the world as plain data in the game master service
   (stonehearth.game_master._sv.aoc_v949; a game without AOC ignores it) and only the host may change it.

   ACE lists an event that is out of season under gm_index.inactive with a first wait that asks for city tier 99, and
   an event in season under campaigns with its real tier (0.9.6.22: all three inactive; 0.9.6.23: Frostfeast in season
   at tier 2). Since 0.9.6.23 each story also offers its season after the arrival and clears it at its end; those are
   later nodes of ACE's own story and nothing here touches them.
   Allow year-round:
   - CampaignCategoryManager:get_subtype_info answers the inactive entry (a copy) for that event, so the stock
     GameMaster:_start_campaign starts the original campaign with its own running/completed checks;
   - a save made while the event was inactive has no node_name -> subtype entry for it, so finishing would index nil;
     the missing entry is added, never overwritten;
   - the event's first wait checks its city_tier rule of value 99 as value 2 on a copy (the saved rule stays 99);
     every other rule, node and value goes to the current check (ACE's body or V-647's wrapper) unchanged.
   Block new starts: the event's first wait is denied; a story past its first wait continues. Follow ACE: untouched.
   Campaigns start after the stock _start_all_campaigns (new game, load) and right after the host changes the choice.
   Nothing polls: the first wait rechecks on its own interval. Recipes, crops, town tier 2, rewards, delays and the
   events' own dialogs stay as ACE has them; Firstbloom's own recipe gates are not lifted. Unknown shapes: SKIPPED.
]]

local V949 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v949'))
local _installed = false
V949._active = false

local _c = { started = 0, map_repaired = 0, lowered = 0, blocked = 0, sets = 0, rejected = 0, conflicts = 0,
             faults = 0, delivered = 0 }
V949.counters = _c

V949.MODES = { follow_ace = true, year_round = true, block_new = true }
-- next = the first wait's out edges: once one has run the story is underway
V949.EVENTS = {
   { key = 'candledark', name = 'Candledark', node = 'candledark',
     campaign = 'campaigns/candledark_ace/candledark_ace_campaign.json',
     wait = 'campaigns/candledark_ace/arcs/trigger/encounters/wait_for_requirements_met.json',
     next = { 'crossroads_check_none', 'crossroads_check_some' } },
   { key = 'frostfeast', name = 'Frostfeast', node = 'frostfeast',
     campaign = 'campaigns/frostfeast_ace/frostfeast_ace_campaign.json',
     wait = 'campaigns/frostfeast_ace/arcs/trigger/encounters/wait_for_requirements_met.json',
     next = { 'crossroads_check_none', 'crossroads_check_some' } },
   { key = 'firstbloom', name = 'Firstbloom', node = 'firstbloom',
     campaign = 'campaigns/firstbloom/firstbloom_campaign.json',
     wait = 'campaigns/firstbloom/arcs/trigger/encounters/wait_for_requirements_met.json',
     next = { 'delay_before_haru_arrival' } },
}
local _by_key, _by_wait, _by_subtype = {}, {}, {}
V949.GATE_FROM, V949.GATE_TO = 99, 2

local function _norm(p)
   if type(p) ~= 'string' then return nil end
   return (p:gsub('^file%(', ''):gsub('%)$', ''):gsub('\\', '/'):lower())
end

local function _ends(s, suffix)
   return s ~= nil and #s >= #suffix and s:sub(-#suffix) == suffix
end

-- Where the live index lists the event: 'active' (ACE or an activation mod already runs it), 'inactive' (AOC can make
-- it available), 'missing'. The subtype is whatever the index uses for the event's node and campaign file.
function V949.resolve(index)
   local out = {}
   for _, ev in ipairs(V949.EVENTS) do
      local r = { availability = 'missing' }
      for _, section in ipairs({ 'campaigns', 'inactive' }) do
         local list = type(index) == 'table' and index[section]
         if r.availability == 'missing' and type(list) == 'table' then
            for subtype, nodes in pairs(list) do
               local file = type(nodes) == 'table' and nodes[ev.node]
               if _ends(_norm(file), ev.campaign) then
                  r.availability = (section == 'campaigns') and 'active' or 'inactive'
                  r.subtype = subtype
                  break
               end
            end
         end
      end
      out[ev.key] = r
   end
   return out
end

local function _gm_service()
   local s = rawget(_G, 'stonehearth') and stonehearth.game_master
   return type(s) == 'table' and s or nil
end

function V949.policy()
   local s = _gm_service()
   local p = s and s._sv and s._sv.aoc_v949
   return type(p) == 'table' and p or {}
end

function V949.mode(key)
   local m = V949.policy()[key]
   return V949.MODES[m] and m or 'follow_ace'
end

local function _index_of(mgr)
   local idx = mgr and mgr._index
   if type(idx) ~= 'table' then idx = radiant.resources.load_json('stonehearth:data:gm_index') end
   return idx
end

local function _ev_state(gm, ev, subtype)
   local mgr = gm and gm._sv and gm._sv._campaign_mgr
   if not mgr then return 'no_town' end
   if not subtype then return 'unsupported' end
   if mgr:is_campaign_completed(subtype) then return 'finished' end
   if not mgr:get_running(subtype) then return 'not_started' end
   for _, edge in ipairs(ev.next) do
      local ok, ran = pcall(gm.has_node_ever_run, gm, subtype, 'trigger', edge)
      if ok and ran then return 'in_progress' end
   end
   return 'waiting'
end

-- Adds node -> subtype when the save lacks it; a different existing entry is reported, never replaced.
local function _repair_map(mgr, ev, subtype)
   local map = mgr._sv.node_name_to_subtype_map
   if type(map) ~= 'table' then return false end
   local cur = map[ev.node]
   if cur == nil then
      map[ev.node] = subtype
      mgr.__saved_variables:mark_changed()
      _c.map_repaired = _c.map_repaired + 1
      return true
   end
   if cur ~= subtype then _c.conflicts = _c.conflicts + 1 end
   return cur == subtype
end

-- Starts every year-round event that the index keeps inactive and that is neither running nor finished in this GM.
function V949.reconcile(gm)
   local mgr = gm and gm._sv and gm._sv._campaign_mgr
   if not mgr then return 0 end
   local res = V949.resolve(_index_of(mgr))
   local n = 0
   for _, ev in ipairs(V949.EVENTS) do
      local r = res[ev.key]
      if r.availability == 'inactive' and V949.mode(ev.key) == 'year_round' then
         _by_subtype[r.subtype] = ev
         if mgr:get_running(r.subtype) then
            _repair_map(mgr, ev, r.subtype)
         elseif not mgr:is_campaign_completed(r.subtype) and _repair_map(mgr, ev, r.subtype) then
            if gm:_start_campaign(r.subtype) == true then
               n = n + 1
               _c.started = _c.started + 1
               log:always('V949 started %s (%s) for %s: year-round chosen for this world', ev.name, r.subtype,
                  tostring(gm._sv.ctx and gm._sv.ctx.player_id))
            end
         end
      end
   end
   return n
end

local function _reconcile_all()
   local s = _gm_service()
   local n = 0
   for _, gm in pairs(s and s._sv and s._sv.game_masters or {}) do
      local ok, k = pcall(V949.reconcile, gm)
      if ok then n = n + (k or 0) else _c.faults = _c.faults + 1; log:always('V949 FAULT reconcile: %s', tostring(k)) end
   end
   return n
end
V949._reconcile_all = _reconcile_all

local function _host_ok(session)
   local ok, host = pcall(function() return _radiant.sim.get_host_player_id() end)
   return ok and host ~= nil and session ~= nil and session.player_id == host
end
V949._host_ok = _host_ok

-- The state the panel shows for one player: the world's choice per event and where that player's story is.
function V949.state(player_id, session)
   local s = _gm_service()
   local gm = s and s._sv and s._sv.game_masters and s._sv.game_masters[player_id]
   local mgr = gm and gm._sv and gm._sv._campaign_mgr
   local res = V949.resolve(_index_of(mgr))
   local events = {}
   for _, ev in ipairs(V949.EVENTS) do
      local r = res[ev.key]
      events[#events + 1] = { key = ev.key, name = ev.name, mode = V949.mode(ev.key), availability = r.availability,
                              subtype = r.subtype, state = _ev_state(gm, ev, r.subtype) }
   end
   return { ok = true, enabled = V949._active, is_host = session == nil or _host_ok(session), events = events }
end

-- Host only. Saves the choice with the world and starts what it allows at once.
function V949.set(session, key, mode)
   if not V949._active then return { ok = false, reason = 'disabled' } end
   if not _host_ok(session) then
      _c.rejected = _c.rejected + 1
      return { ok = false, reason = 'host_only' }
   end
   if not _by_key[key] or not V949.MODES[mode] then return { ok = false, reason = 'unknown' } end
   local s = _gm_service()
   if not (s and s._sv and s.__saved_variables) then return { ok = false, reason = 'no_game' } end
   local p = type(s._sv.aoc_v949) == 'table' and s._sv.aoc_v949 or {}
   p[key] = (mode ~= 'follow_ace') and mode or nil
   s._sv.aoc_v949 = p
   s.__saved_variables:mark_changed()
   _c.sets = _c.sets + 1
   log:always('V949 %s set to %s by %s', key, mode, tostring(session and session.player_id))
   _reconcile_all()
   return V949.state(session and session.player_id or 'player_1', session)
end

-- The event whose first wait this is, for its city_tier rule; nil for everything else.
local function _gate_event(node, name, rule)
   if name ~= 'city_tier' or type(rule) ~= 'table' or rule.item ~= 'city_tier' or rule.type ~= 'deny_if_less_than' then
      return nil
   end
   local sv = type(node) == 'table' and node._sv
   local p = _norm(type(sv) == 'table' and sv.json_path or nil)
   if not p then return nil end
   for suffix, ev in pairs(_by_wait) do
      if _ends(p, suffix) then return ev end
   end
   return nil
end
V949._gate_event = _gate_event

V949._cell_active = false   -- a cell's own probe never takes the receipt
local function _receipt(what)
   if _c.delivered == 0 and not V949._cell_active then
      _c.delivered = 1
      log:always('V949 DELIVERED #1 %s', what)
   end
end

local function _pin(fn, name, suffix, lo, hi)
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src):gsub('\\', '/')
   assert(src:find(suffix, 1, true) and d.linedefined == lo and d.lastlinedefined == hi,
      name .. ' moved: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
end

local function _install()
   local info = radiant.resources.load_json('/stonehearth_ace/version.json')
   assert(info and require('lib.ace_version').known(info.version, 'v949_seasonal'), require('lib.ace_version').why('v949_seasonal'))
   local GM = radiant.mods.require('stonehearth.services.server.game_master.controllers.game_master')
   local CCM = radiant.mods.require('stonehearth.services.server.game_master.controllers.util.campaign_category_manager')
   local Enc = radiant.mods.require('stonehearth.services.server.game_master.controllers.encounter')
   assert(type(GM) == 'table' and type(CCM) == 'table' and type(Enc) == 'table', 'game master classes missing')
   assert(rawget(GM, '_aoc_v949') == nil, 'already patched')
   _pin(GM._start_all_campaigns, '_start_all_campaigns', 'controllers/game_master.lua', 93, 100)
   _pin(GM._start_campaign, '_start_campaign', 'controllers/game_master.lua', 102, 134)
   _pin(CCM.get_subtype_info, 'get_subtype_info', 'util/campaign_category_manager.lua', 56, 58)
   _pin(CCM.get_subtype, 'get_subtype', 'util/campaign_category_manager.lua', 68, 70)
   assert(type(Enc.check_requirement_met) == 'function', 'Encounter.check_requirement_met missing')

   -- The first waits must still carry the shapes this module recognises.
   local res = V949.resolve(radiant.resources.load_json('stonehearth:data:gm_index'))
   local notes = {}
   for _, ev in ipairs(V949.EVENTS) do
      local w = radiant.resources.load_json('/stonehearth_ace/data/gm/' .. ev.wait, true, false)
      local rule = type(w) == 'table' and w.wait_for_requirements_met_info and w.wait_for_requirements_met_info.requirements
      rule = type(rule) == 'table' and rule.city_tier
      local ok = type(rule) == 'table' and rule.item == 'city_tier' and rule.type == 'deny_if_less_than'
         and w.in_edge == 'start' and res[ev.key].availability ~= 'missing'
      if ok then
         _by_key[ev.key] = ev
         _by_wait[ev.wait] = ev
      end
      notes[#notes + 1] = ev.key .. '=' .. (ok and (res[ev.key].availability .. '/tier' .. tostring(rule.value)) or 'unsupported')
   end
   assert(next(_by_key) ~= nil, 'no event in a known shape')

   GM._aoc_v949 = true
   local old_gsi = CCM.get_subtype_info
   CCM.get_subtype_info = function(self, subtype)
      local r = old_gsi(self, subtype)
      if r == nil and _by_subtype[subtype] and V949.mode(_by_subtype[subtype].key) == 'year_round' then
         local idx = self._index
         local list = type(idx) == 'table' and type(idx.inactive) == 'table' and idx.inactive[subtype]
         if type(list) == 'table' then
            local copy = {}
            for k, v in pairs(list) do copy[k] = v end
            return copy
         end
      end
      return r
   end

   local old_all = GM._start_all_campaigns
   GM._start_all_campaigns = function(self, ...)
      local r = old_all(self, ...)
      local ok, err = pcall(V949.reconcile, self)
      if not ok then _c.faults = _c.faults + 1; log:always('V949 FAULT reconcile: %s', tostring(err)) end
      return r
   end

   local old_check = Enc.check_requirement_met
   Enc.check_requirement_met = function(self, ctx, name, rule)
      local ev = name == 'city_tier' and _gate_event(self, name, rule) or nil
      if ev then
         local mode = V949.mode(ev.key)
         if mode == 'block_new' then
            _c.blocked = _c.blocked + 1
            return false
         elseif mode == 'year_round' and rule.value == V949.GATE_FROM then
            local copy = {}
            for k, v in pairs(rule) do copy[k] = v end
            copy.value = V949.GATE_TO
            _c.lowered = _c.lowered + 1
            _receipt(ev.name .. "'s first wait checked city tier " .. V949.GATE_TO .. ' instead of ' .. V949.GATE_FROM)
            return old_check(self, ctx, name, copy)
         end
      end
      return old_check(self, ctx, name, rule)
   end
   return table.concat(notes, ' ')
end

function V949.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v949_fix', true) == false then
      log:always('PATCH v949_fix SKIPPED (kill switch mods.aoc.v949_fix=false)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v949_fix SKIPPED (ACE not present; the seasonal events are ACE content)')
      return
   end
   local ok, notes = pcall(_install)
   if not ok then
      log:always('PATCH v949_fix SKIPPED err=%s', tostring(notes))
      return
   end
   V949._active = true
   pcall(function() require('lib.perf_counters').register('v949', _c) end)
   log:always('PATCH v949_fix INSTALLED (seasonal events per world: follow ACE, year-round or block new starts; host only; %s)', notes)
end

return V949
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 36374849
