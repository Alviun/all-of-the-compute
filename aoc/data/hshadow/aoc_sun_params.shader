[[FX]]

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

// AOC shadows (V-1003, hshadow): run by the AocSun stage's light loop into the 3x1 target AocSunParams, so the passes
// that build the sun's shadow maps get the engine's own sun direction (lightDir is only set inside a light loop). Only
// the strong sky light writes (the dim one discards and leaves the cleared zeros): texel 0 xyz = lightDir, w =
// brightness. Texels 1 and 2 are AocItemParams' two texels (the item window and its height range), copied: the near
// sun pass reads them here, because the engine gives a shader 12 samplers and that pass holds 12 maps beside this one
// ("FX: Too many samplers" and no near map at all with a thirteenth, 2026-12-04).
uniform sampler2D itemParams;

#include "shaders/utilityLib/fragLighting.glsl"

void main(void)
{
  float brightness = max(lightColor.r, max(lightColor.g, lightColor.b));
  if (brightness < 0.15) {
    discard;
  }
  int x = int(gl_FragCoord.x);
  fragColor = x == 0 ? vec4(lightDir.xyz, brightness) : texelFetch(itemParams, ivec2(x - 1, 0), 0);
}
