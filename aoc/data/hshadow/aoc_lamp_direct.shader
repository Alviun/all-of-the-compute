[[FX]]

sampler2D normals = sampler_state
{
  Filter = None;
  Address = Clamp;
};

sampler2D depths = sampler_state
{
  Filter = None;
  Address = Clamp;
};

sampler2D lampParams = sampler_state
{
  Filter = None;
  Address = Clamp;
};

sampler2D lampGrid = sampler_state
{
  Filter = None;
  Address = Clamp;
};

sampler2D lampAtlas = sampler_state
{
  Filter = None;
  Address = Clamp;
};

sampler2D itemParams = sampler_state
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

sampler2D itemTag = sampler_state
{
  Filter = None;
  Address = Clamp;
};

sampler2D albedo = sampler_state
{
  Filter = None;
  Address = Clamp;
};

[[VS]]
#version 410

uniform mat4 viewProjMat;
uniform mat4 worldMat;
in vec3 vertPos;
out vec4 tCoords;

void main(void)
{
  vec4 clipPos = viewProjMat * worldMat * vec4(vertPos, 1.0);
  tCoords = clipPos;
  gl_Position = clipPos;
}


[[FS]]
#version 410
out vec4 fragColor;

// AOC shadows (V-1003, hshadow), lamps and fires: ACE's deferred_omni_lighting.shader with the cube shadow map replaced
// by the lamp's horizon map (AocLamps stage): a few point reads per pixel. Run by the AocLight loop with
// noShadows="true", so the engine renders no shadow maps at all. A lamp without a horizon map (beyond the 64 nearest
// the camera's focus) is lit without a shadow.

#include "shaders/utilityLib/desaturate.glsl"
#include "shaders/utilityLib/fragLighting.glsl"
#include "shaders/utilityLib/camera_transforms.glsl"

uniform mat4 camProjMat;
uniform mat4 camViewMatInv;
uniform vec3 camViewerPos;
uniform sampler2D normals;
uniform sampler2D depths;
uniform sampler2D lampParams;
uniform sampler2D lampGrid;
uniform sampler2D lampAtlas;
uniform sampler2D itemParams;   // texel 0: the item window, texel 1: its height range and (z) the control bits (aoc_item_params.shader)
uniform sampler2D itemTop;      // the fine item map's top layer (depth: 1 - height)
uniform sampler2D itemBot;      // its bottom layer
uniform sampler2D itemTag;      // the top layer's colour: green where a rigged model is the top (aoc_item_both.shader)

in vec4 tCoords;

// BEGIN aoc_lamp_lookup
const float LAMP_R0 = 0.15;       // the horizon maps' first distance step (aoc_lamp_seg.shader)
const float LAMP_DR = 0.19;       // their shortest step
const int LAMP_AZ = 256;          // their directions
const int LAMP_SLOT_H = 64;
const int LAMP_GRID_N = 256;
const float LAMP_FLAME = 0.3;     // the flame's half width (it rises twice that above the light): soft edges widen
                                  // away from the occluder
const float LAMP_W_MIN = 0.015;   // sharpest edge (slope units)
const float LAMP_SPREAD_MAX = 3.0;// widest sideways edge, in directions
const float LAMP_LIFT_TOP = 0.06; // a receiver leaves its own surface along the normal before the lookup
const float LAMP_LIFT_SIDE = 0.12;
const float LAMP_OWN = 0.12;      // and its own column never shades it
const float LAMP_NONE = -1000.0;  // the slope of a class with no occluder (aoc_lamp_seg.shader NONE)
// The figure margin. The maps are rebuilt every few frames and a figure walks 7.5 blocks a second times the game speed,
// so one walking away from a light stood in the shadow of where it had been and its lit side darkened in pulses (player
// report 2026-11-11). The maps mark what a rigged model holds (a hearthling, an animal) by a negative distance
// (aoc_lamp_seg.shader), and a receiver on a rigged model (aocLampRigged) is not shaded by such an occluder standing
// within the margin before it: how far a figure can have walked since the maps were built, and never less than a
// figure's own width, handed in by patches/v1003_hshadow.lua through AocItemParams (texel 1 w). Terrain, buildings and
// every other item shade a figure as they shade anything, and the ground keeps every shadow, so a figure's own shadow
// is whole and starts at its feet.
// A margin read from the maps alone, not a test of what moved: looking each occluder up again in the frame's item map
// gave speckle and spikes on figures that only sway (c324, c325).
const float LAMP_FADE_MAX = 120.0;// lamp shadows are gone this many blocks (in x or z) from the grid's centre (it reaches
                                  // 128) or one ring past the last whose lights all have a slot, whichever is nearer ...
