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

sampler2D sunWNear = sampler_state
{
  Filter = None;
  Address = Clamp;
};

sampler2D sunWFar = sampler_state
{
  Filter = None;
  Address = Clamp;
};

sampler2D itemParams = sampler_state
{
  Filter = None;
  Address = Clamp;
};

sampler2D sunParams = sampler_state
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

sampler2D ssaoImage = sampler_state
{
  Filter = None;
  Address = Clamp;
};

[[VS]]
#version 410

uniform mat4 projMat;
in vec3 vertPos;
out vec2 texCoords;

void main(void)
{
  texCoords = vertPos.xy;
  gl_Position = projMat * vec4(vertPos, 1.0);
}


[[FS]]
#version 410
out vec4 fragColor;

// AOC shadows (V-1003, hshadow), sun and moon: ACE's deferred_lighting.shader with the PSSM lookup replaced by the AOC
// world-grid sun shadow maps (AocSunWNear over the item window, AocSunWFar around it; both on grids fixed in the
// world). Per pixel: the 4 x 4 near texels around it, each lit when the pixel stands above its shadow line and outside
// its floating band, weighted by a cubic B-spline (soft, smooth edges, no pattern); a texel whose own column rises above
// the pixel is skipped (the pixel stands beside it: no light or shade leaks along a wall's foot). The loop that runs
// this renders no engine shadow maps.

#include "shaders/utilityLib/camera_transforms.glsl"
#include "shaders/utilityLib/fragLighting.glsl"
#include "shaders/utilityLib/desaturate.glsl"

uniform vec3 lightAmbientColor;
uniform sampler2D normals;
uniform sampler2D depths;
uniform sampler2D sunWNear;
uniform sampler2D sunWFar;
uniform sampler2D itemParams;
uniform sampler2D sunParams;
uniform sampler2D itemTop;      // the fine item map's top and bottom layers (their depth) and the top layer's colour:
uniform sampler2D itemBot;      // green where a rigged model is the top (aoc_item_both.shader); for receivers on a
uniform sampler2D itemTag;      // figure (aoc_sunw_figure below)
uniform vec3 camViewerPos;
uniform mat4 camProjMat;
uniform mat4 camViewMatInv;

in vec2 texCoords;

// BEGIN aoc_sunw_shared (one block in aoc_fow_max, aoc_sun_wfar, aoc_sun_wnear and aoc_sun_wlighting; gen_aoc_shm.py --check compares them)
const float AOC_W_FAR_T = 2.0;      // far texel side in blocks
const float AOC_W_FAR_N = 512.0;
const float AOC_W_NEAR_N = 1024.0;
const float AOC_W_NONE = -1.0e6;
const float AOC_W_MIN_SLOPE = 0.12; // the sun's rise per block is taken at least this (shadows at most ~8 x height)
const float AOC_W_NEAR_BLOCKS = 48.0; // the near map walks blocks this far itself; the lookup takes the far map beyond (2-block texels: stepped edges, c227)
const float AOC_W_FOW_CELL = 8.0;   // blocks per AocFowMax texel (128 of them span the far map)

// The game centres a block on its whole coordinates: block k spans k - 0.5 .. k + 0.5 in x and z. AOC_W_B0 is block
// 0's lower edge (c243: the walks took k .. k + 1, so every block read straddled two blocks: roofs lost half of each
// step, walls a face, and shadows came out short and stepped).
const float AOC_W_B0 = -0.5;

// the block that holds world xz
vec2 aocWBlock(vec2 xz)
{
  return floor(xz - AOC_W_B0);
}

// the far grid's corner for an item window (its centre, snapped to whole far texels, on block edges)
vec2 aocWFarCorner(vec4 win)
{
  vec2 c = win.xy + 0.5 / win.z;
  return floor((c - 0.5 * AOC_W_FAR_N * AOC_W_FAR_T) / AOC_W_FAR_T) * AOC_W_FAR_T + AOC_W_B0;
}

// the sun's direction across the ground and its rise per block; false when the sun is too low or overhead
bool aocWSun(vec3 toSun, out vec2 dir, out float slope)
{
  float horiz = length(toSun.xz);
  dir = horiz > 1.0e-4 ? toSun.xz / horiz : vec2(1.0, 0.0);
  slope = max(toSun.y / max(horiz, 1.0e-4), AOC_W_MIN_SLOPE);
  return toSun.y > 0.02 && horiz > 1.0e-3;
}
// END aoc_sunw_shared

// BEGIN aoc_sunw_lookup
const float SUNW_LIFT_TOP = 0.06;   // a receiver leaves its own surface along the normal before the lookup
const float SUNW_LIFT_SIDE = 0.12;
const float SUNW_FADE = 0.1;        // the outer part of the item window (a fraction of its size) where near hands to far
// The far map's own square (AOC_W_FAR_N texels of AOC_W_FAR_T blocks around aocWFarCorner): beyond it nothing is known
// and a receiver is lit; its shade fades in over the square's outer SUNW_FAR_FADE blocks, so the cut is soft and moves
// with the square's 2-block steps without a band (Codex G-1459: the lookup clamped to the edge texel and stretched one
// edge row of shadow across the rest of the world, a tree's shadow 190 blocks long)
const float SUNW_FAR_FADE = 16.0;
const float SUNW_BESIDE = 0.05;     // a texel whose own top is this far above the receiver stands beside it
const float SUNW_E_NEAR = 0.03;     // height tolerance of a texel comparison (blocks), near and far map
const float SUNW_E_FAR = 0.08;
const float SUNW_COVER_MIN = 2.0;   // a receiver this far below its own column's top lies under cover (a roof, an eave,
                                    // a canopy; items stand lower)
