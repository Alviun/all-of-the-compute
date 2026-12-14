--[[
   V-1115 The town alarm finds a banner that another citizen has reserved (kill switch mods.aoc.v1115_fix=false;
   server, MPGate first). Player report 2026-11-13: with the alarm on, the citizens stood in combat stance where they
   were instead of running to the placed banner, until the save was loaded again.

   The alarm starts two tasks (town.lua:961-972): run_to_safety (priority 1) and stand_ground (0). The run_to_safety
   compound (run_to_safety_action.lua:50-65) searches the player's safety points with
   stonehearth:find_path_to_entity_type and passes no ignore_leases, so the default false applies
   (find_path_to_entity_type.lua:14-17, :100). IpfSearch:_call_solved_cb (ipf_search.lua:176-185) then hands a
   destination only to a searcher that could take its AI lease. A banner that carries another citizen's lease is kept
   back, and the release listener (:145-150) compares with stonehearth.ai.RESERVATION_LEASE_NAME, which the AI
   service never sets, so the banner is not offered again when the lease ends. run_to_safety never becomes ready and
   stand_ground (wait_at_safety_point_action.lua) runs. AI leases are dropped at load (lease_component.lua:33-50).

   Fix: the compound factory keeps its stock sequence; its instantiate_action builds the node with step 2 given
   ignore_leases = true next to the stock step's own argument objects. The compound never reserves the banner, so
   nobody needs it to themselves. MP and the kill switch get the stock node. A pass-through on the action's start
   counts the citizens that set out for a banner someone else holds (the receipt); it changes nothing.
]]

local MPGate = require 'lib.mp_gate'

local V1115 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1115'))
local _installed = false
local _c = { nodes = 0, nodes_stock = 0, starts = 0, leased = 0, mp = 0, faults = 0, delivered = 0 }
V1115.counters = _c
V1115._cell_active = false

V1115.FACTORY = 'stonehearth:actions:run_to_safety'
V1115.DOES = 'stonehearth:town_alert:run_to_safety'
V1115.SEARCH = 'stonehearth:find_path_to_entity_type'
V1115.SEARCH_ACTION = 'stonehearth:actions:find_path_to_entity_type'
V1115.SEARCH_STEP = 2
V1115.PIN_THINK = { 'stonehearth/ai/actions/town_alert/run_to_safety_action.lua', 10, 31, 'fdc6cc75:1260' }
V1115.PIN_START = { 'stonehearth/ai/actions/town_alert/run_to_safety_action.lua', 33, 37, 'fd872bff:451' }
V1115.PIN_NODE = { 'stonehearth/services/server/ai/compound_action_factory.lua', 68, 76, '0f15271c:425' }

-- the exact stock sequence (run_to_safety_action.lua:51-65): step names and argument names
local WANT = {
   { 'stonehearth:drop_carrying_now', '' },
   { 'stonehearth:find_path_to_entity_type', 'description,filter_fn,solved_cb' },
   { 'stonehearth:stop_on_within_radius', 'destination,radius,within_radius_cb' },
   { 'stonehearth:follow_path', 'path,stop_distance' },
}

V1115._deps = {
   body_hash = function(fn) return require('patches.thought_icon_guard').body_hash(fn) end,
   -- stock's own test (ipf_search.lua:178) without its add_component: a target that has no lease component is free
   held_by_other = function(target, entity)
      local lc = target and target:is_valid() and target:get_component('stonehearth:lease')
      if not lc then return false end
      return lc:can_acquire(stonehearth.constants.ai.RESERVATION_LEASE_NAME, entity) == false
   end,
}

local function _src(fn)
   local d = debug.getinfo(fn, 'S')
   return tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower(), d
end

