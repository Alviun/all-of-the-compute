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

// AOC shadows (V-1003, hshadow): buildings drawn by the fog-of-war camera over the whole map, so their long shadows
// reach in from off screen. The depth buffer carries the exact top height; R holds y/256 (no stock pass reads R) and G
// the same, the height rain, snow cover and weather read. Drawn from the building as it is shown (structure.material)
// and, with the option v1503_fix, from the game's shadow nodes too (aoc_shadow_whole.material), which stand at their
// entity's exact location then (at the grid location they held every house up to half a block wider, c256). Hidden
// roofs reach G through the shadow nodes' own stage either way (fow.pipeline.xml AocFowSnowCover).
void main(void)
{
   gl_FragColor = vec4(pos.y / 256.0, pos.y / 256.0, 0.0, 0.0);
}
