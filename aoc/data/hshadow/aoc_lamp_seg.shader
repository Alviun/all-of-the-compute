[[FX]]

sampler2D lampParams = sampler_state
{
  Filter = None;
  Address = Clamp;
};

sampler2D fowDepth = sampler_state
{
  Filter = None;
  Address = Clamp;
};

sampler2D itemTop = sampler_state
{
  Filter = None;
  Address = Clamp;
};

sampler2D itemBot = sampler_state
{
  Filter = None;
  Address = Clamp;
};

sampler2D itemParams = sampler_state
{
  Filter = None;
  Address = Clamp;
};

sampler2D itemTag = sampler_state
{
  Filter = None;
  Address = Clamp;
};

sampler2D itemMax = sampler_state
{
  Filter = None;
  Address = Clamp;
};

[[VS]]
#version 410

uniform mat4 projMat;
uniform sampler2D lampParams;
uniform vec4 aocLampOpt;
in vec3 vertPos;

// V-1595: the pass covers only the slot rows up to the last one that holds a light (a slot's reach, lampParams texel
// slot w, > 0); the rows above keep what they held, and no lookup reads a slot without a light. The engine's quad is
// one triangle over the unit square (Horde drawFSQuad), so scaling y by rows / 8 still covers every used row whole.
// aocLampOpt.x > 0.5 (mods.aoc.v1595_fix=false): every row as before.
void main(void)
{
  vec3 p = vertPos;
  if (aocLampOpt.x < 0.5) {
    int rows = 0;
    for (int s = 0; s < 64; s++) {
      if (texelFetch(lampParams, ivec2(s, 0), 0).w > 0.0) {
        rows = s / 8 + 1;
      }
    }
    p.y *= float(rows) / 8.0;
  }
  gl_Position = projMat * vec4(p, 1.0);
}


[[FS]]
#version 410
out vec4 fragColor;

// AOC shadows (V-1003, hshadow), lamps: the first of the two passes that build the lamps' horizon maps (AocLampSeg).
// One 256 x 64 block per lamp slot (8 x 8 slots): column = direction a around the light (centred on angle a / 256 turns,
// sampled at a +- 1/4), row = distance step i, covering (R0 + (i-1) dr, R0 + i dr] and row 0 the light's own
// surroundings (0, R0] (the bowl under a fire, the post under a lantern: left out, the floor right under them stayed
// fully lit in a sharp disc, Alviun 2026-11-08), where the step dr = DR, or longer
// for a light that reaches further than R0 + 63 DR (a fire reaches 21 blocks), so the map always covers the whole
// light (aocLampStep, the same in aoc_lamp_lighting.shader). Per texel, for
// occluders within SPLIT of the light (the lamp's own fixture, whose shadow edge is wide far away) and beyond it (the
// scene, with sharper edges) separately: R, B = the steepest slope (height above the light / distance) of anything
// standing in that step of that direction, G, A = the distance where it stands; NONE when nothing. Kept apart so a sharp
// shadow of the scene is not washed out inside the fixture's wide soft edge.
// Occluders: terrain and buildings (fog-of-war map, read at block centres), and items in
// the fine item map. The fog-of-war map holds only top surfaces, so a column that rises above the light within UNDER_R
// of it (its own, or the one it hangs beside) is a roof, an eave or the wall the light is mounted on: then columns that
// rise above the light may be open below (the eave row a wall lantern lights its facade through, the room around a
// lamp) and are left out, while what stays below the light still shades (terrain steps, floors, low walls). A light
// further from any building keeps every column. Sumter's wooden wall lantern (2026-11-07, probe at (-125, 45, 790))
// stands a block out from its wall, just past the eave row 2 above it: that row read as solid and blacked out the
// whole facade. An item column within
// HOUSING_R of the light that encloses the light's height is the lamp's own housing (a lantern's glass): it shades only
// from HOUSING_CLEAR below the light down (the post under it), while parts below the light (a brazier's rim) shade
// as they should. A light under an item of its own (AocLampParams texel 65 + slot, aoc_lamp_params.shader: a forge's
// hood, a hearth's chimney rising more than OWN_RISE above the fire) leaves out the item columns within FIXTURE_R that
// rise above it, as a light under a roof leaves out the building columns: the item map holds a column's top and bottom
// only, so the fixture's mouth reads as solid and its own body shut the light in on every side (B4NTO 2026-11-30).
// Control bit 131072 (mods.aoc.v1504_fix=false) turns the rule off: every item column shades the light as before.
// What a rigged model holds (a hearthling, an animal; the item map's green tag, aoc_item_both.shader) is stored with a
// negative distance: the maps are a few frames old where they are read, a figure has walked on since, and the lookup
// keeps a figure out of the shadow of where it stood (aoc_lamp_lighting.shader, the figure margin).
// aoc_lamp_scan_*.shader keep the steepest up to each step, with its distance and that sign.

