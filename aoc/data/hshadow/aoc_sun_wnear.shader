[[FX]]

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

sampler2D itemMax = sampler_state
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

sampler2D itemMax2 = sampler_state
{
  Filter = None;
  Address = Clamp;
};

sampler2D itemTag = sampler_state
{
  Filter = None;
  Address = Clamp;
};

sampler2D structBot = sampler_state
{
  Filter = None;
  Address = Clamp;
};

sampler2D structLow = sampler_state
{
  Filter = None;
  Address = Clamp;
};

sampler2D structBot2 = sampler_state
{
  Filter = None;
  Address = Clamp;
};

// Declared here or the engine binds nothing to it: without this the GLSL sampler kept unit 0 and groundTopAt read
// the fog-of-war depth texture instead of the terrain's top (c274: every floating test and floor ran on that value;
// tools/tests/shadow_gpu/test_fx_samplers.py holds every sampler to this)
sampler2D fowColor = sampler_state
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

// AOC shadows (V-1003, hshadow), sun: the near shadow map (AocSunWNear, 1024 square) on the item window's own grid,
// fixed in the world (the window moves by whole texels of this map). Per texel, from its centre p towards the sun:
//   R = the shadow line: the highest receiver height at p that something solid shades (terrain, buildings and trees
//       walked block by block out to AOC_W_NEAR_BLOCKS plus two far texels, the lookup reading the far map beyond;
//       items standing on the ground walked texel by texel in the item map), NONE when nothing does;
//   G = p's own top (its block, or an item standing at p): a receiver below it lies beside this column, not in it;
//   B, A = the band of receiver heights at p that floating items (a tabletop, a roof's overhang) shade: of the bands
//       the walk finds, the lowest that rises above R, NONE when there is none.
// Exact per texel: no sampled distances, no filtered heights.

uniform sampler2D fowDepth;
uniform sampler2D itemTop;
uniform sampler2D itemBot;
uniform sampler2D itemMax;
uniform sampler2D sunParams;
uniform sampler2D fowMax;
uniform sampler2D itemMax2;
uniform sampler2D itemTag;   // the item top layer's colour: red 1 where a tree is the top (aoc_item_both_tree.shader)
uniform sampler2D structBot2; // the next underside up: the lowest building face looking down above structBot's (AocStructBot2)
uniform sampler2D structBot; // the underside of what floats in each building column: its lowest face looking down more
                             // than 0.9 above the terrain (AocStructBot, the near map's grid; 1 = none)
uniform sampler2D structLow; // the lowest building face looking up more than 0.5 above the terrain (AocStructLow): the
                             // top of what stands on the ground in the column when it lies under structBot's underside
uniform sampler2D fowColor;  // the fog-of-war map's colour: blue = the terrain's top / 256, under buildings too
                             // (aoc_height_terrain.shader; buildings, their shadow nodes and trees leave blue alone)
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

const float FLOAT_ABOVE = 0.25;     // an item stands when its bottom lies this close to the top of its column in the fog-of-war map;
                                    // above it floats (light passes under it), below it lies under that top (a tree drawn
                                    // into both maps: its canopy and trunk; furniture under a roof) and shades as a band
const float ITEM_REACH = 40.0;      // blocks walked in the item map at most
const int MAX_BLOCKS = 192;         // steps (blocks and skipped cells) of a walk of AOC_W_NEAR_BLOCKS + 2 far texels
const int MAX_ITEM_STEPS = 256;
const float BAND_GAP = 0.02;        // bands closer than this are one
const float SPAN_TOUCH = 0.1;       // under cover, bands this close join one span (V-1513: apart, the gap stays lit)
const float RAMP_FROM = 0.75;       // step ramps fade in between these distances from the receiver (blocks along the ray)
const float RAMP_FULL = 2.0;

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

// a block's top (cell: its index, aocWBlock), read at its centre
float directTop(vec2 cell)
{
  return fowAt(cell + AOC_W_B0 + 0.5);
}

// an item stands (a solid column) when its bottom lies at its column's top
bool aocWStands(float bot, float top)
{
  return abs(bot - top) <= FLOAT_ABOVE;
}

// a block's top as the lowest of four reads 0.3 from its corners (a thin lip at its edge drops; aoc_fow_max.shader takes
// the same reads)
float directMin4(vec2 cell)
{
  vec2 e = cell + AOC_W_B0;
  float h = fowAt(e + vec2(0.3, 0.3));
  h = min(h, fowAt(e + vec2(0.7, 0.3)));
  h = min(h, fowAt(e + vec2(0.3, 0.7)));
  return min(h, fowAt(e + vec2(0.7, 0.7)));
}

// the same four reads: their lowest, and their highest in hi
float directMinMax4(vec2 cell, out float hi)
{
  vec2 e = cell + AOC_W_B0;
  float a = fowAt(e + vec2(0.3, 0.3));
  float b = fowAt(e + vec2(0.7, 0.3));
  float c = fowAt(e + vec2(0.3, 0.7));
  float d = fowAt(e + vec2(0.7, 0.7));
  hi = max(max(a, b), max(c, d));
  return min(min(a, b), min(c, d));
}

// V-1466: the same block reads for the central 128 x 128 blocks of the far map come from AocFowMax's G, B and A
// (aoc_fow_max.shader reads them there with the same lines, bit for bit); a block outside that square, or with
// control bit 65536 (mods.aoc.v1466_fix=false), is read from the fog-of-war map here as before. main sets both.
ivec2 cacheOrigin;
bool cacheOn;

bool cached(vec2 cell, out ivec2 q)
{
  q = ivec2(cell) - cacheOrigin;
  return cacheOn && all(greaterThanEqual(q, ivec2(0))) && all(lessThan(q, ivec2(128)));
}

float fowTop(vec2 cell)
{
  ivec2 q = ivec2(0);
  return cached(cell, q) ? texelFetch(fowMax, q, 0).a : directTop(cell);
}

