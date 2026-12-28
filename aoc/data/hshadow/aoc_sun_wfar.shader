[[FX]]

sampler2D fowDepth = sampler_state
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

sampler2D fowMax = sampler_state
{
  Filter = None;
  Address = Clamp;
};

[[VS]]
#version 410

uniform mat4 projMat;
in vec3 vertPos;

void main(void)
{
  gl_Position = projMat * vec4(vertPos, 1.0);
}


[[FS]]
#version 410
out vec4 fragColor;

// AOC shadows (V-1003, hshadow), sun: the far shadow map (AocSunWFar, 512 square) on a grid fixed in the world: texel
// i covers blocks from the corner O + i * FAR_T, its point the centre of its first block, O snapped to whole texels
// around the item window's centre. Nothing in it turns with the sun or moves with the camera except whole texels, so a
// shadow edge moves only as the sun does (Alviun 2026-11-08: the sun-aligned maps swept their grid through every edge).
// Per texel, walking the fog-of-war blocks (terrain, buildings, trees) towards the sun from its point:
//   R = the shadow line: the highest receiver height at this point that something shades (block top minus the rise of
//       the ray to it), NONE when nothing does;  G = the point's own block top.
//   B, A = the tops of the texel's three other blocks: B the block beside the first along x and the one beside it
//       along z, packed (aocWPackTop), A the diagonal one. The lookup's cover test asks for the receiver's own column:
//       with G alone a receiver beside the first block counted as under it (a dark tooth per block along terrain
//       steps), and with only the first block's receivers under it a roof or a tree crown shaded every other block.

uniform sampler2D fowDepth;
uniform sampler2D itemParams;
uniform sampler2D sunParams;
uniform sampler2D fowMax;
uniform mat4 fowViewMat;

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

const int MAX_STEPS = 512;
const float RISE_MAX = 96.0;        // nothing stands this far above a receiver: the walk stops there

float fowAt(vec2 xz)
{
  vec2 uv = (fowViewMat * vec4(xz.x, 0.0, xz.y, 1.0)).xy;
  if (uv.x <= 0.0 || uv.y <= 0.0 || uv.x >= 1.0 || uv.y >= 1.0) {
    return AOC_W_NONE;
  }
  ivec2 sz = textureSize(fowDepth, 0);
  float d = texelFetch(fowDepth, clamp(ivec2(uv * vec2(sz)), ivec2(0), sz - 1), 0).r;
  return d >= 0.99999 ? AOC_W_NONE : (d - fowViewMat[3].z) / fowViewMat[1].z;
}

// a block's top as the lowest of four reads 0.3 from its corners (as aoc_sun_wnear.shader: thin lips along roof edges drop)
float fowTopMin4(vec2 cell)
{
  vec2 e = cell + AOC_W_B0;
  float h = fowAt(e + vec2(0.3, 0.3));
  h = min(h, fowAt(e + vec2(0.7, 0.3)));
  h = min(h, fowAt(e + vec2(0.3, 0.7)));
  return min(h, fowAt(e + vec2(0.7, 0.7)));
}

// a block's top (cell: its index, aocWBlock), read at its centre
float fowTop(vec2 cell)
{
  float g = fowAt(cell + AOC_W_B0 + 0.5);
  // A coarse, axis-aligned fog-of-war texel can put the next block's cliff over
  // open air. Only if the centre sample is outside this block, agree with
  // the solid walk; keep the original height at missing samples and small steps.
  vec2 sz = vec2(textureSize(fowDepth, 0));
  vec2 scale = vec2(fowViewMat[0].x, fowViewMat[2].y);
  vec2 rate = abs(scale) * sz;
  if (any(lessThan(rate, vec2(1.0))) && fowViewMat[0].y == 0.0 && fowViewMat[2].x == 0.0) {
    vec2 delta = abs(fract((cell * scale + fowViewMat[3].xy) * sz) - 0.5);
    if (any(greaterThan(delta, 0.5 * rate + 0.0001))) {
      float low = fowTopMin4(cell);
      if (low > AOC_W_NONE * 0.5 && g - low >= 1.99) { g = low; }
    }
  }
  return g;
}

// a top in eighths of a block as a whole number 1 .. 4095 (0: none), two of them in one float (24 bits, exact)
float aocWPackTop(float h)
{
  return h <= AOC_W_NONE * 0.5 ? 0.0 : clamp(floor(h * 8.0 + 0.5) + 1.0, 1.0, 4095.0);
}

