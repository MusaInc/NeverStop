shader_type spatial;
// Billboarded soft particles for VehicleFx pools: the instance transform's
// basis is a uniform scale, the shader faces it to the camera. Colour and
// alpha come from the instance colour. Additive for sparks/fire.
//
// Smoke must never hide the road: every puff fades out as it nears the
// camera and as it grows to fill a big part of the screen, so a drift or a
// smoking engine reads as smoke around the car, not a grey screen.
render_mode unshaded, cull_disabled, depth_draw_never, blend_mix;
#include "res://src/fx/particle.gdshaderinc"
