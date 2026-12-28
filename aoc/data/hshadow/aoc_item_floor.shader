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

// V-1260, the item-shadow mode "No light underneath" (stage AocItemHeightTop): instead of drawing the item map's
// bottom layer, the whole right half of AocItemBoth is set to depth 0, the lowest height of the window, before the
// models are drawn (no face looking down passes the LESS test there after that). The sun's near
// walk (aoc_sun_wnear.shader) reads a bottom of exactly 0 as standing on the ground, so every item, figure and tree is
// solid from the ground to its top. All and Nearby only draw the bottom layer and never write a 0 there.
void main(void)
{
  if (gl_FragCoord.x < 2048.0) discard;   // the top layer's half
  fragColor = vec4(0.0);
  gl_FragDepth = 0.0;
}
