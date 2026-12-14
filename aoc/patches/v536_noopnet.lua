--[[
   V-536 (CPU #7; default on per C-720 after the fix/control cells, Codex G-1050; kill switch mods.aoc.v536_fix=false;
   SP only via lib.mp_gate).

   Carrier. ACE WaterWheelComponent:_reconsider_production (water_wheel_component.lua:101-109) always passes a boolean
   should_reverse, so MechanicalComponent:set_power_produced (mechanical_component.lua:86-100) marks changed and fires
   stonehearth_ace:mechanical:changed (:128-131) also for an identical amount. The service receiver (the v130 S10
   debounce in front of mechanical_service.lua:175-179) queues every network of the wheel, and the next frame's
   _update_network (:81-93) runs the whole _enable_network pass (:105-151): two membership loops, a sum loop with
   add_component and three getters per member, and a setter loop whose per-member equality return (:140) is the first
   place the unchanged power is noticed.

   Gate on MechanicalService._enable_network. The pinned ACE body is skipped only when all of these hold; otherwise it
   runs unchanged:
     - SP (MPGate), no pass in progress, the network id not disqualified for the session;
     - a certificate from the last pass on this network table: it ran through this gate at depth zero, returned
       normally, no other pass started inside it, no recipient returned false, and no _update_graphs ran since (the
       topology epoch is bumped BEFORE the shipped _update_graphs);
     - the current state already is the stock post-state: graph.nodes and network.entities hold the same ids, every
       node's networks_by_entity row holds this network, the members' current mechanical components sum to
       network.produced/consumed/resistance in the same pairs order, the stock formula gives
       network.power_percentage exactly, and every member's _sv.power_percentage equals (enabled and that
       percentage or 0), so every set_power_percentage call would take the :140 return. Re-running the body would
       write the same values and start no effect, script, publication or mark_changed: consumer power, callback
       order, persistence and timing are those of stock.
   Method resolution (G-1043): the sums read _sv directly, so every member must resolve get_power_produced,
   get_power_consumed, get_resistance and set_power_percentage to the bound bodies. Admitted is only the plain
   unclasslib instance form (unclasslib.lua:189, :338): getmetatable(mc) is the bound class, whose raw __index is the
   class itself, and _sv is the instance's own field. The class slots are checked once per hit; per member, after the
   metatable check, the effective functions mc.<method> are compared with them (on that form a raw lookup in mc, then
   in the class: an instance slot is honoured and no foreign code runs). Any other form (a subclass, a chained class,
   a proxy or __index function, an instance override) is never read through its methods: the pass runs the stock body
   and the network id is disqualified for the session, because the set_power_percentage observer sits on the class
   and cannot see such a member's returns. The sandbox has no debug.getmetatable (radiant/lib/check_sandbox.lua:17),
   so a protected metatable whose __metatable names the bound class cannot be told apart; that is an identity
   forgery, not a component form.
   Failure policy (the V-536 minimum conservative policy): a pass that throws, a recipient whose set_power_percentage
   returns false (seen by a pass-scoped observer on MechanicalComponent.set_power_percentage) or a pass on the same
   network nested inside itself disqualifies that network id for the session; it then always runs the stock body.
   Nothing is repaired; is_loading, effects and scripts are never forced.

   Cost: the check is one get_component, getmetatable and a few table reads per member, against the body's
   add_component, get_component and five Lua calls per member; it allocates nothing (each member's percentage is
   compared with network.power_percentage in the sum loop; the later exact formula check makes that the stock
   percentage). A real change pays the check before the body runs.

   Receipt: one bounded `V536 DELIVERED #1` the first time, outside a cell, a pass is skipped. Passes of a network that
   contains an id registered in V536._cell_ids, or while V536._in_cell is set, book cell_* counters and never consume it.
]]

local MPGate = require 'lib.mp_gate'
local TXN = require 'lib.txn_install'

local V536 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v536'))
local _installed = false
local _c = { calls = 0, skipped = 0, skipped_members = 0, passes = 0, certified = 0, uncertified = 0, no_cert = 0,
             verify_fail = 0, verify_error = 0, faults = 0, disq_fault = 0, disq_unacked = 0, disq_nested = 0,
             disq_form = 0, disq_stock = 0, epochs = 0, delegated_mp = 0, cell_skipped = 0, cell_passes = 0,
             delivered = 0, receipt_err = 0, certs_released = 0 }
