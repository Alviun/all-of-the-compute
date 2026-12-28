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

// AOC shadows, the fine item map's two layers in one pass (V-1720). Every model is a closed voxel surface with one normal
// per face, seen straight down: the highest surface of a column always faces up and the lowest always faces down, and an
// upright face covers no texel. So each face is drawn once, by the sign of its world normal's height: up into the left
// half of AocItemBoth with depth 1 - height (the highest stays), down into the right half with depth = height (the
// lowest stays), both with the LESS test. The passes that read the map look the bottom up beside the top.
// aocItemWin = (x0, z0, 1/size, 0) and aocItemRange = (ymin, 1/range, 0, 0) are engine globals set from Lua.
uniform vec4 aocItemWin;
uniform vec4 aocItemRange;

attribute vec3 vertPos;
attribute vec3 normal;

varying float side;   // 0 the top half, 1 the bottom half; the same at all three corners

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
   side = (tr * vec4(normal, 0.0)).y > 0.0 ? 0.0 : 1.0;
   vec2 p = uv * 2.0 - 1.0;
   gl_Position = vec4(p.x * 0.5 + (side > 0.5 ? 0.5 : -0.5), p.y, (side > 0.5 ? h : 1.0 - h) * 2.0 - 1.0, 1.0);
}

[[FS]]

// Green marks a rigged model (a hearthling, an animal, a monster, also a workbench or a door: drawn skinned) as the top
// of its texel; trees write red (and every channel, aoc_item_both_tree.shader). The lamp lookup reads it to know a
// receiver on such a model (aoc_lamp_lighting.shader, aocLampRigged). The state must write both channels
// (aoc_item_map.state).
varying float side;

void main(void)
{
   // a face that reaches over the window's edge must not land in the other half
   if ((gl_FragCoord.x >= 2048.0) != (side > 0.5)) discard;
#ifdef DRAW_SKINNED
   gl_FragColor = vec4(0.0, 1.0, 0.0, 0.0);
#else
   gl_FragColor = vec4(0.0);
#endif
}
