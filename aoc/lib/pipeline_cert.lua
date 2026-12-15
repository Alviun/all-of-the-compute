--[[
   Whether AOC's own world pipeline is the one the engine draws with (G-1334). V-1003 (light) and V-1256 (G-buffer and
   fog) switch the game's Light / Attributes / Fog stages off and AOC's replacement stages on. The engine's stage switch
   (x64 0x18088ba80) is a silent no-op for a name the active pipeline does not have, so when another resource wins the
   pipeline file, or the engine runs the forward pipeline, the game's stages go off and nothing replaces them: a world
   without light. AOC takes the stages over only when both hold:
     - renderer.use_high_quality is explicitly true: the engine's reader selects forward.pipeline.xml when the setting is
       missing (0x18087ed70 / 0x18087b090), so absence is not HQ;
     - the HQ pipeline file is AOC's: no renderer.resource_path or renderer.pipeline configured, and no mod but AOC
       overrides or mixes into it (V-488's certification of its own files works the same way).
   Anything unknown keeps the game's stages. The mod list and manifests do not change in a session, so that part is
   read once; the configuration is read at each call.
]]

local PC = {}
PC.TARGET = 'stonehearth/data/horde/pipelines/forward_postprocess.pipeline.xml'
PC.OWNER = 'aoc'
PC.WATER_MATERIAL = 'stonehearth/data/horde/materials/water.material.json'

local _files = nil   -- { ok, why } of the manifest part, once per session
local _owned = {}    -- target -> { ok, why } for PC.aoc_file

function PC.hq()
   local ok, v = pcall(function() return radiant.util.get_global_config('renderer.use_high_quality', false) end)
   return ok and v == true
end

-- AOC alone overrides `target` (no other mod overrides it or mixes into it); raises with the reason otherwise
local function _scan(target, what)
   local mods = radiant.resources.get_mod_list()
   assert(type(mods) == 'table', 'mod list unreadable')
   local own = false
   for _, mod in pairs(mods) do
      local m = radiant.resources.load_manifest(mod)
      assert(type(m) == 'table', 'manifest of ' .. tostring(mod) .. ' unreadable')
      for _, section in ipairs({ 'overrides', 'mixintos' }) do
         local t = m[section]
         if type(t) == 'table' and t[target] ~= nil then
            assert(section == 'overrides' and mod == PC.OWNER, tostring(mod) .. ' ' .. section .. ' ' .. what)
            own = true
         end
      end
   end
   assert(own, 'AOC does not override ' .. what)
end

local function _manifests()
   _scan(PC.TARGET, 'the HQ pipeline')
end

-- true when AOC's pipeline is active, else false and the reason
function PC.aoc_pipeline()
   if not PC.hq() then return false, 'not the HQ renderer (renderer.use_high_quality is not true)' end
   for _, key in ipairs({ 'renderer.resource_path', 'renderer.pipeline' }) do
      local okc, v = pcall(function() return radiant.util.get_global_config(key, nil) end)
      if not okc or v ~= nil then return false, key .. ' is configured' end
   end
   if _files == nil then
      local ok, why = pcall(_manifests)
      _files = { ok = ok == true, why = ok and 'AOC pipeline' or tostring(why) }
   end
   return _files.ok, _files.why
end

-- true when the game file `target` is AOC's own, else false and the reason; read once per session and file
function PC.aoc_file(target, what)
   local r = _owned[target]
   if r == nil then
      local ok, why = pcall(_scan, target, what or target)
      r = { ok = ok == true, why = ok and 'AOC file' or tostring(why) }
      _owned[target] = r
   end
   return r.ok, r.why
end

-- V-1274 draws the water through a stage of AOC's pipeline and a context of AOC's water material: both must be the
-- active ones, or the game's Water stage would go off with nothing in its place
function PC.aoc_water()
   local ok, why = PC.aoc_pipeline()
   if not ok then return false, why end
   return PC.aoc_file(PC.WATER_MATERIAL, 'the water material')
end

-- V-1256 draws the G-buffer through the context AOC_ATTRIBUTES_LOD0, which only AOC's materials carry: the voxel and
-- structure materials, and aoc_voxel_stock, which the terrain and tree materials link to. Geometry whose material
-- another mod replaced would be missing from the picture with the game's Attributes stage off (G-1340), so the stage
-- is AOC's only while all four game files are.
PC.LOD0_MATERIALS = {
   { 'stonehearth/data/horde/materials/voxel.material.json', 'the voxel material' },
   { 'stonehearth/data/horde/materials/structure.material.json', 'the structure material' },
   { 'stonehearth/data/horde/materials/terrain.material.json', 'the terrain material' },
   { 'stonehearth/data/horde/materials/tree.material.json', 'the tree material' },
   -- Codex G-1484: the stage's own shader and the stock voxel copy the terrain and tree materials link to; a mod that
   -- replaced either would leave the stage drawing nothing (the world as sky) while the game's Attributes stage is off
   { 'stonehearth/data/horde/shaders/voxel/aoc_attributes_lod0.shader', 'the LOD 0 attributes shader' },
   { 'stonehearth/data/horde/materials/aoc_voxel_stock.material.json', 'the stock voxel copy material' },
}
function PC.aoc_lod0()
   local ok, why = PC.aoc_pipeline()
   if not ok then return false, why end
   for _, m in ipairs(PC.LOD0_MATERIALS) do
      local okm, whym = PC.aoc_file(m[1], m[2])
      if not okm then return false, whym end
   end
   return true, 'AOC pipeline and materials'
end

-- tests only
function PC._reset() _files = nil; _owned = {} end

return PC
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 8045b921