float fowTopMin4(vec2 cell)
{
  ivec2 q = ivec2(0);
  return cached(cell, q) ? texelFetch(fowMax, q, 0).g : directMin4(cell);
}

float fowTopMinMax4(vec2 cell, out float hi)
{
  ivec2 q = ivec2(0);
  if (!cached(cell, q)) {
    return directMinMax4(cell, hi);
  }
  vec2 v = texelFetch(fowMax, q, 0).gb;
  hi = v.y;
  return v.x;
}

// the centre of the fog-of-war texel that holds xz: fowAt reads that texel, whose height is the scene's at its centre
// (the rasteriser samples pixel centres); fog-of-war texels need not line up with blocks
vec2 fowTexelCentre(vec2 xz)
{
  vec2 uv = (fowViewMat * vec4(xz.x, 0.0, xz.y, 1.0)).xy;
  vec2 sz = vec2(textureSize(fowDepth, 0));
  vec2 uvc = (floor(uv * sz) + 0.5) / sz;
  mat2 a = mat2(fowViewMat[0][0], fowViewMat[0][1], fowViewMat[2][0], fowViewMat[2][1]);
  return inverse(a) * (uvc - vec2(fowViewMat[3][0], fowViewMat[3][1]));
}

// the item map's top at xz where a tree is that top, NONE elsewhere (an item, a hearthling, nothing, outside the window)
float treeTopAt(vec2 xz, vec4 win, vec4 rng, ivec2 isz)
{
  vec2 u = (xz - win.xy) * win.z;
  if (u.x <= 0.0 || u.y <= 0.0 || u.x >= 1.0 || u.y >= 1.0) {
    return AOC_W_NONE;
  }
  ivec2 c = clamp(ivec2(u * vec2(isz)), ivec2(0), isz - 1);
  float dt = texelFetch(itemTop, c, 0).r;
  return dt < 0.99999 && texelFetch(itemTag, c, 0).r > 0.5 ? rng.x + (1.0 - dt) / rng.y : AOC_W_NONE;
}

// a building map's height at xz (AocStructBot: the lowest building face looking down more than 0.9 above the terrain,
// the underside of what floats in the column; AocStructLow: the lowest face looking up more than 0.5 above it), NONE
// where the map holds none or outside the window
float structAt(sampler2D map, vec2 xz, vec4 win, vec4 rng)
{
  vec2 u = (xz - win.xy) * win.z;
  if (u.x <= 0.0 || u.y <= 0.0 || u.x >= 1.0 || u.y >= 1.0) {
    return AOC_W_NONE;
  }
  ivec2 ssz = textureSize(map, 0);
  float d = texelFetch(map, clamp(ivec2(u * vec2(ssz)), ivec2(0), ssz - 1), 0).r;
  return d >= 0.99999 ? AOC_W_NONE : rng.x + d / rng.y;
}

// How far apart a part's top and the next part's underside may read and still be one solid column: a wall and the
// roof on it are separate building pieces, each drawn with its own faces, so the wall's top and the roof's underside
// lie at the same height
const float STRUCT_JOIN = 0.05;
// the roof over a raised floor (main): taken one block thick, and only where the column's top lies this far above a
// one-block slab on the floating part's underside (a lintel over a window with the roof on it is two blocks: its
// wall's top under a hidden roof read lit, a dotted row along New Sumter's house 3; a plain eave, one slab, keeps
// the lookup's own cover test alone)
const float OWN_ROOF_T = 1.0;
const float OWN_ROOF_GAP = 0.5;

// the terrain's top at xz from the fog-of-war map's blue channel (whole blocks, exact: the target holds 8 bits of
// height / 255, aoc_height_terrain.shader), NONE where no terrain was drawn
float groundTopAt(vec2 xz)
{
  vec2 uv = (fowViewMat * vec4(xz.x, 0.0, xz.y, 1.0)).xy;
  if (uv.x <= 0.0 || uv.y <= 0.0 || uv.x >= 1.0 || uv.y >= 1.0) {
    return AOC_W_NONE;
  }
  ivec2 sz = textureSize(fowColor, 0);
  float b = floor(texelFetch(fowColor, clamp(ivec2(uv * vec2(sz)), ivec2(0), sz - 1), 0).b * 255.0 + 0.5);
  return b < 0.5 ? AOC_W_NONE : b;
}