const float SUNW_COVER_T = 1.0;     // the cover's assumed thickness (a roof slab is one block)
const float SUNW_FLOAT_FLAG = 1.0e5; // g above half this: the texel's own column floats, g - this is its underside
// g above three quarters of this: a building column where a part rests on what stands under it (a roof on a wall),
// g - this is its top. A receiver in that column from INSIDE_LO to INSIDE_HI under the top is the surface the top
// part rests on (a wall's top under a hidden roof one block thick): shaded.
const float SUNW_JOIN_FLAG = 2.0e5;
const float SUNW_INSIDE_LO = 1.5;
const float SUNW_INSIDE_HI = 0.5;
// The near filter's result goes through smoothstep(0.5 - this, 0.5 + this): the edge stays where the filter puts it (its
// half-lit line, smooth across the texels) but turns hard like vanilla's. Unsharpened, the B-spline over 0.125-block
// texels faded each edge over about 0.2 block, and at a low sun the soft bands on roof steps and along shadows read as
// stripes (c260, 16:30; Alviun disliked soft penumbra bands before, run 3)
const float SUNW_SHARP = 0.25;
// control bits (aocDiagSun through AocItemParams texel 1 z; 0 in play, the offline tests and lab cells switch one part
// off): 4 the near map alone (no far map), 16 the nearest near texel alone (no filter), 32 floating bands ignored,
// 33554432 the near filter unsharpened, 134217728 the far map's cover from the nearest texel's first block instead of
// the receiver's own column; 64, 128, 256, 512, 1024, 2048, 8192 and 524288 are lab views of the near map (aocWGrid)
int aocSunDiag = 0;

// cubic B-spline weights of the four texels around fraction f (smooth, positive, sum 1)
vec4 aocWSpline(float f)
{
  float f2 = f * f;
  float f3 = f2 * f;
  float g = 1.0 - f;
  return vec4(g * g * g, 3.0 * f3 - 6.0 * f2 + 4.0, -3.0 * f3 + 3.0 * f2 + 3.0 * f + 1.0, f3) / 6.0;
}

// lit 0..1 for height y against one texel (shadow line r, own top g, and in the near map its floating band ba),
// tolerance e
float aocWTexel(float y, vec4 t, float e, bool band)
{
  float lit = t.r <= AOC_W_NONE * 0.5 ? 1.0 : smoothstep(t.r - e, t.r + e, y);
  if (band && t.b > AOC_W_NONE * 0.5 && (aocSunDiag & 32) == 0) {
    lit *= 1.0 - smoothstep(t.b - e, t.b + e, y) * (1.0 - smoothstep(t.a - e, t.a + e, y));
  }
  return lit;
}

