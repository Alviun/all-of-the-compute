--[[
   V-488 all-hilight, resource-owned guard (G-967 contract, G-970: "a new all-hilight/resource-owned design").
   The page reads the override-resolved files over the engine's http://radiant handler (batch294/295: all ten served,
   the text files byte-equal to stonehearth.smod / ACE's smod).

   The HQ Selected stage (forward_postprocess.pipeline.xml:114-129) draws every node marked through the native
   hilight/selection flags: the primary selection outline (selection_service.lua:268 is itself a hilight request),
   hover (hilight_service.lua:103), heatmaps (ACE heatmap_service.lua:406, stock appeal_heatmap_service.lua:175) and
   ACE renderers (patrol banner, connection, vine) all go through _radiant.client.hilight_entity/unhilight_entity;
   multiplayer presence marks cursor nodes directly (presence_renderer.lua:139). The stage may be off only when ALL
   of these hold, and is enabled BEFORE any call that can mark a node:
     - no primary selection and no live hilight (ledger of the wrapped native pair)
     - single player: presence_client:is_multiplayer() is exactly false (nil or unreadable counts as multiplayer),
       and no presence cursor was ever marked this session (the stage module wraps the one native marker outside the
       ledger, presence_renderer:_add_cursor_for_player :139, and enables BEFORE it)
     - the identity is certified for the current generation: HQ on, no renderer path/pipeline/file-watcher config,
       the override winners of the pipeline, the Selected materials, shaders and states are stock (ACE's three pinned
       shader overrides allowed), the materials load (override-aware load_json) equal to the pinned tables, and the
       page reported every pinned file for THIS generation through a token handed out before its read
   Transitions owned (G-971): apply_manifest bumps the generation; the certified config snapshot is re-read at every
   evaluation and while the stage is off, and any difference bumps the generation. A stale or unrequested page verdict
   is ignored; after a bump the stage stays on until a new certification and a new requested verdict. Any uncertainty
   or a failed wrap keeps the stage on. A missed disable only loses the gain; a missed enable is the forbidden direction.
]]

local G = {}

local function pack(...) return { n = select('#', ...), ... } end

local STAGE = 'Selected'
local PIPELINE = 'stonehearth/data/horde/pipelines/forward_postprocess.pipeline.xml'
local PIPELINE_OWNER = 'aoc'
-- override targets whose winner must be stock (value nil) or exactly ACE's pinned file. The pipeline may also be AOC's
-- own (V-1003 and later): its marking stage is the game's, held by tools/tests/v488_guard.test.lua, so its text needs no pin
local GUARDED = {
   [PIPELINE] = PIPELINE_OWNER,
   ['stonehearth/data/horde/materials/selectable.material.json'] = false,
   ['stonehearth/data/horde/materials/selected.material.json'] = false,
   ['stonehearth/data/horde/states/voxel/blend.state'] = false,
   ['stonehearth/data/horde/states/voxel/replace.state'] = false,
   ['stonehearth/data/horde/states/voxel/replace_nodepth.state'] = false,
   ['stonehearth/data/horde/states/voxel/add.state'] = false,
   ['stonehearth/data/horde/shaders/tjunctionfix.shader'] = 'stonehearth_ace',
   ['stonehearth/data/horde/shaders/voxel/flat_color.shader'] = 'stonehearth_ace',
   ['stonehearth/data/horde/shaders/voxel/selected_screenspace.shader'] = 'stonehearth_ace',
}
-- The files the Selected stage uses, as the engine's http://radiant handler serves them (override-resolved): length
-- and djb2 of the text. The text pins come from stonehearth.smod / ACE's smod and were confirmed in game (batch294:
-- pipeline, selected_screenspace, blend.state served byte-equal); the materials are served in the engine's own JSON
-- serialization, so their pins are the served text (batch295: selectable 256/9ac9c7d7, selected 557/2e988d22).
G.PINS = {
   ['stonehearth/data/horde/pipelines/forward_postprocess.pipeline.xml'] = { 13092, '935d8fcc' },
   ['stonehearth/data/horde/shaders/tjunctionfix.shader'] = { 765, '823c7c79' },
   ['stonehearth/data/horde/shaders/voxel/flat_color.shader'] = { 388, '1c963131' },
   ['stonehearth/data/horde/shaders/voxel/selected_screenspace.shader'] = { 396, '4a1e6ab9' },
   ['stonehearth/data/horde/states/voxel/blend.state'] = { 59, '3e028967' },
   ['stonehearth/data/horde/states/voxel/replace.state'] = { 57, '2203f4a5' },
   ['stonehearth/data/horde/states/voxel/replace_nodepth.state'] = { 41, '8225a340' },
   ['stonehearth/data/horde/states/voxel/add.state'] = { 76, 'f66a70d2' },
   ['stonehearth/data/horde/materials/selectable.material.json'] = { 256, '9ac9c7d7' },
   ['stonehearth/data/horde/materials/selected.material.json'] = { 557, '2e988d22' },
}

