--[[
   Voluntary diagnostics, server side (ui/diag/aoc_diag.js): the names the player gave that the UI cuts from an error
   text before it is grouped or sent, because the question promises reports never hold them: the town's name and the
   custom names of the player's citizens, whole and word by word. Read-only; nothing is stored or sent here.
     aoc:diag_names()   { ok_n, count, i1..iN }   (strings of at least MIN_LEN characters, at most MAX_NAMES)
     aoc:diag_world()   the world's size, citizens, players and multiplayer state, as numbers (below)
   Replies carry numbers and strings only (no Lua booleans, V-446) and never a key n: the engine turns a table with
   an n field into a JSON array (an empty one here, cells_fix_20261112_195806).
]]

-- V-1268: 1500 (300 before). A name counts whole and word by word, so 300 held about a hundred two-word names and a
-- larger town's later citizens were left out of the cut.
local MAX_NAMES = 1500
local MIN_LEN = 3

local DiagNamesHandler = class()

local function clock_us()
   return require('lib.clock_us').now_us
end

-- V-1269 (save watch): how long each save stops the server, over the whole session. A save is started by the page and
-- runs in the loop's message phase: radiant:save reaches Lua, then the server thread writes the store, then the next
-- loop starts. The time from radiant:save to the next radiant:gameloop:start is that stop. The players' speed windows
-- of 0.97.0-0.97.7 sat on the autosave's five-minute grid, and the stop they imply is long (median 5.8 s in towns of
-- 31-40 hearthlings on processors with 8 threads or fewer; voluntary diagnostics 2026-11-21), but a mean loop period
-- cannot tell one stop from many slow loops. One listener per server VM, set by the first diagnostics call of a world
-- (made by the page of a player who agreed, or who opened the preview of what would be sent); a one-shot loop listener
-- per save. Counted only: nothing is stored, logged or sent without the player's yes.
local SAVE = { on = false, count = 0, total_us = 0, max_us = 0 }
local function save_watch()
   if SAVE.on then
      return
   end
   SAVE.on = true
   local ok = pcall(function()
      local now_us = clock_us()
      radiant.events.listen(radiant, 'radiant:save', function()
         local t0 = now_us()
         radiant.events.listen_once(radiant, 'radiant:gameloop:start', function()
            local d = now_us() - t0
            SAVE.count = SAVE.count + 1
            SAVE.total_us = SAVE.total_us + d
            if d > SAVE.max_us then
               SAVE.max_us = d
            end
         end)
      end)
   end)
   if not ok then
      SAVE.on = false
   end
end

local function add(list, seen, s)
   if type(s) ~= 'string' or #list >= MAX_NAMES then
      return
   end
   s = s:match('^%s*(.-)%s*$')
   if #s < MIN_LEN or seen[s] then
      return
   end
   seen[s] = true
   table.insert(list, s)
end

local function add_name(list, seen, name)
   add(list, seen, name)
   if type(name) == 'string' then
      for part in name:gmatch('%S+') do
         add(list, seen, part)
      end
   end
end

