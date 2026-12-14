--[[
   V-297 (gate v297_probe, default off): runtime attest of the _sv
   underscore contract using SYNTHETIC fields only -- no production
   field is touched. A transient datastore carries three public and
   three underscore-private fields with known exact values; the client
   probe (ui/perf_probe/v297_svprobe.js) traces the store and verifies
   exact presence/type/value of the publics and ABSENCE of every
   private. Any drift (private visible on the client, public
   missing/wrong) is a loud FAIL -- the serializer/remoting contract is
   then attested at runtime, not by convention.
]]

local V297 = {}

local _installed = false
local _store = nil

function V297.get_store()
   return _store
end

function V297.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v297'))

   if radiant.util.get_config('v297_probe', false) ~= true then
      log:always('PATCH v297_probe SKIPPED (gate off)')
      return
   end
   local ok, err = pcall(function()
      _store = radiant.create_datastore()
      _store:set_data({
         pub_num = 42,
         pub_str = 'attest',
         pub_tbl = { a = 1 },
         _priv_num = 7,
         _priv_str = 'hemlig',
         _priv_tbl = { b = 2 },
      })
      -- The server-side truth line the client diff is judged against.
      log:always('V297PROBE SERVER fields=6 pubs=pub_num:42,pub_str:attest,pub_tbl.a:1 privs=_priv_num,_priv_str,_priv_tbl')
   end)
   log:always('PATCH v297_probe %s%s',
      ok and 'INSTALLED (synthetic _sv underscore attest store)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
end

return V297
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 31327241
