-- V-786 catalog-build seam for the V-446 config reserve (kill switch mods.aoc.v786_fix=false;
-- aoc/patches/v446_config_reserve.lua): ACE's catalog_lib requires the catalog scripts AOC's mixinto enables
-- (aoc/data/v785/catalog_scripts_mixin.json) in every VM of every session, in the server VM before its entry. It only
-- calls the reserve writer, which writes in a server VM only. An error escaping a catalog script aborts the catalog service (V-785's lesson), so the call runs
-- under pcall, and the module returns a table without update_catalog_data (no per-alias callback).
pcall(function() require('patches.v446_config_reserve').install_catalog() end)
return {}
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 4007e174