const float LAMP_FADE_W = 0.25;   // ... fading in over this part of that distance (2 to 24 blocks)
const float LAMP_MOVE = 0.5;      // a light that moved up to this far since its map was built (a candle on a
                                  // hearthling's head; the maps are rebuilt every few frames) keeps that map
const float LAMP_HARD = 0.25;     // with hard edges the result goes through smoothstep(0.5 - this, 0.5 + this)
// The player's "Classic shadow edges" option (control bit 16384, patches/v1003_hshadow.lua): the flame counts as a
// point, as the game's own lamp shadows take it, and the result is sharpened, so every edge is hard.
bool aocLampHard = false;

// the distance step of a light that reaches `reach` (aoc_lamp_seg.shader)
float aocLampStep(float reach)
{
  return max(LAMP_DR, (reach - LAMP_R0) / float(LAMP_SLOT_H - 1));
}

// The light of the slot named in grid block `cell`, kept in lp when it stands nearer L than d so far.
void aocLampTry(ivec2 cell, vec3 L, sampler2D params, sampler2D grid, inout int slot, inout float d, inout vec4 lp)
{
  if (cell.x < 0 || cell.y < 0 || cell.x >= LAMP_GRID_N || cell.y >= LAMP_GRID_N) {
    return;
  }
  int s = int(texelFetch(grid, cell, 0).r + 0.5) - 1;
  if (s < 0) {
    return;
  }
  vec4 l = texelFetch(params, ivec2(s, 0), 0);
  float ds = distance(l.xyz, L);
  if (l.w > 0.0 && ds < d) {
    slot = s;
    d = ds;
    lp = l;
  }
}

// The slot whose map belongs to the light at L: the one in L's own block, else the nearest within LAMP_MOVE in the
// blocks around it (the light moved, or another light shares its block); -1 for none. The four blocks that hold
// L +- LAMP_MOVE are visited only when the own block has no exact match; L is the same for every pixel of a light.
int aocLampSlot(vec3 L, sampler2D params, sampler2D grid, out vec4 lp)
{
  vec2 corner = texelFetch(params, ivec2(64, 0), 0).xy;
  int slot = -1;
  float d = LAMP_MOVE;
  lp = vec4(0.0);
  aocLampTry(ivec2(floor(L.xz) - corner), L, params, grid, slot, d, lp);
  if (d > 0.01) {
    ivec2 c0 = ivec2(floor(L.xz - LAMP_MOVE) - corner);
    for (int j = 0; j < 4; j++) {
      aocLampTry(c0 + ivec2(j & 1, j >> 1), L, params, grid, slot, d, lp);
    }
  }
  return slot;
}

// One occluder's shadow: shaded below its slope m (seen from the light), with an edge that widens away from it (rStar).
// The flame seen through the occluder: half this angle each way across, and the whole of it up, since a flame rises
// from the light. So the soft edge lies inside the hard shadow of the light point: whatever the game's point light
// reaches stays fully lit, and lamps never get dimmer than without AOC.
float aocLampHalf(float rStar, float r)
{
  if (aocLampHard) {
    return 0.0;
  }
  rStar = max(rStar, 0.05);
  return LAMP_FLAME * max(r - rStar, 0.0) / (rStar * r);
}

float aocLampEdge(float s, float m, float rStar, float r)
{
  float w = max(LAMP_W_MIN, 2.0 * aocLampHalf(rStar, r));
  return smoothstep(-w, 0.0, s - m);
}

// The row a receiver reads whose margin ends rr from the light (-1: within LAMP_R0 of it).
int aocLampRow(float rr, float dr)
{
  return rr > LAMP_R0 ? int(min((rr - LAMP_R0) / dr, float(LAMP_SLOT_H) - 1.001)) : -1;
}

