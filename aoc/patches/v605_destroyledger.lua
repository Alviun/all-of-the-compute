--[[
   V-605 (default ON since its fix/control cells, kill switch mods.aoc.v605_fix=false; SP only via lib.mp_gate): the delayed
   destroy/kill actions leave a ledger entry behind when their entity is already gone at the timer.

   Stock DestroyEntity (destroy_entity_action.lua:23-41) and stock KillEntity (kill_entity.lua:24-42) write
   `destroy_scheduled[id] = entity` in run and clear it only inside the timer callback's is_valid branch. An entity
   destroyed by someone else between run and the one-game-second timer keeps its entry for the session; start_thinking
   (:12-21 / :13-22) keeps reading it. ACE's KillEntity (stonehearth_ace/ai/actions/kill_entity.lua:29-49), the
   effective kill action with ACE, had the same defect until 0.9.6.22 and now clears the entry after the is_valid
   test (:45): that body is admitted by its pin and left exactly as it is (OWN below).

   Form: the ledger is a file-local upvalue shared by start_thinking and run, and the server sandbox has no
   debug.getupvalue, so the fix replaces BOTH methods of each class with exact replicas over one private ledger per
   class. The only functional change is in the timer callback's invalid branch: the callback drops the ledger entry
   only while it still holds the token this run wrote (a newer run for the same id keeps its entry). Everything else
   is the original line for line: the is_vaild/nil guard of start_thinking, the 'death' logger rows, the single
   get_id at run, write-before-set_timer (a set_timer throw keeps the entry and propagates), the valid branch's
   terminal call and its unconditional clear (a reentrant same-id run during the native kill is cleared exactly as
   the original clears it), ACE's args.kill_data read at fire time, native throws propagating with the entry kept.
   The ledger stores a token instead of the entity: nothing reads the stored value except start_thinking's truth test.

   Logger (G-1041): each original logs through the file-local logger its chunk created at load, line 1
   require('lib.quiet_log').wrap(radiant.log.create_logger('death')). create_logger (radiant/modules/log.lua:124-185, or V-127's replacement
   v127_share.lua:100-114, which computes the same name) names it (__get_current_module_name(3) or 'c') .. '.death'
   from the defining chunk's source (radiant/lib/env.lua:23-43) and fixes its level methods once from
   Log.get_log_level(category) (log.lua:138,183), a per-category cache that is filled once and never changed
   (log.lua:40-47). Nothing can reach or re-level that file-local logger. Each replica pair therefore logs through an
   owned logger built by the live create_logger and rebound to the category derived from its own pinned chunk's
   source and to that category's cached level: the same rows, argument conversions and format/tostring errors at
   every level. The original and global loggers are not touched. Admission requires get_log_level, create_logger
   (stock or V-127) and __get_current_module_name at their pinned bodies, both methods from one chunk, and an owned
   logger with exactly log.lua's methods whose level methods match the bound level.

   MP: run and start_thinking take MPGate.latched() as their first branch and call the captured originals, whose own
   ledger then serves every later run. A run made before the latch owns its private entry until its own timer: the
   latched start_thinking keeps the original's reaction to a scheduled id (no think output) while that entry is
   pending, so the AI cannot schedule the same id again on the original's ledger, and the timer finishes the entry as
   it started (its invalid branch still drops its own token).

   Admission (fail-closed, originals kept): installed before any world exists (the originals' ledgers are then empty
   because no AI has run), both methods raw slots at their pinned spans and compiled-body hashes (destroy: stock;
   kill: the stock body gets its replica, ACE's body is left alone), `does` unchanged, not already patched, the logger
   binding above. Published through lib.txn_install.

   Receipt: one bounded `V605 DELIVERED #1` the first time a real (non-cell) timer finds its entity already gone and
   drops its own entry. Runs made while V605._cell_active is set carry a cell token and book cell_cleaned.
]]

local MPGate = require 'lib.mp_gate'
local TXN = require 'lib.txn_install'

local V605 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v605'))
local _installed = false
local _world_started = false
local _c = { runs = 0, scheduled = 0, fired_valid = 0, fired_gone = 0, cleaned = 0, cell_cleaned = 0, foreign_kept = 0,
             already_gone = 0, mp_runs = 0, mp_thinks = 0, mp_pending_held = 0, delivered = 0, receipt_err = 0 }
V605.counters = _c
V605._cell_active = false
V605._ledgers = {}   -- [kind] = the private ledger (read by the cell only)
V605._variants = {}  -- [kind] = 'stock' | 'ace'
V605._loggers = {}   -- [kind] = the owned logger bound to the original's category and level (read by tests only)
V605._log_binds = {} -- [kind] = 'category@level'

local DF = 'ai/actions/destroy_entity_action.lua'
local KF = 'ai/actions/kill_entity.lua'
-- { path suffix, linedefined, lastlinedefined, compiled-body hash }
local PINS = {
   destroy = {
      stock = { start_thinking = { DF, 12, 21, '421209ee:437' }, run = { DF, 23, 41, '3e6f7236:966' } },
   },
   kill = {
      ace = { start_thinking = { KF, 18, 27, 'e0bf52c4:437' }, run = { KF, 29, 49, '8f0ad893:1002' } },
      stock = { start_thinking = { KF, 13, 22, '872eeb67:437' }, run = { KF, 24, 42, 'ab156cc4:951' } },
   },
}
V605.PINS = PINS
-- Bodies that clear their own entry: admitted (so a drift is still seen) and never replaced.
local OWN = { kill = { ace = true } }
V605.OWN = OWN
local ALIASES = { destroy = 'stonehearth:actions:destroy_entity', kill = 'stonehearth:actions:kill_entity' }
local DOES = { destroy = 'stonehearth:destroy_entity', kill = 'stonehearth:kill_entity' }
V605.ALIASES, V605.DOES = ALIASES, DOES

-- The originals' logger (destroy_entity_action.lua:1, kill_entity.lua:1) and the bodies its binding relies on.
local SUB_CATEGORY = 'death'
local LOG_SRC = 'radiant/modules/log.lua'
local V127_SRC = 'patches/v127_share.lua'
local LOG_PINS = {
   get_log_level = { LOG_SRC, 40, 47, 'eaa9e42e:245' },
   create_logger = { LOG_SRC, 124, 185, '684d3ee1:2650' },
   v127_create_logger = { V127_SRC, 100, 114, 'c0214383:588' },
   module_name = { 'radiant/lib/env.lua', 23, 43, '737cafdd:693' },
}
V605.LOG_PINS = LOG_PINS
-- log.lua's logger methods (create_logger:145-167) and the level table of set_log_level (log.lua:11-19).
local METHOD_SPANS = { set_prefix = { 145, 148 }, set_entity = { 150, 153 }, is_enabled = { 155, 157 },
                       write = { 159, 163 }, get_log_level = { 165, 167 } }
local LEVEL_OF = { always = 0, error = 1, warning = 3, info = 5, debug = 7, detail = 8, spam = 9 }
local LOGGER_KEYS = { _category = true, _prefix = true, _log_level = true, _entity = true, set_prefix = true,
                      set_entity = true, is_enabled = true, write = true, get_log_level = true, set_log_level = true }
for kw in pairs(LEVEL_OF) do LOGGER_KEYS[kw] = true end

-- The originals' strings and terminal calls, per body.
local SPECS = {
   destroy = { stock = { reason = 'DestroyEntity destroy', run_fmt = '%s in DestroyEntity:run()', fire_fmt = 'Destroying %s',
                         terminal = function(entity, args) radiant.entities.destroy_entity(entity) end } },
   kill = {
      stock = { reason = 'KillEntity kill', run_fmt = '%s in KillEntity:run()', fire_fmt = 'Killing %s',
                terminal = function(entity, args) radiant.entities.kill_entity(entity) end },
   },
}

-- Compiled body after the dump header and source name (djb2), the V-489/V-618 digest.
function V605.body_hash(fn)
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

local function _ends_with_path(src, suffix)
   if src == suffix then return true end
   local n = #suffix
   return #src > n and src:sub(-n) == suffix and src:sub(-n - 1, -n - 1) == '/'
end

local function _where(fn)
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   return src, d.linedefined, d.lastlinedefined
end

local function _matches(fn, p)
   if type(fn) ~= 'function' then return false, 'missing' end
   local src, first, last = _where(fn)
   if not (_ends_with_path(src, p[1]) and first == p[2] and last == p[3]) then
      return false, src .. ':' .. tostring(first) .. '-' .. tostring(last)
   end
   local h, why = V605.body_hash(fn)
   if h ~= p[4] then return false, 'body ' .. tostring(h or why) .. ' pinned ' .. p[4] end
   return true
end
V605._matches = _matches

local function _at(fn, path, first, last)
   if type(fn) ~= 'function' then return false end
   local src, a, b = _where(fn)
   return _ends_with_path(src, path) and a == first and b == last
end

-- radiant/lib/env.lua:31-42 applied to a chunk source (the V-528 derivation); nil where __get_current_module_name
-- returns nil.
function V605.module_name(source)
   if type(source) ~= 'string' or source:sub(1, 1) ~= '@' then
      return nil
   end
   local modname = source:match('@([^/\\]*)')
   if not modname then
      modname = source:match('@\\.[/\\]([^/\\]*)')
   end
   return modname
end

-- The pinned logging bodies; returns get_log_level and the live create_logger.
local function _log_api()
   local L = radiant.log
   assert(type(L) == 'table', 'radiant.log missing')
   local gll = rawget(L, 'get_log_level')
   local ok, why = _matches(gll, LOG_PINS.get_log_level)
   assert(ok, 'get_log_level drifted: ' .. tostring(why))
   local create = rawget(L, 'create_logger')
   local ok1, w1 = _matches(create, LOG_PINS.create_logger)
   local ok2, w2 = _matches(create, LOG_PINS.v127_create_logger)
   assert(ok1 or ok2, 'create_logger is neither stock nor V-127: ' .. tostring(w1) .. ' | ' .. tostring(w2))
   local okE, wE = _matches(__get_current_module_name, LOG_PINS.module_name)
   assert(okE, '__get_current_module_name drifted: ' .. tostring(wE))
   return gll, create
end

-- A logger as create_logger builds it: a plain table with log.lua's methods (set_log_level from log.lua or V-127),
-- no prefix, no entity, no foreign field.
local function _certify_shape(lg)
   assert(type(lg) == 'table' and getmetatable(lg) == nil, 'owned logger is not a plain table')
   for k in pairs(lg) do
      assert(LOGGER_KEYS[k], 'owned logger has a foreign field ' .. tostring(k))
   end
   assert(rawget(lg, '_prefix') == nil and rawget(lg, '_entity') == nil, 'owned logger has a prefix or entity')
   for name, s in pairs(METHOD_SPANS) do
      assert(_at(rawget(lg, name), LOG_SRC, s[1], s[2]), 'owned logger ' .. name .. ' is not log.lua:' .. s[1])
   end
   local sl = rawget(lg, 'set_log_level')
   assert(_at(sl, LOG_SRC, 169, 180) or _at(sl, V127_SRC, 16, 25), 'owned logger set_log_level is foreign')
end

-- Each level method is log.lua's writer (:172-174) exactly when its level is enabled, else its no-op (:176).
local function _certify_levels(lg, level)
   for kw, lv in pairs(LEVEL_OF) do
      local f = rawget(lg, kw)
      if lv <= level then
         assert(_at(f, LOG_SRC, 172, 174), 'owned logger ' .. kw .. ' is not the writer at level ' .. tostring(level))
      else
         assert(_at(f, LOG_SRC, 176, 176), 'owned logger ' .. kw .. ' is not the no-op at level ' .. tostring(level))
      end
   end
end

-- The owned logger of one action class: create_logger's methods rebound to the category create_logger gave the
-- class's chunk and to that category's cached level, from which the original's methods were fixed at load.
local function _bind_logger(gll, create, C)
   local chunk_fn = rawget(C, 'run')
   local source = debug.getinfo(chunk_fn, 'S').source
   assert(debug.getinfo(rawget(C, 'start_thinking'), 'S').source == source, 'start_thinking and run come from different chunks')
   local category = (V605.module_name(source) or 'c') .. '.' .. SUB_CATEGORY
   local level = gll(category)
   assert(type(level) == 'number', 'log level for ' .. category .. ' is ' .. type(level))
   local lg = create('v605_' .. SUB_CATEGORY)
   _certify_shape(lg)
   lg._category = category
   lg._log_level = level
   lg:set_log_level(level)
   _certify_levels(lg, level)
   return lg, category .. '@' .. tostring(level)
end

local function _receipt(kind, id)
   log:always('V605 DELIVERED #1 %s: entity %s was already gone when its delayed timer fired; its own ledger entry was dropped (the original keeps it for the session)',
      tostring(kind), tostring(id))
end

-- Invalid branch of the timer callback (SP): drop the entry only while it is still this run's token.
local function _gone(kind, ledger, id, tok)
   local cur = ledger[id]
   if cur == nil then
      _c.already_gone = _c.already_gone + 1
      return
   end
   if not rawequal(cur, tok) then
      _c.foreign_kept = _c.foreign_kept + 1
      return
   end
   ledger[id] = nil
   if tok.cell then
      _c.cell_cleaned = _c.cell_cleaned + 1
      return
   end
   _c.cleaned = _c.cleaned + 1
   if _c.delivered == 0 then
      _c.delivered = 1
      if not pcall(_receipt, kind, id) then _c.receipt_err = _c.receipt_err + 1 end
   end
end

local function _make_start_thinking(ledger, orig, lg)
   return function(self, ai, entity, args)
      if MPGate.latched() then
         _c.mp_thinks = _c.mp_thinks + 1
         -- A pre-latch entry is pending in the private ledger; the original would find it in its own table.
         if entity and next(ledger) ~= nil and ledger[entity:get_id()] ~= nil then
            _c.mp_pending_held = _c.mp_pending_held + 1
            return
         end
         return orig(self, ai, entity, args)
      end
      if not entity and not entity:is_vaild() then
         ai:set_think_output()
         return
      end
      if not ledger[entity:get_id()]  then
         lg:info('%s is dying', entity)
         ai:set_think_output()
      end
   end
end

local function _make_run(kind, ledger, orig, spec, lg)
   local terminal = spec.terminal
   return function(self, ai, entity, args)
      if MPGate.latched() then
         _c.mp_runs = _c.mp_runs + 1
         return orig(self, ai, entity, args)
      end
      _c.runs = _c.runs + 1
      lg:detail(spec.run_fmt, entity)

      if entity and entity:is_valid() then
         local run_id = entity:get_id()
         local tok = {}
         if V605._cell_active then tok.cell = true end
         ledger[run_id] = tok
         -- Shouldn't destroy the entity while the AI is running
         stonehearth.calendar:set_timer(spec.reason, 1,
            function ()
               if entity:is_valid() then
                  lg:detail(spec.fire_fmt, entity)
                  local id = entity:get_id()
                  terminal(entity, args)
                  ledger[id] = nil
                  _c.fired_valid = _c.fired_valid + 1
               else
                  -- V-605: the only change. A run made before an MP latch finishes here as it started.
                  _c.fired_gone = _c.fired_gone + 1
                  _gone(kind, ledger, run_id, tok)
               end
            end
         )
         _c.scheduled = _c.scheduled + 1
      end
   end
end
V605._make_start_thinking, V605._make_run = _make_start_thinking, _make_run

-- The pinned variant of a class, or nil plus the reason.
local function _variant(kind, C)
   local why = {}
   for name, pins in pairs(PINS[kind]) do
      local ok1, w1 = _matches(rawget(C, 'start_thinking'), pins.start_thinking)
      local ok2, w2 = _matches(rawget(C, 'run'), pins.run)
      if ok1 and ok2 then return name end
      why[#why + 1] = name .. '[' .. tostring(w1 or 'ok') .. '|' .. tostring(w2 or 'ok') .. ']'
   end
   table.sort(why)
   return nil, table.concat(why, ' ')
end
V605._variant = _variant

-- deps = { classes = { destroy = C, kill = C }, world_started = bool, fault_arm = string|nil }
function V605.arm(deps)
   return TXN.run('v605_fix', function(t)
      local variants = {}
      local loggers, binds = {}, {}
      t:preflight(function()
         assert(not deps.world_started, 'a world already exists: the originals may hold ledger entries')
         for _, kind in ipairs({ 'destroy', 'kill' }) do
            local C = deps.classes and deps.classes[kind]
            assert(type(C) == 'table', kind .. ' action class missing')
            assert(rawget(C, '_aoc_v605') == nil, kind .. ' already patched')
            assert(rawget(C, 'does') == DOES[kind], kind .. ' does=' .. tostring(rawget(C, 'does')))
            local v, why = _variant(kind, C)
            assert(v, kind .. ' drifted: ' .. tostring(why))
            variants[kind] = v
         end
         local gll, create = _log_api()
         for _, kind in ipairs({ 'destroy', 'kill' }) do
            if not (OWN[kind] and OWN[kind][variants[kind]]) then
               loggers[kind], binds[kind] = _bind_logger(gll, create, deps.classes[kind])
            end
         end
      end)
      local ledgers = {}
      for _, kind in ipairs({ 'destroy', 'kill' }) do
         if not (OWN[kind] and OWN[kind][variants[kind]]) then
            local C = deps.classes[kind]
            local ledger = {}
            ledgers[kind] = ledger
            local spec = SPECS[kind][variants[kind]]
            t:mut(C, 'start_thinking', _make_start_thinking(ledger, rawget(C, 'start_thinking'), loggers[kind]))
            t:mut(C, 'run', _make_run(kind, ledger, rawget(C, 'run'), spec, loggers[kind]))
            t:fault('after_' .. kind)
            t:sentinel(C, '_aoc_v605', true)
         end
      end
      t:commit()
      for kind, variant in pairs(variants) do
         V605._variants[kind] = variant
         V605._ledgers[kind] = ledgers[kind]
         V605._loggers[kind] = loggers[kind]
         V605._log_binds[kind] = binds[kind] or 'own'
      end
   end, deps.fault_arm)
end

-- Any world load or new game after module load means the originals may already have run.
pcall(function()
   radiant.events.listen_once(radiant, 'radiant:game_loaded', function() _world_started = true end)
   radiant.events.listen_once(radiant, 'radiant:new_game', function() _world_started = true end)
end)

function V605.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v605_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   -- Default ON since 2026-10-09 (C-720: fix 8/0 cells_fix_20261005_135758, control 8/0; G1044 integrated form).
   local gate = radiant.util.get_config('v605_fix', true)
   if gate ~= true then
      log:always('PATCH v605_fix SKIPPED (kill switch mods.aoc.v605_fix=%s)', tostring(gate))
      return
   end
   local ok, err = pcall(function()
      local okA, errA = V605.arm({
         classes = { destroy = radiant.mods.load_script(ALIASES.destroy), kill = radiant.mods.load_script(ALIASES.kill) },
         world_started = _world_started,
      })
      assert(okA, errA)
   end)
   log:always('PATCH v605_fix %s', ok and string.format('INSTALLED (paired start_thinking/run replicas over one private ledger per action, destroy=%s kill=%s; loggers destroy=%s kill=%s; an entity already gone at the timer drops only its own entry; MP delegates to the originals)',
      tostring(V605._variants.destroy), tostring(V605._variants.kill), tostring(V605._log_binds.destroy), tostring(V605._log_binds.kill)) or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v605', _c) end)
   end
end

return V605
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9b64fe5d
