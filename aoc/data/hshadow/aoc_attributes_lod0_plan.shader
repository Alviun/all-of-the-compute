[[FX]]
float4 gridlineColor = { 0.0, 0.0, 0.0, 0.0 };

float4 glossy = { 0.0, 0.0, 0.0, 0.0 };

// Samplers
sampler2D fow = sampler_state
{
   Address = Clamp;
   Filter = Pixely;
};

sampler3D gridMap = sampler_state
{
   Texture = "textures/common/gridMap.dds";
   Filter = Trilinear;
};

[[VS]]
// AOC V-1744 (context AOC_BUILDING_LOD0): aoc_attributes_lod0.shader without aocDim, for the plan pieces of build mode.
// AOC V-1256 (context AOC_ATTRIBUTES_LOD0, stage AocAttributesLod0): the G-buffer drawn once at LOD 0. This is ACE's
// shaders/voxel/deferred_attributes.shader (ACE 0.9.6.21b) without its lodLevels gate. Every install compiles the
// context shaders of the materials it loads, with ACE or without, so nothing is included: the functions the stage
// uses from ACE's vertCommon.glsl, desaturate.glsl, atmosphere.glsl and color_transforms.glsl are written out, in the
// game's own dialect (no #version line: GLSL 1.10, like aoc_item_both.shader). In GLSL 1.30, which this file was
// written in for 0.97.5, gl_FragData is deprecated: NVIDIA's compiler warns (C7533) and the engine shows a shader
// warning to the player as an error. Only a game with ACE draws it (patches/v1256_lod0.lua).

uniform mat4 viewProjMat;
uniform mat4 viewMat;
uniform mat4 worldMat;
uniform float modelScale;
uniform float global_desaturate_multiplier;

// Atmosphere uniforms
uniform vec4 celestialLightPos;
uniform vec4 heightFogParams;
uniform vec4 heightFogParams2;
uniform vec4 scatteringParams;
uniform vec3 camViewerPos;

#ifdef DRAW_SKINNED
attribute float boneIndex;
uniform mat4 bones[50];
#endif

#ifdef DRAW_WITH_INSTANCING
attribute mat4 transform;
#endif

attribute vec3 vertPos;
attribute vec3 normal;
attribute vec3 color;

varying float vsDepth;
varying vec3 albedo;
varying vec3 tsbNormal;
varying vec3 worldPosition;
varying float worldScale;
varying vec3 gridLineCoords;
varying float isAnimated;

// Atmosphere out
varying vec3 scatteringOutColor;
varying vec3 scatteringOutAttenuation;
varying float fogOut;

// vertCommon.glsl
mat4 objectMat()
{
#ifdef DRAW_WITH_INSTANCING
   mat4 tr = transform;
#else
   mat4 tr = worldMat;
#endif
#ifdef DRAW_SKINNED
   // the int cast is kept out of the array lookup, as in ACE's file (a driver made a pure virtual call otherwise)
   int idx = int(boneIndex);
   return tr * bones[idx];
#else
   return tr;
#endif
}

vec4 calcWorldPos( const vec4 pos )
{
   return objectMat() * vec4(pos.xyz * modelScale, 1.0);
}

vec4 calcViewPos( const vec4 worldPos )
{
   return viewMat * worldPos;
}

vec3 calcWorldVec( const vec3 vec )
{
   return (objectMat() * vec4(vec, 0.0)).xyz;
}

float checkIsAnimated()
{
#ifdef DRAW_SKINNED
   if (boneIndex > 0.0) {
      return 1.0;
   }
#endif
   return 0.0;
}

// desaturate.glsl
vec3 globalDesaturate(vec3 c)
{
   vec3 gray = vec3(dot(vec3(0.2126, 0.7152, 0.0722), c));
   return vec3(mix(c, gray, global_desaturate_multiplier));
}

