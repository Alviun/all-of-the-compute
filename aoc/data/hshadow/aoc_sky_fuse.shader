[[FX]]

sampler2D cloudMap = sampler_state
{
  Texture = "textures/environment/cloudmap.png";
  Address = Wrap;
  Filter = Pixely;
};

sampler2D fowRT = sampler_state
{
  Filter = None;
  Address = Clamp;
};

sampler2D depths = sampler_state
{
  Filter = None;
  Address = Clamp;
};

sampler2D atmosphere = sampler_state
{
  Address = Clamp;
  Filter = None;
};

sampler2D skySampler = sampler_state
{
  Address = Clamp;
  Filter = Trilinear;
};

[[VS]]
#version 410

uniform mat4 projMat;
in vec3 vertPos;
out vec2 texCoords;

void main(void)
{
  texCoords = vertPos.xy;
  gl_Position = projMat * vec4(vertPos, 1.0);
}

[[FS]]
#version 410
out vec4 fragColor;

// AOC V-232: FowAndClouds (Mult), ApplyHeightFog (Blend), ApplyScattering (Add) and AocFogQuad (Blend) in one Blend pass.
// Each is linear in what is on the screen, so together they are dst * A + B; A is one number because the cloud texture is
// grey, and the fixed blend src.rgb * src.a + dst * (1 - src.a) gives that with src.a = 1 - A and src.rgb = B / src.a.
// The formulas are ACE's deferred_fowclouds.shader and fullscreen_quad_height_fog.shader and AOC's aoc_fog_quad.shader;
// tools/tests/v232_skyfuse.test.lua holds their text, so a new ACE version that changes them stops the build.
#include "shaders/utilityLib/fragLighting.glsl"
#include "shaders/utilityLib/camera_transforms.glsl"

uniform sampler2D cloudMap;
uniform sampler2D fowRT;
uniform sampler2D depths;
uniform sampler2D atmosphere;
uniform sampler2D skySampler;
uniform float currentTime;
uniform mat4 camProjMat;
uniform mat4 camViewMatInv;
uniform mat4 fowViewMat;
uniform vec4 frameBufSize;
uniform float farPlane;
uniform vec4 heightFogParams;
uniform vec4 heightFogColorMult;
uniform vec4 celestialLightColor;
uniform vec3 camViewerPos;
uniform float global_desaturate_multiplier;
uniform float cloud_speed = 1;
uniform float cloud_opacity = 1;

in vec2 texCoords;

void main(void)
{
  float vsDepth = texture(depths, texCoords).r;
  vec4 atm = texture(atmosphere, texCoords);
  vec3 pos = toWorldSpace(camProjMat, camViewMatInv, texCoords, vsDepth);

  // the clouds and the fog of war: a factor
  vec4 projFowPos = fowViewMat * vec4(pos, 1.0);
  float cloudSpeed = currentTime * 0.0125 * cloud_speed;
  vec2 fragCoord = pos.xz * 0.3;
  float cloud = texture(cloudMap, fragCoord.yx / 192.0 + (cloudSpeed / 10.0)).r;
  cloud = mix(1.0, cloud, cloud_opacity);
  float m = max(global_desaturate_multiplier, cloud) * texture(fowRT, projFowPos.xy + 0.0001).a;

  // the height fog: a blend
  float fFar = clamp(length(pos - camViewerPos) * heightFogParams.w, 0.0, 1.0);
  fFar = smoothstep(0.0, 1.0, fFar);
  vec4 hf = (celestialLightColor * heightFogColorMult) * (atm.a * fFar);

  // the distance fog: a blend towards the sky (0 where nothing was drawn)
  float g = clamp(vsDepth * vsDepth / (farPlane * farPlane) * 2.0 - 1.0, 0.0, 1.0);
  vec3 skyCol = texture(skySampler, gl_FragCoord.xy * frameBufSize.zw).rgb;

  float A = m * (1.0 - hf.a) * (1.0 - g);
  vec3 B = (hf.rgb * hf.a + atm.rgb) * (1.0 - g) + skyCol * g;
  float a = max(1.0 - A, 0.0001);
  fragColor = vec4(B / a, a);
}
