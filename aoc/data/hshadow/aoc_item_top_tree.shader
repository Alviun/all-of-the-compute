[[FX]]

[[VS]]
// No #version line (GLSL 1.10) and no #include, like the game's own shaders: a game without ACE compiles this file
// too when it loads the material (c350), on any graphics card the game itself runs on. See aoc_height_terrain.shader.
uniform mat4 worldMat;
uniform float modelScale;

#ifdef DRAW_SKINNED
attribute float boneIndex;
uniform mat4 bones[50];
#endif

#ifdef DRAW_WITH_INSTANCING
attribute mat4 transform;
#endif

// AOC shadows, the fine item map's top layer for trees (tree.material.json): as aoc_item_top.shader, and the red
// channel 1 marks a tree as the top of its texel. The near sun walk hands only such columns of the fog-of-war map to the
// item walk (a window or a door near a wall's top must not, c229: light then passed through the wall).
uniform vec4 aocItemWin;
uniform vec4 aocItemRange;

attribute vec3 vertPos;

void main(void)
{
   // vertCommon.glsl's calcWorldPos, written out
#ifdef DRAW_WITH_INSTANCING
   mat4 tr = transform;
#else
   mat4 tr = worldMat;
#endif
#ifdef DRAW_SKINNED
   int idx = int(boneIndex);
   tr = tr * bones[idx];
#endif
   vec4 pos = tr * vec4(vertPos * modelScale, 1.0);
   vec2 uv = (pos.xz - aocItemWin.xy) * aocItemWin.z;
   float h = clamp((pos.y - aocItemRange.x) * aocItemRange.y, 0.0, 1.0);
   gl_Position = vec4(uv * 2.0 - 1.0, (1.0 - h) * 2.0 - 1.0, 1.0);
}

[[FS]]

void main(void)
{
   gl_FragColor = vec4(1.0);
}