// The lit of the texels around world point p on a grid (texel k's point at corner + k * cell + offset), each compared
// first and then weighted: 4 x 4 by a cubic B-spline (near: smooth edges), or 2 x 2 bilinear (far: the texels are 2
// blocks). Each texel's line is compared with p's own height at a small fixed tolerance: a tolerance that grew with the
// texel and the sun's slope took the next block of flat ground (same height, a little ahead) for a shadow and darkened
// lit ground along block edges. Not shifted along the sun to p's spot either: p's own block lies between it and a texel
// behind it, and shifting made p shade itself. Texels whose own column rises above p are skipped (p stands beside them);
// the nearest texel when all are skipped.
// Under cover (p far below the top of the nearest texel's column: a hall's floor, the ground under an eave or a
// canopy) p stands inside that column, not beside it: every texel counts (their lines hold what shades below their
// tops too), and the cover over p's own column, which no texel's walk sees, shades p when the ray leaves that column
// less than its assumed thickness below the column's top. Without this, light fell through every roof (c226).
float aocWGrid(vec3 p, vec2 dir, float slope, sampler2D map, vec2 corner, float cell, float offset, float n, float e,
               bool wide)
{
  vec2 u = (p.xz - corner - offset) / cell;
  vec2 i0 = floor(u);
  vec2 f = u - i0;
  vec4 wx = wide ? aocWSpline(f.x) : vec4(0.0, 1.0 - f.x, f.x, 0.0);
  vec4 wy = wide ? aocWSpline(f.y) : vec4(0.0, 1.0 - f.y, f.y, 0.0);
  // the nearest texel (the largest weight: column 1 below a half, 2 above, in both filters), read first: no array of
  // all 16 (it cost the light pass at 4K, c227)
  vec2 kn = clamp(i0 + step(0.5, f), vec2(0.0), vec2(n - 1.0));
  vec4 tn = texelFetch(map, ivec2(kn), 0);
  bool joinedN = tn.g > SUNW_JOIN_FLAG * 0.75;
  if (joinedN) {
    tn.g -= SUNW_JOIN_FLAG;
  }
  // a near texel under a floating building column (an eave) carries that column's real underside + 1e5 in g
  // (aoc_sun_wnear.shader): p is covered when it lies below that underside, and the cover starts there
  bool fcov = tn.g > SUNW_FLOAT_FLAG * 0.5;
  float under = fcov ? tn.g - SUNW_FLOAT_FLAG : tn.g - SUNW_COVER_T;
  bool covered = fcov ? p.y < under : p.y < tn.g - SUNW_COVER_MIN;
  // A far texel spans 2 x 2 blocks and its g is its first block's top; the nearest texel's first block is often not
  // the block p stands in. Read as p's own column it put the low ground in front of a terrain step under the step
  // (the face's lowest block went through the cover path block by block: a dark tooth per block along every such
  // step outside the item window, a player's picture 2026-12-04), so the far map carries the tops of all four blocks
  // of a texel (aoc_sun_wfar.shader: B and A) and p's own column is read from the texel that holds its block.
  // tools/tests/shadow_gpu/test_sun_face.py. Control bit 134217728 keeps the nearest texel's first block (the form
  // before).
  if (!wide && (aocSunDiag & 134217728) == 0) {
    vec2 rel = aocWBlock(p.xz) - (corner + 0.5);
    vec2 ti = floor(rel / cell);
    if (ti.x >= 0.0 && ti.y >= 0.0 && ti.x < n && ti.y < n) {
      vec2 o = rel - ti * cell;
      vec4 tt = texelFetch(map, ivec2(ti), 0);
      float hi = floor(tt.b / 4096.0);
      float lo = tt.b - hi * 4096.0;
      // not "packed": a reserved word NVIDIA's compiler rejects in every GLSL version (0.99.2 did not start there)
      float top12 = o.x > 0.5 ? hi : lo;
      float own = (o.x > 0.5 && o.y > 0.5) ? tt.a
                  : ((o.x > 0.5 || o.y > 0.5) ? (top12 < 0.5 ? AOC_W_NONE : (top12 - 1.0) / 8.0) : tt.g);
      covered = own > AOC_W_NONE * 0.5 && p.y < own - SUNW_COVER_MIN;
      under = own - SUNW_COVER_T;
    }
  }
  // lab views of the near map (0 in play): 64 where p counts as under cover (dark), 128 the texels as a checkerboard,
  // 256 the nearest texel's shadow line alone, 512 its floating band alone, 1024 the nearest texel's own top against
  // p (black: none in the map; a quarter: a floating column, its underside known; a half: a top more than a block
  // above p; three quarters: a top at p's height or just above; white: a top below p)
  if (wide && (aocSunDiag & 536512) != 0) {
    if ((aocSunDiag & 64) != 0) {
      return covered ? 0.0 : 1.0;
    }
    // heights as grey, a block an eighth: 2048 the texel's B above p (with the near map's control bit 1048576: the
    // column's own top in the fog-of-war map), 8192 its A against p, p's own height at a half (with that bit: the
    // lowest building face looking up), 524288 a floating column's underside against p, p's own height at a half
    if ((aocSunDiag & 2048) != 0) {
      return clamp((tn.b - p.y) / 8.0, 0.0, 1.0);
    }
    if ((aocSunDiag & 8192) != 0) {
      return clamp((tn.a - p.y + 4.0) / 8.0, 0.0, 1.0);
    }
    if ((aocSunDiag & 524288) != 0) {
      return fcov ? clamp((under - p.y + 4.0) / 8.0, 0.0, 1.0) : 0.0;
    }
    if ((aocSunDiag & 1024) != 0) {
      if (tn.g <= AOC_W_NONE * 0.5) {
        return 0.0;
      }
      if (fcov) {
        return 0.25;
      }
      return tn.g > p.y + 1.0 ? 0.5 : (tn.g > p.y - 0.2 ? 0.75 : 1.0);
    }
    if ((aocSunDiag & 128) != 0) {
      vec2 k = i0 + step(0.5, f);
      return mod(k.x + k.y, 2.0);
    }
    if ((aocSunDiag & 256) != 0) {
      return tn.r <= AOC_W_NONE * 0.5 ? 1.0 : smoothstep(tn.r - e, tn.r + e, p.y);
    }
    return (tn.b > AOC_W_NONE * 0.5 && p.y > tn.b && p.y < tn.a) ? 0.0 : 1.0;
  }
  // inside a building column, on what its top part rests on (seen only while that part is hidden)
  if (wide && joinedN && p.y < tn.g - SUNW_INSIDE_HI && p.y > tn.g - SUNW_INSIDE_LO
      && all(equal(aocWBlock(p.xz), aocWBlock(corner + offset + kn * cell)))) {
    return 0.0;
  }
  float sum = 0.0;
  float wsum = 0.0;
  // Under cover p takes only texels of its own block: a texel's line leaves out its own column (the cover over it), so
  // a texel of the neighbouring column left out the very eave that shades p, and the filter drew a light seam at every
  // block edge under an eaved gable (c246-c258; the nearest texel alone was right)
  vec2 ownB = aocWBlock(p.xz);
  for (int j = 0; j < 4; j++) {
    for (int i = 0; i < 4; i++) {
      float w = wx[i] * wy[j];
      if (w <= 0.0) {
        continue;
      }
      vec2 ti = i0 + vec2(float(i - 1), float(j - 1));
      if (covered && wide && any(notEqual(aocWBlock(corner + offset + ti * cell), ownB))) {
        continue;
      }
      vec4 t = texelFetch(map, ivec2(clamp(ti, vec2(0.0), vec2(n - 1.0))), 0);
      if (t.g > SUNW_JOIN_FLAG * 0.75) {
        t.g -= SUNW_JOIN_FLAG;
      }
      // beside a floating column p stands beside its underside, not its top
      float tg = t.g > SUNW_FLOAT_FLAG * 0.5 ? t.g - SUNW_FLOAT_FLAG : t.g;
      if (covered || p.y >= tg - SUNW_BESIDE) {
        sum += w * aocWTexel(p.y, t, e, wide);
        wsum += w;
      }
    }
  }
  float lit = ((aocSunDiag & 16) != 0 || wsum <= 1.0e-4) ? aocWTexel(p.y, tn, e, wide) : sum / wsum;
  if (wide && (aocSunDiag & 33554432) == 0) {
    lit = smoothstep(0.5 - SUNW_SHARP, 0.5 + SUNW_SHARP, lit);
  }
  if (covered) {
    // where the ray towards the sun leaves p's own column, and how high it is there
    vec2 inv = 1.0 / vec2(abs(dir.x) < 1.0e-6 ? 1.0e-6 : dir.x, abs(dir.y) < 1.0e-6 ? 1.0e-6 : dir.y);
    vec2 up = vec2(inv.x > 0.0 ? 1.0 : 0.0, inv.y > 0.0 ? 1.0 : 0.0);
    vec2 ex = (ownB + AOC_W_B0 + up - p.xz) * inv;
    float tx = min(ex.x, ex.y);
    float y = p.y + tx * slope;
    float open = 1.0 - smoothstep(under - e, under + e, y);
    float lit1 = 1.0;
    // Where the ray leaves p's column under its cover, p's own ray is followed into the block it enters: the texels'
    // lines hold the ray from each texel's centre, and beside a block face that ray and p's can take different
    // blocks (p's stays under the roof a block longer, the centre's slips out past its edge; a post stands in the
    // row beside), which under a roof left lit lines a fraction of a texel wide along block edges (c276-c278,
    // Ottoman's porch at 13:00). The block entered, from the texel just inside it at the face: a floating column
    // shades the ray when it rises to its underside before leaving it or meets its slab from the side. (A column
    // that stands on the ground is left to the texels' lines: its own top here is the read at its centre, the
    // walks take the lowest of four, and a block half under a roof's end would shade what the walks leave lit.)
    if (wide && open > 0.0 && lit > 0.0) {
      vec2 dirS = 1.0 / inv;
      // The same ray one texel on: what shades it there shades it here. Where p's own cover stops shading (the ray
      // just clears its underside) the bands of the texels beyond take over, but a band starts at a texel's edge
      // and the cover's reach ends anywhere inside one: between them a line a fraction of a texel wide stayed lit,
      // straight across the ground under a roof (c279, the long line under Ottoman's porch)
      // (a texel's line holds for its centre: the ray's height is taken where it passes that centre, not a whole
      // texel on, or a band that ends just above the ray there reads as passed over)
      vec2 i1 = clamp(floor((p.xz + dirS * cell - corner) / cell), vec2(0.0), vec2(n - 1.0));
      vec4 t1 = texelFetch(map, ivec2(i1), 0);
      float d1 = max(dot(corner + (i1 + 0.5) * cell - p.xz, dirS), 0.0);
      lit1 = aocWTexel(p.y + d1 * slope, t1, e, true);
      vec2 step1 = ex.x < ex.y ? vec2(up.x > 0.5 ? 1.0 : -1.0, 0.0) : vec2(0.0, up.y > 0.5 ? 1.0 : -1.0);
      vec2 q = p.xz + dirS * tx + step1 * (0.5 * cell);
      vec4 tq = texelFetch(map, ivec2(clamp(floor((q - corner) / cell), vec2(0.0), vec2(n - 1.0))), 0);
      if (tq.g > SUNW_FLOAT_FLAG * 0.5 && tq.g < SUNW_JOIN_FLAG * 0.75) {
        float uq = tq.g - SUNW_FLOAT_FLAG;
        if (y < uq) {
          vec2 eq = (ownB + step1 + AOC_W_B0 + up - p.xz) * inv;
          open *= 1.0 - smoothstep(uq - e, uq + e, p.y + min(eq.x, eq.y) * slope);
        } else if (y < uq + 1.5) {
          // (its top is not in the map: a slab a block and a half thick is taken)
          open = 0.0;
        }
      }
    }
    // The cover's own shade and the shade of the ray one texel on are the two sides of one edge where the cover
    // stops: each fades over the same tolerance about the same height, so their shares add up. Multiplied, the line
    // where both stood at a half stayed a quarter lit (c282: a faint trace of the long line).
    lit *= 1.0 - clamp((1.0 - open) + (1.0 - lit1), 0.0, 1.0);
  }
  return lit;
}

