
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v127cell'))

local V127Fixture = {}

local _installed = false

local LEVEL_FN = {
   always = 0, error = 1, warning = 3, info = 5, debug = 7, detail = 8, spam = 9,
}
local KEYS = { '_category', '_prefix', '_log_level', '_entity',
   'set_prefix', 'set_entity', 'is_enabled', 'write', 'get_log_level',
   'set_log_level', 'always', 'error', 'warning', 'info', 'debug', 'detail', 'spam' }

local function _sorted_keys(t)
   local out = {}
   for key in pairs(t) do out[#out + 1] = tostring(key) end
   table.sort(out)
   return table.concat(out, ',')
end

local function _probe_active(logger, kw)
   local saved = logger.write
   local hit = nil
   logger.write = function(self, level, format, ...)
      hit = level
   end
   logger[kw](logger, 'probe')
   logger.write = saved
   return hit ~= nil
end

local function _run(k)
   local Log = radiant.log
   if rawget(Log, '_sperf_v127') == nil then
      error('v127_share ar inte installerad -- cellen kraver gate v127_share=true')
   end
   local stock_create = Log._sperf_v127_stock_create

   local s1 = stock_create('sperf_cell_cat')
   local p1 = Log.create_logger('sperf_cell_cat')
   k.category = (s1._category == p1._category) and 1 or 0

   local types_ok = true
   for _, key in ipairs(KEYS) do
      local st, pt = type(s1[key]), type(p1[key])
      if st ~= pt then types_ok = false end
   end
   k.keyset = ((_sorted_keys(s1) == _sorted_keys(p1)) and types_ok) and 1 or 0

   local p2 = Log.create_logger('sperf_cell_cat2')
   local s2 = stock_create('sperf_cell_cat2')
   k.shared = (p1 ~= p2 and p1.write == p2.write and p1.set_prefix == p2.set_prefix
      and p1.set_log_level == p2.set_log_level) and 1 or 0
   k.stock_distinct = (s1.write ~= s2.write) and 1 or 0

   -- LEG 4: levels -1 through 10 preserve stock active and no-op sets.
   local levels_ok = true
   for L = -1, 10 do
      s1:set_log_level(L)
      p1:set_log_level(L)
      for kw, lvl in pairs(LEVEL_FN) do
         local sa = _probe_active(s1, kw)
         local pa = _probe_active(p1, kw)
         if sa ~= pa or pa ~= (lvl <= L) then
            levels_ok = false
         end
      end
   end
   k.levels = levels_ok and 1 or 0

   local s_lv0 = s2._log_level
   local p_lv0 = p2._log_level
   s2:set_log_level(9); p2:set_log_level(9)
   s2:set_log_level(-1); p2:set_log_level(-1)
   k.quirk = (s2._log_level == s_lv0 and p2._log_level == p_lv0) and 1 or 0

   local fake_entity = setmetatable({}, { __tostring = function() return 'FAKEENT' end })
   local s3 = stock_create('sperf_cell_probe')
   local p3 = Log.create_logger('sperf_cell_probe')
   s3:set_prefix('cellprefix'):set_entity(fake_entity)
   p3:set_prefix('cellprefix'):set_entity(fake_entity)
   s3:write(0, 'V127PROBE stock payload=%d', 42)
   p3:write(0, 'V127PROBE patched payload=%d', 42)

   -- LEG 7: reuse a sanitized table after the old stock logger is released.
   s3._probe_marker = nil
   Log.return_logger(s3)
   local s3b = Log.create_logger('sperf_cell_probe')
   k.reuse_stock = (s3b == s3 and s3b._prefix == nil and s3b._entity == nil) and 1 or 0

   p3:set_prefix('x')
   Log.return_logger(p3)
   local p3b = Log.create_logger('sperf_cell_probe')
   k.reuse_new = (p3b == p3 and p3b._prefix == nil and p3b._entity == nil) and 1 or 0
end

function V127Fixture.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v127_fixture', false) ~= true then
      log:always('PATCH v127_fixture SKIPPED (default off)')
      return
   end
   local nonce = tostring(radiant.util.get_config('v127_nonce', 'none'))
   local k = {
      category = -1, keyset = -1, shared = -1, stock_distinct = -1,
      levels = -1, quirk = -1, reuse_stock = -1, reuse_new = -1, err = 0,
   }
   local ok, err = pcall(_run, k)
   if not ok then
      k.err = k.err + 1
      log:always('V127CELL korfel: %s', tostring(err))
   end
   log:always('V127CELL RESULT nonce=%s schema=1 category=%d keyset=%d shared=%d stock_distinct=%d levels=%d quirk=%d reuse_stock=%d reuse_new=%d err=%d',
      nonce, k.category, k.keyset, k.shared, k.stock_distinct, k.levels,
      k.quirk, k.reuse_stock, k.reuse_new, k.err)
end

return V127Fixture
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b0c1b802
