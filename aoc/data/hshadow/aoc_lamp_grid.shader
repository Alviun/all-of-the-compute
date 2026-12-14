[[FX]]

sampler2D lampParams = sampler_state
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

// AOC shadows (V-1003, hshadow), lamps: the slot grid (AocLampGrid, one texel per block over 256 x 256 blocks from the
// corner in AocLampParams texel 64): R = 1 + the slot of the light standing in that block, 0 for none. The light
// shader reads the block its own light stands in, so one read finds that light's horizon map.

uniform sampler2D lampParams;

const int SLOTS = 64;

void main(void)
{
  vec2 cell = texelFetch(lampParams, ivec2(64, 0), 0).xy + floor(gl_FragCoord.xy);
  float slot = 0.0;
  for (int k = 0; k < SLOTS; k++) {
    vec4 l = texelFetch(lampParams, ivec2(k, 0), 0);
    if (l.w > 0.0 && all(equal(floor(l.xz), cell))) {
      slot = float(k + 1);
      break;
    }
  }
  fragColor = vec4(slot, 0.0, 0.0, 0.0);
}
