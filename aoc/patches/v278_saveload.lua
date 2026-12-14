--[[
   V-278 citizen save/load observer (gate v278_saveload, default OFF;
   the leg G-623 point 5 keeps open for V-278).

   Read-only oracle for the real-citizen save->load run:
     * wraps stock AppealComponent._reveal_item_preference (exact span
       311-327) count-only: reveals_new (flag false->true) vs
       reveals_repeat (guarded no-op on an already-discovered uri) --
       a "double reveal" would be a new-transition for a uri that was
       already discovered before the save, which the digest waves
       expose as a lost flag;
     * emits per-citizen digest waves: sorted discovered-uri digest,
       preference-map digest, count and current thought uri. Wave #0
       fires 10 s after install (as close to the load boundary as the
       proven timer route allows), then every 45 s. The runner compares
       the pre-save wave of leg 1 against wave #0 of leg 2: equal
       digests prove every discovered flag survived the save/load;
       reveals_new context in each row explains any natural drift.
]]

local V278SaveLoad = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v278sl'))
local _installed = false

local k = { reveals_new = 0, reveals_repeat = 0, err = 0 }
local _wave = 0

local function _digest_of(list)
   table.sort(list)
   local h = 5381
   for i = 1, #list do
      local s = list[i]
      for j = 1, #s do
         h = (h * 33 + s:byte(j)) % 4294967296
      end
      h = (h * 33 + 124) % 4294967296
   end
   return string.format('%x', h)
end

local function _emit_wave()
   _wave = _wave + 1
   local ok, err = pcall(function()
      local pop = stonehearth.population:get_population('player_1')
      if pop == nil then
         log:always('V278SL WAVE#%d ingen population', _wave)
         return
      end
      for id, citizen in pop:get_citizens():each() do
         local okc = pcall(function()
            local ac = citizen:get_component('stonehearth:appeal')
            if ac ~= nil and ac._sv ~= nil then
               local disc, prefs = {}, {}
               for uri, v in pairs(ac._sv.item_discovered_flags or {}) do
                  if v then disc[#disc + 1] = tostring(uri) end
               end
               for uri, p in pairs(ac._sv.item_preferences or {}) do
                  prefs[#prefs + 1] = tostring(uri) .. '=' .. tostring(p)
               end
               log:always('V278SL WAVE#%d id=%s n=%d dh=%s ph=%s thought=%s new=%d rep=%d',
                  _wave, tostring(id), #disc, _digest_of(disc), _digest_of(prefs),
                  tostring(ac._thought_provoking_item_uri or 'none'),
                  k.reveals_new, k.reveals_repeat)
            end
         end)
         if not okc then k.err = k.err + 1 end
      end
   end)
   if not ok then
      k.err = k.err + 1
      log:always('V278SL WAVE#%d fel: %s', _wave, tostring(err))
   end
end

local function _install()
   local AC = radiant.mods.require('stonehearth.components.appeal.appeal_component')
   assert(type(AC) == 'table', 'AppealComponent saknas')
   assert(rawget(AC, '_sperf_v278sl') == nil, 'already installed')
   local old = AC._reveal_item_preference
   assert(type(old) == 'function', '_reveal_item_preference saknas')
   local d = debug.getinfo(old, 'S')
   local src = tostring(d.source or ''):gsub('\\', '/'):lower()
   if src:sub(1, 1) == '@' then src = src:sub(2) end
   assert(src:sub(-#'components/appeal/appeal_component.lua') == 'components/appeal/appeal_component.lua'
      and d.linedefined == 311 and d.lastlinedefined == 327,
      '_reveal_item_preference foreign: ' .. src .. ':' .. tostring(d.linedefined))
   AC._sperf_v278sl = true
   AC._reveal_item_preference = function(self, uri)
      if self._sv ~= nil and self._sv.item_discovered_flags ~= nil
         and self._sv.item_discovered_flags[uri] then
         k.reveals_repeat = k.reveals_repeat + 1
      else
         k.reveals_new = k.reveals_new + 1
      end
      return old(self, uri)
   end
end

function V278SaveLoad.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v278_saveload', false) ~= true then
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v278_saveload SKIPPED err=' .. tostring(err))
      return
   end
   log:always('PATCH v278_saveload INSTALLED (revealracknare + digestvagor)')
   local function schedule(delay_ms)
      radiant.set_realtime_timer('aoc v278sl wave', delay_ms, function()
         pcall(_emit_wave)
         if _wave < 8 then schedule(45000) end
      end)
   end
   schedule(10000)
end

return V278SaveLoad
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 34710cb5