uniform sampler2D lampParams;
uniform sampler2D fowDepth;
uniform sampler2D itemTop;
uniform sampler2D itemBot;
uniform sampler2D itemParams;
uniform sampler2D itemTag;   // the top layer's colour: green where a rigged model is the top, red where a tree is
uniform mat4 fowViewMat;
// diagnostics only (engine global, 0 unless a lab cell sets it): x > 0.5 leaves items out, y > 0.5 the fog-of-war
// blocks, z > 0.5 keeps every block even under a roof, w > 0 replaces OWN_RISE
uniform vec4 aocLampDiag;
// V-1595: the item map's coarse maximum (AocItemMax, 8 x 8 item texels per texel, NONE where they hold no item; built
// in the same frame as itemTop, aoc_item_max.shader) and the switch (x > 0.5: mods.aoc.v1595_fix=false)
uniform sampler2D itemMax;
uniform vec4 aocLampOpt;

const int SLOT_W = 256;
const int SLOT_H = 64;
const float AZ = 256.0;
const float R0 = 0.15;
const float DR = 0.19;
const float HOUSING_R = 0.6;
const float HOUSING_CLEAR = 0.5;  // a housing's column shades only from this far below its light down
const float UNDER_ROOF = 0.05;   // a column rising this far above the light ...
const float UNDER_R = 0.6;       // ... within this distance of it puts the light under or beside a building
const float SPLIT = 1.0;
const float FIXTURE_R = 3.0;     // a fixture's own columns stand this close to its light (a forge reaches 2-4 blocks)
const float OWN_RISE = 0.05;     // the item over the light is its own hood when it rises this far above the light
const float NONE = -1000.0;
const float BLOCK_B0 = -0.5;     // block 0's lower edge: the game centres blocks on whole coordinates (aoc_sunw AOC_W_B0)

// the distance step of a light that reaches `reach`
float aocLampStep(float reach)
{
  return max(DR, (reach - R0) / float(SLOT_H - 1));
}

float fowAt(vec2 xz)
{
  vec2 uv = (fowViewMat * vec4(xz.x, 0.0, xz.y, 1.0)).xy;
  if (uv.x <= 0.0 || uv.y <= 0.0 || uv.x >= 1.0 || uv.y >= 1.0) {
    return -1.0e6;
  }
  ivec2 sz = textureSize(fowDepth, 0);
  float d = texelFetch(fowDepth, clamp(ivec2(uv * vec2(sz)), ivec2(0), sz - 1), 0).r;
  return d >= 0.99999 ? -1.0e6 : (d - fowViewMat[3].z) / fowViewMat[1].z;
}

// Where the ray from o along d enters (x) and leaves (y) the axis-aligned cell [c0, c0 + size).
vec2 cellSpan(vec2 o, vec2 invD, vec2 c0, vec2 size)
{
  vec2 t0 = (c0 - o) * invD;
  vec2 t1 = (c0 + size - o) * invD;
  vec2 lo = min(t0, t1);
  vec2 hi = max(t0, t1);
  return vec2(max(lo.x, lo.y), min(hi.x, hi.y));
}