// What stands beyond the near map's own walk: the ray from p reaches AOC_W_NEAR_BLOCKS out at height y there; each of
// the 4 far texels around that point is compared with it and the results are blended (compare first, then filter: an
// interpolated far shadow line spread a tower's shadow past its true edge). No own-column test: that point is in the air.
float aocWFarBeyond(vec3 p, vec2 dir, float slope, vec4 win, sampler2D farMap)
{
  vec2 q = p.xz + dir * AOC_W_NEAR_BLOCKS;
  float y = p.y + AOC_W_NEAR_BLOCKS * slope;
  vec2 u = (q - aocWFarCorner(win) - 0.5) / AOC_W_FAR_T;
  if (u.x < 0.0 || u.y < 0.0 || u.x >= AOC_W_FAR_N - 1.0 || u.y >= AOC_W_FAR_N - 1.0) {
    return 1.0;
  }
  vec2 i0 = floor(u);
  vec2 f = u - i0;
  float lit = 0.0;
  vec2 corner = aocWFarCorner(win);
  for (int k = 0; k < 4; k++) {
    ivec2 o = ivec2(k & 1, k >> 1);
    vec2 kk = i0 + vec2(o);
    float s = texelFetch(farMap, ivec2(kk), 0).r;
    float w = (o.x == 1 ? f.x : 1.0 - f.x) * (o.y == 1 ? f.y : 1.0 - f.y);
    lit += w * (s <= AOC_W_NONE * 0.5 ? 1.0 : smoothstep(s - SUNW_E_FAR, s + SUNW_E_FAR, y));
  }
  return lit;
}

