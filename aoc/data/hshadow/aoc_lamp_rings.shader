[[FX]]

sampler2D lampFound = sampler_state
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

// AOC shadows (V-1003, hshadow), lamps: how many lights AocLampFound holds on each ring around the grid's centre
// (AocLampRings, texel d = the blocks d away in x or z, d = 0..128), so aoc_lamp_params.shader can hand the slots to
// the lights nearest the camera's focus first without walking the whole grid per slot.

uniform sampler2D lampFound;

const int HALF = 128;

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

void main(void)
{
  int d = int(gl_FragCoord.x);
  int n = d == 0 ? 1 : 8 * d;
  float count = 0.0;
  for (int i = 0; i < 8 * HALF; i++) {
    if (i >= n) {
      break;
    }
    ivec2 c = aocRingCell(d, i);
    if (c.x < 2 * HALF && c.y < 2 * HALF && texelFetch(lampFound, c, 0).w > 0.0) {
      count += 1.0;
    }
  }
  fragColor = vec4(count, 0.0, 0.0, 0.0);
}