// color_transforms.glsl
vec3 toHSV(vec3 c)
{
    vec4 K = vec4(0.0, -1.0 / 3.0, 2.0 / 3.0, -1.0);
    vec4 p = mix(vec4(c.bg, K.wz), vec4(c.gb, K.xy), step(c.b, c.g));
    vec4 q = mix(vec4(p.xyw, c.r), vec4(c.r, p.yzx), step(p.x, c.r));

    float d = q.x - min(q.w, q.y);
    float e = 1.0e-10;
    return vec3(abs(q.z + (q.w - q.y) / (6.0 * d + e)), d / (q.x + e), q.x);
}

vec3 toRGB(vec3 c)
{
    vec4 K = vec4(1.0, 2.0 / 3.0, 1.0 / 3.0, 3.0);
    vec3 p = abs(fract(c.xxx + K.xyz) * 6.0 - K.www);
    return c.z * mix(K.xxx, clamp(p - K.xxx, 0.0, 1.0), c.y);
}

// atmosphere.glsl
const int nSamples = 10;
const float fSamples = 10.0;
const float fScaleDepth = 0.25;
const float worldRadius = 6000.0;

float scale(float fCos)
{
   float x = 1.0 - fCos;
   return fScaleDepth * exp(-0.00287 + x*(0.459 + x*(3.83 + x*(-6.80 + x*5.25))));
}

void scattering(vec4 pos, vec4 vsPos, vec4 lightPos, vec3 camPos, vec4 params, out vec3 col0, out vec3 col1)
{
   vec3 bsoffset = vec3(0, worldRadius, 0);
   vec3 wavelength = vec3(0.650, 0.570, 0.475);
   vec3 v3InvWavelength = 1.0 / pow(wavelength, vec3(4.0));
   vec3 v3CameraPos = camPos + bsoffset;
   vec3 v3LightPos = lightPos.xyz;

   float fCameraHeight = v3CameraPos.y;
   float fOuterRadius = worldRadius + 500.0;
   float fInnerRadius = worldRadius;
   float ESun = params.w; // Sun brightness.
   float Kr = 0.00045; // Rayleigh Scattering constant.
   float Km = 0.0001; // Mie Scattering constant.
   float fKrESun = Kr * ESun;
   float fKmESun = Km * ESun;
   float fKr4PI = Kr * 4.0 * 3.14159;
   float fKm4PI = Km * 4.0 * 3.14159;
   float fScale = 1.0 / (fOuterRadius - fInnerRadius);
   float fScaleOverScaleDepth = fScale / fScaleDepth;

   // Get the ray from the camera to the vertex, and its length (which is the far point of the ray passing through the atmosphere)
   vec3 v3Pos = pos.xyz + bsoffset;
   vec3 v3Ray = v3Pos - v3CameraPos;
   float fFar = length(v3Ray);
   v3Ray /= fFar;

   // Calculate the ray's starting position, then calculate its scattering offset
   vec3 v3Start = v3CameraPos;
   float fDepth = exp((fInnerRadius - fCameraHeight) / fScaleDepth);
   float fCameraAngle = dot(-v3Ray, v3Pos) / length(v3Pos);
   float fLightAngle = dot(v3LightPos, v3Pos) / length(v3Pos);
   float fCameraScale = scale(fCameraAngle);
   float fLightScale = scale(fLightAngle);
   float fCameraOffset = fDepth*fCameraScale;
   float fTemp = (fLightScale + fCameraScale);

   // Initialize the scattering loop variables
   float fSampleLength = fFar / fSamples;
   float fScaledLength = fSampleLength * fScale;
   vec3 v3SampleRay = v3Ray * fSampleLength;
   vec3 v3SamplePoint = v3Start + v3SampleRay * 0.5;

   // Now loop through the sample rays
   vec3 v3FrontColor = vec3(0.0);
   vec3 v3Attenuate = vec3(0.0);
   for(int i=0; i<nSamples; i++) {
      float fHeight = v3SamplePoint.y;
      float fSampleDepth = exp(fScaleOverScaleDepth * (fInnerRadius - fHeight));
      float fScatter = fSampleDepth*fTemp - fCameraOffset;
      v3Attenuate = exp(-fScatter * (v3InvWavelength * fKr4PI + fKm4PI));
      v3FrontColor += v3Attenuate * (fSampleDepth * fScaledLength);
      v3SamplePoint += v3SampleRay;
   }

   col0 = (v3FrontColor) * (v3InvWavelength * fKrESun + fKmESun);

   // Transform output
   float hueShiftAmount = params.x;
   float saturationFactor = params.y;
   float valueFactor = params.z;

   col0 = toHSV(col0);
   col0.x = mod(col0.x + hueShiftAmount, 1.0);
   col0.y *= saturationFactor;
   col0.z *= valueFactor;
   col0 = toRGB(col0);

   // Calculate the attenuation factor for the ground
   col1 = v3Attenuate;
}