// 1 lit .. 0 shaded by the sun at world position pos with normal n
float aocSunWLit(vec3 pos, vec3 normal, vec3 toSun, vec4 win, sampler2D nearMap, sampler2D farMap)
{
  // (initialised: see aoc_sun_wfar.shader)
  vec2 dir = vec2(1.0, 0.0);
  float slope = AOC_W_MIN_SLOPE;
  if (win.z <= 0.0 || !aocWSun(toSun, dir, slope)) {
    return 1.0;
  }
  vec3 p = pos + normal * mix(SUNW_LIFT_SIDE, SUNW_LIFT_TOP, abs(normal.y));
  bool nearOnly = (aocSunDiag & 4) != 0;
  float size = 1.0 / win.z;
  vec2 rel = (p.xz - win.xy) / size;
  float edge = min(min(rel.x, rel.y), min(1.0 - rel.x, 1.0 - rel.y));
  // The far map alone outside the item window, blended into the near map over the window's outer part; further in,
  // the near map alone, and the far map's own texels are not read there (most of the screen).
  float fade = smoothstep(0.0, SUNW_FADE, edge);
  vec2 farRel = p.xz - aocWFarCorner(win) - 0.5;
  float farSpan = AOC_W_FAR_N * AOC_W_FAR_T;
  float farIn = smoothstep(0.0, SUNW_FAR_FADE, min(min(farRel.x, farRel.y), min(farSpan - farRel.x, farSpan - farRel.y)));
  float far = (nearOnly || fade >= 1.0 || farIn <= 0.0) ? 1.0
              : mix(1.0, aocWGrid(p, dir, slope, farMap, aocWFarCorner(win), AOC_W_FAR_T, 0.5, AOC_W_FAR_N, SUNW_E_FAR, false),
                    farIn);
  if (edge <= 0.0) {
    return far;
  }
  float tw = size / AOC_W_NEAR_N;
  float near = min(aocWGrid(p, dir, slope, nearMap, win.xy, tw, 0.5 * tw, AOC_W_NEAR_N, SUNW_E_NEAR, true),
                   nearOnly ? 1.0 : aocWFarBeyond(p, dir, slope, win, farMap));
  return fade >= 1.0 ? near : mix(far, near, fade);
}
// END aoc_sunw_lookup

// BEGIN aoc_sunw_figure
// A receiver on a rigged model (a hearthling, an animal, a monster). The item map holds one top and one bottom per
// texel, so a figure reads as columns: a head over the feet is one column standing from the ground to the head's top,
// and the belly, which lies in front of the torso inside that column, took the figure's own shade; between the feet the
// head's column floats and the lookup let the light through: a lit stripe down the middle of a dark belly (Alviun
// 2026-12-12, hfig_20261212_231832; tools/tests/shadow_gpu/test_sun_figure.py). Since 2026-12-13 (Alviun on the
// pictures of hfig_20261212_235851: «B är det enda rimliga») such a receiver takes two readings:
//   from the maps    its own ray towards the sun is followed until it has left the figure's columns and is looked up
//                    there, at the ray's height: nothing of the figure shades it through the maps, what stands beyond
//                    (a house, a tree, another figure further off) still does
//   from the picture the figure's own shade: a short march towards the sun against the depth buffer (the head on the
//                    chest, an arm on the torso; aocSunContact)
// Control bits (0 in play): 536870912 the form before (every receiver through the plain lookup), 1073741824 the maps'
// reading alone (lab form A; with neither bit, form B).
const float SUN_RIG_IN = 0.15;      // the rigged test's reach inside the surface and above the column's top, as
const float SUN_RIG_HEAD = 0.25;    // aoc_lamp_lighting.shader's aocLampRigged
const float SUN_RIG_SOFT = 0.1;     // a limit is reached over this much either way
// A face looking up counts from this far above its column's lowest point, reached over SUN_RIG_FEET_SOFT either way:
// the ground under a figure (at that lowest point) is none of it, the top of a foot (0.15 up) is all of it. With the
// lamp lookup's 0.2 and 0.1 a foot's top counted by half, in streaks (Codex G-1432, h12_yawn_arms).
const float SUN_RIG_FEET = 0.08;
const float SUN_RIG_FEET_SOFT = 0.04;
const float SUN_FIG_REACH = 1.6;    // blocks along the ground a ray is followed through rigged columns at most
const int SUN_FIG_STEPS = 24;
const float SUN_FIG_PAD = 0.05;     // the ray has passed over a column when it is this far above its top
const float SUN_FIG_CLEAR = 2.5;    // near texels beyond the last rigged column before the lookup (its filter's reach)
// A receiver inside a wide rigged model, rigged texels SUN_RIG_WIDE away on all four sides, reads the maps as any
// receiver does, without the picture's march: a tent's canvas and its bed are one rig (G-1500, Vyrael's tent), the run
// went on under the canvas and through it, so the maps never shaded the bed, and the march, which sees the canvas edge
// on from the tent's open end, left the bed striped. The form before shades it evenly, as the game's own shadows do. A
// hearthling is 0.9 wide.
const float SUN_RIG_WIDE = 1.2;

