[[FX]]

sampler2D itemTop = sampler_state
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

// AOC shadows (V-1003, hshadow), sun: the item map's coarse maximum (AocItemMax, 256 square): per texel the highest item
// top over its 8 x 8 item texels, or NONE when they hold no item. The near sun map's march skips a cell whose highest
// top, seen from the receiver, stays below that receiver (aoc_sun_wnear.shader).

uniform sampler2D itemTop;
uniform sampler2D itemParams;

const float NONE = -1.0e6;

void main(void)
{
  vec4 rng = texelFetch(itemParams, ivec2(1, 0), 0);
  ivec2 c = ivec2(gl_FragCoord.xy) * 8;
  float lo = 1.0;
  // V-1436: the same 64 texels as 16 2 x 2 gathers. A gather at the corner shared by texels c + (x, y) and
  // c + (x + 1, y + 1) returns exactly those four from level 0 (the sampler's Filter None does not change a gather's
  // footprint), and min does not depend on the order. Control bit 32768 (mods.aoc.v1436_fix=false): one by one.
  if ((int(rng.z) & 32768) == 0) {
    vec2 size = vec2(textureSize(itemTop, 0));
    for (int y = 0; y < 8; y += 2) {
      for (int x = 0; x < 8; x += 2) {
        vec4 g = textureGather(itemTop, vec2(c + ivec2(x + 1, y + 1)) / size);
        lo = min(lo, min(min(g.x, g.y), min(g.z, g.w)));
      }
    }
  } else {
    for (int y = 0; y < 8; y++) {
      for (int x = 0; x < 8; x++) {
        lo = min(lo, texelFetch(itemTop, c + ivec2(x, y), 0).r);
      }
    }
  }
  fragColor = vec4(lo >= 0.99999 || rng.y <= 0.0 ? NONE : rng.x + (1.0 - lo) / rng.y, 0.0, 0.0, 1.0);
}
