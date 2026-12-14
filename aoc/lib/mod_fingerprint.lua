--[[
   V-431 ordered mod/manifest fingerprint (gate v431_fingerprint,
   default OFF).

   The contract's blocking problem is evidential, not performance: the
   endpoint bodies for load_game, apply_saved_mods_and_join and
   apply_host_mods_and_join live only in stonehearthd.dll, and the logs
   never bind an identical ORDERED mod/manifest/content fingerprint
   across two loads. Without that, the word "unchanged" is forbidden and
   so is treating the ~9.2 s window as a removable win.

   This produces the missing half from Lua: the ordered active mod list
   and a deterministic hash of each mod's manifest, plus a combined
   hash. The native phase timestamps are NOT reachable from here and are
   deliberately left to log parsing -- the two are stitched together by
   tools/loading_timeline.ps1 rather than guessed at.

   ORDER IS PART OF THE FINGERPRINT. _host:get_mod_list() returns the
   host's own order; two loads with the same mods in a different order
   are a DIFFERENT fingerprint, because load behaviour may depend on it.
   The combined hash therefore folds position in, and the per-mod list
   is emitted in host order so a diff shows where it moved.

   COST IS REPORTED. Reading and hashing every manifest is real work, so
   the row carries its own wall time. An instrument that cannot say what
   it cost cannot be trusted near a loading measurement.
]]

local ModFingerprint = {}

-- djb2-style multiply-add hash, 32-bit, using ONLY +, * and %.
--
-- The engine is Lua 5.1: there is no bitwise `~` operator and no bit32
-- library, so an FNV-1a style XOR fold does not compile here at all.
-- This is a change detector, never a security digest, and multiply-add
-- is entirely adequate for that.
local HASH_SEED = 5381
local HASH_MULT = 33
local MOD32 = 4294967296

local function _hash_str(str, seed)
   local h = seed or HASH_SEED
   for i = 1, #str do
      h = (h * HASH_MULT + str:byte(i)) % MOD32
   end
   return h
end

local function _hex(n)
   return string.format('%08x', n)
end

-- Canonical serialisation: sorted keys, typed values, explicit nesting.
-- Two structurally identical tables must produce the same string
-- regardless of pairs() order, which is exactly what a fingerprint of a
-- manifest requires.
local function _canon(v, out, depth)
   depth = depth or 0
   if depth > 24 then
      out[#out + 1] = '!deep'
      return
   end
   local t = type(v)
   if t == 'table' then
      local keys = {}
      for k in pairs(v) do
         keys[#keys + 1] = tostring(k)
      end
      table.sort(keys)
      out[#out + 1] = '{'
      for _, ks in ipairs(keys) do
         -- Re-fetch by the original key when it was not a string.
         local val = v[ks]
         if val == nil then
            for k2, v2 in pairs(v) do
               if tostring(k2) == ks then val = v2 break end
            end
         end
         out[#out + 1] = ks
         out[#out + 1] = '='
         _canon(val, out, depth + 1)
         out[#out + 1] = ';'
      end
      out[#out + 1] = '}'
   elseif t == 'string' then
      out[#out + 1] = 's:' .. v
   elseif t == 'number' or t == 'boolean' then
      out[#out + 1] = t:sub(1, 1) .. ':' .. tostring(v)
   else
      out[#out + 1] = t
   end
end

local function _hash_table(tbl)
   local out = {}
   _canon(tbl, out, 0)
   return _hash_str(table.concat(out))
end

-- Returns { ok, list } where list is an array of
-- { name, manifest_hash, err } in HOST ORDER.
local function _collect()
   local mods = radiant.resources.get_mod_list()
   assert(type(mods) == 'table', 'get_mod_list did not return a table')

   -- The host may hand back an array or a map; preserve array order when
   -- present, and fall back to a sorted key order so the fingerprint is
   -- still deterministic rather than pairs-random.
   local names = {}
   if #mods > 0 then
      for i = 1, #mods do names[i] = tostring(mods[i]) end
   else
      for k, v in pairs(mods) do
         names[#names + 1] = (type(v) == 'string') and v or tostring(k)
      end
      table.sort(names)
   end

   local list = {}
   for i, name in ipairs(names) do
      local entry = { name = name, hash = 0, err = nil }
      local ok, man = pcall(function()
         return radiant.resources.load_manifest(name)
      end)
      if ok and type(man) == 'table' then
         entry.hash = _hash_table(man)
      else
         entry.err = (not ok) and 'throw' or ('type=' .. type(man))
      end
      list[i] = entry
   end
   return list
end

-- Emits the fingerprint rows. `tag` distinguishes server from client;
-- `nonce` ties the rows of one run together across both hosts.
function ModFingerprint.report(log, tag, nonce, list_mods)
   local clock
   pcall(function() clock = require('lib.sub_profiler').pick_clock() end)
   local t0 = clock and clock() or nil

   local ok, list = pcall(_collect)
   local wall = (t0 ~= nil and clock) and math.floor((clock() - t0) * 1000000 + 0.5) or -1

   if not ok then
      log:always('V431FP %s nonce=%s ERROR=%s', tostring(tag), tostring(nonce), tostring(list))
      return
   end

   -- Combined hash folds POSITION in, so a reordered mod set is a
   -- different fingerprint even when the members are identical.
   local combined = HASH_SEED
   local errs = 0
   for i, e in ipairs(list) do
      combined = _hash_str(i .. ':' .. e.name .. ':' .. _hex(e.hash), combined)
      if e.err then errs = errs + 1 end
   end

   log:always('V431FP %s nonce=%s mods=%d combined=%s errors=%d wall_us=%d clock=%s',
      tostring(tag), tostring(nonce), #list, _hex(combined), errs, wall,
      clock and 'host_us' or 'none')

   if list_mods then
      for i, e in ipairs(list) do
         log:always('V431FP   %s #%d %s %s%s', tostring(tag), i, e.name,
            _hex(e.hash), e.err and (' err=' .. e.err) or '')
      end
   end
end

return ModFingerprint
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 68f8b62d
