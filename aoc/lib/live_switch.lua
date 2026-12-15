--[[
   Live switches (Alviun 2026-11-30: the flip bench measures a release's new fixes on and off in one session). A fix
   that registers here asks LiveSwitch.on(key) on every call, so its switch acts at once instead of at the next load:
   the flip bench (tools/cells/flipbench.ps1, aoc:drive_v1447 'live_set') turns a release's new fixes off and on in
   blocks, and the player's Advanced Settings switch (mods.aoc.<key>) is read again every few seconds while nothing
   holds the switches. A key that is not registered is always on (the fix decides at install as before). A fix that
   its kill switch kept from installing never registers: the live switch only turns an installed fix off and on.
]]

local LiveSwitch = {}
local _on = {}        -- key -> boolean, registered keys only
local _setters = {}   -- key -> function(on) for fixes that keep their own flag
local _config = {}    -- key -> the config value last seen (true, false or nil)
local _held = false   -- the bench owns the switches: config reads change nothing
local _timer = nil

-- ok, value of mods.aoc.<key>. Read with the full key: get_config names its mod from the caller's frame
-- (radiant/lib/util.lua, __get_current_module_name(3)), and with pcall as the caller that frame is =[C], so every read
-- was nil and no switch followed the player's settings (Codex G-1487). A failed read is reported as such, so it never
-- turns a switched-off fix back on.
local function _read(key)
   local ok, v = pcall(radiant.util.get_global_config, 'mods.aoc.' .. key, nil)
   return ok, v
end

local function _apply(key, on)
   on = on and true or false
   if _on[key] == on then return end
   _on[key] = on
   local s = _setters[key]
   if s then pcall(s, on) end
end

-- the player's Advanced Settings: an explicit false turns the fix off, anything else back on
local function _refresh()
   if _held then return end
   for key in pairs(_on) do
      local ok, v = _read(key)
      if ok and v ~= _config[key] then
         _config[key] = v
         _apply(key, v ~= false)
      end
   end
end

-- called by a fix at install, after it installed; on = its state now (default true)
function LiveSwitch.register(key, on, setter)
   _on[key] = on ~= false
   _setters[key] = setter
   local okr, vr = _read(key)
   if okr then _config[key] = vr else _config[key] = nil end
   if not _timer and radiant.set_realtime_interval then
      local ok, t = pcall(radiant.set_realtime_interval, 'aoc live switches', 5000, _refresh)
      if ok then _timer = t end
   end
end

-- true unless the key is registered and switched off
function LiveSwitch.on(key)
   return _on[key] ~= false
end

-- the bench: set a registered key (false when it is not registered)
function LiveSwitch.set(key, on)
   if _on[key] == nil then return false end
   _apply(key, on)
   return true
end

-- the bench holds the switches while it runs, and gives them back to the config after
function LiveSwitch.hold(on)
   _held = on == true
   if not _held then
      for key in pairs(_on) do _config[key] = nil end
      _refresh()
   end
end

function LiveSwitch.keys()
   local list = {}
   for key, on in pairs(_on) do list[#list + 1] = { key = key, on = on } end
   table.sort(list, function(a, b) return a.key < b.key end)
   return list
end

-- test seams
LiveSwitch._refresh = _refresh
function LiveSwitch._reset() _on, _setters, _config, _held, _timer = {}, {}, {}, false, nil end

return LiveSwitch
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 66bb13cd