// A cell of height h that the ray crosses from tIn to tOut: its steepest slope seen from the light is at its far edge
// (its near edge when it stands above the light), kept within this step. rig: a rigged model's column, stored with a
// negative distance.
void offer(inout vec4 best, float h, float tIn, float tOut, float r0, float r1, float Ly, bool rig)
{
  float re = clamp(h > Ly ? tIn : tOut, max(r0, 0.05), r1);
  float slope = (h - Ly) / re;
  if (re < SPLIT) {
    if (slope > best.r) {
      best.rg = vec2(slope, rig ? -re : re);
    }
  } else if (slope > best.b) {
    best.ba = vec2(slope, rig ? -re : re);
  }
}

// Visits every cell of a grid (corner g0, cell size cs) that the ray o + t d crosses for t in [t0, t1] of the step
// [rs, re]: mode 0 the fog-of-war blocks (those rising above cap left out), mode 1 the item map's texels. Exact cells,
// not samples: a sampled edge snaps to the samples and the soft ring around a lamp breaks into spokes. 24 cells cover a
// fire's longest step (0.33) across the finest item map (1/32 block) diagonally.
void walk(int mode, inout vec4 best, vec4 L, vec2 d, vec2 invD, float rs, float re, float t0, float t1, vec2 g0,
          vec2 cs, vec4 rng, ivec2 isz, float cap, float ownR)
{
  ivec2 botAt = ivec2(textureSize(itemBot, 0).x - isz.x, 0);   // the bottom layer: the item map's right half
  ivec2 c = ivec2(floor((L.xz + t0 * d - g0) / cs));
  ivec2 st = ivec2(invD.x > 0.0 ? 1 : -1, invD.y > 0.0 ? 1 : -1);
  vec2 tDelta = abs(cs * invD);
  vec2 tMax = (g0 + (vec2(c) + vec2(st.x > 0 ? 1.0 : 0.0, st.y > 0 ? 1.0 : 0.0)) * cs - L.xz) * invD;
  float tIn = t0;
  for (int k = 0; k < 24; k++) {
    float tOut = min(tMax.x, tMax.y);
    if (mode == 0) {
      float h = fowAt(g0 + (vec2(c) + 0.5) * cs);
      if (h > -1.0e5 && h <= cap) {
        offer(best, h, tIn, tOut, rs, re, L.y, false);
      }
    } else if (c.x >= 0 && c.y >= 0 && c.x < isz.x && c.y < isz.y) {
      float dt = texelFetch(itemTop, c, 0).r;
      if (dt < 0.99999) {
        float top = rng.x + (1.0 - dt) / rng.y;
        float bot = rng.x + texelFetch(itemBot, c + botAt, 0).r / rng.y;
        vec4 tg = texelFetch(itemTag, c, 0);
        bool rig = tg.g >= 0.5 && tg.r <= 0.5;
        float mid = 0.5 * (tIn + min(tOut, t1));
        if (mid < ownR && !rig && tg.r <= 0.5 && top > L.y + UNDER_ROOF) {
          // the light's own fixture rising above it: open below (its mouth), left out
        } else if (mid < HOUSING_R && bot <= L.y && top >= L.y) {
          // the lamp's own housing: what of the column stands HOUSING_CLEAR below the light or lower still shades
          // (the post a lantern sits on, the table under a candle); leaving the whole column out lit a full circle
          // under every lamp post (Alviun 2026-11-08)
          if (bot < L.y - HOUSING_CLEAR) {
            offer(best, L.y - HOUSING_CLEAR, tIn, tOut, rs, re, L.y, rig);
          }
        } else {
          offer(best, top, tIn, tOut, rs, re, L.y, rig);
        }
      }
    }
    if (tOut >= t1) {
      break;
    }
    if (tMax.x < tMax.y) {
      tMax.x += tDelta.x;
      c.x += st.x;
    } else {
      tMax.y += tDelta.y;
      c.y += st.y;
    }
    tIn = tOut;
  }
}

