-- Client endpoint for the UI visibility watchdog. Plain RPC remains available
-- when Ember and route traces are stalled.

-- The router instantiates handlers, so this must remain a class. A request that
-- arrives while the client VM is being replaced fails inside the router itself
-- (V-331, R286c); the loading page therefore arms its aoc: polls only after a
-- positive client-ready point and ends its lifecycle on the first failure --
-- nothing here retries.
local UiWatchCallHandler = class()

function UiWatchCallHandler:get_ui_watch_state(session, response)
   local sp = rawget(_G, 'aoc')
   -- V-360/R183 boot 1: a truthy non-boolean here (boxed userdata)
   -- made the native response encoder emit '"game_joined":' with NO
   -- value -- invalid JSON, stranding the caller's deferred. Response
   -- fields must be hard-coerced to plain JSON types.
   local joined = (sp and sp._ui_watch and sp._ui_watch.game_joined) == true

   local route = ''
   local ok, data = pcall(function()
      return _radiant.client.get_ui_route_datastore():get_data()
   end)
   if ok and data and type(data.route) == 'string' then
      route = data.route
   end

   response:resolve({ game_joined = joined, route = route })
end

-- ui_ready_signal calls this after each document load, once the overlay is gone.
function UiWatchCallHandler:notify_ui_ready(session, response)
   local sp = rawget(_G, 'aoc')
   if sp and sp._ui_watch then
      sp._ui_watch.ui_ready = true
   end
   response:resolve({})
end


-- Called by the title page before the loading transition so the menu music is
-- already fading when the overlay's HTML audio starts. G-973: the answer is the owner's own result (faded=1 only when
-- its native recommendation went out; owner=0 when the function is missing), numbers rather than booleans.
function UiWatchCallHandler:menu_fade_out(session, response, reason)
   local sp = rawget(_G, 'aoc')
   local fn = sp and sp.menu_fade_out
   local ok, faded = false, false
   if fn then
      ok, faded = pcall(fn, reason)
   end
   response:resolve({ faded = (ok and faded == true) and 1 or 0, owner = fn and 1 or 0 })
end

-- Release the hold before the page swap so normal game music can fade in.
function UiWatchCallHandler:overlay_music_release(session, response)
   local sp = rawget(_G, 'aoc')
   local fn = sp and sp.overlay_music_release
   if fn then
      pcall(fn)
   end
   response:resolve({})
end

-- Report the engine's current UI screen so the loading overlay can stop its
-- audio when the player returns to the title screen. The engine keeps
-- playing title music through FMOD regardless of which browser page is
-- active, so the overlay cannot infer this from its own document.
function UiWatchCallHandler:overlay_screen_check(session, response)
   local scr = ''
   pcall(function()
      scr = _radiant.client.get_current_ui_screen()
   end)
   response:resolve({ screen = scr })
end

-- status (V-143): 'cued' (the channel is displaced), 'retry', 'terminal' (the hold went back to stock) or 'stopped'
-- (feature off, hold released, or not a loading screen). `cued` stays for the pre-V-143 page contract.
function UiWatchCallHandler:overlay_music_cue(session, response, opts)
   local sp = rawget(_G, 'aoc')
   local fn = sp and sp.overlay_music_cue
   local status = 'retry'
   if fn then
      local html_mode = type(opts) == 'table' and opts.html_audio == true
      -- V-143: the page's claim that its HTML audio really plays (the claim's admission)
      local playing = type(opts) == 'table' and opts.playing == true
      local ok, res = pcall(fn, html_mode, playing)
      if ok and res == true then
         status = 'cued'
      elseif ok and type(res) == 'string' then
         status = res
      end
   end
   response:resolve({ cued = status == 'cued', status = status })
end

-- Prints the client VM's mass seam census row on demand (play-session lane;
-- the row is otherwise timer-driven). Inert unless mass_census is on.
function UiWatchCallHandler:mass_client_report(session, response)
   local ok, err = pcall(function()
      require('patches.mass_seam_census').report('client')
   end)
   response:resolve({ ok = ok == true, err = (not ok) and tostring(err) or nil })
end

-- Measurement instrument (gate mods.aoc.camera_rpc, default OFF).
-- The game ignores synthetic keyboard/mouse input for camera control,
-- so a benchmark cannot position the view for the mandatory sky and
-- geometry measurement windows. This drives the first-party client
-- camera service directly, which makes the camera EXACTLY reproducible
-- across every leg of a paired series instead of hand-placed. It never
-- runs in normal play and changes no gameplay state.
function UiWatchCallHandler:set_camera(session, response, opts)
   if radiant.util.get_config('camera_rpc', false) ~= true then
      response:resolve({ ok = false, reason = 'gate off' })
      return
   end
   local out = { ok = false }
   local okc, err = pcall(function()
      local cam = stonehearth.camera
      assert(cam ~= nil, 'camera service missing')
      local Point3 = _radiant.csg.Point3
      if type(opts) == 'table' and opts.pos then
         cam:set_position(Point3(opts.pos.x, opts.pos.y, opts.pos.z))
      end
      if type(opts) == 'table' and opts.look_at then
         cam:look_at(Point3(opts.look_at.x, opts.look_at.y, opts.look_at.z))
      end
      local p = cam:get_position()
      out.ok = true
      out.pos = { x = p.x, y = p.y, z = p.z }
   end)
   if not okc then
      out.err = tostring(err)
   end
   response:resolve(out)
end

return UiWatchCallHandler
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 63cf26fe