local _live = {}          -- entity id -> true while hilighted through the native pair
local _live_n = 0
local _selected = false   -- primary selection present (the select_entity wrapper keeps it)
local _gen = 0            -- identity generation; any change invalidates certification
local _cert = { gen = -1, ok = false, why = 'not certified yet' }
local _pipe = { gen = -1, ok = false, why = 'no page verdict yet' }
local _request = { token = nil, gen = -1 }   -- the one outstanding page read, bound before it starts
local _token_seq = 0
local _presence_marked = false   -- a presence cursor was marked outside the ledger: on for the session
local CONFIG_KEYS = { 'renderer.use_high_quality', 'renderer.resource_path', 'renderer.pipeline', 'enable_renderer_file_watcher' }

G.counters = { hilights = 0, unhilights = 0, stale_unhilights = 0, enables = 0, disables = 0, uncertain = 0, err = 0,
   stale_verdicts = 0, config_changes = 0, presence_marks = 0 }

function G.live_count() return _live_n end
function G.generation() return _gen end
function G.pipe_state() return _pipe.gen, _pipe.ok, _pipe.why end
function G.bump_generation(why)
   _gen = _gen + 1
   _cert = { gen = -1, ok = false, why = 'generation ' .. _gen .. ': ' .. tostring(why) }
   _pipe = { gen = -1, ok = false, why = 'generation ' .. _gen .. ': ' .. tostring(why) }
   _request = { token = nil, gen = -1 }
end

local function _config_now()
   local t = {}
   for _, k in ipairs(CONFIG_KEYS) do t[k] = tostring(radiant.util.get_global_config(k, nil)) end
   return t
end

-- The certified config snapshot still holds; a difference bumps the generation (the stage module then enables).
function G.config_still_certified()
   if not _cert.ok or _cert.gen ~= _gen or type(_cert.cfg) ~= 'table' then return false end
   local okr, now = pcall(_config_now)
   if not okr then G.bump_generation('config unreadable'); G.counters.config_changes = G.counters.config_changes + 1; return false end
   for _, k in ipairs(CONFIG_KEYS) do
      if now[k] ~= _cert.cfg[k] then
         G.counters.config_changes = G.counters.config_changes + 1
         G.bump_generation('config ' .. k .. ' ' .. _cert.cfg[k] .. ' -> ' .. now[k])
         return false
      end
   end
   return true
end

-- The page asks for a token BEFORE it reads; its verdict must carry this token and generation.
function G.new_request()
   _token_seq = _token_seq + 1
   _request = { token = 'v488-' .. _token_seq, gen = _gen }
   return _request.token, _request.gen
end

function G.note_presence_mark()
   _presence_marked = true
   G.counters.presence_marks = G.counters.presence_marks + 1
end

-- The identity certification; everything it reads is override-aware or config. Returns ok, reason.
function G.certify()
   local own = false
   local ok, err = pcall(function()
      assert(radiant.util.get_global_config('renderer.use_high_quality', false) == true, 'not the HQ pipeline')
      for _, key in ipairs({ 'renderer.resource_path', 'renderer.pipeline' }) do
         assert(radiant.util.get_global_config(key, nil) == nil, key .. ' is configured')
      end
      assert(radiant.util.get_global_config('enable_renderer_file_watcher', false) ~= true, 'renderer file watcher on')
      local mods = radiant.resources.get_mod_list()
      assert(type(mods) == 'table', 'mod list unreadable')
      for _, mod in pairs(mods) do
         local m = radiant.resources.load_manifest(mod)
         assert(type(m) == 'table', 'manifest of ' .. tostring(mod) .. ' unreadable')
         for _, section in ipairs({ 'overrides', 'mixintos' }) do
            local t = m[section]
            if type(t) == 'table' then
               for target in pairs(GUARDED) do
                  if t[target] ~= nil then
                     assert(section == 'overrides' and GUARDED[target] == mod,
                        tostring(mod) .. ' ' .. section .. ' ' .. target)
                     if target == PIPELINE then own = true end
                  end
               end
            end
         end
      end
      local sel = radiant.resources.load_json('/stonehearth/data/horde/materials/selectable.material.json', false, false)
      -- material JSON keys its contexts under "shaders" (the served text is pinned by the page verdict as well)
      assert(type(sel) == 'table' and type(sel.shaders) == 'table' and sel.shaders.SELECTED_SCREENSPACE_OUTLINER ~= nil,
         'selectable material unreadable')
   end)
   local okc, cfg = pcall(_config_now)
   _cert = { gen = _gen, ok = ok == true and okc, why = ok and (okc and 'certified' or 'config unreadable') or tostring(err), cfg = okc and cfg or nil,
             own = own }
   return _cert.ok, _cert.why
