[[FX]]

[[VS]]
// No #version line (GLSL 1.10) and no #include, like the game's own shaders: every install compiles and draws this
// file (the water material's sky-light pass), with ACE and without it. vertCommon.glsl's calcWorldPos and calcWorldVec
// are written out. See aoc_height_terrain.shader.
uniform mat4 viewProjMat;
uniform mat4 worldMat;
uniform float modelScale;

#ifdef DRAW_SKINNED
attribute float boneIndex;
uniform mat4 bones[50];
#endif

#ifdef DRAW_WITH_INSTANCING
attribute mat4 transform;
#endif

attribute vec3 vertPos;
attribute vec4 color;
attribute vec3 normal;

varying vec4 outColor;
varying vec3 tsbNormal;

void main(void)
{
#ifdef DRAW_WITH_INSTANCING
   mat4 tr = transform;
#else
   mat4 tr = worldMat;
#endif
#ifdef DRAW_SKINNED
   int idx = int(boneIndex);
   tr = tr * bones[idx];
#endif
   outColor = color;
   tsbNormal = -(tr * vec4(normal, 0.0)).xyz;
   gl_Position = viewProjMat * (tr * vec4(vertPos * modelScale, 1.0));
}

[[FS]]

// V-1001: the water's sky light (context DIRECTIONAL_LIGHTING_WATER). The game runs this pass once per active sky
// light with BlendMode Replace (states/voxel/water.state), so with the sun and the moon both active (dawn and dusk)
// the water shows only the light drawn last and steps when a light switches on or off: at 05:00 the sun becomes
// active with an ambient of zero and the water goes dark at once. With aocWaterMix.x above 0.5
// (patches/v1001_watermix.lua, every sky update) each pass writes the SUM of both lights instead, so whichever pass
// is last the water is the same and follows both lights smoothly; with one light active the sum is exactly the game's
// own value. aocWaterSun and aocWaterMoon: xyz = the light's direction as the engine gives it in lightDir, w = the
// length of its ambient colour (0 while the light is off). Unset (AOC's Lua not running, the switch off, a modded
// sky) the uniforms are zero and the game's own formula below is used unchanged.
uniform vec4 lightDir;
uniform vec3 lightAmbientColor;
uniform vec4 aocWaterSun;
uniform vec4 aocWaterMoon;
uniform vec4 aocWaterMix;

varying vec4 outColor;
varying vec3 tsbNormal;

void main(void)
{
   // the game's formula: a strong ambient part so the back of a water volume does not get too dark
   float intensity = length(lightAmbientColor) * (max(dot(tsbNormal, lightDir.xyz), 0.0) * 0.5 + 0.5);
   if (aocWaterMix.x > 0.5) {
      intensity = aocWaterSun.w * (max(dot(tsbNormal, aocWaterSun.xyz), 0.0) * 0.5 + 0.5)
                + aocWaterMoon.w * (max(dot(tsbNormal, aocWaterMoon.xyz), 0.0) * 0.5 + 0.5);
   }
   gl_FragColor = vec4(outColor.rgb * intensity, 1.0);
}