// The underside of a building column's floating part (an eave, a roof's overhang, a porch roof, a jetty, the lintel
// over a door or a window): its lowest face looking down that lies over air, most of a block above the terrain under
// it (the terrain's top comes in whole blocks; AocStructBot holds only such faces, so a house standing on a rock or a
// ledge, whose lowest surface is well above the open ground beside it, does not float: as a band it let the light
// through the rock, c263). NONE where nothing floats: the column is solid up to its top. Also NONE where that
// underside lies on the top of what stands under it (a roof on a wall, a jetty on a post, an upper wall on a
// floor): those are separate pieces with their own faces, and together one solid column. The fog-of-war map holds
// only tops, so without this a ray passing under a neighbouring eave column took it for solid (c252: a dark tooth
// per block along an eaved gable at a high sun). The neighbours are not asked: inside a wide upper storey on posts
// every neighbour has the same underside (c268).
// stand: the top of what stands on the ground under the floating part (a stone, a low wall or a window's sill under a
// roof, a jetty or a lintel: the lowest face looking up, when it lies under the underside; above it, it is the
// floating part's own top), NONE where nothing stands. Such a column is solid up to that top, open above it and
// shades again from its underside: with one top and one lowest surface per column it counted as solid up to the roof
// (c282: a stone under a roof cast a shadow as tall as the roof, and no light came through a door or a window).
// gap: the air over the floating part where more floats above it (a roof over a raised floor): x the floating part's
// own top (the lowest face looking up where that lies above the underside; a slab one block thick where the lowest
// face is a cellar's floor or a sill), y the next underside up (AocStructBot2). NONE where the next part stands on
// the first (a wall on the floor, a storey on a jetty: its lowest face lies at the first part's top) or nothing
// floats above. Control bit 268435456 (gapOn) leaves the gap out: the column solid from its underside to its top,
// as before (a veranda on posts took no light under its roof).
bool gapOn = true;
float floatingBot(vec2 b, vec4 win, vec4 rng, out float stand, out vec2 gap)
{
  stand = AOC_W_NONE;
  gap = vec2(AOC_W_NONE);
  vec2 c = b + AOC_W_B0 + 0.5;
  float sb = structAt(structBot, c, win, rng);
  if (sb <= AOC_W_NONE * 0.5) {
    return AOC_W_NONE;
  }
  // A terrain underside is below the terrain top. Only accept it where
  // aoc_struct_under also recorded a real lower floor in this same block.
  // Never infer a gap from the height of a neighbouring block.
  float terrainTop = groundTopAt(c);
  if (sb < terrainTop - 0.5) {
    vec2 uv = (c - win.xy) * win.z;
    ivec2 q = ivec2(uv * vec2(textureSize(structBot, 0)));
    if (q.x < 1 || win.z < 1.0 / 512.0) return AOC_W_NONE;
    float fd = texelFetch(structBot, q - ivec2(1,0), 0).r;
    float floorY = rng.x + fd / rng.y;
    if (fd <= 0.0 || fd >= 0.99999 || floorY > sb - 0.9) return AOC_W_NONE;
    stand = floorY;
    // West Reed: above an excavation the first underside is terrain, but a building
    // on it can still have open air between a sill and an eave. Keep the lower
    // opening and split the upper band only where both building faces prove it.
    if (gapOn) {
      float roofBase = structAt(structBot2, c, win, rng);
      if (roofBase > terrainTop + STRUCT_JOIN) {
        float sillTop = structAt(structLow, c, win, rng);
        if (sillTop > terrainTop && roofBase > sillTop + STRUCT_JOIN) {
          gap = vec2(sillTop, roofBase);
        }
      }
    }
    return sb;
  }
  float m = structAt(structLow, c, win, rng);
  if (m > AOC_W_NONE * 0.5 && abs(m - sb) <= STRUCT_JOIN) {
    return AOC_W_NONE;
  }
  stand = m < sb - STRUCT_JOIN ? m : AOC_W_NONE;
  if (gapOn) {
    float sb2 = structAt(structBot2, c, win, rng);
    float t1 = m > sb + 0.01 ? m : sb + 1.0;
    if (sb2 > t1 + STRUCT_JOIN) {
      gap = vec2(t1, sb2);
    }
  }
  return sb;
}

// up to three bands of shaded heights, kept apart unless they touch
void addBand(inout vec2 b0, inout vec2 b1, inout vec2 b2, vec2 nb)
{
  if (nb.y < nb.x) {
    return;
  }
  for (int pass = 0; pass < 3; pass++) {
    if (b0.y >= b0.x && nb.x <= b0.y + BAND_GAP && nb.y >= b0.x - BAND_GAP) {
      nb = vec2(min(nb.x, b0.x), max(nb.y, b0.y)); b0 = vec2(1.0, 0.0);
    } else if (b1.y >= b1.x && nb.x <= b1.y + BAND_GAP && nb.y >= b1.x - BAND_GAP) {
      nb = vec2(min(nb.x, b1.x), max(nb.y, b1.y)); b1 = vec2(1.0, 0.0);
    } else if (b2.y >= b2.x && nb.x <= b2.y + BAND_GAP && nb.y >= b2.x - BAND_GAP) {
      nb = vec2(min(nb.x, b2.x), max(nb.y, b2.y)); b2 = vec2(1.0, 0.0);
    }
  }
  if (b0.y < b0.x) { b0 = nb; return; }
  if (b1.y < b1.x) { b1 = nb; return; }
  if (b2.y < b2.x) { b2 = nb; return; }
  // all three taken: join the new band with the nearest one (fills a gap, never loses a shadow)
  float d0 = max(nb.x - b0.y, b0.x - nb.y);
  float d1 = max(nb.x - b1.y, b1.x - nb.y);
  float d2 = max(nb.x - b2.y, b2.x - nb.y);
  if (d0 <= d1 && d0 <= d2) { b0 = vec2(min(nb.x, b0.x), max(nb.y, b0.y)); }
  else if (d1 <= d2) { b1 = vec2(min(nb.x, b1.x), max(nb.y, b1.y)); }
  else { b2 = vec2(min(nb.x, b2.x), max(nb.y, b2.y)); }
}