// The steepest occluder of both classes in direction bin b standing before rr (slope, distance; the distance negative
// for a rigged model's). Row k holds everything up to its end, which lies before rr; row k + 1 also what stands between
// there and one step further, so its steepest is used when it stands before rr: exact edge distances make the shadow
// start right at the occluder, and nothing beyond the receiver (the next terrain step, its own block) can shade it.
// k = -1: a receiver within LAMP_R0 + LAMP_OWN of the light, under or beside what stands within LAMP_R0 of it (row 0).
// That occluder's steepest point (its far edge) may lie beyond the receiver, so the receiver is shaded when it lies
// below the occluder's top there (its slope taken at the receiver's distance): the floor under a fire's bowl is dark,
// the bowl's own top (lifted along its normal) is not.
vec4 aocLampRead(float r, float rr, int b, int k, ivec2 base, sampler2D atlas)
{
  ivec2 t = base + ivec2(b & (LAMP_AZ - 1), max(k, 0));
  vec4 m1 = texelFetch(atlas, t + ivec2(0, k < 0 ? 0 : 1), 0);
  vec2 d1 = abs(m1.ga);
  if (k < 0) {
    return vec4(d1.x > r ? m1.r * d1.x / r : m1.r, m1.g, d1.y > r ? m1.b * d1.y / r : m1.b, m1.a);
  }
  vec4 m0 = texelFetch(atlas, t, 0);
  return vec4(d1.x <= rr ? m1.rg : m0.rg, d1.y <= rr ? m1.ba : m0.ba);
}

// A rigged model's occluder (negative distance d) standing beyond rw: within the figure margin of the receiver.
bool aocLampInMargin(float d, float rw)
{
  return d < 0.0 && -d > rw;
}

// Light from the lamp in direction bin b (both classes, the darker wins); m: each class's slope and distance.
// rw < rr for a receiver on a rigged model (its figure margin ends at rw, row kw): a class whose steepest is a rigged
// model's within the margin falls back to what stands before the margin.
float aocLampBin(float s, float r, float rr, float rw, int b, int k, int kw, ivec2 base, sampler2D atlas, out vec4 m)
{
  m = aocLampRead(r, rr, b, k, base, atlas);
  if (rw < rr && (aocLampInMargin(m.g, rw) || aocLampInMargin(m.a, rw))) {
    vec4 w = aocLampRead(r, rw, b, kw, base, atlas);
    if (aocLampInMargin(m.g, rw)) {
      m.rg = aocLampInMargin(w.g, rw) ? vec2(LAMP_NONE, 0.0) : w.rg;
    }
    if (aocLampInMargin(m.a, rw)) {
      m.ba = aocLampInMargin(w.a, rw) ? vec2(LAMP_NONE, 0.0) : w.ba;
    }
  }
  m.ga = abs(m.ga);
  return min(aocLampEdge(s, m.r, m.g, r), aocLampEdge(s, m.b, m.a, r));
}