void main(void)
{
  ivec2 p = ivec2(gl_FragCoord.xy);
  int sx = p.x / SLOT_W;
  int sy = p.y / SLOT_H;
  int a = p.x - sx * SLOT_W;
  int i = p.y - sy * SLOT_H;
  // L.w = the light's reach: steps beyond it hold nothing
  vec4 L = texelFetch(lampParams, ivec2(sx + sy * 8, 0), 0);
  float dr = aocLampStep(L.w);
  float r0 = i == 0 ? 0.0 : R0 + float(i - 1) * dr;
  float r1 = i == 0 ? R0 : r0 + dr;
  if (L.w <= 0.0 || r0 > L.w) {
    fragColor = vec4(NONE, 0.0, NONE, 0.0);
    return;
  }
  vec4 win = texelFetch(itemParams, ivec2(0, 0), 0);
  vec4 rng = texelFetch(itemParams, ivec2(1, 0), 0);
  bool items = win.z > 0.0 && rng.y > 0.0 && aocLampDiag.x < 0.5;
  bool blocks = aocLampDiag.y < 0.5;
  float nearTop = -1.0e6;
  // the blocks around the light, by their lower corners (blocks are centred on whole coordinates: BLOCK_B0)
  vec2 lc = floor(L.xz - BLOCK_B0) + BLOCK_B0;
  for (int j = -1; j <= 1; j++) {
    for (int k = -1; k <= 1; k++) {
      vec2 c0 = lc + vec2(float(k), float(j));
      if (distance(clamp(L.xz, c0, c0 + 1.0), L.xz) <= UNDER_R) {
        nearTop = max(nearTop, fowAt(c0 + 0.5));
      }
    }
  }
  bool under = nearTop > L.y + UNDER_ROOF && aocLampDiag.z < 0.5;
  int ctl = int(texelFetch(itemParams, ivec2(1, 0), 0).z + 0.5);
  float ownRise = aocLampDiag.w > 0.0 ? aocLampDiag.w : OWN_RISE;
  bool own = (ctl & 131072) == 0 && texelFetch(lampParams, ivec2(65 + sx + sy * 8, 0), 0).x > ownRise;
  float cap = under ? L.y : 1.0e9;
  ivec2 isz = ivec2(textureSize(itemTop, 0).y);   // the top layer is the left half (V-1720)
  vec2 itemCell = 1.0 / (win.z * vec2(isz));
  vec4 best = vec4(NONE, 0.0, NONE, 0.0);
  for (int l = -1; l <= 1; l += 2) {
    float ang = (float(a) + 0.25 * float(l)) / AZ * 6.28318531;
    vec2 d = vec2(cos(ang), sin(ang));
    vec2 invD = 1.0 / vec2(abs(d.x) < 1.0e-6 ? 1.0e-6 : d.x, abs(d.y) < 1.0e-6 ? 1.0e-6 : d.y);
    if (blocks) {
      walk(0, best, L, d, invD, r0, r1, r0, r1, vec2(BLOCK_B0), vec2(1.0), rng, isz, cap, 0.0);
    }
    if (items) {
      vec2 w = cellSpan(L.xz, invD, win.xy, vec2(1.0 / win.z));
      // V-1595: a step no longer than 7 item texels lies inside the 2 x 2 coarse texels around the coarse corner nearest
      // its middle (the middle is at most 4 item texels from that corner, the step's ends 3.5 further, a coarse texel is
      // 8): when all four hold no item, neither do the cells the walk would visit, so it is skipped
      bool empty = false;
      if (aocLampOpt.x < 0.5 && r1 - r0 <= 7.0 * min(itemCell.x, itemCell.y)) {
        vec2 msz = vec2(textureSize(itemMax, 0));
        vec2 k = floor((L.xz + 0.5 * (r0 + r1) * d - win.xy) * win.z * msz + 0.5);
        vec4 g = textureGather(itemMax, k / msz);
        empty = max(max(g.x, g.y), max(g.z, g.w)) < -5.0e5;
      }
      if (!empty && w.x < w.y && w.y > r0 && w.x < r1) {
        float t0 = max(r0, w.x + 1.0e-4);
        float t1 = min(r1, w.y - 1.0e-4);
        walk(1, best, L, d, invD, r0, r1, t0, t1, win.xy, itemCell, rng, isz, 1.0e9, own ? FIXTURE_R : 0.0);
      }
    }
  }
  fragColor = best;
}