float heightFog(vec4 pos, vec4 params, vec4 params2)
{
   float fogHeight = params.x;
   float fogThicknessFactor = params.y;
   float normalizedHeight = smoothstep(fogHeight - 20.0, fogHeight, pos.y);
   float heightFactor = 1.0 - normalizedHeight;
   return clamp(heightFactor * fogThicknessFactor, 0.0, 1.0);
}

void main( void )
{
  vec4 pos = calcWorldPos(vec4(vertPos, 1.0));
  vec4 vsPos = calcViewPos(pos);

  scattering(pos, vsPos, celestialLightPos, camViewerPos, scatteringParams, scatteringOutColor, scatteringOutAttenuation);
  fogOut = heightFog(pos, heightFogParams, heightFogParams2);

  gridLineCoords = pos.xyz + vec3(0.5, 0, 0.5);
  vsDepth = -vsPos.z;
  albedo = globalDesaturate(color);
  tsbNormal = calcWorldVec(normal);
  worldPosition = pos.xyz;
  worldScale = modelScale;
  isAnimated = checkIsAnimated();
  gl_Position = viewProjMat * pos;
}


[[FS]]
// ACE's fragment stage with fragWeather.glsl's colorizeByWeather written out and without the lodLevels gate: the
// stage draws every object once at LOD 0, so every pixel takes its albedo here.

uniform sampler2D fow;
uniform sampler3D gridMap;
uniform vec4 gridlineColor;
uniform vec4 glossy;
uniform float gridActive;
uniform float snow_amount;
uniform mat4 fowViewMat;

varying float vsDepth;
varying vec3 albedo;
varying vec3 tsbNormal;
varying vec3 worldPosition;
varying float worldScale;
varying vec3 gridLineCoords;
varying float isAnimated;

// Atmosphere in
varying vec3 scatteringOutColor;
varying vec3 scatteringOutAttenuation;
varying float fogOut;

// fragWeather.glsl: adds snow
vec3 colorizeByWeather(const vec3 c, const vec3 worldPos, const vec3 n, float animated) {
   if (animated < 0.5 && snow_amount > 0.0) {
      vec4 projFowPos = fowViewMat * vec4(worldPos, 1.0);
      float maxHeight = texture2D(fow, projFowPos.xy).g * 256.0;
      float height = worldPos.y;

      if (abs(height - maxHeight) < 2.0) {
         return mix(c, vec3(1.0, 1.0, 1.0), n.y * snow_amount);
      }
   }

   return c;
}

void main(void)
{
  gl_FragData[0] = vec4(vsDepth, worldScale, glossy.z, glossy.a);
  gl_FragData[1] = vec4(normalize(tsbNormal), 1.0);

  vec3 shaded = colorizeByWeather(albedo, worldPosition, normalize(tsbNormal), isAnimated);

  // gridActive is the global opacity of gridlines for all nodes; gridlineColor is the per-material color of the
  // gridline to use. Only drawn if both are > 0.0.
  float gridline = mix(1.0, texture3D(gridMap, gridLineCoords).a, gridActive);
  shaded = mix(gridlineColor.rgb, shaded, mix(1.0, gridline, gridlineColor.a));

  gl_FragData[2] = vec4(shaded, 1.0);

  // Atmosphere
  gl_FragData[3] = vec4(0.0325 * scatteringOutAttenuation + scatteringOutColor, fogOut);
}
