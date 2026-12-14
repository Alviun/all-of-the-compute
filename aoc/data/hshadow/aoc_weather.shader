[[FX]]

sampler2D depths = sampler_state
{
  Filter = None;
  Address = Clamp;
};

sampler2D normals = sampler_state
{
  Filter = None;
  Address = Clamp;
};

sampler2D fow = sampler_state
{
  Filter = Pixely;
  Address = Clamp;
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

// AOC weather: rain and snow drawn on the GPU in one screen pass instead of the stock camera-attached cubemitters
// (stock snow keeps about 2 000 particles alive, a blizzard 2 300, each simulated on the client's main thread every
// frame). Every pixel walks its view ray through a grid of cells around the camera; each cell holds at most one
// particle at a hashed place, falling through an endless column (its height is a phase that runs with time, so it
// passes into the cell below). The look follows the stock emitters: unlit, alpha-faded, rain a thin streak, snow a
// small flat square; hidden below the fog-of-war height (stock cubemitter_height_shadowed: under roofs and trees).
// aocWeather = (kind 0 none / 1 rain / 2 snow, density 0..1, wind x, wind z) and aocWeather2 = (fall speed, cell size,
// particle half-width, particle half-height) are engine globals set from Lua; currentTime is the engine's clock.

#include "shaders/utilityLib/camera_transforms.glsl"

uniform sampler2D depths;
uniform sampler2D normals;
uniform sampler2D fow;
uniform mat4 camProjMat;
uniform mat4 camViewMatInv;
uniform mat4 fowViewMat;
uniform float currentTime;
uniform vec4 aocWeather;
uniform vec4 aocWeather2;

in vec2 texCoords;

const float NEAR = 12.0;       // the stock emitter box (80 blocks, centred 50 ahead) starts about 10 blocks out
const float FAR = 70.0;
const int MAX_CELLS = 48;

float hash13(vec3 p)
{
  p = fract(p * 0.1031);
  p += dot(p, p.zyx + 31.32);
  return fract((p.x + p.y) * p.z);
}

vec3 hash33(vec3 p)
{
  p = fract(p * vec3(0.1031, 0.1030, 0.0973));
  p += dot(p, p.yxz + 33.33);
  return fract((p.xxy + p.yxx) * p.zyx);
}

// ray against an axis-aligned box of half extents h around c; returns the entry distance or -1
float hitBox(vec3 o, vec3 d, vec3 c, vec3 h)
{
  vec3 inv = 1.0 / d;
  vec3 t0 = (c - h - o) * inv;
  vec3 t1 = (c + h - o) * inv;
  vec3 tmin = min(t0, t1);
  vec3 tmax = max(t0, t1);
  float tn = max(max(tmin.x, tmin.y), tmin.z);
  float tf = min(min(tmax.x, tmax.y), tmax.z);
  return (tf >= max(tn, 0.0)) ? max(tn, 0.0) : -1.0;
}

void main(void)
{
  int kind = int(aocWeather.x + 0.5);
  if (kind == 0) {
    discard;
  }
  float density = aocWeather.y;
  vec2 wind = aocWeather.zw;
  float speed = aocWeather2.x;
  float cell = aocWeather2.y;
  vec3 ext = vec3(aocWeather2.z, aocWeather2.w, aocWeather2.z);

  vec3 camPos = camViewMatInv[3].xyz;
  vec3 farPt = toWorldSpace(camProjMat, camViewMatInv, texCoords, 1.0);
  vec3 dir = normalize(farPt - camPos);
  float maxT = FAR;
  if (texture(normals, texCoords).w != 0.0) {
    vec3 scene = toWorldSpace(camProjMat, camViewMatInv, texCoords, texture(depths, texCoords).r);
    maxT = min(maxT, length(scene - camPos));
  }
  if (maxT <= NEAR) {
    discard;
  }

  // the grid drifts with the wind: walk it in a frame that moves with the air
  vec3 drift = vec3(wind.x, 0.0, wind.y) * currentTime;
  vec3 o = camPos - drift + dir * NEAR;
  vec3 ci = floor(o / cell);
  vec3 stepDir = sign(dir);
  vec3 tDelta = abs(cell / dir);
  vec3 nextB = (ci + max(stepDir, 0.0)) * cell;
  vec3 tMax = (nextB - o) / dir;
  float t = 0.0;
  float span = maxT - NEAR;

  vec3 acc = vec3(0.0);
  float accA = 0.0;
  for (int i = 0; i < MAX_CELLS; i++) {
    if (t > span || accA > 0.95) {
      break;
    }
    vec3 r = hash33(vec3(ci.x, 0.0, ci.z) + 17.0);
    if (hash13(ci) < density) {
      // the column's particles: one per cell height, moving down with time
      float phase = fract(r.y - currentTime * speed / cell);
      vec3 c = vec3((ci.x + 0.15 + 0.7 * r.x) * cell, (ci.y + phase) * cell, (ci.z + 0.15 + 0.7 * r.z) * cell);
      float th = hitBox(o, dir, c, ext);
      if (th >= 0.0 && th <= span) {
        vec3 world = c + drift;
        vec2 fuv = (fowViewMat * vec4(world, 1.0)).xy;
        float sheltered = texture(fow, fuv).g * 256.0;
        if (world.y > sheltered) {
          float along = th + NEAR;
          float fade = smoothstep(NEAR, NEAR + 6.0, along) * (1.0 - smoothstep(FAR - 15.0, FAR, along));
          vec3 col = kind == 1 ? vec3(0.55, 0.60, 0.73) : vec3(0.90, 0.94, 0.97);
          float a = (kind == 1 ? 0.7 : 0.9) * fade;
          acc += (1.0 - accA) * a * col;
          accA += (1.0 - accA) * a;
        }
      }
    }
    // next cell (Amanatides-Woo)
    if (tMax.x < tMax.y && tMax.x < tMax.z) {
      t = tMax.x; tMax.x += tDelta.x; ci.x += stepDir.x;
    } else if (tMax.y < tMax.z) {
      t = tMax.y; tMax.y += tDelta.y; ci.y += stepDir.y;
    } else {
      t = tMax.z; tMax.z += tDelta.z; ci.z += stepDir.z;
    }
  }
  if (accA <= 0.0) {
    discard;
  }
  // the stage blends with SRC_ALPHA, ONE_MINUS_SRC_ALPHA (aoc_weather.state): hand over the straight colour
  fragColor = vec4(acc / accA, accA);
}