// How much of a receiver lies on a rigged model, 0 to 1: the item map's top layer marks skinned draws green, read a
// little inside the surface, and the receiver lies in that column from its lowest point up (a face looking up: from a
// little above it; the lamp lookup's limits otherwise, with the window and range passed in). The ground under a figure
// is none. The most of the texels around the point and SUN_RIG_LAG either way, not their weighted share: the map is
// drawn every other frame and a moving figure's outline in it is up to a frame behind, and weighted, the texel-wide
// rim of a foot or a hand read partly as the form before, in saw teeth (Alviun 2026-12-13, hfigmove_20261213_010053
// at 5.4 s). Only the height limits are soft.
const float SUN_RIG_LAG = 0.15;
float aocSunRigged(vec3 pos, vec3 normal, vec4 win, vec4 rng, sampler2D top, sampler2D bot, sampler2D tag)
{
  if (win.z <= 0.0 || rng.y <= 0.0) {
    return 0.0;
  }
  // (the item map holds the top layer in its left half and the bottom layer in its right half: V-1720)
  ivec2 isz = ivec2(textureSize(top, 0).y);
  ivec2 botAt = ivec2(textureSize(bot, 0).x - isz.x, 0);
  vec2 base = pos.xz - normal.xz * SUN_RIG_IN;
  // (the margin over the column's lowest point keeps the ground under a figure out; a face looking sideways is not
  // that ground, and over a column that floats, the gap between the legs or under an arm, the belly starts right at
  // its lowest point)
  float feet = mix(-SUN_RIG_SOFT, SUN_RIG_FEET, abs(normal.y));
  float los = mix(SUN_RIG_SOFT, SUN_RIG_FEET_SOFT, abs(normal.y));
  float most = 0.0;
  for (int k = 0; k < 5; k++) {
    vec2 o = vec2(0.0);
    if (k == 1) { o = vec2(SUN_RIG_LAG, 0.0); }
    if (k == 2) { o = vec2(-SUN_RIG_LAG, 0.0); }
    if (k == 3) { o = vec2(0.0, SUN_RIG_LAG); }
    if (k == 4) { o = vec2(0.0, -SUN_RIG_LAG); }
    vec2 u = (base + o - win.xy) * win.z;
    if (u.x <= 0.0 || u.y <= 0.0 || u.x >= 1.0 || u.y >= 1.0) {
      continue;
    }
    // one read says whether any texel around the point is green at all (for most receivers none is); at the window's
    // right edge it may see the bottom half's first column, which only sends the point on to the exact reads below
    vec4 g = textureGather(tag, vec2(u.x * float(isz.x) / float(textureSize(tag, 0).x), u.y), 1);
    if (max(max(g.x, g.y), max(g.z, g.w)) < 0.5) {
      continue;
    }
    ivec2 i0 = ivec2(floor(u * vec2(isz) - 0.5));
    for (int j = 0; j < 4; j++) {
      ivec2 c = clamp(i0 + ivec2(j & 1, j >> 1), ivec2(0), isz - 1);
      vec4 t = texelFetch(tag, c, 0);
      float dt = texelFetch(top, c, 0).r;
      if (t.g < 0.5 || t.r > 0.5 || dt >= 0.99999) {
        continue;
      }
      float hi = rng.x + (1.0 - dt) / rng.y + SUN_RIG_HEAD;
      float lo = rng.x + texelFetch(bot, c + botAt, 0).r / rng.y + feet;
      most = max(most, smoothstep(lo - los, lo + los, pos.y) * (1.0 - smoothstep(hi - SUN_RIG_SOFT, hi + SUN_RIG_SOFT, pos.y)));
    }
    if (most >= 0.99) {
      break;
    }
  }
  return most;
}
// true when rigged texels (no tree's top) lie SUN_RIG_WIDE from pos on all four sides, inside the item window
bool aocSunRigWide(vec3 pos, vec4 win, sampler2D tag)
{
  ivec2 isz = ivec2(textureSize(tag, 0).y);
  for (int k = 0; k < 4; k++) {
    vec2 o = vec2(SUN_RIG_WIDE, 0.0);
    if (k == 1) { o = vec2(-SUN_RIG_WIDE, 0.0); }
    if (k == 2) { o = vec2(0.0, SUN_RIG_WIDE); }
    if (k == 3) { o = vec2(0.0, -SUN_RIG_WIDE); }
    vec2 u = (pos.xz + o - win.xy) * win.z;
    if (u.x <= 0.0 || u.y <= 0.0 || u.x >= 1.0 || u.y >= 1.0) {
      return false;
    }
    vec4 t = texelFetch(tag, clamp(ivec2(u * vec2(isz)), ivec2(0), isz - 1), 0);
    if (t.g < 0.5 || t.r > 0.5) {
      return false;
    }
  }
  return true;
}
// How far along the ground p's ray towards the sun runs through rigged columns (the figure p lies on, and one standing
// against it): just past the last sample that is still over a rigged texel and not above its top; 0 when none is.
float aocSunFigureRun(vec3 p, vec2 dir, float slope, vec4 win, vec4 rng, sampler2D top, sampler2D tag)
{
  ivec2 isz = ivec2(textureSize(top, 0).y);
  float stepLen = max(1.0 / (win.z * float(isz.x)), SUN_FIG_REACH / float(SUN_FIG_STEPS));
  float run = 0.0;
  for (int i = 0; i <= SUN_FIG_STEPS; i++) {
    float d = float(i) * stepLen;
    if (d > SUN_FIG_REACH) {
      break;
    }
    vec2 u = (p.xz + dir * d - win.xy) * win.z;
    if (u.x <= 0.0 || u.y <= 0.0 || u.x >= 1.0 || u.y >= 1.0) {
      break;
    }
    ivec2 c = clamp(ivec2(u * vec2(isz)), ivec2(0), isz - 1);
    vec4 t = texelFetch(tag, c, 0);
    float dt = texelFetch(top, c, 0).r;
    if (t.g > 0.5 && t.r < 0.5 && dt < 0.99999 && p.y + d * slope <= rng.x + (1.0 - dt) / rng.y + SUN_FIG_PAD) {
      run = d + stepLen;
    }
  }
  return run;
}

// 1 lit .. 0 shaded for a receiver on a rigged model: its ray past the figure, looked up as a point in the air there
float aocSunWLitFigure(vec3 pos, vec3 normal, vec3 toSun, vec4 win, vec4 rng, sampler2D nearMap, sampler2D farMap,
                       sampler2D top, sampler2D tag)
{
  // (initialised: see aoc_sun_wfar.shader)
  vec2 dir = vec2(1.0, 0.0);
  float slope = AOC_W_MIN_SLOPE;
  if (win.z <= 0.0 || !aocWSun(toSun, dir, slope)) {
    return 1.0;
  }
  vec3 p = pos + normal * mix(SUNW_LIFT_SIDE, SUNW_LIFT_TOP, abs(normal.y));
  float run = aocSunFigureRun(p, dir, slope, win, rng, top, tag);
  float d = run + SUN_FIG_CLEAR / (win.z * AOC_W_NEAR_N);
  // (the lookup lifts a point along its normal: up, by SUNW_LIFT_TOP)
  vec3 q = vec3(p.x + dir.x * d, p.y + d * slope - SUNW_LIFT_TOP, p.z + dir.y * d);
  return aocSunWLit(q, vec3(0.0, 1.0, 0.0), toSun, win, nearMap, farMap);
}

