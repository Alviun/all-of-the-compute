[[FX]]

[[VS]]
// Written like the game's own height.shader: no #version line (GLSL 1.10) and no #include, because every install
// draws this pass (the fog-of-war pipeline), with ACE and without it, on any graphics card the game itself runs on.
// ACE's copy of shaders/utilityLib/vertCommon.glsl is GLSL 4.10 ("in" inputs): a shader that includes it must be 4.10
// too (0.96.5 mixed the two and stopped at load on Mesa), and a 4.10 shader does not compile on OpenGL 2.1-4.0
// cards, which run the game without ACE. So the few lines of vertCommon's calcWorldPos are written out here; the
// uniform and attribute names are the engine's.
uniform mat4 worldMat;
uniform float modelScale;
uniform mat4 viewProjMat;

#ifdef DRAW_SKINNED
attribute float boneIndex;
uniform mat4 bones[50];
#endif

#ifdef DRAW_WITH_INSTANCING
attribute mat4 transform;
#endif

attribute vec3 vertPos;

varying vec4 pos;

void main( void )
{
#ifdef DRAW_WITH_INSTANCING
   mat4 tr = transform;
#else
   mat4 tr = worldMat;
#endif
#ifdef DRAW_SKINNED
   int idx = int(boneIndex);
   tr = tr * bones[idx];
#endif
   pos = tr * vec4(vertPos * modelScale, 1.0);
   gl_Position = viewProjMat * pos;
}

[[FS]]
varying vec4 pos;

// AOC shadows (V-1003): the stock height pass for terrain, which also keeps the terrain's top in blue. Buildings and
// their shadow nodes write red and green only, and trees red and green (aoc_height_top.state), so blue holds the
// terrain under a building: the near sun walk takes a building column as floating (an eave) only over air above it.
// Blue holds y / 255, so the 8-bit target keeps a whole block's height exactly (green stays the stock y / 256, which
// reads back up to a block too high at the top of the range).
void main(void)
{
   float height = pos.y / 256.0;
   gl_FragColor = vec4(0.0, height, pos.y / 255.0, 0.0);
}