// 1 lit .. 0 shaded for the lamp whose light stands at L. Its horizon map holds, per direction and distance, the
// steepest slope (height above the light / distance) of anything between the light and that distance, for the lamp's
// own fixture (within a block of the light) and the scene apart; a receiver below either is shaded, the darker wins.
// Across directions the bins' results (never their slopes, which would move a hard edge sideways) are averaged over
// the flame's sideways penumbra, at least one bin wide. The map is read around the point it was built for (lp).
// figure: the figure margin of a receiver on a rigged model, 0 for every other receiver.
float aocLampLit(vec3 pos, vec3 normal, vec3 L, sampler2D params, sampler2D grid, sampler2D atlas, float figure)
{
  vec3 p = pos + normal * mix(LAMP_LIFT_SIDE, LAMP_LIFT_TOP, abs(normal.y));
  vec4 lp = vec4(0.0);
  int slot = aocLampSlot(L, params, grid, lp);
  if (slot < 0) {
    return 1.0;
  }
  vec2 v = p.xz - lp.xz;
  float r = max(length(v), 0.01);
  float rr = r - LAMP_OWN;
  float rw = min(rr, r - figure);
  float dr = aocLampStep(lp.w);
  int k = aocLampRow(rr, dr);
  int kw = aocLampRow(rw, dr);
  float ang = atan(v.y, v.x);
  if (ang < 0.0) {
    ang += 6.28318531;
  }
  float fa = ang / 6.28318531 * float(LAMP_AZ);
  int sx = slot - (slot / 8) * 8;
  int sy = slot / 8;
  ivec2 base = ivec2(sx * LAMP_AZ, sy * LAMP_SLOT_H);
  float s = (p.y - lp.y) / r;
  vec4 m = vec4(0.0);
  int c = int(floor(fa + 0.5));
  float lc = aocLampBin(s, r, rr, rw, c, k, kw, base, atlas, m);
  float rStar = aocLampEdge(s, m.r, m.g, r) < aocLampEdge(s, m.b, m.a, r) ? m.g : m.a;
  float spread = clamp(2.0 * aocLampHalf(rStar, r) * float(LAMP_AZ) / 6.28318531, 1.0, LAMP_SPREAD_MAX);
  float lo = fa - 0.5 * spread;
  float hi = fa + 0.5 * spread;
  int b0 = int(floor(lo + 0.5));
  int b1 = int(floor(hi + 0.5));
  float sum = 0.0;
  for (int j = 0; j < 5; j++) {
    int b = b0 + j;
    if (b > b1) {
      break;
    }
    float w = min(hi, float(b) + 0.5) - max(lo, float(b) - 0.5);
    sum += w * (b == c ? lc : aocLampBin(s, r, rr, rw, b, k, kw, base, atlas, m));
  }
  // lamps get maps only near the camera's focus (the slot grid, its 64 nearest), so their shadows fade out by ring
  // (blocks away in x or z) before the slots or the grid end, instead of switching off as the camera moves
  vec4 gp = texelFetch(params, ivec2(64, 0), 0);
  vec2 rel = abs(floor(lp.xz) - gp.xy - 0.5 * float(LAMP_GRID_N));
  float ring = max(rel.x, rel.y);
  float fade1 = min(LAMP_FADE_MAX, gp.z + 1.0);
  float fade0 = fade1 - clamp(LAMP_FADE_W * fade1, 2.0, 24.0);
  float lit = sum / spread;
  if (aocLampHard) {
    lit = smoothstep(0.5 - LAMP_HARD, 0.5 + LAMP_HARD, lit);
  }
  return mix(lit, 1.0, smoothstep(fade0, fade1, ring));
}
// END aoc_lamp_lookup

