
local V127 = {}

local _installed = false
local _c = { created = 0, reused = 0, returned = 0, err = 0, name_hits = 0, name_misses = 0 }
V127.counters = _c

local LEVEL_FN = {
   always = 0, error = 1, warning = 3, info = 5, debug = 7, detail = 8, spam = 9,
}

local _shared = nil       -- { set_prefix, set_entity, is_enabled, write, get_log_level, set_log_level, noop, active = {kw->fn} }
local _free = {}          -- category -> { logger, ... }; each category owns its free list.

function V127._make_shared_set_log_level()
   return function(self, new_level)
      for keyword, level in pairs(LEVEL_FN) do
         if level <= new_level then
            self[keyword] = _shared.active[keyword]
         else
            self[keyword] = _shared.noop
         end
      end
      return self
   end
end

function V127._new_logger(category)
   local level = radiant.log.get_log_level(category)
   local logger = {
      _category = category,
      _prefix = nil,
      _log_level = level,
      _entity = nil,
      set_prefix = _shared.set_prefix,
      set_entity = _shared.set_entity,
      is_enabled = _shared.is_enabled,
      write = _shared.write,
      get_log_level = _shared.get_log_level,
      set_log_level = _shared.set_log_level,
   }
   logger:set_log_level(level)
   return logger
end

local function _install()
   local Log = radiant.log
   assert(type(Log.create_logger) == 'function', 'create_logger saknas')
   assert(type(Log.return_logger) == 'function', 'return_logger saknas')

   if radiant.util.get_config('v127_test_prewrap', false) == true then
      local orig = Log.create_logger
      Log.create_logger = function(...)
         return orig(...)
      end
   end

   local dc = debug.getinfo(Log.create_logger, 'S')
   assert(dc.short_src:find('radiant/modules/log', 1, true) and dc.linedefined == 124,
      'create_logger wrapped/moved: ' .. tostring(dc.short_src) .. '@' .. tostring(dc.linedefined))
   local dr = debug.getinfo(Log.return_logger, 'S')
   assert(dr.short_src:find('radiant/modules/log', 1, true) and dr.linedefined == 113,
      'return_logger wrapped/moved: ' .. tostring(dr.linedefined))
   assert(rawget(Log, '_sperf_v127') == nil, 'already patched')

   local stock_create = Log.create_logger
   local template = stock_create('sperf_v127_template')
   assert(type(template) == 'table' and type(template.write) == 'function', 'templateform okand')
   local expect = { _category = true, _prefix = true, _log_level = true, _entity = true,
                    set_prefix = true, set_entity = true, is_enabled = true, write = true,
                    get_log_level = true, set_log_level = true,
                    always = true, error = true, warning = true, info = true,
                    debug = true, detail = true, spam = true }
   for k in pairs(template) do
      assert(expect[k], 'ovantat templatefalt: ' .. tostring(k))
   end

   _shared = {
      set_prefix = template.set_prefix,
      set_entity = template.set_entity,
      is_enabled = template.is_enabled,
      write = template.write,
      get_log_level = template.get_log_level,
      active = {},
   }
   template:set_log_level(9)   -- All seven enabled.
   for kw in pairs(LEVEL_FN) do
      assert(type(template[kw]) == 'function', 'aktiv levelfn saknas: ' .. kw)
      _shared.active[kw] = template[kw]
   end
   template:set_log_level(-1)  -- All no-op.
   _shared.noop = template.always
   assert(type(_shared.noop) == 'function', 'no-op saknas')
   _shared.set_log_level = V127._make_shared_set_log_level()

   Log._sperf_v127 = true
   Log._sperf_v127_stock_create = stock_create
   local stock_return = Log.return_logger

   Log.create_logger = function(sub_category)
      local category = (V127._creator_name() or 'c') .. '.' .. sub_category
      local list = _free[category]
      if list then
         local n = #list
         if n > 0 then
            local logger = list[n]
            list[n] = nil
            _c.reused = _c.reused + 1
            return logger
         end
      end
      _c.created = _c.created + 1
      return V127._new_logger(category)
   end

   Log.return_logger = function(logger)
      logger:set_prefix(nil)
      logger:set_entity(nil)
      local list = _free[logger._category]
      if not list then
         list = {}
         _free[logger._category] = list
      end
      list[#list + 1] = logger
      _c.returned = _c.returned + 1
   end

   -- V-1422 (kill switch mods.aoc.v1422_fix=false): the module name of a logger's creator is looked up once per
   -- creating function. The game asks debug.getinfo for the creator's source and matches the mod name out of it at
   -- every create_logger (env.lua:23-43; 15 735 loggers in a large town's load, a 384-byte table each). A function's
   -- source never changes, so the name is kept per function object (weak keys); the function comes from
   -- debug.getinfo(3, 'f'), a table with one field. A level without a function (a tail call) and a function seen for
   -- the first time ask the game's own lookup, one level deeper, so every name is the one the game computes and every
   -- logger keeps its category and its rows. Both helpers are called from Log.create_logger above only: level 1 is the
   -- helper, 2 create_logger, 3 the logger's creator (4 from inside the game's lookup). They sit below the replicas
   -- because V-605, V-911 and V-1335 pin the replicas' line spans.
   local cache_on = radiant.util.get_config('v1422_fix', true) ~= false
   local getinfo = debug.getinfo
   local name_of = setmetatable({}, { __mode = 'k' })   -- creating function -> module name, false for none
   local function cached_name()
      local info = getinfo(3, 'f')
      local fn = info and info.func
      if fn ~= nil then
         local name = name_of[fn]
         if name ~= nil then
            _c.name_hits = _c.name_hits + 1
            if _c.name_hits == 1 and V127._log and not V127._cell_active then
               pcall(V127._log.always, V127._log, 'V1422 DELIVERED #1 a logger was created with the module name of its creator read from the per-function cache')
            end
            return name or nil
         end
      end
      _c.name_misses = _c.name_misses + 1
      local name = __get_current_module_name(4)
      if fn ~= nil then
         name_of[fn] = name or false
      end
      return name
   end
   local function game_name()
      local name = __get_current_module_name(4)   -- not a tail call: the level count must hold
      return name
   end
   V127._creator_name = cache_on and cached_name or game_name
   V127.name_cache_on = cache_on
end

function V127.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v127'))
   V127._log = log
   if radiant.util.get_config('v127_share', true) ~= true then
      log:always('PATCH v127_share SKIPPED (kill switch mods.aoc.v127_share=false)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v127_share %s%s',
      ok and 'INSTALLED (shared logger methods; objects never pooled)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end
   log:always('PATCH v1422_fix %s', V127.name_cache_on and 'INSTALLED (the creator module of a logger is looked up once per creating function)'
      or 'SKIPPED (kill switch mods.aoc.v1422_fix=false)')

   local ticks = 0
   local done = false
   local interval = nil
   interval = require('lib.telemetry_gate').enabled() and radiant.set_realtime_interval('sperf v127 summary', 5000, function()
      if done then return end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if finished or ticks % 12 == 0 then
         log:always('V127 %s created=%d reused=%d returned=%d err=%d',
            finished and 'FINAL' or 'SUMMARY',
            _c.created, _c.reused, _c.returned, _c.err)
      end
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)
end

return V127
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3d08f0cf