V536.counters = _c
V536.fail_reasons = {}
V536._in_cell = false
V536._cell_ids = {}

local ACE_VERSION_LOCK = '0.9.6.22/0.9.6.22b'   -- lib/ace_version.lua decides
local MECH = 'stonehearth_ace:mechanical'
local MS_PATH = 'stonehearth_ace.services.server.mechanical.mechanical_service'
local MC_PATH = 'stonehearth_ace.components.mechanical.mechanical_component'
local MS_SRC = 'services/server/mechanical/mechanical_service.lua'
local MC_SRC = 'components/mechanical/mechanical_component.lua'
local PINS = {
   update_graphs = { MS_SRC, 51, 53, '982bdebe:223' },
   get_networks_by_entity = { MS_SRC, 62, 69, 'da79c713:210' },
   update_network = { MS_SRC, 81, 93, '4e48b7e9:383' },
   add_network = { MS_SRC, 95, 103, '91ef6b52:376' },
   enable_network = { MS_SRC, 105, 151, 'b57893ef:2205' },
   get_power_produced = { MC_SRC, 59, 61, '0de2c019:120' },
   get_power_consumed = { MC_SRC, 63, 65, '2908ad97:202' },
   get_resistance = { MC_SRC, 67, 69, 'c4110777:122' },
   set_power_percentage = { MC_SRC, 134, 163, '79152aa2:922' },
}
V536.PINS = PINS
local CHECKS = {
   { 'MS', '_update_graphs', 'update_graphs' },
   { 'MS', '_get_networks_by_entity', 'get_networks_by_entity' },
   { 'MS', '_update_network', 'update_network' },
   { 'MS', '_add_network', 'add_network' },
   { 'MS', '_enable_network', 'enable_network' },
   { 'MC', 'get_power_produced', 'get_power_produced' },
   { 'MC', 'get_power_consumed', 'get_power_consumed' },
   { 'MC', 'get_resistance', 'get_resistance' },
   { 'MC', 'set_power_percentage', 'set_power_percentage' },
}

-- Bound at install (or by bind()): the original bodies and the class slots a skip requires.
local O = {}
V536.orig = O
local LIVE = {}
local MC_cls = nil

