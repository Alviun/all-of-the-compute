--[[
   TXN_REGISTRY -- adopted transactional installers (V-302). Each
   adopted module registers its install body plus two read-only state
   probes so the fault matrix (patches/v302_matrix.lua) can drive the
   full inject-throw / verify-stock / retry-install verdict in one VM.

     REG.add{
        name = 'v032_fix',
        body = function(t) ... t:mut(...) t:fault('label') ... end,
        faults = { 'label1', 'label2' },   -- every fault point in body
        is_stock = function() return <no trace of the patch> end,
        is_installed = function() return <patch fully live> end,
     }

   Bodies must be self-contained (require their own classes) and
   idempotent under rollback: after a failed TXN.run the next call
   starts from clean stock.
]]

local REG = {}

local _entries = {}

function REG.add(entry)
   assert(type(entry) == 'table' and type(entry.name) == 'string'
      and type(entry.body) == 'function' and type(entry.faults) == 'table'
      and type(entry.is_stock) == 'function'
      and type(entry.is_installed) == 'function',
      'ogiltig txn-registrering')
   -- entry.mutant (optional, stacked entries): a G-640 p3 self-test the
   -- matrix runs after the clean install -- clear the entry's own
   -- sentinel while LEAVING the outer wrapper and the underlying owner
   -- sentinel; both probes must then refuse (foreign, never stock).
   _entries[#_entries + 1] = entry
end

function REG.entries()
   return _entries
end

-- G-640 p3: per-entry install notes. TXN.run reports every committed
-- mutation's EXACT pre-install (base) and written reference; stacked
-- probes then compare method slots against those instead of trusting
-- an owner sentinel (a leftover outer wrapper with its own sentinel
-- cleared must read as FOREIGN, never as stock).
local _install_notes = {}

function REG.note_install(name, muts)
   local list = {}
   for _, m in ipairs(muts or {}) do
      list[#list + 1] = { tbl = m.tbl, key = m.key, base = m.base, written = m.written }
   end
   _install_notes[name] = list
end

local function _find_note(name, C, key)
   local list = _install_notes[name]
   if not list then return nil end
   for i = #list, 1, -1 do
      local n = list[i]
      if n.key == key and rawequal(n.tbl, C) then
         return n
      end
   end
   return nil
end

-- G-637 point 4: full-slot probes. A partial rollback could leave a
-- LATER method slot wrapped while the first sentinel looks clean, so
-- both probes must compare EVERY mutated slot.
--
-- Snapshot timing (R81 lesson): module load runs BEFORE ACE's server
-- monkey-patch phase, so an eager snapshot there captures the wrong
-- stock base for every ACE-patched method (v130_a2/k6e, v510_z39 all
-- read as "foreign"). Snapshots are therefore taken at FREEZE time:
-- REG.freeze_snapshots() is called from the install chain right after
-- the ACE boundary and before the first owner install in each VM.
-- specs = { { path=, sentinels={...}, methods={...} }, ... }.
-- A failed snapshot (e.g. an ACE-only class in vanilla) makes both
-- probes throw loudly instead of guessing.
-- Matrix ownership: when the fault matrix runs (gate v302_matrix) it
-- must OWN every adopted installation in the boot. Adopted owner
-- installs consult this instead of growing one bespoke kill switch per
-- bundle: with the matrix gate on they skip loudly and leave the
-- entries stock for the matrix to fault and clean-install.
function REG.owner_installs_enabled()
   return radiant.util.get_config('v302_matrix', false) ~= true
end

local _pending_freezes = {}

function REG.freeze_snapshots()
   for _, fn in ipairs(_pending_freezes) do
      fn()
   end
   _pending_freezes = {}
end

function REG.slot_probes(specs, entry_name)
   local snap, snap_err = nil, nil
   _pending_freezes[#_pending_freezes + 1] = function()
      local ok, err = pcall(function()
         local s = {}
         for _, spec in ipairs(specs) do
            local C = radiant.mods.require(spec.path)
            local per = {}
            for _, m in ipairs(spec.methods) do
               local f = C[m]
               assert(type(f) == 'function', spec.path .. '.' .. m .. ' saknas vid snapshot')
               per[m] = f
            end
            s[#s + 1] = { spec = spec, methods = per }
         end
         snap = s
      end)
      if not ok then snap_err = err end
   end
   local function _need()
      if not snap then
         error('slot-snapshot saknas (freeze ej korda eller fel): ' .. tostring(snap_err), 0)
      end
   end
   local function is_stock()
      _need()
      for _, e in ipairs(snap) do
         local C = radiant.mods.require(e.spec.path)
         for _, s in ipairs(e.spec.sentinels) do
            if rawget(C, s) ~= nil then return false end
         end
         local owned = false
         for _, os in ipairs(e.spec.allow_owner_sentinels or {}) do
            if rawget(C, os) ~= nil then owned = true end
         end
         for _, m in ipairs(e.spec.methods) do
            -- G-640 p3: once THIS entry has installed in this VM, its
            -- stock state means the slot equals the EXACT reference
            -- that existed immediately before that install -- a
            -- leftover outer wrapper reads FOREIGN even when an
            -- underlying owner sentinel is present.
            local note = entry_name and _find_note(entry_name, C, m) or nil
            if note then
               if C[m] ~= note.base then return false end
            elseif not owned then
               -- Never installed here: fall back to the freeze
               -- snapshot; a declared underlying owner explains a
               -- differing slot (z15-on-z6 stacking).
               if C[m] ~= e.methods[m] then return false end
            end
         end
      end
      return true
   end
   local function is_installed()
      _need()
      for _, e in ipairs(snap) do
         local C = radiant.mods.require(e.spec.path)
         for _, s in ipairs(e.spec.sentinels) do
            if rawget(C, s) == nil then return false end
         end
         for _, m in ipairs(e.spec.methods) do
            local note = entry_name and _find_note(entry_name, C, m) or nil
            if note then
               -- Installed means the slot holds exactly what we wrote.
               if C[m] ~= note.written then return false end
            else
               if C[m] == e.methods[m] then return false end
            end
         end
      end
      return true
   end
   -- G-640 p3 stacked mutant: with the entry INSTALLED, clear its own
   -- sentinel while leaving the outer wrapper and the underlying owner
   -- sentinel in place. Both probes must refuse (a leftover outer
   -- wrapper may never read as stock). Restores the sentinel exactly.
   local stacked_mutant = nil
   for _, spec in ipairs(specs) do
      if spec.allow_owner_sentinels and #spec.allow_owner_sentinels > 0 then
         stacked_mutant = function()
            _need()
            for _, e in ipairs(snap) do
               local sp = e.spec
               if sp.allow_owner_sentinels and #sp.allow_owner_sentinels > 0 then
                  local C = radiant.mods.require(sp.path)
                  for _, s in ipairs(sp.sentinels) do
                     local saved = rawget(C, s)
                     if saved == nil then
                        return false, 'mutant: entryns sentinel ' .. s .. ' var inte satt (ej installerad?)'
                     end
                     rawset(C, s, nil)
                     local st, inst
                     local okP, errP = pcall(function()
                        st = is_stock()
                        inst = is_installed()
                     end)
                     rawset(C, s, saved)
                     if not okP then
                        return false, 'mutant: probe kastade: ' .. tostring(errP)
                     end
                     if st then
                        return false, 'mutant: kvarlamnad yttre wrapper laste som STOCK (' .. s .. ')'
                     end
                     if inst then
                        return false, 'mutant: kvarlamnad yttre wrapper laste som INSTALLED (' .. s .. ')'
                     end
                  end
               end
            end
            return true
         end
         break
      end
   end
   return is_stock, is_installed, stacked_mutant
end

return REG
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 6f151b03
