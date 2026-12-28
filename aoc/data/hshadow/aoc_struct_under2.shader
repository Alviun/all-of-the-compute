[[FX]]

sampler2D fowColor = sampler_state
{
  Filter = None;
  Address = Clamp;
};

sampler2D structBot = sampler_state
{
  Filter = None;
  Address = Clamp;
};

[[VS]]
#version 130
// GLSL 1.30 (OpenGL 3.0, for texelFetch below) and no #include: a game without ACE compiles this file too when it
// loads the material (c350), although only AOC shadows, which need ACE, ever draw it. ACE's vertCommon.glsl is GLSL
// 4.10, so its calcWorldPos and calcWorldVec are written out here.
uniform mat4 worldMat;
uniform float modelScale;

#ifdef DRAW_SKINNED
in float boneIndex;
uniform mat4 bones[50];
#endif

#ifdef DRAW_WITH_INSTANCING
in mat4 transform;
#endif

// AOC shadows (V-1003, hshadow), AocStructBot2: as AocStructBot (aoc_struct_under.shader, described below), one
// underside further up: the lowest building face looking down that lies above the first one. Where a floor floats
// over lower ground or a cellar and a roof floats over the floor, the first underside is the floor's and this one
// the roof's: the near sun walk then knows the air between the two (a veranda on posts took no light under its roof,
// the column read solid from the floor's underside to the roof's top). A wall standing on the floor has its own
// lowest face at the floor's top, so this map holds that height there and the walk finds no gap.
// AocStructBot: per texel of the near sun map's grid, the lowest building face that
// looks DOWN and lies more than 0.9 above the terrain under it: the underside of what floats in that column (an eave,
// a jetty, a roof on posts, a lintel over a door or a window). The bottom of a wall, a stone or a post on the ground
// is left out, so a stone under a roof no longer makes its whole column count as standing on the ground (c282: such
// a column was taken as solid up to the roof). With aoc_struct_low.shader (the top of what stands on the ground) the
// near sun walk knows a column as: solid up to that top, air, then the floating part from this underside.
// Depth = the height itself (as aoc_item_both.shader): the lowest such face stays.
uniform vec4 aocItemWin;
uniform vec4 aocItemRange;

in vec3 vertPos;
in vec3 normal;

out vec3 wpos;
out float ny;

void main(void)
{
   // vertCommon.glsl's calcWorldPos and calcWorldVec, written out
#ifdef DRAW_WITH_INSTANCING
   mat4 tr = transform;
#else
   mat4 tr = worldMat;
#endif
#ifdef DRAW_SKINNED
   int idx = int(boneIndex);
   tr = tr * bones[idx];
#endif
   vec4 pos = tr * vec4(vertPos * modelScale, 1.0);
   vec2 uv = (pos.xz - aocItemWin.xy) * aocItemWin.z;
   float h = clamp((pos.y - aocItemRange.x) * aocItemRange.y, 0.0, 1.0);
   wpos = pos.xyz;
   ny = (tr * vec4(normal, 0.0)).y;
   gl_Position = vec4(uv * 2.0 - 1.0, h * 2.0 - 1.0, 1.0);
}

[[FS]]
#version 130
out vec4 fragColor;

uniform sampler2D fowColor;   // the fog-of-war map's colour: blue = the terrain's top / 255 (aoc_height_terrain.shader)
uniform sampler2D structBot;  // AocStructBot's depth: the first underside as a height in the item range
uniform vec4 aocItemRange;
uniform mat4 fowViewMat;

in vec3 wpos;
in float ny;

void main(void)
{
   vec2 uv = (fowViewMat * vec4(wpos.x, 0.0, wpos.z, 1.0)).xy;
   ivec2 sz = textureSize(fowColor, 0);
   float gt = floor(texelFetch(fowColor, clamp(ivec2(uv * vec2(sz)), ivec2(0), sz - 1), 0).b * 255.0 + 0.5);
   // no terrain known under it: nothing floats (the column stays solid)
   if (ny > -0.5 || gt < 0.5 || wpos.y <= gt + 0.9) {
      discard;
   }
   // only what lies above the first underside (this target's texels are that map's)
   float first = texelFetch(structBot, ivec2(gl_FragCoord.xy), 0).r;
   if (first >= 0.99999 || (wpos.y - aocItemRange.x) * aocItemRange.y <= first + 0.05 * aocItemRange.y) {
      discard;
   }
   fragColor = vec4(0.0);
}
