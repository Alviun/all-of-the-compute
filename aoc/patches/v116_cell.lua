
local V116Cell = {}

local _installed = false

local function _mk(PIR)
   local s
   s = setmetatable({
      _data = {},
      _component_data = { feed_model_trough_type = 'tt' },
      _trough_feed_data = {
         tt = { feed = { good_feed = { model = 'm1', scale = 0.5, origin = { x = 1, y = 2, z = 3 } },
                         other_feed = { model = 'm2', scale = 1.0, origin = { x = 0, y = 0, z = 0 } } } },
         tt2 = { feed = { good_feed = { model = 'm3', scale = 2.0, origin = { x = 4, y = 5, z = 6 } } } },
      },
      _stock_calls = 0,
      create_ok = true,
   }, { __index = PIR })
   s._datastore = { get_data = function() return s._data end }
   s._destroy_trough_feed_node = function(self)
      self._stock_calls = self._stock_calls + 1
      self._trough_feed_node = nil
   end
   s._create_trough_feed_node = function(self, feed_data)
      if self.create_fault then
         error('v116 injected create fault')
      end
      if self.on_create then
         self.on_create(self)
      end
      if self.create_ok then
         self._trough_feed_node = { destroy = function() end }
      end
   end
   return s
end

local function _run_cell(k)
   local PIR = radiant.mods.require('stonehearth_ace.renderers.pasture_item.pasture_item_renderer')
   assert(rawget(PIR, '_sperf_v116') == true, 'v116-gaten ej installerad')
   local ddname = type(rawget(PIR, '__user_destroy')) == 'function' and '__user_destroy' or 'destroy'

   local s1 = _mk(PIR)
   s1:_update_render()
   local a = s1._stock_calls == 1 and s1._sperf_v116_snap ~= nil
   s1:_update_render()
   k.empty_first = (a and s1._stock_calls == 1) and 1 or 0

   local s2 = _mk(PIR)
   s2._data.trough_feed_uri = 'good_feed'
   s2:_update_render()
   local b = s2._stock_calls == 1 and s2._trough_feed_node ~= nil
      and s2._sperf_v116_snap ~= nil and s2._sperf_v116_snap.model == 'm1'
   s2:_update_render()
   k.same_feed = (b and s2._stock_calls == 1) and 1 or 0

   s2._data.trough_feed_uri = 'other_feed'
   s2:_update_render()
   local c = s2._stock_calls == 2
   s2._data.trough_feed_uri = nil
   s2:_update_render()
   k.feed_change = (c and s2._stock_calls == 3 and s2._trough_feed_node == nil) and 1 or 0

   local s4 = _mk(PIR)
   s4.create_ok = false
   s4._data.trough_feed_uri = 'good_feed'
   s4:_update_render()
   local d = s4._stock_calls == 1 and s4._sperf_v116_snap == nil
   s4:_update_render()
   local e = s4._stock_calls == 2
   s4.create_ok = true
   s4:_update_render()
   local f = s4._stock_calls == 3 and s4._sperf_v116_snap ~= nil
   s4:_update_render()
   k.failed_create_retry = (d and e and f and s4._stock_calls == 3) and 1 or 0

   local s5 = _mk(PIR)
   s5._data.trough_feed_uri = 'good_feed'
   s5:_update_render()
   local fd = s5._trough_feed_data.tt.feed.good_feed
   fd.model = 'm1b'
   s5:_update_render()
   local g = s5._stock_calls == 2
   fd.scale = 0.75
   s5:_update_render()
   local h = s5._stock_calls == 3
   fd.origin.y = 9
   s5:_update_render()
   k.inplace_mutation = (g and h and s5._stock_calls == 4) and 1 or 0

   local s6 = _mk(PIR)
   s6._data.trough_feed_uri = 'good_feed'
   s6:_update_render()
   s6._component_data.feed_model_trough_type = 'tt2'
   s6:_update_render()
   k.type_switch = (s6._stock_calls == 2) and 1 or 0

   -- LEG 7: replacing the node reference forces stock behavior.
   local s7 = _mk(PIR)
   s7._data.trough_feed_uri = 'good_feed'
   s7:_update_render()
   s7._trough_feed_node = { destroy = function() end }
   s7:_update_render()
   k.replaced_node = (s7._stock_calls == 2) and 1 or 0

   local s8 = _mk(PIR)
   s8._data.trough_feed_uri = 'good_feed'
   s8.on_create = function(self)
      self._data.trough_feed_uri = 'other_feed'
      self.on_create = nil
   end
   s8:_update_render()
   local i = s8._sperf_v116_snap == nil and s8._stock_calls == 1
   s8:_update_render()
   k.reentrant_nopublish = (i and s8._stock_calls == 2) and 1 or 0

   local s9 = _mk(PIR)
   s9._data.trough_feed_uri = 'good_feed'
   s9.create_fault = true
   local ok9 = pcall(function() s9:_update_render() end)
   s9.create_fault = nil
   local j = (not ok9) and s9._sperf_v116_snap == nil and s9._stock_calls == 1
   s9:_update_render()
   k.create_fault = (j and s9._stock_calls == 2 and s9._sperf_v116_snap ~= nil) and 1 or 0

   local s10 = _mk(PIR)
   s10._datastore = { get_data = function() error('v116 injected read') end }
   local ok10a = pcall(function() s10:_update_render() end)
   local ok10b = pcall(function() s10:_update_render() end)
   k.read_fault = ((not ok10a) and (not ok10b) and s10._stock_calls == 2) and 1 or 0

   local s11 = _mk(PIR)
   s11._data.trough_feed_uri = 'good_feed'
   s11:_update_render()
   local had_snap = s11._sperf_v116_snap ~= nil
   PIR[ddname](s11)
   local cleared = s11._sperf_v116_snap == nil
   PIR[ddname](s11)
   k.destroy_clear = (had_snap and cleared and s11._sperf_v116_snap == nil) and 1 or 0

   local s12 = _mk(PIR)
   s12._data.trough_feed_uri = 'good_feed'
   s12:_update_render()
   k.fresh_start = (s12._stock_calls == 1 and s12._sperf_v116_snap ~= nil) and 1 or 0
end

function V116Cell.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v116cell'))
   if radiant.util.get_config('v116_cell', false) ~= true then
      return
   end
   local nonce = tostring(radiant.util.get_config('v116_nonce', 'none'))
   radiant.set_realtime_timer('v116 cell start', 25000, function()
      local k = { empty_first = -1, same_feed = -1, feed_change = -1,
                  failed_create_retry = -1, inplace_mutation = -1, type_switch = -1,
                  replaced_node = -1, reentrant_nopublish = -1, create_fault = -1,
                  read_fault = -1, destroy_clear = -1, fresh_start = -1, err = 0 }
      local okc, errc = pcall(_run_cell, k)
      if not okc then
         k.err = k.err + 1
         log:always('V116CELL korfel: %s', tostring(errc))
      end
      log:always('V116CELL RESULT nonce=%s schema=1 empty_first=%d same_feed=%d feed_change=%d failed_create_retry=%d inplace_mutation=%d type_switch=%d replaced_node=%d reentrant_nopublish=%d create_fault=%d read_fault=%d destroy_clear=%d fresh_start=%d err=%d',
         nonce, k.empty_first, k.same_feed, k.feed_change, k.failed_create_retry,
         k.inplace_mutation, k.type_switch, k.replaced_node, k.reentrant_nopublish,
         k.create_fault, k.read_fault, k.destroy_clear, k.fresh_start, k.err)
   end)
end

return V116Cell
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 26b037cf
