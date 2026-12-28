[[FX]]

sampler2D lampFound = sampler_state
{
  Filter = None;
  Address = Clamp;
};

sampler2D lampRings = sampler_state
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

sampler2D itemTag = sampler_state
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

// AOC shadows (V-1003, hshadow), lamps: hands the 64 horizon-map slots to the lights AocLampFound holds, nearest the
// grid's centre (the camera's focus) first, ring by ring (AocLampRings counts each ring). AocLampParams texel k =
// slot k's light (xyz, w = its radius; w 0 for a free slot), texel 64 = the grid's corner (x, z) in blocks, z = the
// last ring whose lights all have a slot (HALF when every light has one): the lookup fades shadows out by that ring, so
// a light past the slots never loses its shadow at once. Texel 65 + k: x = how far (blocks) the tallest item column
// within UNDER_R of slot k's light rises above it (a forge's hood, a hearth's chimney; trees and figures do not
// count), 0 when none does (aoc_lamp_seg.shader leaves a fixture's columns out when its light stands under a hood).

uniform sampler2D lampFound;
uniform sampler2D lampRings;
uniform sampler2D itemParams;
uniform sampler2D itemTop;   // AocItemBoth's depth: its left half is the top of the item map
uniform sampler2D itemTag;   // AocItemBoth's colour: green where a rigged model is the top, red where a tree is

const int HALF = 128;
const int SLOTS = 64;
const float UNDER_ROOF = 0.05;   // as aoc_lamp_seg.shader
const float UNDER_R = 0.6;

ivec2 aocRingCell(int d, int i)
{
  if (d == 0) {
    return ivec2(HALF);
  }
  int side = 2 * d;
  int seg = i / side;
  int o = i - seg * side;
  ivec2 rel = seg == 0 ? ivec2(-d + o, -d) : (seg == 1 ? ivec2(d, -d + o) : (seg == 2 ? ivec2(d - o, d) : ivec2(-d, d - o)));
  return rel + ivec2(HALF);
}

// slot k's light (xyz, w = its radius), or 0 for a free slot
vec4 aocSlotLight(int k)
{
  // the ring that holds the k-th light, and how many come before it
  int before = 0;
  int ring = -1;
  for (int d = 0; d <= HALF; d++) {
    int n = int(texelFetch(lampRings, ivec2(d, 0), 0).r + 0.5);
    if (before + n > k) {
      ring = d;
      break;
    }
    before += n;
  }
  if (ring < 0) {
    return vec4(0.0);
  }
  int n = ring == 0 ? 1 : 8 * ring;
  int seen = before;
  for (int i = 0; i < 8 * HALF; i++) {
    if (i >= n) {
      break;
    }
    ivec2 c = aocRingCell(ring, i);
    if (c.x < 2 * HALF && c.y < 2 * HALF) {
      vec4 l = texelFetch(lampFound, c, 0);
      if (l.w > 0.0) {
        if (seen == k) {
          return l;
        }
        seen++;
      }
    }
  }
  return vec4(0.0);
}

// How far the tallest item column within UNDER_R of the light rises above it (0 when none rises above it)
float aocUnderItem(vec4 L)
{
  vec4 win = texelFetch(itemParams, ivec2(0, 0), 0);
  vec4 rng = texelFetch(itemParams, ivec2(1, 0), 0);
  if (L.w <= 0.0 || win.z <= 0.0 || rng.y <= 0.0) {
    return 0.0;
  }
  ivec2 isz = ivec2(textureSize(itemTop, 0).y);   // the top layer is the left half (V-1720)
  vec2 cell = 1.0 / (win.z * vec2(isz));
  float rise = 0.0;
  for (int j = 0; j < 17; j++) {
    float rad = j == 0 ? 0.0 : (j <= 8 ? 0.5 * UNDER_R : UNDER_R);
    float ang = float(j) * 0.78539816;
    ivec2 c = ivec2(floor((L.xz + rad * vec2(cos(ang), sin(ang)) - win.xy) / cell));
    if (c.x >= 0 && c.y >= 0 && c.x < isz.x && c.y < isz.y) {
      float dt = texelFetch(itemTop, c, 0).r;
      vec4 tg = texelFetch(itemTag, c, 0);
      if (dt < 0.99999 && tg.g < 0.5 && tg.r <= 0.5) {
        rise = max(rise, rng.x + (1.0 - dt) / rng.y - L.y);
      }
    }
  }
  return rise > UNDER_ROOF ? rise : 0.0;
}

void main(void)
{
  int k = int(gl_FragCoord.x);
  if (k == SLOTS) {
    vec4 win = texelFetch(itemParams, ivec2(0, 0), 0);
    vec2 corner = win.z > 0.0 ? floor(win.xy + 0.5 / win.z) - float(HALF) : vec2(0.0);
    int full = HALF;
    int taken = 0;
    for (int d = 0; d <= HALF; d++) {
      taken += int(texelFetch(lampRings, ivec2(d, 0), 0).r + 0.5);
      if (taken > SLOTS) {
        full = d - 1;
        break;
      }
    }
    fragColor = vec4(corner, float(full), win.z > 0.0 ? 1.0 : 0.0);
    return;
  }
  if (k > SLOTS) {
    fragColor = vec4(aocUnderItem(aocSlotLight(k - SLOTS - 1)), 0.0, 0.0, 0.0);
    return;
  }
  fragColor = aocSlotLight(k);
}
