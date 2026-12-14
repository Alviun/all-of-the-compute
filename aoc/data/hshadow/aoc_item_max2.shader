[[FX]]

sampler2D itemMax = sampler_state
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

// AOC shadows (V-1003, hshadow), sun: the item map's second coarse level (AocItemMax2, 32 square): per texel the highest
// of its 8 x 8 AocItemMax texels (64 x 64 item texels), NONE when none holds an item.

uniform sampler2D itemMax;
uniform sampler2D itemParams;

const float NONE = -1.0e6;

void main(void)
{
  ivec2 c = ivec2(gl_FragCoord.xy) * 8;
  float m = NONE;
  // V-1436: 16 2 x 2 gathers on the corners shared by c + (x, y) .. c + (x + 1, y + 1), as in aoc_item_max; control
  // bit 32768 (AocItemParams texel 1 z, mods.aoc.v1436_fix=false) reads them one by one
  if ((int(texelFetch(itemParams, ivec2(1, 0), 0).z) & 32768) == 0) {
    vec2 size = vec2(textureSize(itemMax, 0));
    for (int y = 0; y < 8; y += 2) {
      for (int x = 0; x < 8; x += 2) {
        vec4 g = textureGather(itemMax, vec2(c + ivec2(x + 1, y + 1)) / size);
        m = max(m, max(max(g.x, g.y), max(g.z, g.w)));
      }
    }
  } else {
    for (int y = 0; y < 8; y++) {
      for (int x = 0; x < 8; x++) {
        m = max(m, texelFetch(itemMax, c + ivec2(x, y), 0).r);
      }
    }
  }
  fragColor = vec4(m, 0.0, 0.0, 1.0);
}
