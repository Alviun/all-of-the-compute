(window._aocUiEntries = window._aocUiEntries || []).push('v191_cert');
// SUPERSEDED (G-381/G-382 redesign): V-191 certification is now fully
// server-side -- the server polls the real viewer flags itself via
// get_global_config and drives its state machine directly, so the
// former client protocol (config mirroring, generation-tagged acks,
// renderer gating, retry/timeout handling) no longer exists. This file
// stays as an inert registration stub so the UI entry sweep's
// manifest-derived expectations remain satisfied.
(function () {
   'use strict';
   // Intentionally no behavior.
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2e746048 */