// 1 lit .. 0 shaded for any receiver from the maps, form 0 (before), 1 (A) or 2 (B: the same reading as A; main adds
// the picture's); rig is how much of it lies on a rigged model (0 in form 0)
float aocSunWLitAny(vec3 pos, vec3 normal, vec3 toSun, vec4 win, vec4 rng, sampler2D nearMap, sampler2D farMap,
                    sampler2D top, sampler2D bot, sampler2D tag, int form, out float rig)
{
  rig = form > 0 ? aocSunRigged(pos, normal, win, rng, top, bot, tag) : 0.0;
  // a receiver partly on a rigged model (its outline in the item map) gets both readings by its share
  rig = rig < 0.01 ? 0.0 : (rig > 0.99 ? 1.0 : rig);
  if (rig > 0.0 && aocSunRigWide(pos, win, tag)) {
    rig = 0.0;
  }
  float plain = rig < 1.0 ? aocSunWLit(pos, normal, toSun, win, nearMap, farMap) : 1.0;
  float fig = rig > 0.0 ? aocSunWLitFigure(pos, normal, toSun, win, rng, nearMap, farMap, top, tag) : 1.0;
  return mix(plain, fig, rig);
}
// END aoc_sunw_figure

// The picture's reading for a receiver on a rigged model: 0 where its ray towards the sun passes just behind a surface
// the camera sees, within SUN_CONTACT_LEN blocks (a figure's height: from a foot's top to the head over it), else 1.
// "Just behind" is a thin window, SUN_CONTACT_NEAR deep: the ray then really runs beside that surface, through the
// part it bounds (it enters or leaves a part through a face the camera sees) and the steps are shorter than the
// window, so the ray cannot step across it. A deep window (0.8 was tried, hfig_20261213_003039) shaded everything
// hidden behind a fringe or a hand from the camera's side: the shade ended on a level line across the face and grew
// from the wrong end (Alviun 2026-12-13). What the camera does not see (off screen, or a part entered and left through
// faces turned away from it) shades nothing here; the maps' reading still holds everything that is not the figure.
// BEGIN aoc_sunw_contact (lifted whole into tools/tests/shadow_gpu/test_sun_contact.py)
// Two steps 0.055 apart can still land on both sides of the window when the ray meets a surface at a grazing angle (a
// wing's underside seen from below: -0.075 past the margin, then +0.244; the half step, +0.090, is never read), and
// rows of the receiver stay lit: light dashes across its shade (Codex G-1466, Vyrael's Hornet Queen). The first such
// jump is kept and, only when the march found nothing, the picture is read again inside it, towards the window's
// middle, at most SUN_CONTACT_REFINE times, with the same window. A jump of SUN_CONTACT_JUMP or more is two surfaces.
const int SUN_CONTACT_STEPS = 40;
const float SUN_CONTACT_LEN = 2.2;
const float SUN_CONTACT_NEAR = 0.16;
const int SUN_CONTACT_REFINE = 2;
const float SUN_CONTACT_JUMP = 0.8;
// x: how far the point lies behind the picture's surface, y: the depth buffer's own error there (it grows with the
// distance: the window starts past it), z: 1 while the point is in front of the camera and on screen, else 0
vec3 aocSunContactRead(vec3 w, mat4 view)
{
  vec4 v = view * vec4(w, 1.0);
  vec4 clip = camProjMat * v;
  if (clip.w <= 0.0) {
    return vec3(0.0);
  }
  vec2 uv = clip.xy / clip.w * 0.5 + 0.5;
  if (uv.x <= 0.0 || uv.y <= 0.0 || uv.x >= 1.0 || uv.y >= 1.0) {
    return vec3(0.0);
  }
  float sampleDepth = -v.z;
  return vec3(sampleDepth - texture(depths, uv).r, 0.03 + 0.002 * sampleDepth, 1.0);
}
float aocSunContact(vec3 pos, vec3 normal, vec3 toSun)
{
  mat4 view = inverse(camViewMatInv);
  vec3 p = pos + normal * 0.06;
  vec3 ray = normalize(toSun);
  float prevGap = 0.0;
  float jumpFrom = -1.0;
  float gapLow = 0.0;
  float gapHigh = 0.0;
  for (int i = 1; i <= SUN_CONTACT_STEPS; i++) {
    vec3 r = aocSunContactRead(p + ray * (SUN_CONTACT_LEN * float(i) / float(SUN_CONTACT_STEPS)), view);
    if (r.z == 0.0) {
      break;
    }
    if (r.x > r.y && r.x < r.y + SUN_CONTACT_NEAR) {
      return 0.0;
    }
    float gap = r.x - r.y;
    if (jumpFrom < 0.0 && i > 1 && prevGap <= 0.0 && gap >= SUN_CONTACT_NEAR && gap - prevGap < SUN_CONTACT_JUMP) {
      jumpFrom = float(i - 1);
      gapLow = prevGap;
      gapHigh = gap;
    }
    prevGap = gap;
  }
  if (jumpFrom >= 0.0) {
    float lowAt = 0.0;
    float highAt = 1.0;
    for (int k = 0; k < SUN_CONTACT_REFINE; k++) {
      float at = mix(lowAt, highAt, clamp((SUN_CONTACT_NEAR * 0.5 - gapLow) / (gapHigh - gapLow), 0.05, 0.95));
      vec3 r = aocSunContactRead(p + ray * (SUN_CONTACT_LEN * (jumpFrom + at) / float(SUN_CONTACT_STEPS)), view);
      if (r.z == 0.0) {
        break;
      }
      if (r.x > r.y && r.x < r.y + SUN_CONTACT_NEAR) {
        return 0.0;
      }
      if (r.x - r.y <= 0.0) {
        lowAt = at;
        gapLow = r.x - r.y;
      } else {
        highAt = at;
        gapHigh = r.x - r.y;
      }
    }
  }
  return 1.0;
}
// END aoc_sunw_contact
// V-1726: made from aoc_sun_wlighting.shader by forslag/v1726_direct.py's edits (its --check compares them): the light is
// multiplied by the surface colour and written into the finished picture here, not summed first.
// Replaces the picture under it, so exactly one sky light may be lit.
uniform sampler2D albedo;
uniform sampler2D ssaoImage;
uniform vec4 frameBufSize;

