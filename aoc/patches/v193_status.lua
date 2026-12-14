
local V193 = {}

local _installed = false

local function _install()
   local AI = radiant.mods.require('stonehearth.components.ai.ai_component')
   assert(type(AI) == 'table', 'AIComponent saknas')
   assert(rawget(AI, '_sperf_v193') == nil, 'already patched')
   local d = debug.getinfo(AI.set_status_text_key, 'S')
   assert(d.short_src:find('ace_ai_component', 1, true)
      and d.linedefined == 6 and d.lastlinedefined == 26,
      'set_status_text_key moved/wrapped: ' .. tostring(d.short_src)
      .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   AI._sperf_v193 = true

   local old = AI.set_status_text_key
   AI.set_status_text_key = function(self, key, data)
      if data == nil
            and self._sv.status_text_data == nil
            and self._sv.status_text_key == key then
         return
      end
      old(self, key, data)
   end
end

-- ==== Cell ================================================================
local function _run_cell(k)
   local AI = radiant.mods.require('stonehearth.components.ai.ai_component')
   assert(rawget(AI, '_sperf_v193') == true, 'v193_fix ej installerad')

   local function mk()
      local s = setmetatable({ _sv = {} }, { __index = AI })
      s.marks = 0
      s.__saved_variables = { mark_changed = function() s.marks = s.marks + 1 end }
      return s
   end

   local s1 = mk()
   AI.set_status_text_key(s1, 'k:idle', nil)
   local a = s1.marks == 1 and s1._sv.status_text_key == 'k:idle'
   AI.set_status_text_key(s1, 'k:idle', nil)
   k.nil_same_skip = (a and s1.marks == 1) and 1 or 0

   AI.set_status_text_key(s1, 'k:work', nil)
   k.changed_key = (s1.marks == 2 and s1._sv.status_text_key == 'k:work') and 1 or 0

   local s3 = mk()
   local t3 = { foo = 1 }
   AI.set_status_text_key(s3, 'k', t3)
   local b = s3.marks == 1 and rawequal(s3._sv.status_text_data, t3)
   AI.set_status_text_key(s3, 'k', nil)
   k.table_to_nil = (b and s3.marks == 2 and s3._sv.status_text_data == nil) and 1 or 0

   local t4 = { bar = 2 }
   AI.set_status_text_key(s3, 'k', t4)
   k.nil_to_table = (s3.marks == 3 and rawequal(s3._sv.status_text_data, t4)) and 1 or 0

   local t5 = { bar = 2 }
   AI.set_status_text_key(s3, 'k', t5)
   k.equal_table_stock = (s3.marks == 4 and rawequal(s3._sv.status_text_data, t5)
      and not rawequal(s3._sv.status_text_data, t4)) and 1 or 0

   AI.set_status_text_key(s3, 'k', t5)
   k.same_table_stock = (s3.marks == 5) and 1 or 0

   local s7 = mk()
   local t7 = { target = 'stonehearth:resources:wood:oak_log' }
   AI.set_status_text_key(s7, 'k', t7)
   k.target_uri = (s7.marks == 1 and t7.target == nil
      and type(t7.target_display_name) == 'string') and 1 or 0

   local s8 = mk()
   local dead = { is_valid = function() return false end }
   local t8 = { target = dead }
   AI.set_status_text_key(s8, 'k', t8)
   k.invalid_target = (s8.marks == 1 and rawequal(s8._sv.status_text_data, t8)
      and t8.target == nil and t8.target_display_name == nil) and 1 or 0
end

function V193.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v193'))
   if radiant.util.get_config('v193_fix', true) ~= true then
      log:always('PATCH v193_fix SKIPPED (kill switch)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v193_fix %s%s',
      ok and 'INSTALLED (same-key nil-status skips dirty mark)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end

   if radiant.util.get_config('v193_cell', false) == true then
      local nonce = tostring(radiant.util.get_config('v193_nonce', 'none'))
      radiant.set_realtime_timer('v193 cell start', 25000, function()
         local k = { nil_same_skip = -1, changed_key = -1, table_to_nil = -1,
                     nil_to_table = -1, equal_table_stock = -1, same_table_stock = -1,
                     target_uri = -1, invalid_target = -1, err = 0 }
         local okc, errc = pcall(_run_cell, k)
         if not okc then
            k.err = k.err + 1
            log:always('V193CELL korfel: %s', tostring(errc))
         end
         log:always('V193CELL RESULT nonce=%s schema=1 nil_same_skip=%d changed_key=%d table_to_nil=%d nil_to_table=%d equal_table_stock=%d same_table_stock=%d target_uri=%d invalid_target=%d err=%d',
            nonce, k.nil_same_skip, k.changed_key, k.table_to_nil, k.nil_to_table,
            k.equal_table_stock, k.same_table_stock, k.target_uri, k.invalid_target, k.err)
      end)
   end
end

return V193
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1bde18b6
