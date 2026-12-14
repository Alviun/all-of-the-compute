[[FX]]

[[VS]]
#version 410

// AOC shadows (V-1003, hshadow), lamps: the finder's pass for a light without shadows in the stock game (lighting
// context OMNI_LIGHTING_NO_SHADOW: lanterns, lamp posts). The engine names that context from the light's own shadow
// flag (FUN_1812d6520) and the light loop appends its suffix whatever noShadows says (FUN_181286400), so such a light
// is left out of AocLampFound: it takes no slot and gets no AOC shadow, as it gets none from the engine.

in vec3 vertPos;

void main(void)
{
  gl_Position = vec4(-10.0, -10.0, 0.0, 1.0);
}


[[FS]]
#version 410
out vec4 fragColor;

void main(void)
{
  discard;
}