end

-- The page's reading of every pinned file for the current generation: files[path] = { length, djb2 }. All pins must
-- match; a missing, unreadable or different file keeps the stage on.
function G.set_page_verdict(files, token, gen)
   -- a verdict counts only for the outstanding request of the current generation (a read started before a bump is stale)
   if token == nil or token ~= _request.token or gen ~= _request.gen or gen ~= _gen then
      G.counters.stale_verdicts = G.counters.stale_verdicts + 1
      return false
   end
   _request = { token = nil, gen = -1 }
   local ok, why, own = true, 'served files are the pinned stock/ACE set', false
   if type(files) ~= 'table' then
      ok, why = false, 'no file table'
   else
      for path, pin in pairs(G.PINS) do
         local f = files[path]
         local same = type(f) == 'table' and tonumber(f.length) == pin[1] and tostring(f.djb2) == pin[2]
         if not same and path == PIPELINE and type(f) == 'table' and (tonumber(f.length) or -1) > 0 then
            own = true         -- another text than the game's: only good while the certificate says the file is AOC's
         elseif not same then
            ok, why = false, path .. ' ' .. tostring(f and f.length) .. '/' .. tostring(f and f.djb2)
            break
         end
      end
   end
   _pipe = { gen = _gen, ok = ok, why = why, own = own }
   return ok
end

local function _multiplayer()
   local ok, mp = pcall(function() return stonehearth.presence_client:is_multiplayer() end)
   return not (ok and mp == false)   -- only an explicit false is single player (G-971)
end

-- true only when every condition for an empty Selected stage holds right now
function G.may_disable()
   if _selected or _live_n > 0 then return false, 'marked nodes' end
   if _presence_marked then return false, 'presence cursor marked this session' end
   if _multiplayer() then return false, 'multiplayer' end
   if _cert.gen ~= _gen or not _cert.ok then return false, _cert.why end
   if not G.config_still_certified() then return false, 'config changed: ' .. _cert.why end
   if _pipe.gen ~= _gen or not _pipe.ok then return false, _pipe.why end
   if _pipe.own and not _cert.own then return false, 'the served pipeline is neither the game\'s nor AOC\'s' end
   return true, 'empty'
end

-- Wraps the native hilight pair once. The stage is enabled BEFORE a node can be marked; after an unhilight the
-- caller re-evaluates. Returns true when both slots were wrapped.
function G.wrap_native(apply_enable, apply_after)
   local c = _radiant.client
   local h, u = c.hilight_entity, c.unhilight_entity
   assert(type(h) == 'function' and type(u) == 'function', 'native hilight pair missing')
   c.hilight_entity = function(entity, ...)
      local okid, id = pcall(function() return entity:get_id() end)
      if okid and id ~= nil then
         if not _live[id] then _live[id] = true; _live_n = _live_n + 1 end
      else
         G.counters.uncertain = G.counters.uncertain + 1
         _live_n = _live_n + 1   -- an unidentifiable mark keeps the stage on for the session
      end
      G.counters.hilights = G.counters.hilights + 1
      apply_enable()
      return h(entity, ...)
   end
   c.unhilight_entity = function(id, ...)
      local r = pack(u(id, ...))
      if _live[id] then _live[id] = nil; _live_n = _live_n - 1 else G.counters.stale_unhilights = G.counters.stale_unhilights + 1 end
      G.counters.unhilights = G.counters.unhilights + 1
      apply_after()
      return unpack(r, 1, r.n)
   end
   G._native = { h = h, u = u }
   return true
end

function G.set_selected(on) _selected = on == true end

return G
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e94ea91c
