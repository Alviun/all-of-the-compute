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

// AOC shadows, the fine item map's top layer: items, hearthlings and animals seen straight down inside the window that
// patches/v1003_hshadow.lua keeps around the camera's focus. aocItemWin = (x0, z0, 1/size, 0) and
// aocItemRange = (ymin, 1/range, 0, 0) are engine globals set from Lua (a geometry pass receives them). The depth is
// 1 - height, so with the LESS test the highest surface in each texel stays. No culling: what a top-down view sees is
// not what the main camera's winding says.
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

// Green marks a rigged model (a hearthling, an animal, a monster, also a workbench or a door: drawn skinned) as the top
// of its texel; trees write red (and every channel, aoc_item_top_tree.shader). The lamp lookup reads it to know a
// receiver on such a model (aoc_lamp_lighting.shader, aocLampRigged). The state must write both channels
// (aoc_item_map.state).
void main(void)
{
#ifdef DRAW_SKINNED
   gl_FragColor = vec4(0.0, 1.0, 0.0, 0.0);
#else
   gl_FragColor = vec4(0.0);
#endif
}
