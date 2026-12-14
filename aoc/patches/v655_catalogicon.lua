--[[
   V-655 (gate v655_fix, default OFF until the cell passes; G-897 build/test pre-GO):
   ACE's rc_herbalist_hood.json:36 declares icon file(rc_herbalist_helm.png), a file that
   does not exist in the shipped smod, while rc_herbalist_hood.png does. ACE's catalog
   copies the icon verbatim (catalog_lib.lua:219-220) and the citizen sheet binds it to
   img.src, so the Rayya herbalist hood shows a broken image.

   Fix: after ACE's catalog has been built, every catalog entry whose icon ends with
   rc_herbalist_hood/rc_herbalist_helm.png gets rc_herbalist_hood.png instead. Only that
   string is changed, in the entry the UI already reads; nothing is written to disk or
   saves. Exact-suffix guard; the install is skipped when no entry carries the pinned wrong
   icon (fixed upstream or drifted). The catalog is a static server table, so the
   multiplayer gate is evaluated at install time (stock catalog when latched). One bounded
   `V655 DELIVERED #1` receipt on the corrected entry.
]]

local MPGate = require 'lib.mp_gate'

local V655 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v655'))
local _installed = false
local _c = { scanned = 0, corrected = 0, delivered = 0, err = 0 }
V655.counters = _c

local WRONG_BASENAME = 'rc_herbalist_helm.png'
local WRONG_TAIL = 'rc_herbalist_hood/' .. WRONG_BASENAME
local RIGHT_BASENAME = 'rc_herbalist_hood.png'

-- The corrected icon string for one catalog icon, or nil when it is not the pinned wrong one
-- (resolved '/stonehearth_ace/.../rc_herbalist_hood/rc_herbalist_helm.png' or the raw file() form).
function V655._corrected_icon(icon)
   if type(icon) ~= 'string' then
      return nil
   end
   if #icon > #WRONG_TAIL and icon:sub(-#WRONG_TAIL) == WRONG_TAIL then
      return icon:sub(1, #icon - #WRONG_BASENAME) .. RIGHT_BASENAME
   end
   if icon == 'file(' .. WRONG_BASENAME .. ')' then
      return 'file(' .. RIGHT_BASENAME .. ')'
   end
   return nil
end

-- Corrects the pinned icon in place in a catalog table; returns the corrected uris.
function V655._apply(catalog)
   local fixed = {}
   for uri, data in pairs(catalog) do
      _c.scanned = _c.scanned + 1
      if type(data) == 'table' then
         local icon = V655._corrected_icon(data.icon)
         if icon then
            data.icon = icon
            fixed[#fixed + 1] = tostring(uri)
         end
      end
   end
   return fixed
end

function V655.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v655_fix', false) ~= true then
      log:always('PATCH v655_fix SKIPPED (gate off; awaiting cells)')
      return
   end
   if MPGate.latched() then
      log:always('PATCH v655_fix SKIPPED (multiplayer latched; stock catalog)')
      return
   end
   local ok, err = pcall(function()
      local svc = rawget(_G, 'stonehearth') and stonehearth.catalog
      assert(svc and type(svc.get_catalog) == 'function', 'catalog service missing')
      local catalog = svc:get_catalog()
      assert(type(catalog) == 'table' and next(catalog) ~= nil, 'catalog not built yet')
      local fixed = V655._apply(catalog)
      assert(#fixed >= 1, 'no catalog entry carries the pinned wrong icon (fixed upstream or drifted)')
      _c.corrected = _c.corrected + #fixed
      if _c.delivered == 0 then
         _c.delivered = 1
         log:always('V655 DELIVERED #1 (catalog icon %s -> %s for %s)', WRONG_BASENAME, RIGHT_BASENAME, table.concat(fixed, ', '))
      end
   end)
   log:always('PATCH v655_fix %s', ok and 'INSTALLED (Rayya herbalist hood catalog icon corrected in place)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v655', _c) end)
   end
end

return V655
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5601cf6b
