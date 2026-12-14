[[FX]]

sampler2D itemParams = sampler_state
{
  Filter = None;
  Address = Clamp;
};

[[VS]]
#version 410

// AOC shadows (V-1003, hshadow), lamps: run by the AocLamps stage's light loop for every light on screen that casts
// shadows in the stock game (its lighting context OMNI_LIGHTING: fires, braziers, oil pots; a light without shadows
// has OMNI_LIGHTING_NO_SHADOW and runs aoc_lamp_skip.shader instead, so lanterns take no slot, as they cast no shadow
// in the stock game). Instead of the light's volume on screen it draws that volume shrunk onto
// the texel of AocLampFound for the block the light stands in (256 x 256 blocks around the item window's centre), and
// writes the light's exact position there, so the lamp passes need no list from the game. The volume is a closed mesh
// around the light (a unit sphere scaled by worldMat), so its outline seen along z covers its centre and, drawn
// without culling at under half a texel, covers that one texel's centre and no other.

uniform mat4 worldMat;
uniform vec4 lightPos;
uniform vec4 lightRadii;
uniform sampler2D itemParams;
in vec3 vertPos;
flat out vec4 found;

const float GRID_N = 256.0;

void main(void)
{
  vec4 win = texelFetch(itemParams, ivec2(0, 0), 0);
  if (win.z <= 0.0) {
    gl_Position = vec4(-10.0, -10.0, 0.0, 1.0);
    found = vec4(0.0);
    return;
  }
  vec2 corner = floor(win.xy + 0.5 / win.z) - 0.5 * GRID_N;
  vec2 cell = floor(lightPos.xz) - corner;
  vec2 c = (cell + 0.5) / GRID_N * 2.0 - 1.0;
  // the volume around the light at about unit size, however the engine splits it between the mesh and worldMat; the
  // small offset keeps the texel centre off the mesh's own vertices and edges
  vec3 rel = ((worldMat * vec4(vertPos, 1.0)).xyz - lightPos.xyz) / max(lightRadii.y, 0.01);
  gl_Position = vec4(c + (clamp(rel.xy, -1.2, 1.2) + vec2(0.013, 0.007)) * (0.35 * 2.0 / GRID_N), 0.0, 1.0);
  found = vec4(lightPos.xyz, max(lightRadii.y, 0.5));
}


[[FS]]
#version 410
out vec4 fragColor;

flat in vec4 found;

void main(void)
{
  fragColor = found;
}
