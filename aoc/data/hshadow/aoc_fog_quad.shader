[[FX]]

sampler2D skySampler = sampler_state
{
  Address = Clamp;
  Filter = Trilinear;
};

sampler2D depths = sampler_state
{
  Filter = None;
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

// AOC V-1257: the game's distance fog (shaders/voxel/fog.shader) for every pixel in one screen pass, instead of a
// second draw of every distant object. The view depth comes from the G-buffer's first colour buffer (vsDepth =
// -vsPos.z, written by the attributes pass; 0 where nothing was drawn, which gives no fog). The colour and the fog
// factor are the game's own expressions. Nothing is included; the stage runs only in V-1256's LOD 0 mode, which
// needs ACE, and a pipeline stage's shader is compiled when the stage first draws.
uniform sampler2D skySampler;
uniform sampler2D depths;
uniform vec4 frameBufSize;
uniform float farPlane;

in vec2 texCoords;

void main(void)
{
  float vsDepth = texture(depths, texCoords).r;
  float fogFac = clamp(vsDepth * vsDepth / (farPlane * farPlane) * 2.0 - 1.0, 0.0, 1.0);
  vec3 fogColor = texture(skySampler, gl_FragCoord.xy * frameBufSize.zw).rgb;
  fragColor = vec4(fogColor, fogFac);
}