const float W2 = 0.54881163609;   // exp(-4 / 6.666..), blur.glsl's weights at 2, 3 and 4 steps
const float W3 = 0.25924026064;
const float W4 = 0.09071795329;

// the corner shadow around a pixel: blur_radial.shader's 17 readings (the BLUR_SUB pass) as 4 gathers and the middle
float aocOcclusion()
{
  vec2 px = frameBufSize.zw;
  float s = texture(ssaoImage, texCoords).r;
  vec4 a = textureGather(ssaoImage, texCoords + vec2(-1.5, -1.5) * px);
  vec4 b = textureGather(ssaoImage, texCoords + vec2( 1.5, -1.5) * px);
  vec4 c = textureGather(ssaoImage, texCoords + vec2(-1.5,  1.5) * px);
  vec4 d = textureGather(ssaoImage, texCoords + vec2( 1.5,  1.5) * px);
  s += W4 * a.w; s += W3 * a.x; s += W3 * c.w; s += W4 * c.x;
  s += W3 * a.z; s += W2 * a.y; s += W2 * c.z; s += W3 * c.y;
  s += W3 * b.w; s += W2 * b.x; s += W2 * d.w; s += W3 * d.x;
  s += W4 * b.z; s += W3 * b.y; s += W3 * d.z; s += W4 * d.y;
  return s / (1.0 + 4.0 * W2 + 8.0 * W3 + 4.0 * W4);
}

void main(void)
{
  vec4 normal = texture(normals, texCoords);
  if (normal.w == 0.0) {
    fragColor = vec4(0.0, 0.0, 0.0, aocOcclusion() > 0.0 ? 1.0 : 0.0);
    return;
  }
  vec4 depthInfo = texture(depths, texCoords);
  vec3 pos = toWorldSpace(camProjMat, camViewMatInv, texCoords, depthInfo.r);

  // The shadow takes all of the light away, as the game's does (deferred_lighting.shader: the light times its shadow
  // value); only the light the maps were built for gets shadows. Until V-1505 the strength followed the light's
  // brightness (smoothstep 0.15..0.6), which left shadows under a cloudy or snowy sky much lighter than the game's
  // (B4NTO 2026-11-30); control bit 262144 (mods.aoc.v1505_fix=false) gives that rule back.
  float brightness = max(lightColor.r, max(lightColor.g, lightColor.b));
  float strength = (int(texelFetch(itemParams, ivec2(1, 0), 0).z + 0.5) & 262144) != 0 ? smoothstep(0.15, 0.6, brightness) : 1.0;
  // V-1511: while the sun and the moon swap which of them casts the shadows, the shadow fades out and in again
  // (aocItemWin.w, patches/v1511_skyfade.lua; 0 with the option off)
  strength *= 1.0 - clamp(texelFetch(itemParams, ivec2(0, 0), 0).w, 0.0, 1.0);
  vec4 sp = texelFetch(sunParams, ivec2(0, 0), 0);
  float lit = 1.0;
  // (a surface turned away from the light gets none of it: calcPhongDirectionalLight's Lambert term is 0 there, so its
  // shadow is not looked up)
  if (sp.w > 0.0 && dot(normalize(sp.xyz), normalize(lightDir.xyz)) > 0.9999 && -lightDir.y > 0.0
      && dot(normal.xyz, lightDir.xyz) < 0.0) {
    // (this line as it stands is lifted into the offline tests' lookup programs: tools/tests/shadow_gpu/test_sun_*.py)
    aocSunDiag = int(texelFetch(itemParams, ivec2(1, 0), 0).z + 0.5);
    vec4 rng = texelFetch(itemParams, ivec2(1, 0), 0);
    // (this line too is lifted into tools/tests/shadow_gpu/test_sun_figure.py) receivers on a rigged model
    // (aoc_sunw_figure): 2 in play (form B), control bits give 0 the form before and 1 the maps' reading alone (A)
    int figForm = (aocSunDiag & 536870912) != 0 ? 0 : ((aocSunDiag & 1073741824) != 0 ? 1 : 2);
    vec3 n = normalize(normal.xyz);
    float rig = 0.0;
    lit = aocSunWLitAny(pos, n, -sp.xyz, texelFetch(itemParams, ivec2(0, 0), 0), rng, sunWNear, sunWFar,
                        itemTop, itemBot, itemTag, figForm, rig);
    if (figForm == 2 && rig > 0.0 && lit > 0.0) {
      lit *= mix(1.0, aocSunContact(pos, n, -sp.xyz), rig);
    }
  }
  float shadowTerm = mix(1.0, lit, strength) * (1.0 - global_desaturate_multiplier);

  vec4 lightColor = calcPhongDirectionalLight(camViewerPos, pos, normal.xyz, depthInfo.b, depthInfo.a) * shadowTerm;
  // added by ACE, courtesy of Agon
  float ambientShade = calcDirectionalAmbientShade(normal.xyz);
  vec4 light = vec4(globalDesaturate(lightColor.rgb + ambientShade * lightAmbientColor), lightColor.a);
  light.rgb -= aocOcclusion();
  // deferred_composition.shader
  fragColor = vec4(texture(albedo, texCoords).rgb * light.rgb + light.aaa, dot(light, light) > 0.0 ? 1.0 : 0.0);
}
