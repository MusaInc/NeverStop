shader_type spatial;
// Sparks and fire (VD-14): additive, as the particle shader always meant –
// they were mix-blended, so they drew as opaque discs instead of glowing.
render_mode unshaded, cull_disabled, depth_draw_never, blend_add;
#include "res://src/fx/particle.gdshaderinc"
