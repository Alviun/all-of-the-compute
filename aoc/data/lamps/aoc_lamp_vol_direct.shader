[[FX]]

sampler2D normals = sampler_state
{
  Filter = None;
  Address = Clamp;
};
sampler2D depths = sampler_state
{
  Filter = None;
  Address = Clamp;
};

sampler2D albedo = sampler_state
{
  Filter = None;
  Address = Clamp;
};

[[VS]]
// V-1310, the lamp rebuild's phase 2: the lights of the lamps the server runs without their engine light, drawn by the
// light stages (Light, AocLight, AocLightN) as light volumes (patches/v1309_lampparts_client.lua), each an icosphere
// around its lamp, as the engine draws its own: lamps the camera stands outside of depth tested with back faces culled
// (aoc_lamp_vol.material.json, add.state), those it stands inside of without depth test with front faces culled
// (aoc_lamp_vol_in.material.json, add_nocull.state). Per vertex: vertPos the light's world position, normal the
// icosphere vertex at 1.08 times the outer radius, color the light's colour / 4 and its inner radius / outer radius. The light itself is the game's shadowless omni light (deferred_no_shadow_omni_lighting.shader,
// fragLighting.glsl calcPhongOmniLight, the same in the game and in ACE) with the animated light's constant values
// (uniform lightRadii = (inner, outer, 1 / (outer - inner)), stonehearthd 0x128E470). GLSL 1.10, no includes.
uniform mat4 viewProjMat;
attribute vec3 vertPos;
attribute vec3 normal;
attribute vec4 color;
varying vec4 tCoords;
varying vec4 lampPos;
varying vec4 lampCol;

void main(void)
{
   float r2 = length(normal) / 1.08;   // the icosphere's vertices stand at 1.08 times the outer radius
   lampPos = vec4(vertPos, r2);
   lampCol = vec4(color.rgb * 4.0, color.a * r2);
   vec4 clipPos = viewProjMat * vec4(vertPos + normal, 1.0);
   tCoords = clipPos;
   gl_Position = clipPos;
}

[[FS]]
// V-1726: made from aoc_lamp_vol.shader by forslag/v1726_direct.py's edits (its --check compares them): the light is
// multiplied by the surface colour and written into the finished picture here, not summed first.
uniform sampler2D albedo;
uniform mat4 camProjMat;
uniform mat4 camViewMatInv;
uniform vec3 camViewerPos;
uniform sampler2D normals;
uniform sampler2D depths;
varying vec4 tCoords;
varying vec4 lampPos;
varying vec4 lampCol;

// camera_transforms.glsl
vec3 toCameraSpace(mat4 cProjMat, vec2 fragCoord, float depth)
{
   vec4 projInfo = vec4(-2.0 / cProjMat[0][0], -2.0 / cProjMat[1][1],
                        (1.0 - cProjMat[0][2]) / cProjMat[0][0], (1.0 + cProjMat[1][2]) / cProjMat[1][1]);
   return vec3((fragCoord.xy * projInfo.xy + projInfo.zw) * depth, depth);
}

vec3 toWorldSpace(mat4 cProjMat, mat4 cRotInv, vec2 fragCoord, float linearDepth)
{
   vec3 viewPos = toCameraSpace(cProjMat, fragCoord, linearDepth);
   return -(cRotInv * vec4(viewPos, -1.0)).xyz;
}

void main(void)
{
   vec2 texCoords = (tCoords.xy / tCoords.w * 0.5) + vec2(0.5);
   // the depth first: a pixel beyond the light's reach (most of the cube's outline) stops before the normal is read
   vec4 depthAttribs = texture2D(depths, texCoords);
   vec3 pos = toWorldSpace(camProjMat, camViewMatInv, texCoords, depthAttribs.r);
   vec3 lightDir = lampPos.xyz - pos;
   float lightLen = length(lightDir);
   float r2 = lampPos.w;
   if (lightLen >= r2) {
      discard;
   }
   vec4 n = texture2D(normals, texCoords);
   if (n.w == 0.0) {
      discard;
   }
   // fragLighting.glsl _calcOmniAttenuation and calcPhongOmniLight (HARDNESS 0.8)
   float r1 = lampCol.a;
   float falloff = clamp(lightLen - r1, 0.0, r2 - r1) / max(r2 - r1, 0.0001);
   float atten = max(1.0 - smoothstep(0.0, 1.0, falloff), 0.0);
   lightDir /= max(lightLen, 0.0001);
   float NdotL = max(dot(n.xyz, lightDir), 0.0);
   NdotL = NdotL * 0.8 + 1.0 - 0.8;
   atten *= NdotL;
   vec3 view = normalize(pos - camViewerPos);
   vec3 halfVec = normalize(lightDir - view);
   float specAngle = max(dot(halfVec, n.xyz), 0.0);
   float specExp = exp2(10.0 * depthAttribs.a);
   float specular = pow(specAngle, specExp) * depthAttribs.b * (specExp * 0.125 + 0.25);
   gl_FragColor = vec4(texture2D(albedo, texCoords).rgb * (lampCol.rgb * atten) + vec3(atten * specular), 0.0);
}
