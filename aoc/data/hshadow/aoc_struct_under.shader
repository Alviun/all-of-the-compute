[[FX]]
float4 aocTerrainGap = { 0.0, 0.0, 0.0, 0.0 };

sampler2D fowColor = sampler_state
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

// AOC shadows (V-1003, hshadow), AocStructBot: per texel of the near sun map's grid, the lowest building face that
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
uniform mat4 fowViewMat;
uniform vec4 aocItemWin;
uniform vec4 aocItemRange;
uniform vec4 aocTerrainGap; // per-material flag: terrain 1, buildings 0

in vec3 wpos;
in float ny;

void main(void)
{
   if (aocTerrainGap.x > 0.5) {
      // In the 1024 near map each block spans 2..16 texels. The sun walk reads
      // the centre. Use the preceding texel in the SAME block for its floor.
      // Z less retains the lowest real face of each kind. No new target.
      vec2 c = floor(wpos.xz + 0.5);
      vec2 mid = floor((c - aocItemWin.xy) * (1024.0 * aocItemWin.z));
      vec2 at = floor(gl_FragCoord.xy) - mid;
      if (at.y != 0.0 || !((ny < -0.5 && at.x == 0.0) ||
                             (ny >  0.5 && at.x == -1.0))) discard;
      if (aocItemWin.z < 1.0 / 512.0 || wpos.y <= max(0.0,aocItemRange.x)) discard;
      // Do not change a solid terrain column or a building on top of it.
      vec2 uv = (fowViewMat * vec4(c.x, 0.0, c.y, 1.0)).xy;
      if (any(lessThanEqual(uv,vec2(0.0))) || any(greaterThanEqual(uv,vec2(1.0)))) discard;
      ivec2 sz = textureSize(fowColor, 0);
      float gt = floor(texelFetch(fowColor, ivec2(uv * vec2(sz)), 0).b * 255.0 + 0.5);
      if (wpos.y >= gt - 0.5) discard;
      fragColor = vec4(0.0);
      return;
   }
   vec2 uv = (fowViewMat * vec4(wpos.x, 0.0, wpos.z, 1.0)).xy;
   ivec2 sz = textureSize(fowColor, 0);
   float gt = floor(texelFetch(fowColor, clamp(ivec2(uv * vec2(sz)), ivec2(0), sz - 1), 0).b * 255.0 + 0.5);
   // no terrain known under it: nothing floats (the column stays solid)
   if (ny > -0.5 || gt < 0.5 || wpos.y <= gt + 0.9) {
      discard;
   }
   fragColor = vec4(0.0);
}
