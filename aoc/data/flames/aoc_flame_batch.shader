[[FX]]

[[VS]]
// Lamp-flame lab (research, 2026-11-24): ACE's lamp sparkles (stonehearth_ace lamp_sparkles.cubemitter.json) for many
// lamps in one mesh. Each particle is a cube of eight vertices: vertPos is its emitter's world position, normal is the
// cube corner (+-0.5 per axis) and color carries four random bytes. The particle's age comes from currentTime (seconds)
// and its seeds, so the mesh never changes while the lamps stay lit; a new random path is drawn every lifetime. The
// curves are the file's: lifetime 5-10 s, speed 0.2-0.4 falling about as exp(-5a), up-acceleration to 0.2, cone 40-70
// degrees, scale 0.01-0.03 with a 10 % wobble, colour (1, 0.87, 0.48) with the file's alpha curve. GLSL 1.10, no
// includes, like aoc_honey.shader.
uniform mat4 viewProjMat;
uniform mat4 worldMat;
uniform float currentTime;

#ifdef DRAW_WITH_INSTANCING
attribute mat4 transform;
#endif

attribute vec3 vertPos;
attribute vec4 color;
attribute vec3 normal;

varying vec4 outColor;

float hash(float x)
{
   return fract(sin(x * 12.9898 + 78.233) * 43758.5453);
}

// over_lifetime_a: (0,0) (0.22,0.34) (0.5,0.5) (0.819,0.358) (1,0)
float alphaCurve(float a)
{
   if (a < 0.22) return mix(0.0, 0.34, a / 0.22);
   if (a < 0.5) return mix(0.34, 0.5, (a - 0.22) / 0.28);
   if (a < 0.819) return mix(0.5, 0.358, (a - 0.5) / 0.319);
   return mix(0.358, 0.0, (a - 0.819) / 0.181);
}

void main(void)
{
#ifdef DRAW_WITH_INSTANCING
   mat4 tr = transform;
#else
   mat4 tr = worldMat;
#endif
   vec4 s = color;
   float life = mix(5.0, 10.0, s.g);
   float t = currentTime + s.r * 10.0;
   float cycle = floor(t / life);
   float a = fract(t / life);
   float k = s.b * 97.0 + cycle * 13.0;
   // a new path every lifetime: origin in the emitter's box, a direction in the 40-70 degree cone around up
   vec3 origin = vec3(hash(k + 1.0) - 0.5, (hash(k + 2.0) - 0.5) * 0.4, hash(k + 3.0) - 0.5) * vec3(1.3, 1.0, 1.3);
   float cone = radians(mix(40.0, 70.0, hash(k + 4.0)));
   float az = hash(k + 5.0) * 6.2831853;
   vec3 dir = vec3(sin(cone) * cos(az), cos(cone), sin(cone) * sin(az));
   float speed = mix(0.2, 0.4, hash(k + 6.0));
   float dist = speed * life * (1.0 - exp(-5.0 * a)) / 5.0;
   float rise = life * life * 0.2 * pow(a, 6.0) / 30.0;
   float wobble = 1.0 + 0.1 * abs(sin(a * 31.4159));
   float scale = mix(0.01, 0.03, hash(k + 7.0)) * wobble;
   vec3 p = vertPos + origin + dir * dist + vec3(0.0, rise, 0.0) + normal * scale;
   outColor = vec4(1.0, 0.87, 0.48, alphaCurve(a));
   gl_Position = viewProjMat * (tr * vec4(p, 1.0));
}

[[FS]]
varying vec4 outColor;

void main(void)
{
   gl_FragColor = outColor;
}
