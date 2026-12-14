--[[
   V297 save-side probe component (aoc:v297_probe). Carries three
   public and three underscore fields with exact known values in its
   OWN _sv (no production controller is touched -- the component rides
   a disposable entity spawned by the persist matrix). On restore it
   logs exact presence/type/value per field: the definitive runtime
   answer to whether the underscore contract also gates SAVE
   persistence (remoting side already attested by v297_svprobe).
]]

local V297Probe = radiant.class()

local log = radiant.log.create_logger('v297probe')

local EXPECTED = {
   pub_num = { t = 'number', v = 42 },
   pub_str = { t = 'string', v = 'attest' },
   pub_tbl = { t = 'table' },
   _priv_num = { t = 'number', v = 7 },
   _priv_str = { t = 'string', v = 'hemlig' },
   _priv_tbl = { t = 'table' },
}

function V297Probe:initialize()
end

function V297Probe:create()
   self._sv.pub_num = 42
   self._sv.pub_str = 'attest'
   self._sv.pub_tbl = { a = 1 }
   self._sv._priv_num = 7
   self._sv._priv_str = 'hemlig'
   self._sv._priv_tbl = { b = 2 }
   self.__saved_variables:mark_changed()
   log:always('V297SAVELOAD SEEDED fields=6 (3 pub + 3 underscore, markerade)')
end

function V297Probe:restore()
   local present, missing = {}, {}
   for name, exp in pairs(EXPECTED) do
      local v = self._sv[name]
      if v == nil then
         missing[#missing + 1] = name
      else
         local okType = type(v) == exp.t
         local okVal = (exp.v == nil) or (v == exp.v)
         local okDeep = true
         if name == 'pub_tbl' then okDeep = type(v) == 'table' and v.a == 1 end
         if name == '_priv_tbl' then okDeep = type(v) == 'table' and v.b == 2 end
         present[#present + 1] = string.format('%s(%s%s)', name,
            okType and 'typ_ok' or ('FEL_TYP:' .. type(v)),
            (okVal and okDeep) and ',varde_ok' or ',FEL_VARDE')
      end
   end
   table.sort(present)
   table.sort(missing)
   log:always('V297SAVELOAD RESTORE present=%d/6 [%s] missing=[%s]',
      #present, table.concat(present, ' '), table.concat(missing, ' '))
end

return V297Probe
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 0a006a18
