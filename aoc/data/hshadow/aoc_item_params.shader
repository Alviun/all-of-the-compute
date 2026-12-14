[[FX]]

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

// AOC shadows: copies the item window's two engine globals into the 2x1 target AocItemParams, texel 0 aocItemWin and
// texel 1 aocItemRange. The shadow shaders run in a deferred light loop, which does not receive engine globals (an
// in-boot test, 2026-11-07), so they read the window from this target instead. Texel 1's z carries aocDiagSun.x, the
// diagnostic bits (0 unless a lab cell sets it through aoc:rp_uniform; aoc_sun_wnear/wfar/wlighting.shader,
// aoc_lamp_lighting.shader), and its w aocItemRange.w, the lamp lookup's margin for receivers on rigged models
// (patches/v1003_hshadow.lua, V1003.figure_margin).
uniform vec4 aocItemWin;
uniform vec4 aocItemRange;
uniform vec4 aocDiagSun;

void main(void)
{
  fragColor = gl_FragCoord.x < 1.0 ? aocItemWin : vec4(aocItemRange.xy, aocDiagSun.x, aocItemRange.w);
}