void main(void)
{
  vec4 win = texelFetch(itemParams, ivec2(0, 0), 0);
  vec3 toSun = -texelFetch(sunParams, ivec2(0, 0), 0).xyz;
  // (initialised: aocWSun sets both, but a compiler that does not follow the || below warns, and the game shows a
  // shader warning to the player as an error)
  vec2 dir = vec2(1.0, 0.0);
  float slope = AOC_W_MIN_SLOPE;
  vec2 corner = aocWFarCorner(win);
  // the centre of the texel's first block (the corner lies on a block edge)
  vec2 p = corner + floor(gl_FragCoord.xy) * AOC_W_FAR_T + 0.5;
  vec2 first = aocWBlock(p);
  float g = fowTop(first);
  float tops = aocWPackTop(fowTop(first + vec2(1.0, 0.0))) * 4096.0 + aocWPackTop(fowTop(first + vec2(0.0, 1.0)));
  float top11 = fowTop(first + vec2(1.0, 1.0));
  // control bit 2 (aocDiagSun, 0 in play): no terrain or building shadow
  int diag = int(texelFetch(itemParams, ivec2(1, 0), 0).z + 0.5);
  if (win.z <= 0.0 || !aocWSun(toSun, dir, slope) || (diag & 2) != 0) {
    fragColor = vec4(AOC_W_NONE, g, tops, top11);
    return;
  }
  // the blocks the ray crosses, from the exit of p's own block (left out) on; a whole 8 x 8 cell is skipped when its
  // highest top, seen from p, cannot rise above what already shades p (not p's own top: receivers under cover lie below
  // it). A component of dir that is
  // exactly 0 (sun due east) becomes +1e-6 in inv, and the exits use inv's signs: a sign taken from dir walked backwards.
  vec2 inv = 1.0 / vec2(abs(dir.x) < 1.0e-6 ? 1.0e-6 : dir.x, abs(dir.y) < 1.0e-6 ? 1.0e-6 : dir.y);
  // the ray's points use the same direction as its exits: a component of a few 1e-8 below zero (a noon sun on an
  // axis) put a point that starts on a cell edge (every near texel centre lies on an item texel edge) in the cell
  // behind, whose exit was its own start, and the item walk stood still (no item shadow at noon, c237)
  vec2 dirS = 1.0 / inv;
  vec2 up = vec2(inv.x > 0.0 ? 1.0 : 0.0, inv.y > 0.0 ? 1.0 : 0.0);
  vec2 oe = (aocWBlock(p) + AOC_W_B0 + up - p) * inv;
  float t = min(oe.x, oe.y);
  float s = AOC_W_NONE;
  for (int k = 0; k < MAX_STEPS; k++) {
    if (t * slope > RISE_MAX) {
      break;
    }
    // (moved a little into the cell the ray enters, on each axis in its own direction: a step along the ray alone left
    // the point on an edge the ray meets nearly parallel, and the walk stood still there; aoc_sun_wnear.shader. Control
    // bit 4096 leaves the move out.)
    vec2 q = p + dirS * (t + 1.0e-3) + ((diag & 4096) != 0 ? vec2(0.0) : (up * 2.0 - 1.0) * 2.0e-3);
    vec2 cu = (q - corner) / AOC_W_FOW_CELL;
    if (cu.x < 0.0 || cu.y < 0.0 || cu.x >= 128.0 || cu.y >= 128.0) {
      break;
    }
    ivec2 cc = ivec2(floor(cu));
    vec2 ce = (corner + (vec2(cc) + up) * AOC_W_FOW_CELL - p) * inv;
    float cm = texelFetch(fowMax, cc, 0).r;
    if (cm <= AOC_W_NONE * 0.5 || cm - t * slope <= s) {
      t = min(ce.x, ce.y);
      continue;
    }
    vec2 b = aocWBlock(q);
    vec2 be = (b + AOC_W_B0 + up - p) * inv;
    float h = fowTopMin4(b);
    if (h > AOC_W_NONE * 0.5) {
      s = max(s, h - t * slope);
    }
    t = min(be.x, be.y);
  }
  fragColor = vec4(s, g, tops, top11);
}
