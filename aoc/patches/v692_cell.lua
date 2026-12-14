--[[
   V-692 singleton cell (route aoc:drive_v692 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only). Legs: v692_fix=true (fix) and v692_fix=false (control).
     begin        live resolver identity read off a throwaway manager's class (ACE's mixin, the stock body or the
                  V-692 wrapper), the module state and a product-counter snapshot
     window       product-counter deltas since begin: resolutions, admitted singletons and every delegated class from
                  the village's own effect starts (recorded admitted rate; no speed claim)
     real_setup   a disposable parked citizen (custom hold action) and its LIVE effect manager with the real posture
                  component, posture/mood maps and live mood
     arms         under V692._cell_active, raised only around the cell's own resolutions:
                  A six real posture configurations through radiant.entities.set_posture/unset_posture (two singletons,
                    multi, an empty list), six actions each: the live method against the captured ACE resolver (fix:
                    V692.orig; control: the live slot) and a cell-side classifier of the contract per resolution
                  B an instance spy on the component's get_postures: one copy per resolution in both legs (control: the
                    original copies every resolution, the POSITIVE control; fix: the spy is foreign, ACE's resolver runs)
                  C the natural routes radiant.effects.run_effect and has_effect on a singleton list reach the live method
                  D the public get_postures stays a fresh copy independent of the live list
                  The citizen's list is restored to what real_setup found.
     real_cleanup postures restored, hold removed, citizen destroyed
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v692_cell'))
local Point3 = _radiant.csg.Point3

local PLAYER = 'player_1'
local fx = {}
local st = nil
local ACTIONS = { 'run', 'idle_breathe', 'idle_sway', 'eat', 'combat_1h_idle', 'carry_walk' }
-- arms first normalise the list to {default_posture}; real_setup's list is restored afterwards
local CONFIGS = {
   { name = 'default_found' },
   { name = 'carry_multi', set = { 'stonehearth:carrying' } },
   { name = 'carry_single', unset = { 'stonehearth:default_posture' } },
   { name = 'sit_multi', set = { 'stonehearth:sitting' } },
   { name = 'empty', unset = { 'stonehearth:carrying', 'stonehearth:sitting' } },
   { name = 'default_single', set = { 'stonehearth:default_posture' } },
}
local CLASS_KEYS = { 'fast', 'empty', 'multi', 'label', 'form', 'foreign', 'no_posture' }

local Hold = radiant.class()
Hold.name = 'aoc v692 cell hold'
Hold.does = 'stonehearth:top'
Hold.args = {}
Hold.priority = 1
function Hold:start_thinking(ai, entity, args)
   ai:set_think_output()
end
function Hold:run(ai, entity, args)
   ai:suspend('aoc v692 cell hold')
end

local function _module()
   local V = require 'patches.v692_posturecopy'   -- not a tail call: env.lua resolves the requiring module from this frame
   return V
end

local function _where(fn)
   if type(fn) ~= 'function' then return type(fn) end
   local d = debug.getinfo(fn, 'S')
   return tostring(d.source):gsub('^@', ''):gsub('\\', '/') .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
end

local function _copy(t)
   local c = {}
   for k, v in pairs(t) do c[k] = v end
   return c
end

local function _resolver_kind(V, fn)
   if V.fixed ~= nil and rawequal(fn, V.fixed) then return 'v692' end
   if V._matches(fn, 'ace_get_resolved') then return 'ace' end
   if V._matches(fn, 'stock_get_resolved') then return 'stock' end
   return 'other'
end

-- The live class through a throwaway manager (the module's own route); the release is confirmed.
local function _live_class(out)
   local e = radiant.entities.create_entity('stonehearth:object:transient')
   local ok, C = pcall(function()
      local cls = getmetatable(radiant.effects.get_effect_mgr(e))
      assert(type(cls) == 'table' and rawequal(cls.__index, cls), 'EffectManager class not reachable through the instance')
      return cls
   end)
   local released = pcall(radiant.entities.destroy_entity, e)
   out.throwaway_released_n = (released and not e:is_valid()) and 1 or 0
   if not ok then error(C, 0) end
   return C
end

-- The contract's classification of one resolution, read before the call.
local function _classify(V, mgr, getter, mapper)
   local pc = mgr._posture_component
   if not pc then return 'no_posture' end
   local g = type(pc) == 'table' and pc.get_postures
   if type(pc) ~= 'table' or not (rawequal(g, getter) or (type(g) == 'function' and V._matches(g, 'ace_get_postures')))
      or not rawequal(mgr._get_posture_mapped_action, mapper) then return 'foreign' end
   local list = rawget(pc, '_requested_postures')
   if type(list) ~= 'table' or getmetatable(list) ~= nil then return 'form' end
   if #list == 0 then return 'empty' end
   if #list > 1 then return 'multi' end
   if type(list[1]) ~= 'string' then return 'label' end
   local map = mgr._postures
   if map and (type(map) ~= 'table' or getmetatable(map) ~= nil) then return 'form' end
   local row = map and map[list[1]]
   if row and (type(row) ~= 'table' or getmetatable(row) ~= nil) then return 'form' end
   return 'fast'
end

function CELL.begin(arg)
   local out = { cell_ok = 0 }
   local ok, err = pcall(function()
      local V = _module()
      local C = _live_class(out)
      out.owner = tostring(rawget(C, '_aoc_v692') or 'none')
      out.live_kind = _resolver_kind(V, rawget(C, 'get_resolved_action'))
      out.live_slot = _where(rawget(C, 'get_resolved_action'))
      out.orig_kind = V.orig and _resolver_kind(V, V.orig) or 'none'
      out.orig_src = _where(V.orig)
      out.fix_live_n = (rawget(C, '_aoc_v692') == 'fix' and V.fixed ~= nil and rawequal(rawget(C, 'get_resolved_action'), V.fixed)) and 1 or 0
      out.nonce = tostring(radiant.util.get_config('v692_nonce', 'none'))
      st = { c0 = _copy(V.counters), rt0 = (_host and _host.get_realtime_us) and _host:get_realtime_us() or 0 }
      out.cell_ok = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V692CELL begin ok=%d live=%s orig=%s owner=%s err=%s', out.cell_ok, tostring(out.live_kind), tostring(out.orig_kind),
      tostring(out.owner), tostring(out.err))
   return out
end

function CELL.window(arg)
   local out = { cell_ok = 0 }
   local ok, err = pcall(function()
      assert(st ~= nil, 'no begin state')
      local V = _module()
      for k, v in pairs(V.counters) do out['d_' .. k] = v - (st.c0[k] or 0) end
      local rt = (_host and _host.get_realtime_us) and _host:get_realtime_us() or 0
      out.real_elapsed_ms = math.floor((rt - st.rt0) / 1000)
      local with = out.d_calls - out.d_no_posture
      out.admitted_permille = with > 0 and math.floor(1000 * out.d_fast / with) or -1
      out.cell_ok = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V692CELL window ok=%d calls=%s fast=%s multi=%s empty=%s foreign=%s permille=%s err=%s', out.cell_ok, tostring(out.d_calls),
      tostring(out.d_fast), tostring(out.d_multi), tostring(out.d_empty), tostring(out.d_foreign), tostring(out.admitted_permille), tostring(out.err))
   return out
end

function CELL.real_setup(arg)
   local out = { cell_ok = 0 }
   local ok, err = pcall(function()
      assert(fx.citizen == nil, 'carrier already armed; real_cleanup first')
      local town = stonehearth.town:get_town(PLAYER)
      local o = town and town:get_landing_location()
      assert(o, 'no landing location')
      local c = stonehearth.population:get_population(PLAYER):create_new_citizen()
      fx.citizen = c
      radiant.terrain.place_entity(c, radiant.terrain.get_point_on_terrain(Point3(o.x - 18, 0, o.z - 12)))
      local aic = c:get_component('stonehearth:ai')
      if aic then aic:add_custom_action(Hold); fx.hold = true end
      local mgr = radiant.effects.get_effect_mgr(c)
      fx.mgr = mgr
      fx.cls = getmetatable(mgr)
      local V = _module()
      out.live_kind = _resolver_kind(V, rawget(fx.cls, 'get_resolved_action'))
      local pc = mgr._posture_component
      out.posture_n = pc and 1 or 0
      out.happiness_n = mgr._happiness_component and 1 or 0
      out.postures_n = type(mgr._postures) == 'table' and 1 or 0
      out.hold_n = fx.hold and 1 or 0
      fx.found = {}
      if pc then for i, p in ipairs(pc._requested_postures) do fx.found[i] = p end end
      out.found = table.concat(fx.found, ',')
      out.cell_ok = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- the ACE resolver the live method is judged against
local function _oracle(V)
   if V.orig then return V.orig end
   return rawget(fx.cls, 'get_resolved_action')
end

function CELL.arms(arg)
   local out = { cell_ok = 0 }
   local V = _module()
   local c0 = _copy(V.counters)
   local want = {}
   for _, k in ipairs(CLASS_KEYS) do want[k] = 0 end
   local ok, err = pcall(function()
      assert(fx.mgr, 'no carrier')
      local mgr, c = fx.mgr, fx.citizen
      local oracle = _oracle(V)
      local PC = getmetatable(mgr._posture_component)
      local getter = PC and rawget(PC, 'get_postures') or nil
      local mapper = rawget(fx.cls, '_get_posture_mapped_action')
      out.getter_src, out.mapper_src = _where(getter), _where(mapper)
      -- A. real posture configurations from a normalised {default_posture} list
      do
         local pc0 = mgr._posture_component
         local now = {}
         for _, p in ipairs(pc0 and pc0._requested_postures or {}) do now[#now + 1] = p end
         for _, p in ipairs(now) do radiant.entities.unset_posture(c, p) end
         radiant.entities.set_posture(c, 'stonehearth:default_posture')
      end
      local resolutions, mism, trace = 0, {}, {}
      for ci, cfg in ipairs(CONFIGS) do
         for _, p in ipairs(cfg.set or {}) do radiant.entities.set_posture(c, p) end
         for _, p in ipairs(cfg.unset or {}) do radiant.entities.unset_posture(c, p) end
         local pc = mgr._posture_component
         trace[#trace + 1] = cfg.name .. ':' .. (pc and table.concat(pc:get_postures(), '+') or '-')
         for _, a in ipairs(ACTIONS) do
            local cls = _classify(V, mgr, getter, mapper)
            want[cls] = want[cls] + 1
            V._cell_active = true
            local okL, live = pcall(mgr.get_resolved_action, mgr, a)
            V._cell_active = false
            local okW, wanted = pcall(oracle, mgr, a)
            resolutions = resolutions + 1
            if okL ~= okW or live ~= wanted then mism[#mism + 1] = cfg.name .. ':' .. a .. '=' .. tostring(live) .. '/' .. tostring(wanted) end
         end
      end
      out.a_resolutions = resolutions
      out.a_mismatch = table.concat(mism, ';')
      out.a_trace = table.concat(trace, ' ')
      for _, k in ipairs(CLASS_KEYS) do out['want_' .. k] = want[k] end
      -- B. instance spy on the public getter
      local copies = 0
      local pc = mgr._posture_component
      if pc then
         local real = pc.get_postures
         rawset(pc, 'get_postures', function(self) copies = copies + 1; return real(self) end)
         V._cell_active = true
         for _, a in ipairs(ACTIONS) do pcall(mgr.get_resolved_action, mgr, a) end
         V._cell_active = false
         rawset(pc, 'get_postures', nil)
      end
      out.b_resolutions, out.b_copies = #ACTIONS, copies
      -- C. natural routes on a singleton list (default_single is the last configuration)
      out.c_singleton_n = (pc and #pc._requested_postures == 1) and 1 or 0
      local f0 = V.counters.cell_fast
      V._cell_active = true
      local eff = radiant.effects.run_effect(c, 'idle_breathe')
      out.c_has_effect_n = radiant.effects.has_effect(c, 'run') and 1 or 0
      V._cell_active = false
      out.c_effect_n = eff and 1 or 0
      if eff then pcall(function() eff:stop() end) end
      out.c_cell_fast = V.counters.cell_fast - f0
      -- D. public copy independence
      if pc then
         local x, y = pc:get_postures(), pc:get_postures()
         local n0 = #pc._requested_postures
         x[#x + 1] = 'aoc:v692:junk'
         out.d_fresh_n = (x ~= y and y ~= pc._requested_postures and #pc._requested_postures == n0 and #y == n0) and 1 or 0
      end
      out.cell_ok = 1
   end)
   V._cell_active = false
   if not ok then out.err = tostring(err) end
   -- restore the list real_setup found
   local okR, errR = pcall(function()
      local pc = fx.mgr and fx.mgr._posture_component
      if not pc then return end
      local now = {}
      for _, p in ipairs(pc._requested_postures) do now[#now + 1] = p end
      for _, p in ipairs(now) do radiant.entities.unset_posture(fx.citizen, p) end
      for _, p in ipairs(fx.found or {}) do radiant.entities.set_posture(fx.citizen, p) end
      local got = pc:get_postures()
      out.restored = table.concat(got, ',')
      local a, b = {}, {}
      for _, p in ipairs(got) do a[#a + 1] = p end
      for _, p in ipairs(fx.found or {}) do b[#b + 1] = p end
      table.sort(a); table.sort(b)
      out.restored_same_n = table.concat(a, ',') == table.concat(b, ',') and 1 or 0
   end)
   out.restore_ok_n = okR and 1 or 0
   if not okR then out.restore_err = tostring(errR) end
   for k, v in pairs(V.counters) do out['d_' .. k] = v - (c0[k] or 0) end
   out.flag_down_n = V._cell_active == false and 1 or 0
   return out
end

function CELL.real_cleanup()
   local out = { cell_ok = 0, destroyed = 0 }
   local errs = {}
   local function try(label, fn)
      local okd, ed = pcall(fn)
      if not okd then errs[#errs + 1] = label .. ': ' .. tostring(ed) end
   end
   _module()._cell_active = false
   try('citizen', function()
      if fx.citizen and fx.citizen:is_valid() then
         if fx.hold then fx.citizen:get_component('stonehearth:ai'):remove_custom_action(Hold) end
         radiant.entities.destroy_entity(fx.citizen)
         out.destroyed = out.destroyed + 1
         out.citizen_gone_n = fx.citizen:is_valid() and 0 or 1
      end
   end)
   out.cleanup_err = table.concat(errs, ' | ')
   fx = {}
   st = nil
   out.cell_ok = 1
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v692_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f909410f
