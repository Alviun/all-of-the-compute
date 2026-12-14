--[[
   Benchmark v3 calibration pack (both VMs). Pure Lua work with no game state: the instrument's own noise floor in
   the boot it runs in. An A/A comparison of these rows shows how much of a scenario's spread is the machine, not
   the game.
]]

return function(Core, vm)
   -- No empty-loop scenario: a bare increment loop measures interpreter dispatch alignment, which shifts by ~10 %
   -- between boots of identical bytes, and says nothing about game cost.

   -- fixed arithmetic and string work (deterministic inputs from the scenario's own stream)
   Core.register({
      name = 'calib_mix_' .. vm, group = 'calibration', ops = 20000,
      setup = function(ctx)
         local v = {}
         for i = 1, 256 do v[i] = ctx.rng.int(1, 100000) end
         return { v = v, acc = 0 }
      end,
      rep = function(st)
         local v, acc = st.v, 0
         for i = 1, 20000 do
            local x = v[(i % 256) + 1]
            acc = (acc + x * 31 + (x % 7)) % 1000003
         end
         st.acc = acc
      end,
      check = function(st) return Core.fingerprint(st.acc) end,
   })

   -- table allocation and sort: the Lua allocator and the comparison path
   Core.register({
      name = 'calib_alloc_' .. vm, group = 'calibration', ops = 200,
      setup = function(ctx)
         local src = {}
         for i = 1, 200 do src[i] = ctx.rng.int(1, 1000000) end
         return { src = src, last = 0 }
      end,
      rep = function(st)
         local last = 0
         for _ = 1, 200 do
            local t = {}
            for i = 1, #st.src do t[i] = st.src[i] end
            table.sort(t)
            last = t[1] + t[#t]
         end
         st.last = last
      end,
      check = function(st) return Core.fingerprint(st.last) end,
   })
end
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file d346aa6b
