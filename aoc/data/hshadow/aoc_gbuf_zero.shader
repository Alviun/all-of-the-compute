[[FX]]

[[VS]]
#version 410

uniform mat4 projMat;
in vec3 vertPos;

void main(void)
{
  vec4 p = projMat * vec4(vertPos, 1.0);
  gl_Position = vec4(p.xy, p.w, p.w);   // on the far plane: the depth test leaves only pixels where nothing was drawn
}

[[FS]]
#version 410
layout(location = 0) out vec4 o0;
layout(location = 1) out vec4 o1;
layout(location = 2) out vec4 o2;
layout(location = 3) out vec4 o3;

// V-1722: the values the full clear left in the sky. Everything the LOD 0 stage draws writes all four layers itself.
void main(void)
{
  o0 = vec4(0.0);
  o1 = vec4(0.0);
  o2 = vec4(0.0);
  o3 = vec4(0.0);
}
