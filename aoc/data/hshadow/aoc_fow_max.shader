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

// AOC shadows (V-1003, hshadow), sun: the fog-of-war blocks' coarse maximum (AocFowMax, 128 square over the far map's
// area, 8 x 8 blocks per texel, the same corner): per texel the highest block top in it, NONE outside the map. The sun
// walks skip a cell whose highest top stays below what they already know shades the point (aoc_sun_wfar/wnear).
// V-1466: G, B and A carry the near walk's block reads for the central 128 x 128 blocks of the far map (one block per
// texel, from block 448 of the far map's 1024): the lowest and highest of fowTopMinMax4 and fowTop, read exactly as
// aoc_sun_wnear.shader reads them, which then takes them from here instead of reading the fog-of-war map again.
// Control bit 65536 (mods.aoc.v1466_fix=false): G, B and A stay 0, 0, 1 and the near walk reads as before.

uniform sampler2D fowDepth;
uniform sampler2D itemParams;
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

// V-1466: aoc_sun_wnear.shader's block reads, the same lines (a block's top at its centre; the four reads 0.3 from its
// corners, lowest and highest)
float fowTop(vec2 cell)
{
  return fowAt(cell + AOC_W_B0 + 0.5);
}

float fowTopMinMax4(vec2 cell, out float hi)
{
  vec2 e = cell + AOC_W_B0;
  float a = fowAt(e + vec2(0.3, 0.3));
  float b = fowAt(e + vec2(0.7, 0.3));
  float c = fowAt(e + vec2(0.3, 0.7));
  float d = fowAt(e + vec2(0.7, 0.7));
  hi = max(max(a, b), max(c, d));
  return min(min(a, b), min(c, d));
}

void main(void)
{
  vec4 win = texelFetch(itemParams, ivec2(0, 0), 0);
  vec2 c0 = aocWFarCorner(win) + floor(gl_FragCoord.xy) * AOC_W_FOW_CELL;
  float m = AOC_W_NONE;
  for (int y = 0; y < 8; y++) {
    for (int x = 0; x < 8; x++) {
      // the walks read a block's top from four reads inside it, the lowest for a solid column and the highest for a
      // floating building column (aoc_sun_wnear.shader): the cell's maximum is the highest of the same reads, so no
      // walk skips a cell that holds a top it would use
      vec2 b = c0 + vec2(float(x), float(y));
      float h = max(max(fowAt(b + vec2(0.3, 0.3)), fowAt(b + vec2(0.7, 0.3))), max(fowAt(b + vec2(0.3, 0.7)), fowAt(b + vec2(0.7, 0.7))));
      m = max(m, h);
    }
  }
  int diag = int(texelFetch(itemParams, ivec2(1, 0), 0).z + 0.5);
  if ((diag & 65536) == 0) {
    vec2 cell = aocWFarCorner(win) - AOC_W_B0 + 448.0 + floor(gl_FragCoord.xy);
    float hi = 0.0;
    float lo = fowTopMinMax4(cell, hi);
    fragColor = vec4(m, lo, hi, fowTop(cell));
  } else {
    fragColor = vec4(m, 0.0, 0.0, 1.0);
  }
}
