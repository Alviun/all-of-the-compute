[[FX]]

float4 alpha = { 0, 0, 0, 0.5 };

[[VS]]
// No #version line (GLSL 1.10) and no #include, like aoc_water_lighting.shader: the file compiles the same with ACE
// and without it and does not follow ACE's shared files. vertCommon.glsl's calcWorldPos and calcWorldVec are written
// out. Otherwise this stage is the game's shaders/transparent_color.shader.
uniform mat4 viewProjMat;
uniform mat4 worldMat;
uniform float modelScale;
uniform vec4 alpha;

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
   outColor = vec4(color.rgb, alpha.a);
   tsbNormal = (tr * vec4(normal, 0.0)).xyz;
   gl_Position = viewProjMat * (tr * vec4(vertPos * modelScale, 1.0));
}

[[FS]]

// V-1113: the colour pass of ACE's honey (context BLUEPRINTS_COLOR_PASS of aoc_honey.material.json). The pass is a
// plain DrawGeometry in the Translucent stage, outside every light loop, so the engine sets no light uniform for it;
// the game's shader (shaders/transparent_color.shader) shades with a fixed pretend light only, and the honey is as
// bright at midnight as at noon. aocHoneyLight is an engine global (patches/v1113_honeylight.lua, after every sky
// update): rgb = colour plus ambient colour summed over the active sky lights, w = 1. With w above 0.5 the honey is
// multiplied by that light, capped at 1 per channel: unchanged in full daylight, dimmer and tinted as the sky light
// falls. No shadow and no lamp reaches this pass. Unset (the switch off, AOC's Lua not running, no readable sky
// light) the uniform is zero and the result is the game's own formula, term for term.
uniform float global_desaturate_multiplier;
uniform vec4 aocHoneyLight;

varying vec4 outColor;
varying vec3 tsbNormal;

const vec3 pretendLightDir = vec3(-0.3, -0.5, 0.8);

void main(void)
{
   // the game's depth cue: a pretend light at a fixed orientation
   float atten = min(abs(dot(tsbNormal, pretendLightDir)) + 0.3, 1.0);
   vec3 level = vec3(1.0);
   if (aocHoneyLight.w > 0.5) {
      level = min(aocHoneyLight.rgb, vec3(1.0));
   }
   vec3 lit = outColor.rgb * atten * level;
   // utilityLib/desaturate.glsl's globalDesaturateRGBA, written out
   vec3 gray = vec3(dot(vec3(0.2126, 0.7152, 0.0722), lit));
   gl_FragColor = vec4(mix(lit, gray, global_desaturate_multiplier), outColor.a);
}