void main(void)
{
  // the item window and its range: AocItemParams' two texels, copied into the sun's parameter target beside the sun's
  // direction (aoc_sun_params.shader: this pass holds the 12 samplers the engine gives a shader without them)
  vec4 win = texelFetch(sunParams, ivec2(1, 0), 0);
  vec4 rng = texelFetch(sunParams, ivec2(2, 0), 0);
  vec3 toSun = -texelFetch(sunParams, ivec2(0, 0), 0).xyz;
  float size = 1.0 / max(win.z, 1.0e-9);
  float tw = size / AOC_W_NEAR_N;
  ivec2 me = ivec2(gl_FragCoord.xy);
  vec2 p = win.xy + (vec2(me) + 0.5) * tw;
  // the item map holds the top layer in its left half and the bottom layer in its right half (V-1720)
  ivec2 isz = ivec2(textureSize(itemTop, 0).y);
  ivec2 botAt = ivec2(textureSize(itemBot, 0).x - isz.x, 0);
  float itw = size / float(isz.x);
  // Control bits (aocDiagSun through AocItemParams): 16384 leaves the step ramps out, which is also the player's
  // "Classic shadow edges" option (patches/v1003_hshadow.lua: block steps instead of a straight edge; the lamp
  // lookup reads the same bit for hard edges). The others are
  // 0 in play; the offline tests and lab cells switch one part off to show a check tells the difference: 1 leaves
  // items out, 2 the terrain and building walk, 2097152 the floating building columns, 268435456 the gap between a
  // raised floor and what floats over it, 4194304 the mark on a column
  // where a part rests on what stands under it, 8388608 the roof over a raised floor in p's own column, 16777216 the
  // ramps'
  // next-step rule, 4096 the walks' points taken a step along the ray only (the form before 2026-11-15: at a sun
  // almost on an axis a walk stood still on a cell edge).
  int diag = int(rng.z + 0.5);
  bool items = win.z > 0.0 && rng.y > 0.0 && (diag & 1) == 0;
  bool ramps = (diag & 16384) == 0;
  cacheOn = (diag & 65536) == 0;
  gapOn = (diag & 268435456) == 0;
  cacheOrigin = ivec2(aocWFarCorner(win) - AOC_W_B0) + ivec2(448);

  // own top: the block, and an item standing at p (2 of this texel's 2 x 2 item texels). A block whose top is a tree
  // (handed to the item walk below) has none from the fog-of-war map: the item map knows what floats there, and as
  // cover over p (a slab one block thick) a low branch shaded every block in bars (c234)
  float g = fowTop(aocWBlock(p));
  if (items && g > AOC_W_NONE * 0.5
      && treeTopAt(fowTexelCentre(aocWBlock(p) + AOC_W_B0 + 0.5), win, rng, isz) >= g - 0.5) {
    g = AOC_W_NONE;
  }
  // the block's own top in the fog-of-war map (before an item standing on it)
  float gFow = g;
  int n = 0;
  float itop = AOC_W_NONE;
  if (items) {
    for (int k = 0; k < 4; k++) {
      ivec2 c = me * 2 + ivec2(k & 1, k >> 1);
      float dt = texelFetch(itemTop, c, 0).r;
      if (dt < 0.99999) {
        float top = rng.x + (1.0 - dt) / rng.y;
        // V-1260 "No light underneath" sets the whole bottom map to depth 0 (aoc_item_floor.shader): read as standing
        float dbot = texelFetch(itemBot, c + botAt, 0).r;
        float bot = rng.x + dbot / rng.y;
        vec2 cc = win.xy + (vec2(c) + 0.5) * itw;
        // not a tree: the walk below shades with its texels, and as p's own top under a branch it made the lookup's
        // cover test draw a bar in every block (c236)
        if (texelFetch(itemTag, c, 0).r < 0.5 && (dbot <= 0.0 || aocWStands(bot, fowTop(aocWBlock(cc))))) {
          n++;
          itop = max(itop, top);
        }
      }
    }
  }
  if (n >= 2) {
    g = max(g, itop);
  }
  // the top p stands on (before the floating flag below): the step ramps leave out the step right above it
  float gOwn = g;
  // Floating building columns (an eave, a porch roof) inside the item window are known by their real underside
  // (AocStructBot; control bit 2097152 leaves this out). Under one, p's own top g carries that underside + 1e5: the
  // lookup reads it as cover from the underside up instead of a guessed one-block slab under the column's top.
  bool fl = win.z > 0.0 && (diag & 2097152) == 0;
  // the top of the roof over a raised floor in p's own column (the own-column band after the walk), NONE elsewhere
  float roofOver = AOC_W_NONE;
  // the gap over p's own floating part (floatingBot) and what stands under that part
  vec2 gapOwn = vec2(AOC_W_NONE);
  float standLow = AOC_W_NONE;
  if (fl && g > AOC_W_NONE * 0.5) {
    float standOwn = AOC_W_NONE;
    vec2 gp = vec2(AOC_W_NONE);
    float fo = floatingBot(aocWBlock(p), win, rng, standOwn, gp);
    // (only an underside under p's own top: see the walk below)
    if (fo > AOC_W_NONE * 0.5 && g > fo + 0.01) {
      g = fo + 1.0e5;
      gapOwn = gp;
      standLow = standOwn;
      // more of the building above the underside than one slab: a roof over a raised floor. (Not asked through the
      // floor's own top: the lowest face looking up is a cellar's floor where the house has one, New Sumter's house
      // 3.) Control bit 8388608 leaves this out (the form before).
      if ((diag & 8388608) == 0 && gFow > fo + OWN_ROOF_T + OWN_ROOF_GAP) {
        roofOver = gFow;
      }
    } else if (fo <= AOC_W_NONE * 0.5 && (diag & 4194304) == 0) {
      // A part resting on what stands under it (a roof on a wall: floatingBot's one solid column). g carries the
      // column's top + 2e5: the lookup reads the top as before and knows that a receiver inside this column just
      // under its top part is a surface that part rests on, seen only while the part is hidden (a wall's top under
      // a hidden roof read lit: it lies one block under its column's top, where the lookup takes a receiver for
      // standing beside the column). Control bit 4194304 leaves the mark out (the form before).
      vec2 cj = aocWBlock(p) + AOC_W_B0 + 0.5;
      float sbJ = structAt(structBot, cj, win, rng);
      float mJ = structAt(structLow, cj, win, rng);
      if (sbJ > AOC_W_NONE * 0.5 && mJ > AOC_W_NONE * 0.5 && abs(mJ - sbJ) <= STRUCT_JOIN && g > sbJ + 0.01) {
        g += 2.0e5;
      }
    }
  }
  // (initialised: aocWSun sets both, but a compiler that does not follow the || below warns, and the game shows a
  // shader warning to the player as an error)
  vec2 dir = vec2(1.0, 0.0);
  float slope = AOC_W_MIN_SLOPE;
  if (win.z <= 0.0 || !aocWSun(toSun, dir, slope)) {
    fragColor = vec4(AOC_W_NONE, g, AOC_W_NONE, AOC_W_NONE);
    return;
  }
  // A component of dir that is exactly 0 (sun due east) becomes +1e-6 in inv, and every exit uses inv's signs: a sign
  // taken from dir walked that axis backwards.
  vec2 inv = 1.0 / vec2(abs(dir.x) < 1.0e-6 ? 1.0e-6 : dir.x, abs(dir.y) < 1.0e-6 ? 1.0e-6 : dir.y);
  // the ray's points use the same direction as its exits: a component of a few 1e-8 below zero (a noon sun on an
  // axis) put a point that starts on a cell edge (every near texel centre lies on an item texel edge) in the cell
  // behind, whose exit was its own start, and the item walk stood still (no item shadow at noon, c237)
  vec2 dirS = 1.0 / inv;
  vec2 up = vec2(inv.x > 0.0 ? 1.0 : 0.0, inv.y > 0.0 ? 1.0 : 0.0);
  // The point a walk takes after an exit is moved a little into the cell the ray enters, on each axis in its own
  // direction. A step along the ray alone moves it almost nothing across an edge the ray meets nearly parallel: with a
  // noon sun 2 degrees off an axis, 1e-3 of a texel along the ray is 3e-5 of one across, less than the spacing of
  // floats at a world coordinate of several hundred. The point then stayed on the edge, in the cell it had just left
  // when the ray runs towards lower coordinates, whose exit is that same edge: the walk stood still until its steps
  // ran out and left the receiver lit, in the texel rows that meet such an edge before their caster (Alviun
  // 2026-11-15, 11:48 to 12:50 and after 14:00: comb teeth along a large oak's shadow in Sumter, z near 800).
  // Control bit 4096 leaves the move out.
  vec2 into = (diag & 4096) != 0 ? vec2(0.0) : up * 2.0 - 1.0;
  float s = AOC_W_NONE;
  // floating bands (floating building columns from the walk below, floating items from the item walk)
  vec2 b0 = vec2(1.0, 0.0), b1 = vec2(1.0, 0.0), b2 = vec2(1.0, 0.0);

  // terrain, buildings and trees: the blocks after p's own, out to two far texels past AOC_W_NEAR_BLOCKS (the lookup
  // takes what lies beyond from the far map, compared texel by texel: a shadow line interpolated between far texels
  // spread a tower's shadow past its true edge); an 8 x 8 cell is skipped when its highest top, seen from p, cannot
  // rise above what already shades p. Not against p's own top: a receiver under cover (a hall's floor, the ground under
  // an eave) lies below it, and skipping by it left those in full sun (Sumter, c226)
  if ((diag & 2) == 0) {
    vec2 corner = aocWFarCorner(win);
    vec2 oe = (aocWBlock(p) + AOC_W_B0 + up - p) * inv;
    float t = min(oe.x, oe.y);
    float tStop = AOC_W_NEAR_BLOCKS + 2.0 * AOC_W_FAR_T;
    // the most a step ramp lifts a block's top (one block, with a margin)
    float rampRise = ramps ? 1.02 : 0.0;
    // the last floating building column met: where the ray left its block, and its band's bottom
    float prevFloatT = -1.0e9;
    float prevFloatBot = 0.0;
    for (int k = 0; k < MAX_BLOCKS; k++) {
      if (t > tStop) {
        break;
      }
      vec2 q = p + dirS * (t + 1.0e-3) + into * 2.0e-3;
      vec2 cu = (q - corner) / AOC_W_FOW_CELL;
      if (cu.x < 0.0 || cu.y < 0.0 || cu.x >= 128.0 || cu.y >= 128.0) {
        break;
      }
      ivec2 cc = ivec2(floor(cu));
      vec2 ce = (corner + (vec2(cc) + up) * AOC_W_FOW_CELL - p) * inv;
      // (the cell's maximum leaves room for a step ramp's rise)
      float cm = texelFetch(fowMax, cc, 0).r + rampRise;
      if (cm <= AOC_W_NONE * 0.5 || cm - t * slope <= s) {
        t = min(ce.x, ce.y);
        continue;
      }
      vec2 b = aocWBlock(q);
      vec2 be = (b + AOC_W_B0 + up - p) * inv;
      float tOutB = min(be.x, be.y);
      // a block's top as the lowest of four reads inside it: a single read at its centre caught thin lips along roof
      // edges and drew teeth along every roof step (c237)
      float hHi = AOC_W_NONE;
      float h = fowTopMinMax4(b, hHi);
      if (h > AOC_W_NONE * 0.5) {
        float stand = AOC_W_NONE;
        vec2 gap = vec2(AOC_W_NONE);
        float fbot = (fl && t < ITEM_REACH) ? floatingBot(b, win, rng, stand, gap) : AOC_W_NONE;
        // An underside above the block's own tops is not this block's slab (the building map is read at the block's
        // centre, the tops at four points beside it: a thin part over the centre, an edge that crosses the block).
        // The column then counts as solid up to its top, as before the building maps: taken as floating its band came
        // out upside down and was dropped, and the wall under it cast nothing (c285: two roof steps lost the shadow
        // of the wall they end at).
        if (fbot > AOC_W_NONE * 0.5 && hHi <= fbot + 0.01) {
          fbot = AOC_W_NONE;
        }
        bool floats = fbot > AOC_W_NONE * 0.5;
        // A solid column whose top, with the most a ramp can add, stays under what already shades p changes nothing
        // (most blocks of a walk past a house): it is left before its tree test and its neighbours are read.
        if (!floats && h + rampRise - t * slope <= s) {
          t = tOutB;
          continue;
        }
        // a column whose top is a tree (drawn into both maps, marked in the item map) is left to the item walk below,
        // which knows what floats (a canopy, a branch); read as a solid column it cast a wide blocky shadow (c228). Only
        // trees: a window near a wall's top handed its wall over and let light through the wall (c229)
        if (items && t < ITEM_REACH && treeTopAt(fowTexelCentre(b + AOC_W_B0 + 0.5), win, rng, isz) >= h - 0.5) {
          t = tOutB;
          continue;
        }
        if (floats) {
          // a floating building column shades only the receivers whose ray meets it: the band from its underside where
          // the ray leaves the block to its top where it enters (a ray passing under an eave stays lit). Its top is
          // the highest of the block's four reads: where a block holds two steps of a pitched roof (a roof part that
          // does not fill its block), the lowest as its top ended each such block's band a block short of the next
          // one's and left a lit line per block on the ground under the roof, and a band whose top came out under
          // its underside was dropped whole (tools/tests/shadow_gpu/test_sun_offset.py).
          float ftop = hHi - t * slope;
          // The floating column right after another along the ray is the same roof: where its top lies up to a block
          // under that one's underside (a step down with no riser in the maps, or two steps that touch read a hair
          // apart), its band reaches up to the other's bottom, so no height between them stays lit (c276: thin lit
          // lines along block edges in the shadow under Ottoman's roofs at 13:00)
          if (t <= prevFloatT + 2.0e-3 && ftop < prevFloatBot && prevFloatBot - ftop <= 1.05) {
            ftop = prevFloatBot;
          }
          prevFloatT = tOutB;
          if (gap.y > AOC_W_NONE * 0.5 && gap.y < hHi - 0.01) {
            // a raised floor with a roof floating over it: the floor's slab, the air, then the roof from its own
            // underside (one band from the floor's underside to the roof's top shaded a veranda's floor whole)
            addBand(b0, b1, b2, vec2(fbot - tOutB * slope, gap.x - t * slope));
            prevFloatBot = gap.y - tOutB * slope;
          } else {
            prevFloatBot = fbot - tOutB * slope;
          }
          addBand(b0, b1, b2, vec2(prevFloatBot, ftop));
          // what stands on the ground under it (a stone, a low wall, a sill) is solid up to its own top
          if (stand > AOC_W_NONE * 0.5) {
            s = max(s, stand - t * slope);
          }
        } else {
          // A step of at most one block to a neighbour is a ramp, not a ledge: the top slopes linearly to meet the
          // neighbour's halfway at their shared edge, so a stepped roof or gable casts a straight edge instead of a
          // staircase (Alviun 2026-11-08: "smooth istället för hack"); higher drops (walls, cliffs) stay sharp.
          // Only for casters a little away: a roof step shades the step below it exactly, as vanilla does (the ramp
          // lowered the riser at the shared edge and lit the lower step, c245). Never for a caster at most a block above
          // the top p stands on (the roof's next step, a curb): at a low sun its riser reaches more than RAMP_FROM across
          // p's step, and the ramp drew each step's shadow too shallow with a soft band (c260, 16:30; control bit
          // 16777216: the distance fade alone).
          bool nextStep = (diag & 16777216) == 0 && gOwn > AOC_W_NONE * 0.5 && h <= gOwn + 1.01;
          float fade = (!ramps || nextStep) ? 0.0 : smoothstep(RAMP_FROM, RAMP_FULL, t);
          if (fade <= 0.0) {
            // no ramp: the block's own top where the ray enters it (its neighbours are not read)
            s = max(s, h - t * slope);
          } else {
            // the neighbours read as the block itself (lowest of four): a centre read caught roof lips as one-block
            // steps and put the teeth back as ramps (c239)
            vec4 nb = vec4(fowTopMin4(b + vec2(-1.0, 0.0)), fowTopMin4(b + vec2(1.0, 0.0)), fowTopMin4(b + vec2(0.0, -1.0)),
                           fowTopMin4(b + vec2(0.0, 1.0)));
            vec4 dn = nb - h;
            dn = vec4(abs(dn.x) <= 1.01 ? dn.x : 0.0, abs(dn.y) <= 1.01 ? dn.y : 0.0, abs(dn.z) <= 1.01 ? dn.z : 0.0,
                      abs(dn.w) <= 1.01 ? dn.w : 0.0);
            dn *= fade;
            // highest of the ramp where the ray enters, crosses the middle of, and leaves the block
            float best = AOC_W_NONE;
            for (int e = 0; e < 3; e++) {
              float te = e == 0 ? t : (e == 1 ? 0.5 * (t + tOutB) : tOutB);
              vec2 f = p + dirS * te - (b + AOC_W_B0 + 0.5);
              f = clamp(f, vec2(-0.5), vec2(0.5));
              float hr = h + (f.x < 0.0 ? dn.x : dn.y) * abs(f.x) + (f.y < 0.0 ? dn.z : dn.w) * abs(f.y);
              best = max(best, hr - te * slope);
            }
            s = max(s, best);
          }
        }
      }
      t = tOutB;
    }
  }

  // items: texel by texel in the item map, skipping 64 x 64 and 8 x 8 cells whose highest top, seen from p, cannot rise
  // above what already shades p
  if (items) {
    vec2 wmin = win.xy;
    vec2 wmax = win.xy + size;
    // the walk starts a quarter item texel off p: p lies on an item texel's edge (and on the 8 x 8 and 64 x 64 cells'
    // edges), where rounding could put a point in the cell behind, whose exit is the start, and the walk stood still
    // (no item or tree shadow at noon, c237); the offset moves the shadow by at most 1/16 block
    vec2 pI = p + vec2(0.25 * itw);
    // where the ray leaves the window
    float tEnd = min(min(((inv.x > 0.0 ? wmax.x : wmin.x) - pI.x) * inv.x, ((inv.y > 0.0 ? wmax.y : wmin.y) - pI.y) * inv.y),
                     ITEM_REACH);
    float coarse = itw * 8.0;
    float coarse2 = itw * 64.0;
    float t = 0.0;
    for (int k = 0; k < MAX_ITEM_STEPS; k++) {
      if (t >= tEnd) {
        break;
      }
      vec2 q = pI + dirS * (t + itw * 1.0e-3) + into * (itw * 0.02);
      // not against p's own top: under a tree's column (or a roof) the receiver lies below it, and skipping by it left
      // out the trunk (c233)
      float floorH = s - 0.02;
      ivec2 c2 = ivec2(floor((q - wmin) / coarse2));
      float m2 = texelFetch(itemMax2, clamp(c2, ivec2(0), ivec2(31)), 0).r;
      if (m2 <= AOC_W_NONE * 0.5 || m2 - t * slope < floorH) {
        vec2 e2 = (wmin + (vec2(c2) + up) * coarse2 - pI) * inv;
        t = min(e2.x, e2.y);
        continue;
      }
      vec2 cu = (q - wmin) / coarse;
      ivec2 cc = ivec2(floor(cu));
      vec2 c0 = wmin + vec2(cc) * coarse;
      vec2 ce = (c0 + up * coarse - pI) * inv;
      float cExit = min(ce.x, ce.y);
      float mt = texelFetch(itemMax, clamp(cc, ivec2(0), ivec2(255)), 0).r;
      if (mt <= AOC_W_NONE * 0.5 || mt - t * slope < floorH) {
        t = cExit;
        continue;
      }
      vec2 fu = (q - wmin) / itw;
      ivec2 fc = ivec2(floor(fu));
      vec2 f0 = wmin + vec2(fc) * itw;
      vec2 fe = (f0 + up * itw - pI) * inv;
      float tOut = max(min(fe.x, fe.y), t + itw * 1.0e-3);
      if (fc.x >= 0 && fc.y >= 0 && fc.x < isz.x && fc.y < isz.y) {
        float dt = texelFetch(itemTop, fc, 0).r;
        if (dt < 0.99999) {
          float top = rng.x + (1.0 - dt) / rng.y;
          // a bottom of exactly 0 is V-1260's "No light underneath": the column stands on the ground
          float dbot = texelFetch(itemBot, fc + botAt, 0).r;
          float bot = rng.x + dbot / rng.y;
          bool own = (fc / 2) == me;
          // a tree stands from the ground to its top: tree models have no faces looking down, so the bottom layer holds
          // each column's top and a trunk read as a slab high up (c235)
          if (texelFetch(itemTag, fc, 0).r > 0.5 || dbot <= 0.0 || aocWStands(bot, fowTop(aocWBlock(f0 + 0.5 * itw)))) {
            if (!own) {
              s = max(s, top - t * slope);
            }
          } else {
            addBand(b0, b1, b2, vec2(bot - tOut * slope, top - t * slope));
          }
        }
      }
      t = tOut;
    }
  }
  // The roof over a raised floor. The building map holds one underside per column, the lowest: where a floor floats
  // over lower ground (a house over dug-out ground, a porch on posts) that is the floor's own, a receiver on the
  // floor stands above it and the lookup takes its column for open; the roof over it is in no walk (a walk leaves its
  // own column out). At a high sun the ray then stays inside the column until it is past the roof, and the far side
  // of every block of the floor lay in the sun (V-1503, Alviun's New Sumter: a grid of light squares on the floor
  // under a hidden low roof; tools/tests/shadow_gpu/test_sun_house.py). The roof is the column's top, taken one
  // block thick: it shades what stands in this column from the height whose ray reaches its underside before it
  // leaves the column.
  if (roofOver > AOC_W_NONE * 0.5) {
    vec2 oe = (aocWBlock(p) + AOC_W_B0 + up - p) * inv;
    // (its real underside where the second building map holds it)
    float ru = gapOwn.y > AOC_W_NONE * 0.5 ? gapOwn.y : roofOver - OWN_ROOF_T;
    addBand(b0, b1, b2, vec2(ru - min(oe.x, oe.y) * slope, roofOver));
  }
  // On a raised floor with air over it the receivers stand on the floor, and the bands wholly under its top are the
  // floor slabs of the columns beyond: they shade what lies under the floor (as a shadow line, where they hold the
  // level under it) and nothing on it. The one band kept is then one that reaches above the floor.
  if (gapOwn.x > AOC_W_NONE * 0.5) {
    float low = (standLow > AOC_W_NONE * 0.5 ? standLow : groundTopAt(aocWBlock(p) + AOC_W_B0 + 0.5)) + 0.06;
    if (b0.y >= b0.x && b0.y <= gapOwn.x + 0.02) { if (b0.x <= low) { s = max(s, b0.y); } b0 = vec2(1.0, 0.0); }
    if (b1.y >= b1.x && b1.y <= gapOwn.x + 0.02) { if (b1.x <= low) { s = max(s, b1.y); } b1 = vec2(1.0, 0.0); }
    if (b2.y >= b2.x && b2.y <= gapOwn.x + 0.02) { if (b2.x <= low) { s = max(s, b2.y); } b2 = vec2(1.0, 0.0); }
  }
  // One band fits in B, A: the one this texel's receivers need. They stand on p's own top (the ground, a roof, an
  // item's top) and, where that top lies above the terrain, on the terrain under it too: the ground under an eave or
  // a jetty, and under a roof whose column rests on the ground through a stone or a post (its top in the fog-of-war
  // map is still the roof; with the floor taken from that top every band under the roof was left out and the
  // stone's top and the ground beside it lay in the sun, c276). A band holding one of those two heights wins; when
  // two different bands hold them, their span (it only adds heights inside p's own column between its ground and
  // its roof). With neither, the lowest band that reaches above the lower of them: a band wholly below shades no
  // receiver here, and kept as the lowest it left out the one that did (c268: the ground beside an Ottoman house
  // lit where a jetty shades it).
  float floor_ = s + 0.01;
  float topAt = AOC_W_NONE;
  float lowAt = AOC_W_NONE;
  if (gOwn > AOC_W_NONE * 0.5) {
    topAt = gOwn + 0.06;
    float gnd = groundTopAt(aocWBlock(p) + AOC_W_B0 + 0.5);
    if (standLow > AOC_W_NONE * 0.5 && standLow < gnd - 0.5) gnd = standLow;
    lowAt = gnd > AOC_W_NONE * 0.5 ? min(gnd + 0.06, topAt) : topAt;
    floor_ = max(floor_, lowAt - 0.04);
  }
  if (gapOwn.x > AOC_W_NONE * 0.5 && topAt > AOC_W_NONE * 0.5) {
    lowAt = min(gapOwn.x + 0.06, topAt);
    floor_ = max(floor_, lowAt - 0.04);
  }
  vec2 best = vec2(AOC_W_NONE, AOC_W_NONE);
  if (b0.y >= b0.x && b0.y > floor_ && (best.x <= AOC_W_NONE * 0.5 || b0.x < best.x)) { best = b0; }
  if (b1.y >= b1.x && b1.y > floor_ && (best.x <= AOC_W_NONE * 0.5 || b1.x < best.x)) { best = b1; }
  if (b2.y >= b2.x && b2.y > floor_ && (best.x <= AOC_W_NONE * 0.5 || b2.x < best.x)) { best = b2; }
  if (topAt > AOC_W_NONE * 0.5 && topAt - lowAt > 1.5) {
    // Under cover (p's top well above the terrain) receivers stand at every height between the two: a stone's top
    // and its sides, a post, furniture. Every band that reaches into that range counts (with only the band at the
    // ground kept, the side of a stone under Ottoman's roof stayed lit above it, c281), but only bands that touch join
    // one span. Joined across a gap, the span shaded every height between two bands that shade p, though the gap
    // between them is lit: on a wall under an eave at a low sun, a window frame's band and the eave's became one,
    // and a dark line ran down the wall from the eave to the window under each block of the eave (V-1513, Alviun
    // 2026-12-01; players' "lines on buildings"). Apart, the lowest of them is kept: the one nearest the floor and
    // the ground, which most receivers under cover stand on. Control bit 67108864 (mods.aoc.v1513_fix=false) joins
    // them all as before.
    vec2 sp = vec2(1.0, 0.0);
    vec2 c0 = (b0.y >= b0.x && b0.y > floor_ && b0.x <= topAt) ? b0 : vec2(1.0, 0.0);
    vec2 c1 = (b1.y >= b1.x && b1.y > floor_ && b1.x <= topAt) ? b1 : vec2(1.0, 0.0);
    vec2 c2 = (b2.y >= b2.x && b2.y > floor_ && b2.x <= topAt) ? b2 : vec2(1.0, 0.0);
    if ((diag & 67108864) != 0) {
      if (c0.y >= c0.x) { sp = c0; }
      if (c1.y >= c1.x) { sp = sp.y >= sp.x ? vec2(min(sp.x, c1.x), max(sp.y, c1.y)) : c1; }
      if (c2.y >= c2.x) { sp = sp.y >= sp.x ? vec2(min(sp.x, c2.x), max(sp.y, c2.y)) : c2; }
    } else {
      // the candidates by their bottoms (an empty one sorts last), then the lowest one grown by those that touch it
      vec2 e = vec2(1.0e7, 1.0e7 - 1.0);
      if (c0.y < c0.x) { c0 = e; }
      if (c1.y < c1.x) { c1 = e; }
      if (c2.y < c2.x) { c2 = e; }
      vec2 tmp = vec2(0.0);
      if (c1.x < c0.x) { tmp = c0; c0 = c1; c1 = tmp; }
      if (c2.x < c1.x) { tmp = c1; c1 = c2; c2 = tmp; }
      if (c1.x < c0.x) { tmp = c0; c0 = c1; c1 = tmp; }
      if (c0.y >= c0.x && c0.x < 1.0e6) {
        sp = c0;
        if (c1.x < 1.0e6 && c1.x <= sp.y + SPAN_TOUCH) {
          sp.y = max(sp.y, c1.y);
          if (c2.x < 1.0e6 && c2.x <= sp.y + SPAN_TOUCH) {
            sp.y = max(sp.y, c2.y);
          }
        }
      }
    }
    if (sp.y >= sp.x) { best = sp; }
  } else if (topAt > AOC_W_NONE * 0.5) {
    vec2 bT = vec2(1.0, 0.0);
    vec2 bL = vec2(1.0, 0.0);
    if (b0.y >= b0.x && b0.x <= topAt && topAt <= b0.y) { bT = b0; }
    else if (b1.y >= b1.x && b1.x <= topAt && topAt <= b1.y) { bT = b1; }
    else if (b2.y >= b2.x && b2.x <= topAt && topAt <= b2.y) { bT = b2; }
    if (b0.y >= b0.x && b0.x <= lowAt && lowAt <= b0.y) { bL = b0; }
    else if (b1.y >= b1.x && b1.x <= lowAt && lowAt <= b1.y) { bL = b1; }
    else if (b2.y >= b2.x && b2.x <= lowAt && lowAt <= b2.y) { bL = b2; }
    if (bT.y >= bT.x && bL.y >= bL.x) { best = vec2(min(bT.x, bL.x), max(bT.y, bL.y)); }
    else if (bT.y >= bT.x) { best = bT; }
    else if (bL.y >= bL.x) { best = bL; }
  }
  // lab (0 in play): control bit 1048576 writes the block's own top in the fog-of-war map and the lowest building face
  // looking up in its column (AocStructLow) in place of the band, for the lookup's views 2048 and 8192
  if ((diag & 1048576) != 0) {
    // (with bit 8 as well: the gap over p's own floating part, its bottom and the next underside up)
    fragColor = (diag & 8) != 0 ? vec4(s, g, gapOwn.x, gapOwn.y)
                                : vec4(s, g, gFow, structAt(structLow, aocWBlock(p) + AOC_W_B0 + 0.5, win, rng));
    return;
  }
  if (n < 2 && g == gFow && g > AOC_W_NONE * 0.5) {
    vec2 cell = aocWBlock(p);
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
  }
  fragColor = vec4(s, g, best.x, best.y);
}