function V536.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil, 'no dump' end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil, 'dump failed' end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil, 'unexpected size_t ' .. tostring(sizet) end
   local len = 0
   for k = sizet, 1, -1 do len = len * 256 + d:byte(12 + k) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil, 'empty body' end
   local h = 5381
   for k = 1, #body do
      h = (h * 33 + body:byte(k)) % 4294967296
   end
   return string.format('%08x:%d', h, #body)
end

local function _ends_with_path(src, suffix)
   if src == suffix then return true end
   local n = #suffix
   return #src > n and src:sub(-n) == suffix and src:sub(-n - 1, -n - 1) == '/'
end

-- The chunk name form differs between hosts; the file name (as V-541's in-game pins use it), the line span and the
-- body hash carry the identity.
local function _matches(fn, p)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local named = _ends_with_path(src, p[1]) or src:match('([^/]+)$') == p[1]:match('([^/]+)$')
   if not (named and d.linedefined == p[2] and d.lastlinedefined == p[3]) then
      return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
   end
   local h, why = V536.body_hash(fn)
   if h ~= p[4] then return false, 'body ' .. tostring(h or why) .. ' pinned ' .. p[4] end
   return true
end
V536._matches = _matches

-- Per service instance; transient, never saved.
local _states = setmetatable({}, { __mode = 'k' })
local function _st(svc)
   local st = _states[svc]
   if st == nil then
      st = { epoch = 0, depth = 0, rev = 0, certs = {}, disq = {}, active = {}, unacked = {} }
      _states[svc] = st
   end
   return st
end
V536.state = _st

-- Passes in progress, innermost last; the set_power_percentage observer books into the top entry.
local _stack = {}

local function _fail(reason)
   V536.fail_reasons[reason] = (V536.fail_reasons[reason] or 0) + 1
   return false, reason
end

local function _cell_net(ents)
   if V536._in_cell then return true end
   if next(V536._cell_ids) == nil or type(ents) ~= 'table' then return false end
   for id in pairs(V536._cell_ids) do
      if ents[id] then return true end
   end
   return false
end

-- Failure reasons that name a member's component form (G-1043); the predicate's caller disqualifies on them.
local FOREIGN = { form = true, method = true }

-- True (and the member count) when the pinned _enable_network body would change nothing on this network.
local function _idempotent(svc, network, graph)
   local cls, gpp, gpc, gr, spp = MC_cls, LIVE.gpp, LIVE.gpc, LIVE.gr, LIVE.spp
   -- the class resolves its instances through itself to the bound bodies (a __user_get would make __index a function)
   if not rawequal(rawget(cls, '__index'), cls) or rawget(cls, 'get_power_produced') ~= gpp
         or rawget(cls, 'get_power_consumed') ~= gpc or rawget(cls, 'get_resistance') ~= gr
         or rawget(cls, 'set_power_percentage') ~= spp then
      return _fail('slots')
   end
   local nodes, ents = graph.nodes, network.entities
   local nbe, nid = svc._networks_by_entity, network.id
   -- :116-124 add nothing: every node is a member whose row already holds this network
   local n = 0
   for id in pairs(nodes) do
      if not ents[id] then return _fail('join') end
      local row = nbe[id]
      if row == nil or row[nid] ~= true then return _fail('row') end
      n = n + 1
   end
   -- :107-113 remove nothing; :127-135 the same sums in the same pairs order; :147-150 every member takes the :140
   -- return, compared with network.power_percentage here and made exact by the formula check below. A missing
   -- component would be created by the body's add_component, so it is a miss here.
   local pct = network.power_percentage
   local produced, consumed, resistance, m = 0, 0, 0, 0
   for id, entity in pairs(ents) do
      if not nodes[id] then return _fail('leave') end
      local mc = entity:get_component(MECH)
      if mc == nil then return _fail('component') end
      -- checked before mc is indexed: on this form the lookups below touch only mc and cls
      if not rawequal(getmetatable(mc), cls) then return _fail('form') end
      if mc.get_power_produced ~= gpp or mc.get_power_consumed ~= gpc or mc.get_resistance ~= gr
            or mc.set_power_percentage ~= spp then
         return _fail('method')
      end
      local sv = rawget(mc, '_sv')
      if type(sv) ~= 'table' then return _fail('form') end
      produced = produced + sv.produces
      consumed = consumed + (sv.enabled and sv.consumes or 0)
      resistance = resistance + sv.resistance
      if sv.power_percentage ~= (sv.enabled and pct or 0) then return _fail('member') end
      m = m + 1
   end
   if m ~= n then return _fail('count') end
   -- :137-144
   local percentage = math.min(1, (produced - resistance) / math.max(1, consumed))
   if percentage < 0.01 then
      percentage = 0
   end
   if produced ~= network.produced or consumed ~= network.consumed or resistance ~= network.resistance
         or percentage ~= pct then
      return _fail('sums')
   end
   return true, m
end

local function _book_skip(network, members, cell)
   if cell then
      _c.cell_skipped = _c.cell_skipped + 1
      return
   end
   _c.skipped = _c.skipped + 1
   _c.skipped_members = _c.skipped_members + members
   if _c.delivered == 0 then
      _c.delivered = 1
      if not pcall(function()
         log:always('V536 DELIVERED #1 mechanical network %s: an unchanged recompute over %d members was skipped after the full state matched the stock post-state (stock reruns the whole _enable_network pass)',
            tostring(network.id), members)
      end) then _c.receipt_err = _c.receipt_err + 1 end
   end
end

-- The pinned body under the certificate/disqualification bookkeeping.
local function _pass(svc, st, network, graph, id, cell)
   if id ~= nil and st.active[id] then
      if not st.disq[id] then
         st.disq[id] = true
         _c.disq_nested = _c.disq_nested + 1
      end
   end
   local outer = st.depth == 0
   st.rev = st.rev + 1
   local rev0, epoch0 = st.rev, st.epoch
   if id ~= nil then
      st.certs[id] = nil
      st.unacked[id] = nil
      st.active[id] = (st.active[id] or 0) + 1
   end
   st.depth = st.depth + 1
   _stack[#_stack + 1] = { st = st, id = id }
   if cell then _c.cell_passes = _c.cell_passes + 1 else _c.passes = _c.passes + 1 end
   -- V301-EXEMPT: the error is rethrown unchanged after the bookkeeping unwinds; the network then stays stock.
   local ok, err = pcall(O.enable_network, svc, network, graph)
   _stack[#_stack] = nil
   st.depth = st.depth - 1
   if id ~= nil then
      local a = st.active[id] - 1
      st.active[id] = (a > 0) and a or nil
   end
   if not ok then
      _c.faults = _c.faults + 1
      if id ~= nil then
         st.certs[id] = nil
         if not st.disq[id] then
            st.disq[id] = true
            _c.disq_fault = _c.disq_fault + 1
         end
      end
      error(err, 0)
   end
   if id == nil then return end
   if st.unacked[id] then
      st.unacked[id] = nil
      if not st.disq[id] then
         st.disq[id] = true
         _c.disq_unacked = _c.disq_unacked + 1
      end
   end
   -- an inner pass (rev moved) or a topology update (epoch moved) inside this one: no certificate
   if outer and not st.disq[id] and st.rev == rev0 and st.epoch == epoch0 then
      st.certs[id] = { net = network, graph = graph, epoch = epoch0 }
      _c.certified = _c.certified + 1
   else
      _c.uncertified = _c.uncertified + 1
   end
end

local function _enable_network(self, network, graph)
   if MPGate.latched() then
      _c.delegated_mp = _c.delegated_mp + 1
      return O.enable_network(self, network, graph)
   end
   _c.calls = _c.calls + 1
   local st = _st(self)
   local id = type(network) == 'table' and network.id or nil
   -- a new network's first pass still has empty entities; its members-to-be are the graph's nodes
   local cell = _cell_net(type(network) == 'table' and network.entities or nil)
      or _cell_net(type(graph) == 'table' and graph.nodes or nil)
   if id ~= nil and st.depth == 0 then
      if st.disq[id] then
         _c.disq_stock = _c.disq_stock + 1
      else
         local cert = st.certs[id]
         if cert ~= nil and rawequal(cert.net, network) and rawequal(cert.graph, graph) and cert.epoch == st.epoch then
            local okV, same, members = pcall(_idempotent, self, network, graph)
            if okV and same == true then
               _book_skip(network, members, cell)
               return
            end
            if okV then
               _c.verify_fail = _c.verify_fail + 1
               -- a member resolved outside the plain class form: its setter returns need not reach the class
               -- observer, so no later certificate on this network could vouch for them
               if FOREIGN[members] then
                  st.disq[id] = true
                  _c.disq_form = _c.disq_form + 1
               end
            else
               _c.verify_error = _c.verify_error + 1
            end
         else
            _c.no_cert = _c.no_cert + 1
         end
      end
   end
   _pass(self, st, network, graph, id, cell)
end
V536.enable_network = _enable_network

-- The topology epoch moves before the shipped _update_graphs, so every certificate is void before its loop runs. The
-- void certificates are released here too: a network the update removes never gets another pass that would clear its
-- certificate, which would otherwise keep that network and graph table alive for the session (G-1114).
local function _update_graphs(self)
   if MPGate.latched() then
      return O.update_graphs(self)
   end
   local st = _st(self)
   st.epoch = st.epoch + 1
   _c.epochs = _c.epochs + 1
   if next(st.certs) ~= nil then
      st.certs = {}
      _c.certs_released = _c.certs_released + 1
   end
   return O.update_graphs(self)
end
V536.update_graphs = _update_graphs

local function _acked(top, ...)
   if top.id ~= nil and (...) == false then
      top.st.unacked[top.id] = true
   end
   return ...
end

-- Observer only: arguments, returns and errors pass through unchanged.
local function _set_power_percentage(self, ...)
   if MPGate.latched() then
      return O.set_power_percentage(self, ...)
   end
   local top = _stack[#_stack]
   if top == nil then
      return O.set_power_percentage(self, ...)
   end
   return _acked(top, O.set_power_percentage(self, ...))
end
V536.set_power_percentage = _set_power_percentage

-- The predicate alone, without a certificate (cells and tests).
function V536.would_skip(svc, network, graph)
   local ok, same, why = pcall(_idempotent, svc, network, graph)
   if not ok then return false, 'error: ' .. tostring(same) end
   return same == true, why
end

local function _resolve()
   local MS = radiant.mods.require(MS_PATH)
   assert(type(MS) == 'table', 'ACE MechanicalService missing')
   local MC = radiant.mods.require(MC_PATH)
   assert(type(MC) == 'table', 'ACE MechanicalComponent missing')
   local cls = { MS = MS, MC = MC }
   for _, ch in ipairs(CHECKS) do
      local ok, why = _matches(rawget(cls[ch[1]], ch[2]), PINS[ch[3]])
      assert(ok, ch[2] .. ' is not the pinned ACE body: ' .. tostring(why))
   end
   return MS, MC
end

local function _bind_slots(MS, MC, spp_live)
   MC_cls = MC
   O.enable_network = rawget(MS, '_enable_network')
   O.update_graphs = rawget(MS, '_update_graphs')
   O.set_power_percentage = rawget(MC, 'set_power_percentage')
   LIVE.gpp = rawget(MC, 'get_power_produced')
   LIVE.gpc = rawget(MC, 'get_power_consumed')
   LIVE.gr = rawget(MC, 'get_resistance')
   LIVE.spp = spp_live or O.set_power_percentage
end

-- For a cell in a leg without the install: binds the pins read-only so would_skip runs against stock.
function V536.bind()
   local MS, MC = _resolve()
   _bind_slots(MS, MC, nil)
   return true
end

-- deps = { version = ACE version string, fault_arm = string|nil }
function V536.arm(deps)
   return TXN.run('v536_fix', function(t)
      local MS, MC
      t:preflight(function()
         assert(require('lib.ace_version').known(deps.version, 'v536_noopnet'), 'ACE ' .. tostring(deps.version) .. ' != locked ' .. ACE_VERSION_LOCK)
         MS, MC = _resolve()
         assert(rawget(MS, '_aoc_v536') == nil and rawget(MC, '_aoc_v536') == nil, 'already patched')
      end)
      _bind_slots(MS, MC, _set_power_percentage)
      t:mut(MS, '_update_graphs', _update_graphs)
      t:fault('after_graphs')
      t:mut(MC, 'set_power_percentage', _set_power_percentage)
      t:fault('after_setter')
      t:mut(MS, '_enable_network', _enable_network)
      t:fault('after_enable')
      t:sentinel(MS, '_aoc_v536', true)
      t:sentinel(MC, '_aoc_v536', true)
      t:commit()
   end, deps.fault_arm)
end

function V536.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v536_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v536_fix', true) == false then
      log:always('PATCH v536_fix SKIPPED (kill switch mods.aoc.v536_fix=false)')
      return
   end
   local s10a = 0
   local ok, err = pcall(function()
      assert(rawget(_G, 'stonehearth_ace'), 'ACE not present (vanilla mode)')
      local info = radiant.resources.load_json('/stonehearth_ace/version.json')
      local okA, errA = V536.arm({ version = info and tostring(info.version) })
      assert(okA, errA)
      local MS = radiant.mods.require(MS_PATH)
      s10a = (type(MS) == 'table' and rawget(MS, '_sperf_old__on_entity_changed') ~= nil) and 1 or 0
   end)
   if ok then
      log:always('PATCH v536_fix INSTALLED (ACE MechanicalService._enable_network: a pass is skipped only when the network state already equals the stock post-state under a certificate from its last clean pass; members admitted only as plain instances of the bound class; topology epoch before _update_graphs; a fault, a false recipient return, a nested same-network pass or a member of another form leaves the network stock for the session; MP delegates to stock; s10a=%d)', s10a)
      pcall(function() require('lib.perf_counters').register('v536', _c) end)
   else
      log:always('PATCH v536_fix SKIPPED err=%s', tostring(err))
   end
end

return V536
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file afd4d61c
