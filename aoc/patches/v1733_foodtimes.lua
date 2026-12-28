--[[
   V-1733 Food keeps for a time one can guess (Alviun 2026-12-25/26; a choice on the Gameplay tab, "Food keeps longer or
   shorter by kind", mods.aoc.food_times, off by default, the host's in multiplayer; kill switch mods.aoc.v1733_fix=false;
   server; MPGate first; ACE only).

   Every food has a number of hours of its own (stonehearth:food_decay initial_decay) and ACE's service takes one away an
   hour, fewer in storage, in a cooler or a freezer (food_decay_service.lua:169-205, 241-273). The numbers do not hang
   together: carrots spoil before the next harvest is ripe, a stew keeps almost as long as dried meat.

   With the choice on, _get_decay_rate's answer is multiplied by the food's own time divided by the time in
   data/food_times/food_times.json (129 foods). No food file changes and nothing is written to a food, so food in an old
   save follows and the choice off gives ACE's times back at once. A food that is not in the table keeps its own time.
   Two more things belong to it, or the change is never noticed:
     * spoiled food, ten hours on the ground and two in storage in ACE, lies for a day in both;
     * at 20:00 one notice says what spoiled since the last one, only when something did (in memory only: what spoiled
       before a load is not told).
   The page half (ui/perf_probe/v1733_foodtimes.js) shows "Keeps about 14 days" with the food; it asks aoc:v1733_times.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1733'))
local _installed = false
local _c = { passes = 0, slowed = 0, hastened = 0, rotten = 0, spoiled = 0, notices = 0, faults = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V.TABLE = '/aoc/data/food_times/food_times.json'
V.SPOILED_HOURS = 24
V.NOTICE_HOUR = 20
V.on = false             -- read once per hour of the game
V.installed = false
V._days = nil            -- alias -> days
V._factor = {}           -- uri -> number, or false for a food that keeps its own time
V._spoiled = {}          -- player id -> { [display name] = number }

V._deps = {
   setting = function() return radiant.util.get_global_config('mods.aoc.food_times', false) == true end,
   hour = function() return stonehearth.calendar:get_time_and_date().hour end,
   plays = function(player_id) return player_id and player_id ~= '' and not stonehearth.player:is_player_npc(player_id) end,
   post = function(player_id) return stonehearth.bulletin_board:post_bulletin(player_id) end,
}

function V.wanted() return V.installed and not MPGate.latched() and V._deps.setting() end

function V.days()
   if not V._days then
      local t = {}
      for _, g in ipairs(radiant.resources.load_json(V.TABLE).groups) do
         for _, uri in ipairs(g.items) do t[uri] = g.days end
      end
      V._days = t
   end
   return V._days
end

-- what the hourly loss is multiplied by
function V.factor(uri, tuning)
   local f = V._factor[uri]
   if f == nil then
      f = false
      local days, life = V.days()[uri], tuning.initial_decay
      if days == 0 then
         f = 0
      elseif days and life and life.min and life.max then
         f = (life.min + life.max) / 2 / (days * 24)
      end
      V._factor[uri] = f
   end
   return f
end

-- a food in its spoiled form: ACE names them all so and gives them no form of their own to turn into
local function is_spoiled(uri, tuning)
   return tuning.rotten_entity_alias == nil and tuning.initial_decay ~= nil and uri:find(':rotten:', 1, true) ~= nil
end

function V.rate(uri, tuning, rate, base)
   if is_spoiled(uri, tuning) then
      _c.rotten = _c.rotten + 1
      return base * tuning.initial_decay.max / V.SPOILED_HOURS
   end
   local f = V.factor(uri, tuning)
   if not f then return rate end
   if f < 1 then _c.slowed = _c.slowed + 1 else _c.hastened = _c.hastened + 1 end
   return rate * f
end

function V.note(player_id, name)
   if not name or not V._deps.plays(player_id) then return end
   local t = V._spoiled[player_id] or {}
   V._spoiled[player_id] = t
   t[name] = (t[name] or 0) + 1
   _c.spoiled = _c.spoiled + 1
end

-- the notice: the three kinds most of which spoiled, and how many portions of other kinds
function V.notice(player_id, spoiled)
   local rows, rest = {}, 0
   for name, n in pairs(spoiled) do rows[#rows + 1] = { name = name, n = n } end
   table.sort(rows, function(a, b) if a.n ~= b.n then return a.n > b.n end return a.name < b.name end)
   for i = 4, #rows do rest = rest + rows[i].n end
   local key = rest > 0 and 'more' or tostring(#rows)
   local bulletin = V._deps.post(player_id)
   bulletin:set_type('info'):set_data({ title = 'i18n(aoc:food_times.spoiled_' .. key .. ')' }):set_active_duration('8h')
   for i = 1, math.min(3, #rows) do
      bulletin:add_i18n_data('food' .. i, rows[i].name)
      bulletin:add_i18n_data('count' .. i, rows[i].n)
   end
   bulletin:add_i18n_data('rest', rest)
   _c.notices = _c.notices + 1
end

function V._pass()
   _c.passes = _c.passes + 1
   V.on = V.wanted()
   if not V.on then
      if next(V._spoiled) then V._spoiled = {} end
      return
   end
   if _c.delivered == 0 and not V._cell_active then
      _c.delivered = 1
      log:always('V1733 DELIVERED #1 food keeps for AOC\'s times')
   end
   if V._deps.hour() ~= V.NOTICE_HOUR then return end
   local all = V._spoiled
   V._spoiled = {}
   for player_id, spoiled in pairs(all) do V.notice(player_id, spoiled) end
end

local function guarded(fn, ...)
   local ok, err = pcall(fn, ...)
   if not ok then
      _c.faults = _c.faults + 1
      if _c.faults <= 3 then log:always('V1733 fault, ACE\'s time holds: %s', tostring(err)) end
   end
   return ok, err
end

-- svc: the live service (ACE replaces its file, so the class another require gives need not be this one's)
function V._install(svc)
   assert(type(svc) == 'table', 'the food decay service is missing')
   assert(rawget(svc, '_aoc_v1733') == nil, 'already patched')
   local rate, convert, pass = svc._get_decay_rate, svc._convert_to_rotten_form, svc._on_decay
   assert(type(rate) == 'function', 'this game has no _get_decay_rate (ACE\'s own step)')
   assert(type(convert) == 'function' and type(pass) == 'function', 'the food decay service has another shape')
   local n = 0
   for _ in pairs(V.days()) do n = n + 1 end
   assert(n > 0, 'the table of times is empty')
   svc._aoc_v1733 = true
   svc._get_decay_rate = function(self, entity, tuning, base, ...)
      local r = rate(self, entity, tuning, base, ...)
      if not V.on or type(r) ~= 'number' or type(tuning) ~= 'table' then return r end
      local ok, out = guarded(function() return V.rate(entity:get_uri(), tuning, r, base) end)
      return ok and out or r
   end
   svc._convert_to_rotten_form = function(self, entity, rotten_alias, ...)
      if V.on and rotten_alias then
         guarded(function() V.note(entity:get_player_id(), radiant.entities.get_display_name(entity)) end)
      end
      return convert(self, entity, rotten_alias, ...)
   end
   svc._on_decay = function(self, ...)
      guarded(V._pass)
      return pass(self, ...)
   end
   V.installed = true
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1733_fix', true) == false then
      log:always('PATCH v1733_fix SKIPPED (kill switch mods.aoc.v1733_fix=false)')
      return
   end
   local ok, err = pcall(function() V._install(stonehearth.food_decay) end)
   if ok then pcall(function() require('lib.perf_counters').register('v1733', _c) end) end
   log:always('PATCH v1733_fix %s', ok and 'INSTALLED (food keeps for AOC\'s times when the choice food_times is on; it is ' .. (V._deps.setting() and 'on' or 'off') .. ')'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 290e4656