// BEGIN aoc_lamp_rigged
// How much of a receiver lies on a rigged model, 0 to 1 (a hearthling, an animal, a monster; also a workbench or a
// door, which draw skinned as well): the item map's top layer marks skinned draws green (aoc_item_both.shader), read a
// little inside the surface, and the receiver lies in that column from a little above its lowest point up. The ground
// under a figure is none, nor is anything under a tree or outside the item window. Weighted over the four texels
// around the point and with soft height limits, so the result has no steps of the item map's grid: read from one texel,
// the seat under a sitting hearthling and the figure's own edges got serrated borders (c326).
const float LAMP_RIG_IN = 0.15;   // blocks inside the surface, against the normal
const float LAMP_RIG_FEET = 0.2;  // above the column's lowest point ...
const float LAMP_RIG_HEAD = 0.25; // ... to this far above its top (the map is up to a frame old)
const float LAMP_RIG_SOFT = 0.1;  // each limit is reached over this much either way
float aocLampRigged(vec3 pos, vec3 normal, sampler2D params, sampler2D top, sampler2D bot, sampler2D tag)
{
  vec4 win = texelFetch(params, ivec2(0, 0), 0);
  vec4 rng = texelFetch(params, ivec2(1, 0), 0);
  if (win.z <= 0.0 || rng.y <= 0.0) {
    return 0.0;
  }
  vec2 u = (pos.xz - normal.xz * LAMP_RIG_IN - win.xy) * win.z;
  if (u.x <= 0.0 || u.y <= 0.0 || u.x >= 1.0 || u.y >= 1.0) {
    return 0.0;
  }
  // (the item map holds the top layer in its left half and the bottom layer in its right half: V-1720)
  ivec2 isz = ivec2(textureSize(top, 0).y);
  ivec2 botAt = ivec2(textureSize(bot, 0).x - isz.x, 0);
  // one read says whether any texel around the point is green at all (for most receivers none is); at the window's
  // right edge it may see the bottom half's first column, which only sends the point on to the exact reads below
  vec4 g = textureGather(tag, vec2(u.x * float(isz.x) / float(textureSize(tag, 0).x), u.y), 1);
  if (max(max(g.x, g.y), max(g.z, g.w)) < 0.5) {
    return 0.0;
  }
  vec2 st = u * vec2(isz) - 0.5;
  ivec2 i0 = ivec2(floor(st));
  vec2 f = st - vec2(i0);
  float sum = 0.0;
  for (int j = 0; j < 4; j++) {
    ivec2 o = ivec2(j & 1, j >> 1);
    ivec2 c = clamp(i0 + o, ivec2(0), isz - 1);
    vec4 t = texelFetch(tag, c, 0);
    float dt = texelFetch(top, c, 0).r;
    if (t.g < 0.5 || t.r > 0.5 || dt >= 0.99999) {
      continue;
    }
    float hi = rng.x + (1.0 - dt) / rng.y + LAMP_RIG_HEAD;
    float lo = rng.x + texelFetch(bot, c + botAt, 0).r / rng.y + LAMP_RIG_FEET;
    float wy = smoothstep(lo - LAMP_RIG_SOFT, lo + LAMP_RIG_SOFT, pos.y)
             * (1.0 - smoothstep(hi - LAMP_RIG_SOFT, hi + LAMP_RIG_SOFT, pos.y));
    sum += (o.x == 1 ? f.x : 1.0 - f.x) * (o.y == 1 ? f.y : 1.0 - f.y) * wy;
  }
  return sum;
}
// END aoc_lamp_rigged

// V-1726: made from aoc_lamp_lighting.shader by forslag/v1726_direct.py's edits (its --check compares them): the light is
// multiplied by the surface colour and written into the finished picture here, not summed first.
uniform sampler2D albedo;

void main(void)
{
  vec2 texCoords = ((tCoords.xy / tCoords.w * 0.5) + vec2(0.5));
  vec4 normal = texture(normals, texCoords);
  if (normal.w == 0.0) {
    discard;
  }
  vec4 depthAttribs = texture(depths, texCoords);
  vec3 pos = toWorldSpace(camProjMat, camViewMatInv, texCoords, depthAttribs.r);
  float shadowTerm = 1.0;
  if (global_desaturate_multiplier == 0.0) {
    int ctl = int(texelFetch(itemParams, ivec2(1, 0), 0).z + 0.5);
    aocLampHard = (ctl & 16384) != 0;
    // control bit 32768 (0 in play): no receiver gets the figure margin, so a lab cell can show the difference
    float figure = texelFetch(itemParams, ivec2(1, 0), 0).w;
    float rig = 0.0;
    if ((ctl & 32768) == 0 && figure > LAMP_OWN) {
      rig = aocLampRigged(pos, normal.xyz, itemParams, itemTop, itemBot, itemTag);
    }
    // a receiver partly on a rigged model (its outline in the item map) gets both readings by its share
    rig = rig < 0.01 ? 0.0 : (rig > 0.99 ? 1.0 : rig);
    float plain = rig < 1.0 ? aocLampLit(pos, normal.xyz, lightPos.xyz, lampParams, lampGrid, lampAtlas, 0.0) : 1.0;
    float margin = rig > 0.0 ? aocLampLit(pos, normal.xyz, lightPos.xyz, lampParams, lampGrid, lampAtlas, figure) : 1.0;
    shadowTerm = mix(plain, margin, rig);
  }
  vec4 light = globalDesaturateRGBA(calcPhongOmniLight(camViewerPos, pos, normal.xyz, depthAttribs.b, depthAttribs.a) * shadowTerm);
  fragColor = vec4(texture(albedo, texCoords).rgb * light.rgb + light.aaa, 0.0);
}
