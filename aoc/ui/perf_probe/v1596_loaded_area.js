(window._aocUiEntries = window._aocUiEntries || []).push('v1596_loaded_area');
// V-1596 (UI; kill switch mods.aoc.v1596_fix=false, default on; the map pick page). The map pick (ui/shell/
// select_settlement/map.js _drawCrosshairs) clears a square of settlement_radius cells around the pointer (38 on
// Normal), while the server loads whole tiles: generate_start_location (game_creation_service.lua:497-520) takes the
// cell's centre (overview_map.lua:86-95), its tile (world_generation_service.lua:237-243) and generate_tiles with the
// generation radius around it (:255-263). The tile borders fall in the middle of the map's cells, so per axis, for the
// 0-based cell c, b = 8 cells a tile, the margin m = map_info.macro_block_margin and the radius R = m / b, the tiles
// t - R .. t + R load with t = floor((c + 1 + m) / b): cells [(t - R) b - m - 0.5, (t + R + 1) b - m - 0.5). The game's
// Tiny world has no margin and loads its whole 2 x 2 tiles (radius 1); Extra Map Options keeps the margin equal to its
// radius (world_size), so the same rule holds there (Micro: one tile). Codex G-1452: the old square was off in 5 969
// of 5 985 picks on Normal.
// Fix: the widget's _drawCrosshairs draws the loaded area instead of the square: the page darkened outside it, the
// area's border, and where it reaches past the map's edge (the margin the map does not show) a heavy dashed border on
// that edge; the pointer's cell and its dashed lines (the start point) as before. A click also draws it for the
// clicked cell (a click with no move before it showed nothing). Terrain, coordinates and the seed are untouched. A map
// without a usable map_info is drawn as the game draws it. ES5 for Chromium 55.
(function () {
   'use strict';
   var TAG = '[aoc] PATCH v1596_fix';
   var B = 8;   // map cells (macro blocks) per tile: tile size 256 / macro block 32
   var counters = { install_state: 'none', installed: 0, draws: 0, stock: 0, clipped: 0, faults: 0, delivered: 0 };
   var api = window._aocV1596 = { counters: counters, cell_active: false, last: null };

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }

   // the tiles one axis loads for 0-based cell c of an inset map n cells long with margin m: [lo, hi) in cells
   function axis(c, n, m) {
      var tiles = Math.round((n + 2 * m + 1) / B);
      var R = m / B;
      if (m === 0 && tiles <= 2) { R = 1; }   // the game's Tiny world: generation radius 1 on 2 x 2 tiles
      var t = Math.floor((c + 1 + m) / B);
      if (tiles > 2 * R + 1) { t = Math.max(R, Math.min(tiles - 1 - R, t)); }
      var t0 = Math.max(t - R, 0);
      var t1 = Math.min(t + R, tiles - 1);
      return [t0 * B - m - 0.5, (t1 + 1) * B - m - 0.5];
   }
   // the loaded area in cells for the map info and the 0-based cell, or null when the map info is not usable
   function loadedArea(info, cellX, cellY) {
      if (!info || typeof info.width !== 'number' || typeof info.height !== 'number' || typeof info.macro_block_margin !== 'number') { return null; }
      var m = info.macro_block_margin;
      if (m < 0 || m % B !== 0 || info.width <= 0 || info.height <= 0) { return null; }
      var x = axis(cellX, info.width, m), y = axis(cellY, info.height, m);
      return { x0: x[0], x1: x[1], y0: y[0], y1: y[1] };
   }
   api.loadedArea = loadedArea;
   api.axis = axis;

   function draw(self, context, cellX, cellY, area) {
      var cs = self.options.cellSize;
      var W = self.mapWidth, H = self.mapHeight;
      self._clearCrosshairs(context);
      context.globalAlpha = 0.4;
      context.fillStyle = '#000000';
      context.fillRect(0, 0, W, H);
      var px0 = area.x0 * cs, px1 = area.x1 * cs, py0 = area.y0 * cs, py1 = area.y1 * cs;
      var cx0 = Math.max(0, px0), cx1 = Math.min(W, px1), cy0 = Math.max(0, py0), cy1 = Math.min(H, py1);
      if (cx1 > cx0 && cy1 > cy0) { context.clearRect(cx0, cy0, cx1 - cx0, cy1 - cy0); }
      // the area's border: thin and solid inside the map; heavy and dashed where the area goes on past the map's edge
      var edges = [
         [cx0, cy0, cx1, cy0, py0 < 0], [cx0, cy1, cx1, cy1, py1 > H],
         [cx0, cy0, cx0, cy1, px0 < 0], [cx1, cy0, cx1, cy1, px1 > W]
      ];
      var clipped = 0;
      context.globalAlpha = 0.9;
      context.strokeStyle = '#ffffff';
      for (var i = 0; i < edges.length; i++) {
         var e = edges[i];
         if (e[4]) { clipped++; context.lineWidth = 3.0; context.setLineDash([6, 4]); } else { context.lineWidth = 1.0; context.setLineDash([]); }
         self._drawLine(context, e[0] + (e[4] && e[0] === e[2] ? (e[0] === 0 ? 1.5 : -1.5) : 0), e[1] + (e[4] && e[1] === e[3] ? (e[1] === 0 ? 1.5 : -1.5) : 0),
                        e[2] + (e[4] && e[0] === e[2] ? (e[2] === 0 ? 1.5 : -1.5) : 0), e[3] + (e[4] && e[1] === e[3] ? (e[3] === 0 ? 1.5 : -1.5) : 0));
      }
      if (clipped) { counters.clipped++; }
      // the start point: the pointer's cell and its dashed lines, as the game draws them
      var lineX = cellX * cs + cs / 2, lineY = cellY * cs + cs / 2;
      context.globalAlpha = 0.8;
      context.fillStyle = '#ffc000';
      context.fillRect(cellX * cs, cellY * cs, cs, cs);
      context.strokeStyle = '#000000';
      context.lineWidth = 1.0;
      context.setLineDash([2]);
      self._drawLine(context, 0, lineY, lineX - cs / 2, lineY);
      self._drawLine(context, lineX + cs / 2, lineY, W, lineY);
      self._drawLine(context, lineX, 0, lineX, lineY - cs / 2);
      self._drawLine(context, lineX, lineY + cs / 2, lineX, H);
      context.globalAlpha = 1.0;
      api.last = { cellX: cellX, cellY: cellY, x0: area.x0, x1: area.x1, y0: area.y0, y1: area.y1, clipped: clipped };
   }

   function install() {
      if (counters.install_state === 'installed') { return; }
      var W = window.jQuery && jQuery.stonehearth && jQuery.stonehearth.stonehearthMap;
      if (typeof W !== 'function' || !W.prototype || typeof W.prototype._drawCrosshairs !== 'function' || typeof W.prototype._onMouseClick !== 'function'
          || typeof W.prototype._drawLine !== 'function' || typeof W.prototype._clearCrosshairs !== 'function') {
         counters.install_state = 'skipped';
         jslog(TAG + ' SKIPPED (the map widget is not the game\'s shape)');
         return;
      }
      jQuery.widget('stonehearth.stonehearthMap', W, {
         _drawCrosshairs: function (context, cellX, cellY) {
            var area = null;
            try { area = loadedArea(this.options.mapInfo, cellX, cellY); } catch (e) { counters.faults++; }
            if (!area) {
               counters.stock++;
               return this._super(context, cellX, cellY);
            }
            try {
               draw(this, context, cellX, cellY, area);
               counters.draws++;
               if (counters.delivered === 0 && !api.cell_active) {
                  counters.delivered = 1;
                  jslog('[aoc] V1596 DELIVERED #1 the map pick shows the area that loads');
               }
            } catch (e2) {
               counters.faults++;
               return this._super(context, cellX, cellY);
            }
         },
         // a click draws the area of the clicked cell too (no mouse move may have come before it)
         _onMouseClick: function (view, e) {
            try {
               if (!this._suspended && this.options.mapInfo) {
                  var cs = this.options.cellSize;
                  var cx = Math.floor(e.offsetX / cs), cy = Math.floor(e.offsetY / cs);
                  if (cx !== this.mouseCellX || cy !== this.mouseCellY) {
                     this.mouseCellX = cx;
                     this.mouseCellY = cy;
                     this._drawCrosshairs(this.overlayContext, cx, cy);
                  }
               }
            } catch (e3) { counters.faults++; }
            return this._super(view, e);
         }
      });
      counters.installed = 1;
      counters.install_state = 'installed';
      jslog(TAG + ' INSTALLED (the map pick shows the tiles that load around the chosen cell; default on, kill switch mods.aoc.v1596_fix=false)');
   }
   api.install = install;

   var attempts = 0;
   function query(key, cb) {
      var settled = false;
      (window._aocConfig || radiant).call('radiant:get_config', key)
         .done(function (o) { if (!settled) { settled = true; cb(true, o ? o[key] : undefined); } })
         .fail(function () { if (!settled) { settled = true; cb(false); } });
      setTimeout(function () { if (!settled) { settled = true; cb(false); } }, 8000);
   }
   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call) { setTimeout(gate, 1000); return; }
      attempts++;
      query('mods.aoc.patches_enabled', function (ok1, master) {
         if (!ok1) { if (attempts < 3) { setTimeout(gate, 1000); return; } jslog(TAG + ' SKIPPED (master gate unanswered -- fail-closed)'); return; }
         if (master === false) { jslog(TAG + ' SKIPPED (patches_enabled=false -- disabled via config)'); return; }
         query('mods.aoc.v1596_fix', function (ok2, val) {
            if (!ok2) { if (attempts < 3) { setTimeout(gate, 1000); return; } jslog(TAG + ' SKIPPED (config reply missing -- fail-closed)'); return; }
            if (val === false) { jslog(TAG + ' SKIPPED (kill switch mods.aoc.v1596_fix=false)'); return; }
            try { install(); } catch (e) { jslog(TAG + ' SKIPPED (install fault: ' + errText(e) + ')'); }
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2791008c */