function DiagNamesHandler:diag_names(session, response)
   local list, seen = {}, {}
   local ok = pcall(function()
      local pid = session and session.player_id
      if not pid then
         return
      end
      local town = stonehearth.town:get_town(pid)
      if town then
         add_name(list, seen, town:get_town_name())
      end
      local pop = stonehearth.population:get_population(pid)
      local citizens = pop and pop:get_citizens()
      if citizens then
         for _, citizen in citizens:each() do
            if citizen and citizen:is_valid() then
               local info = citizen:get_component('stonehearth:unit_info')
               add_name(list, seen, info and info:get_custom_name())
            end
         end
      end
   end)
   local out = { ok_n = ok and 1 or 0, count = #list }
   for i, s in ipairs(list) do
      out['i' .. i] = s
   end
   response:resolve(out)
end

-- The world the player is in, as numbers only (Alviun 2026-11-12): its size in blocks (terrain bounds, x and z), the
-- player's citizens, the human players of the world and whether it is multiplayer (open to remote players or remote
-- connections enabled, lib/mp_gate.lua). Each part is read on its own, so one failing read leaves the others.
-- Also the clocks the UI turns into the simulation's pace: game days played, elapsed game seconds, the server's real
-- time and the chosen game speed (0 = paused). boot and up_s (lib/diag_clock.lua) are the server clock at this VM's
-- start and the seconds since; they are not a load time (the clock is the save's own, restored by a load).
--   aoc:diag_world()   { ok_n, w, d, citizens, players, mp, days, game_s, real_s, speed, up_s, boot, lua_s_kb, host,
--                        conn, citizens_all, towns }   (mp, host, conn, lua_s_kb, citizens_all, towns: -1 = unknown)
--   citizens_all / towns (V-1184): the hearthlings of every connected human player's town, the caller's included, and
--   how many such towns have at least one: what the server thread carries in a multiplayer world
--   lua_s_kb: this server VM's Lua memory; host: 1 when the caller is the session's host, 0 when a guest; conn: the
--   human players connected right now
function DiagNamesHandler:diag_world(session, response)
   local out = { ok_n = 1, w = 0, d = 0, citizens = 0, players = 0, mp = -1, days = 0, game_s = 0, real_s = 0, speed = -1,
                 up_s = 0, boot = 0, lua_s_kb = -1, host = -1, conn = -1, citizens_all = -1, towns = -1, rc = -1 }
   -- V-1439: the human players' roster and the caller's citizens are read once per call (the roster was built three
   -- times and the caller's citizens counted twice); a read that failed is tried again where the next part needs it,
   -- inside that part's own protection, as before. Nothing is kept past this call.
   local roster, roster_n
   local function players()
      if roster == nil then
         local t, n = stonehearth.player:get_non_npc_players()
         if type(t) == 'table' then roster, roster_n = t, n end
         return t, n
      end
      return roster, roster_n
   end
   local caller_citizens = nil
   save_watch()
   -- V-1267: the save's own switch for remote connections (session_server_service.lua:14,35); with it on, fixes that
   -- are single-player only keep the game's own code although nobody else is connected
   pcall(function()
      local sv = stonehearth.session_server._sv
      out.rc = (sv.remote_connections_enabled == true) and 1 or 0
   end)
   pcall(function()
      out.lua_s_kb = math.floor(collectgarbage('count'))
   end)
   pcall(function()
      local host_id = _radiant.sim.get_host_player_id()
      if host_id ~= nil and session.player_id ~= nil then
         out.host = (session.player_id == host_id) and 1 or 0
      end
   end)
   pcall(function()
      local n = 0
      for player_id in pairs((players())) do
         if stonehearth.presence:is_player_connected(player_id) then
            n = n + 1
         end
      end
      out.conn = n
   end)
   pcall(function()
      out.days = math.floor(tonumber(stonehearth.calendar:get_elapsed_days()) or 0)
   end)
   pcall(function()
      out.game_s = tonumber(stonehearth.calendar:get_elapsed_time()) or 0
   end)
   pcall(function()
      out.speed = tonumber(stonehearth.game_speed:get_game_speed()) or -1
   end)
   pcall(function()
      local clock = require('lib.diag_clock')
      out.real_s = radiant.get_realtime()
      out.boot = clock.t0
      out.up_s = clock.t0 > 0 and (out.real_s - clock.t0) or 0
   end)
   pcall(function()
      local b = radiant.terrain.get_terrain_component():get_bounds()
      out.w = math.floor(b.max.x - b.min.x)
      out.d = math.floor(b.max.z - b.min.z)
   end)
   pcall(function()
      local pop = stonehearth.population:get_population(session.player_id)
      local c = 0
      for _, citizen in pop:get_citizens():each() do
         if citizen and citizen:is_valid() then
            c = c + 1
         end
      end
      out.citizens = c
      caller_citizens = c
   end)
   pcall(function()
      local all, towns = 0, 0
      for player_id in pairs((players())) do
         if player_id == session.player_id or stonehearth.presence:is_player_connected(player_id) then
            local c = 0
            if player_id == session.player_id and caller_citizens ~= nil then
               c = caller_citizens   -- counted above in this call
            else
               local pop = stonehearth.population:get_population(player_id)
               if pop then
                  for _, citizen in pop:get_citizens():each() do
                     if citizen and citizen:is_valid() then
                        c = c + 1
                     end
                  end
               end
            end
            if c > 0 then
               all = all + c
               towns = towns + 1
            end
         end
      end
      out.citizens_all, out.towns = all, towns
   end)
   pcall(function()
      local _, count = players()
      out.players = tonumber(count) or 0
   end)
   pcall(function()
      out.mp = require('lib.mp_gate').is_mp_now() and 1 or 0
   end)
   response:resolve(out)
end

-- The server thread's load over `seconds` (5..120): the engine's game loop triggers radiant:gameloop:start and :end
-- around each tick (measured reaching Lua, cells_fix_20261112_222153, tools/cells/gameloopprobe.ps1); the time between
-- them over the window is the share the core tick takes (simulation, Lua game loop, jobs; garbage collection and sleep
-- come after). Listeners exist only for the window and are removed when it ends; answers then.
--   aoc:diag_tick(seconds)   { ok_n, ticks, busy_pct, period_ms, max_ms, late_n, late_ms, late_in_ms, block_n,
--                              block_ms, period_max_ms, still_n, saves, save_n, save_ms, save_max_ms }
--   save_n / save_ms / save_max_ms: the session's saves so far, their stops added up and the longest (the save watch)
-- V-1269: the mean period cannot tell a server that is busy in every loop from one long stop, and the pace the page
-- computes from the game clock cannot tell either from a paused clock (no speed window of the players lost under 0.3 s
-- of its 30 s, also in towns whose Lua update is 3 ms of a 51 ms loop; voluntary diagnostics 2026-11-21). So the window
-- also says: late_n / late_ms, the loops that took over LATE_US from start to start and their time, with late_in_ms
-- the part of it between the loop's two events (the Lua update; the rest is the engine's jobs, traces and sending);
-- block_n / block_ms, the loops that took over BLOCK_US (a save, a stop); period_max_ms; still_n, the loops in which
-- the game clock did not move (a pause; -1 when the clock cannot be read); saves, the saves started in the window.
local LATE_US = 60000
local BLOCK_US = 1000000
function DiagNamesHandler:diag_tick(session, response, seconds)
   seconds = math.max(5, math.min(tonumber(seconds) or 30, 120))
   save_watch()
   local ok = pcall(function()
      local now_us = clock_us()
      local t_start, last_start, t0 = nil, nil, now_us()
      local busy, max_busy, ticks, period, periods = 0, 0, 0, 0, 0
      local late_n, late_us, late_in_us, block_n, block_us, max_period, last_busy = 0, 0, 0, 0, 0, 0, 0
      local still_n, last_game, saves = 0, nil, 0
      local calendar = stonehearth.calendar
      local clock_ok = pcall(function() last_game = calendar:get_elapsed_time() end) and type(last_game) == 'number'
      if not clock_ok then still_n = -1 end
      local l1, l2, l3
      l1 = radiant.events.listen(radiant, 'radiant:gameloop:start', function()
         local t = now_us()
         if last_start then
            local p = t - last_start
            period = period + p
            periods = periods + 1
            if p > max_period then max_period = p end
            if p > BLOCK_US then
               block_n = block_n + 1
               block_us = block_us + p
            elseif p > LATE_US then
               late_n = late_n + 1
               late_us = late_us + p
               late_in_us = late_in_us + last_busy
            end
            if clock_ok then
               local g = calendar:get_elapsed_time()
               if g == last_game then still_n = still_n + 1 end
               last_game = g
            end
         end
         last_start, t_start = t, t
      end)
      l2 = radiant.events.listen(radiant, 'radiant:gameloop:end', function()
         if not t_start then return end
         local b = now_us() - t_start
         busy = busy + b
         last_busy = b
         if b > max_busy then max_busy = b end
         ticks = ticks + 1
         t_start = nil
      end)
      l3 = radiant.events.listen(radiant, 'radiant:save', function() saves = saves + 1 end)
      radiant.set_realtime_timer('aoc diag tick', seconds * 1000, function()
         pcall(function() l1:destroy() end)
         pcall(function() l2:destroy() end)
         pcall(function() l3:destroy() end)
         local window = now_us() - t0
         response:resolve({ ok_n = 1, ticks = ticks, busy_pct = window > 0 and 100 * busy / window or 0,
                            period_ms = periods > 0 and period / periods / 1000 or 0, max_ms = max_busy / 1000,
                            late_n = late_n, late_ms = late_us / 1000, late_in_ms = late_in_us / 1000, block_n = block_n,
                            block_ms = block_us / 1000, period_max_ms = max_period / 1000, still_n = still_n, saves = saves,
                            save_n = SAVE.count, save_ms = SAVE.total_us / 1000, save_max_ms = SAVE.max_us / 1000 })
      end)
   end)
   if not ok then response:resolve({ ok_n = 0 }) end
end

return DiagNamesHandler
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f9e3d46e
