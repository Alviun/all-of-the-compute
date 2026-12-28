-- V-1003 AOC shadows: the Graphics settings page (ui/perf_probe/v1003_shadow_setting.js) calls aoc:v1003_apply on
-- Apply with the switch and shadow level it is saving, so the render stages change at once instead of at the next
-- start. The renderer mode is always the engine's own (a mode change in the same Apply swaps the pipeline). Client.
-- lamps (optional, nil = the saved mods.aoc.v1003_lamp_shadows) lets a test cell compare lamps with and without AOC
-- shadows in one frame state; item_every / lamp_every (optional) the map redraw cadence (1 = every frame); classic
-- (optional, nil = the saved shadows_classic_edges option) the stepped or straight look of roof shadows; item_mode
-- (optional, nil = the saved shadows_items option, V-1260) which item stage draws the item map: off, near or top; ssao
-- (optional, nil = the saved renderer.enable_ssao) the page's corner-shadow box, which Apply does not save (V-1726).
local V1003 = require 'patches.v1003_hshadow'

local V1003CallHandler = class()

-- `deferred`: only an explicit false is passed on (the Graphics page's fallback renderer chosen in this Apply, Codex
-- G-1481); anything else leaves the renderer mode to the engine's own setting
function V1003CallHandler:v1003_apply(session, response, on, shadows, quality, lamps, item_every, lamp_every, classic, deferred, item_mode, ssao)
   -- not `(deferred == false) and false or nil`: that is always nil (false or nil), Codex G-1488
   local chosen = nil
   if deferred == false then chosen = false end
   local ok, res = pcall(V1003.run, { on = on, shadows = shadows, quality = quality, lamps = lamps,
                                      item_every = item_every, lamp_every = lamp_every, classic = classic,
                                      deferred = chosen, v1260_mode = (type(item_mode) == 'string') and item_mode or nil, ssao = ssao })
   response:resolve({ ok = ok, mode = ok and res or nil, err = (not ok) and tostring(res) or nil,
                      light_given_back = V1003.counters.light_given_back or 0 })
end

-- V-1425 (addendum on V-1003): whether AOC shadows can run, for the Graphics page. Read only: ACE present, the
-- high-quality renderer running now, and that pipeline certified as AOC's (lib/pipeline_cert.lua). The page combines it
-- with its own window state (the fallback renderer box), so a change in the same window is followed before Apply.
function V1003CallHandler:v1003_support(session, response)
   local oka, ace = pcall(V1003.has_ace)
   local okh, hq = pcall(function() return require('lib.pipeline_cert').hq() end)
   local okc, cert = pcall(V1003.pipeline_ok)
   response:resolve({ ace = oka and ace == true, hq_now = okh and hq == true, cert = okc and cert == true })
end

return V1003CallHandler
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e0870862