local function _pinned(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local src, d = _src(fn)
   local h = V1115._deps.body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

local function _aoc_owned(fn)
   return type(fn) == 'function' and _src(fn):find('aoc/patches/', 1, true) ~= nil
end

local function _keys(t)
   local k = {}
   for name in pairs(t or {}) do k[#k + 1] = name end
   table.sort(k)
   return table.concat(k, ',')
end

local function _check(seq)
   assert(#seq == #WANT, 'run_to_safety sequence has ' .. tostring(#seq) .. ' steps')
   for i, want in ipairs(WANT) do
      assert(seq[i].name == want[1], 'run_to_safety step ' .. i .. ' is ' .. tostring(seq[i].name))
      assert(_keys(seq[i].args) == want[2], 'run_to_safety step ' .. i .. ' arguments: ' .. _keys(seq[i].args))
   end
end

-- the stock sequence with the search step's arguments copied and the one option added; every other step is the
-- stock activity object, so the ai.BACK offsets stay
function V1115._sequence(svc, seq)
   local args = {}
   for name, value in pairs(seq[V1115.SEARCH_STEP].args) do args[name] = value end
   args.ignore_leases = true
   local seq2 = {}
   for i = 1, #seq do seq2[i] = seq[i] end
   seq2[V1115.SEARCH_STEP] = svc:create_activity(V1115.SEARCH, args)
   return seq2
end

function V1115._wrap_start(prev)
   return function(self, ai, entity, args, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return prev(self, ai, entity, args, ...)
      end
      _c.starts = _c.starts + 1
      local ok, held = pcall(V1115._deps.held_by_other, self._safety_point, entity)
      if not ok then
         _c.faults = _c.faults + 1
      elseif held then
         _c.leased = _c.leased + 1
         if not V1115._cell_active and _c.delivered == 0 then
            _c.delivered = 1
            pcall(function() log:always('V1115 DELIVERED #1 a citizen answered the town alarm at a banner that another citizen had reserved') end)
         end
      end
      return prev(self, ai, entity, args, ...)
   end
end

function V1115._install()
   local svc = stonehearth.ai
   assert(type(svc) == 'table' and type(svc.create_activity) == 'function' and type(svc.create_compound_action_node) == 'function',
      'AiService surface missing')
   local f = radiant.mods.load_script(V1115.FACTORY)
   assert(type(f) == 'table' and type(rawget(f, '_activity_sequence')) == 'table', V1115.FACTORY .. ' is not a compound factory')
   local base = rawget(f, '_base_action')
   assert(type(base) == 'table' and base.does == V1115.DOES, V1115.FACTORY .. ' does ' .. tostring(base and base.does))
   assert(rawget(f, 'instantiate_action') == nil and rawget(f, '_aoc_v1115') == nil and rawget(base, '_aoc_v1115') == nil,
      V1115.FACTORY .. ' already patched')
   local think, start, node = rawget(base, 'start_thinking'), rawget(base, 'start'), f.instantiate_action
   local ok, why = _pinned(think, V1115.PIN_THINK)
   assert(ok or _aoc_owned(think), 'start_thinking is neither the pinned stock body nor an AOC wrapper: ' .. tostring(why))
   ok, why = _pinned(start, V1115.PIN_START)
   assert(ok or _aoc_owned(start), 'start is neither the pinned stock body nor an AOC wrapper: ' .. tostring(why))
   -- an AOC wrapper here is V-420's on the class: a pass-through for a factory it did not touch
   ok, why = _pinned(node, V1115.PIN_NODE)
   assert(ok or _aoc_owned(node), 'instantiate_action is neither the pinned stock body nor an AOC wrapper: ' .. tostring(why))
   local seq = rawget(f, '_activity_sequence')
   _check(seq)
   local search = radiant.mods.load_script(V1115.SEARCH_ACTION)
   local option = type(search) == 'table' and type(search.args) == 'table' and search.args.ignore_leases
   assert(type(search) == 'table' and search.does == V1115.SEARCH and type(option) == 'table' and option.type == 'boolean'
      and option.default == false, V1115.SEARCH .. ' does not declare ignore_leases')
   local seq2 = V1115._sequence(svc, seq)
   rawset(f, '_aoc_v1115', true)
   rawset(base, '_aoc_v1115', true)
   rawset(base, 'start', V1115._wrap_start(start))
   rawset(f, 'instantiate_action', function(self, entity, debug_route, parent_node)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         _c.nodes_stock = _c.nodes_stock + 1
         return node(self, entity, debug_route, parent_node)
      end
      _c.nodes = _c.nodes + 1
      return stonehearth.ai.create_compound_action_node(entity, debug_route, rawget(self, '_base_action'), seq2,
         rawget(self, '_think_output_placeholders'), parent_node, rawget(self, '_disable_preemption'))
   end)
end

function V1115.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1115_fix', true) == false then
      log:always('PATCH v1115_fix SKIPPED (kill switch mods.aoc.v1115_fix=false)')
      return
   end
   local ok, err = pcall(V1115._install)
   if ok then pcall(function() require('lib.perf_counters').register('v1115', _c) end) end
   log:always('PATCH v1115_fix %s', ok and 'INSTALLED (the town alarm finds a banner that another citizen has reserved; MP keeps stock)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V1115
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 57759a76
