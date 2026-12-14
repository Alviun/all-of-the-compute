--[[
   V-1379 cell (tools/cells/v1379.ps1; route aoc:drive_v1960 command 'v1379' with { op = ... }; the dispatcher refuses
   it without mods.aoc.drive_rpc, and this test module is not read in a player's game). Server side, every
   SubjectMatterComponent of every entity in the world. Fix leg: AOC's patched class; control leg (v1379_fix=false):
   the stock class with stock entries. Only add_subject writes (one call per op 'add'); every other op reads.
     census   components (and how many run the patched class), entries, compact (V-1379 metatable) and plain
              entries, raw keys per entry, the raw values
              a compact entry may still hold (a false flag, a string equal to the derived one: what a load rebuilds),
              stale strings, the module's counters and whether the class is patched
     reads    every entry against the stock oracle: permanent/unvarying are the raw value or false when absent,
              sentiment_string the raw value or _sentiment_to_string(sentiment) when absent, the rest raw; read through
              normal indexing, get_subject (same table) and get_actives (membership by the stock rule), the
              serializer's probe keys nil. Stock rules: a plain entry holds both flags as booleans and a string
     record   writes every entry as read (normal indexing) to saved_objects/aoc/<name>.json: key "<entity id>|<subject>",
              value "<timestamp>|<permanent>|<unvarying>|<sentiment>|<emote>|<sentiment_string>|<subject>"
     compare  reads such a record and compares every entry whose timestamp is the same here (an entry the game
              touched since then has a newer timestamp and is counted as touched, not compared)
     add      one add_subject on a player_1 citizen for a real subject it does not hold and one for a subject it
              holds: same table back from get_subject, the existing table kept, fresh string and timestamp, flags kept;
              fix: the new entry compact with four raw keys, the existing one without new raw keys
]]

local CELL = {}

local KEYS = { 'permanent', 'unvarying', 'sentiment', 'emote', 'sentiment_string', 'subject', 'timestamp' }
local PROBES = { '__type', '__saved_variables', '__tojson', '__fields', '__nonpersistent' }
local NEW_SUBJECTS = { 'stonehearth:subjects:darkness', 'stonehearth:subjects:death', 'stonehearth:resources:wood:oak_log',
   'stonehearth:resources:stone:hunk_of_stone', 'stonehearth:resources:fiber:silkweed_bundle', 'stonehearth:furniture:comfy_bed' }

local function _module()
   local M = require 'patches.v1379_subjects'   -- not a tail call: env.lua resolves the mod from this frame
   return M
end

local function _class()
   local C = radiant.mods.require('stonehearth.components.subject_matter.subject_matter_component')
   return C
end

-- every (entity id, component) with a subject table
local function _each_component(fn)
   for id, e in pairs(_radiant.sim.get_all_entities()) do
      if e:is_valid() then
         local c = e:get_component('stonehearth:subject_matter')
         local t = c and c._sv and c._sv.table
         if type(t) == 'table' then fn(e:get_id(), c, t) end
      end
   end
end

local function _rawkeys(e)
   local n = 0
   local k = next(e)
   while k ~= nil do
      n = n + 1
      k = next(e, k)
   end
   return n
end

local function _now()
   return stonehearth.calendar:get_elapsed_time()
end

-- what stock answers for an entry, from its raw values
local function _expect(c, e)
   local x = {}
   for _, k in ipairs(KEYS) do x[k] = rawget(e, k) end
   if x.permanent == nil then x.permanent = false end
   if x.unvarying == nil then x.unvarying = false end
   if x.sentiment_string == nil and type(x.sentiment) == 'number' then x.sentiment_string = c:_sentiment_to_string(x.sentiment) end
   return x
end

local function _line(e)
   return string.format('%s|%s|%s|%s|%s|%s|%s', tostring(e.timestamp), tostring(e.permanent), tostring(e.unvarying),
      tostring(e.sentiment), tostring(e.emote), tostring(e.sentiment_string), tostring(e.subject))
end

local function _short(s)
   return tostring(s):gsub('[\r\n]+', ' '):sub(1, 220)
end

function CELL.census()
   local M = _module()
   local C = _class()
   local out = { comps = 0, entries = 0, compact = 0, plain = 0, k4 = 0, k5 = 0, k6 = 0, k7 = 0, k_other = 0,
                 raw_keys = 0, raw_false = 0, raw_derived = 0, stale = 0, plain_missing = 0, rebuild_candidates = 0 }
   out.patched_comps = 0
   _each_component(function(id, c, t)
      out.comps = out.comps + 1
      if c._aoc_v1379 == true then out.patched_comps = out.patched_comps + 1 end
      for subject, e in pairs(t) do
         if type(e) == 'table' then
            out.entries = out.entries + 1
            local n = _rawkeys(e)
            out.raw_keys = out.raw_keys + n
            if n >= 4 and n <= 7 then out['k' .. n] = out['k' .. n] + 1 else out.k_other = out.k_other + 1 end
            local s = rawget(e, 'sentiment')
            local derived = type(s) == 'number' and c:_sentiment_to_string(s) or nil
            local rs = rawget(e, 'sentiment_string')
            if rs ~= nil and rs ~= derived then out.stale = out.stale + 1 end
            if M.is_compact(e) then
               out.compact = out.compact + 1
               local f = rawget(e, 'permanent') == false or rawget(e, 'unvarying') == false
               if f then out.raw_false = out.raw_false + 1 end
               if rs ~= nil and rs == derived then out.raw_derived = out.raw_derived + 1 end
               if f or (rs ~= nil and rs == derived) then out.rebuild_candidates = out.rebuild_candidates + 1 end
            else
               out.plain = out.plain + 1
               if rawget(e, 'permanent') == nil or rawget(e, 'unvarying') == nil or rs == nil then
                  out.plain_missing = out.plain_missing + 1
               end
            end
         end
      end
   end)
   out.installed = (type(C) == 'table' and rawget(C, '_aoc_v1379') == true) and 1 or 0
   for k, v in pairs(M.counters) do out['c_' .. k] = v end
   out.now = _now()
   return out
end

function CELL.reads()
   local M = _module()
   local out = { comps = 0, entries = 0, mismatch = 0, probe_mismatch = 0, get_mismatch = 0, active_mismatch = 0,
                 actives = 0, rule_violations = 0, stale = 0, compact = 0, first = '' }
   local now = _now()
   local function miss(kind, id, subject, detail)
      out[kind] = out[kind] + 1
      if out.first == '' then out.first = _short(string.format('%s %d %s %s', kind, id, tostring(subject), detail)) end
   end
   _each_component(function(id, c, t)
      out.comps = out.comps + 1
      local active = {}
      for _, a in ipairs(c:get_actives()) do active[a] = true end
      local life = c._active_lifetime_seconds
      for subject, e in pairs(t) do
         if type(e) == 'table' then
            out.entries = out.entries + 1
            if M.is_compact(e) then out.compact = out.compact + 1 end
            local x = _expect(c, e)
            for _, k in ipairs(KEYS) do
               local v = e[k]
               if v ~= x[k] or type(v) ~= type(x[k]) then
                  miss('mismatch', id, subject, string.format('%s read=%s expected=%s', k, tostring(v), tostring(x[k])))
               end
            end
            if x.subject ~= subject then miss('mismatch', id, subject, 'subject differs from its key') end
            for _, k in ipairs(PROBES) do
               if e[k] ~= nil then miss('probe_mismatch', id, subject, k .. ' is not nil') end
            end
            if not rawequal(c:get_subject(subject), e) then miss('get_mismatch', id, subject, 'get_subject returned another table') end
            local should = (x.permanent and true or false) or (type(x.timestamp) == 'number' and type(life) == 'number' and now - x.timestamp <= life)
            if should then out.actives = out.actives + 1 end
            if (active[e] == true) ~= (should and true or false) then
               miss('active_mismatch', id, subject, 'in get_actives=' .. tostring(active[e] == true) .. ' by the stock rule=' .. tostring(should))
            end
            if type(x.sentiment) == 'number' and x.sentiment_string ~= c:_sentiment_to_string(x.sentiment) then out.stale = out.stale + 1 end
            -- the stock shape adoption relies on: a plain entry holds both flags as booleans and its string
            if not M.is_compact(e) and (type(rawget(e, 'permanent')) ~= 'boolean' or type(rawget(e, 'unvarying')) ~= 'boolean'
                  or rawget(e, 'sentiment_string') == nil) then
               miss('rule_violations', id, subject, 'plain entry without both flags or its string')
            end
         end
      end
   end)
   out.now = now
   return out
end

function CELL.record(arg)
   local name = tostring(arg and arg.name or 'v1379_cell')
   assert(name:match('^v1379_cell_[%w_]+$'), 'record name must start with v1379_cell_')
   local map, n = {}, 0
   _each_component(function(id, c, t)
      for subject, e in pairs(t) do
         if type(e) == 'table' then
            map[tostring(id) .. '|' .. tostring(subject)] = _line(e)
            n = n + 1
         end
      end
   end)
   radiant.mods.write_object(name, { entries = map, count = n, now = tostring(_now()) })
   return { written = n, name = name, now = _now() }
end

function CELL.compare(arg)
   local name = tostring(arg and arg.name or 'v1379_cell')
   assert(name:match('^v1379_cell_[%w_]+$'), 'record name must start with v1379_cell_')
   local rec = nil
   pcall(function()
      rec = radiant.mods.read_object(name)
   end)
   if type(rec) ~= 'table' or type(rec.entries) ~= 'table' then return { found = 0, name = name } end
   -- differ_fix: a compared entry whose sentiment is the same but whose flags or sentiment string differ (what the
   -- fix answers); a different sentiment or emote at the same timestamp is the game rewriting the entry at the load's
   -- game time with its own random pick (both runs store those raw), counted per field in dfields
   local out = { found = 1, name = name, recorded = tonumber(rec.count) or -1, compared = 0, equal = 0, differ = 0,
                 differ_fix = 0, touched = 0, new_here = 0, missing_here = 0, first = '', dfields = '' }
   local FIELDS = { 'timestamp', 'permanent', 'unvarying', 'sentiment', 'emote', 'sentiment_string', 'subject' }
   local tally = {}
   local seen = {}
   _each_component(function(id, c, t)
      for subject, e in pairs(t) do
         if type(e) == 'table' then
            local key = tostring(id) .. '|' .. tostring(subject)
            local want = rec.entries[key]
            if want == nil then
               out.new_here = out.new_here + 1
            else
               seen[key] = true
               local here = _line(e)
               if here:match('^[^|]*') ~= tostring(want):match('^[^|]*') then
                  out.touched = out.touched + 1
               else
                  out.compared = out.compared + 1
                  if here == want then
                     out.equal = out.equal + 1
                  else
                     out.differ = out.differ + 1
                     local a, b = {}, {}
                     for f in (here .. '|'):gmatch('([^|]*)|') do a[#a + 1] = f end
                     for f in (tostring(want) .. '|'):gmatch('([^|]*)|') do b[#b + 1] = f end
                     for i, f in ipairs(FIELDS) do
                        if a[i] ~= b[i] then tally[f] = (tally[f] or 0) + 1 end
                     end
                     if a[4] == b[4] and (a[2] ~= b[2] or a[3] ~= b[3] or a[6] ~= b[6]) then
                        out.differ_fix = out.differ_fix + 1
                     end
                     if out.first == '' then out.first = _short(key .. ' here=' .. here .. ' recorded=' .. tostring(want)) end
                  end
               end
            end
         end
      end
   end)
   for key in pairs(rec.entries) do
      if not seen[key] then out.missing_here = out.missing_here + 1 end
   end
   local parts = {}
   for _, f in ipairs(FIELDS) do
      if tally[f] then parts[#parts + 1] = f .. '=' .. tally[f] end
   end
   out.dfields = table.concat(parts, ',')
   return out
end

-- one add_subject for a subject the citizen does not hold and one for a subject it holds
function CELL.add()
   local M = _module()
   local out = { found = 0, first = '' }
   local pick, ids = nil, {}
   for _, cit in stonehearth.population:get_population('player_1'):get_citizens():each() do
      ids[#ids + 1] = cit:get_id()
   end
   table.sort(ids)
   for _, id in ipairs(ids) do
      local e = radiant.entities.get_entity(id)
      local c = e and e:is_valid() and e:get_component('stonehearth:subject_matter')
      local t = c and c._sv and c._sv.table
      if type(t) == 'table' and next(t) ~= nil then
         for _, s in ipairs(NEW_SUBJECTS) do
            if t[s] == nil then
               pick = { id = id, c = c, t = t, new = s }
               break
            end
         end
         if pick then break end
      end
   end
   if not pick then return out end
   out.found, out.citizen, out.new_subject = 1, pick.id, pick.new
   local keys = {}
   for k in pairs(pick.t) do keys[#keys + 1] = k end
   table.sort(keys)
   local old_key = keys[1]
   M._cell_active = true
   local ok, err = pcall(CELL._add_pair, M, pick, old_key, out)
   M._cell_active = false
   assert(ok, err)
   return out
end

function CELL._add_pair(M, pick, old_key, out)
   local c, t = pick.c, pick.t
   local now = _now()
   -- a subject it holds
   local before = t[old_key]
   local bx = _expect(c, before)
   local raw0 = _rawkeys(before)
   local compact0 = M.is_compact(before)
   local r1 = c:add_subject(old_key)
   out.old_subject = old_key
   out.old_same_table = rawequal(r1, before) and 1 or 0
   out.old_get_same = rawequal(c:get_subject(old_key), r1) and 1 or 0
   out.old_fresh = (r1.subject == old_key and r1.timestamp == now and r1.sentiment_string == c:_sentiment_to_string(r1.sentiment)) and 1 or 0
   out.old_flags_kept = (r1.permanent == bx.permanent and r1.unvarying == bx.unvarying) and 1 or 0
   out.old_raw_before, out.old_raw_after = raw0, _rawkeys(r1)
   out.old_compact_before, out.old_compact_after = compact0 and 1 or 0, M.is_compact(r1) and 1 or 0
   out.old_line = _short(_line(r1))
   -- a subject it does not hold
   local r2 = c:add_subject(pick.new)
   out.new_get_same = rawequal(c:get_subject(pick.new), r2) and 1 or 0
   out.new_fresh = (r2.subject == pick.new and r2.timestamp == now and r2.sentiment_string == c:_sentiment_to_string(r2.sentiment)) and 1 or 0
   out.new_flags = (r2.permanent == false and r2.unvarying == false) and 1 or 0
   out.new_raw = _rawkeys(r2)
   out.new_compact = M.is_compact(r2) and 1 or 0
   out.new_line = _short(_line(r2))
end

function CELL.drive(arg)
   local op = tostring(arg and arg.op or '')
   local f = CELL[op]
   assert(type(f) == 'function' and op ~= 'drive' and op:sub(1, 1) ~= '_', 'v1379_subjectcell: unknown op ' .. op)
   local r = f(arg)
   r.op = op
   return r
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 385f6b67
