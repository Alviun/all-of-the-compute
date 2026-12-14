[[FX]]

[[VS]]
// Lamp-flame lab (research, 2026-11-24): bantonia's window glow (bantonia lamp_glow.cubemitter.json) for many lamps in
// one mesh. Each particle is a cube of eight vertices: vertPos is its emitter's world position, normal is the cube
// corner (+-0.5 per axis) and color carries four random bytes. The file's curves: lifetime 2-4 s, no speed, scale
// 1-1.3 growing to 1.3 times over its life, colour (1.2, 0.97, 0.68) with alpha 0 -> 0.03 -> 0.05 -> 0.03 -> 0.
// GLSL 1.10, no includes, like aoc_honey.shader.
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

// over_lifetime_a: (0,0) (0.1,0.03) (0.5,0.05) (0.9,0.03) (1,0)
float alphaCurve(float a)
{
   if (a < 0.1) return mix(0.0, 0.03, a / 0.1);
   if (a < 0.5) return mix(0.03, 0.05, (a - 0.1) / 0.4);
   if (a < 0.9) return mix(0.05, 0.03, (a - 0.5) / 0.4);
   return mix(0.03, 0.0, (a - 0.9) / 0.1);
}

void main(void)
{
#ifdef DRAW_WITH_INSTANCING
   mat4 tr = transform;
#else
   mat4 tr = worldMat;
#endif
   vec4 s = color;
   float life = mix(2.0, 4.0, s.g);
   float a = fract((currentTime + s.r * 4.0) / life);
   float scale = mix(1.0, 1.3, s.b) * (1.0 + 0.3 * a);
   vec3 p = vertPos + normal * scale;
   outColor = vec4(min(vec3(1.2, 0.97, 0.68), vec3(1.0)), alphaCurve(a));
   gl_Position = viewProjMat * (tr * vec4(p, 1.0));
}

[[FS]]
varying vec4 outColor;

void main(void)
{
   gl_FragColor = outColor;
}
