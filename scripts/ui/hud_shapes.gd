class_name HudShapes
extends RefCounted
## Native-drawn geometry + colours of the "Clean Minimal Sci-Fi" gameplay HUD (D137). Panels, buttons and icons all
## draw from here so the angular look, the thin cyan edge and the restrained glow stay identical everywhere.
## Everything is vector `_draw()` output (cached by the canvas until a resize/state change): no textures, no shaders.

enum Shape { CHAMFER, HEX, CIRCLE }

const EDGE := Color(0.18, 0.78, 1.0)
const EDGE_BRIGHT := Color(0.55, 0.93, 1.0)
const FILL := Color(0.015, 0.045, 0.105, 0.82)
const FILL_PRESSED := Color(0.04, 0.16, 0.28, 0.92)
const FILL_HOVER := Color(0.03, 0.09, 0.18, 0.88)
const TEXT_MAIN := Color(0.95, 0.98, 1.0)
const TEXT_CYAN := Color(0.30, 0.86, 1.0)

## Border / glow widths in logical px (1080-wide reference canvas).
const BORDER_W := 2.5
const GLOW_LAYERS := [[12.0, 0.035], [7.0, 0.06], [3.5, 0.10]]


## Polygon (clockwise) for `rect`. CHAMFER cuts the four corners by `cuts` = Vector4(tl, tr, br, bl) px;
## HEX points the left/right ends by `cuts.x` px; CIRCLE ignores `cuts` and uses a 40-gon.
static func polygon(shape: int, rect: Rect2, cuts: Vector4) -> PackedVector2Array:
	var p := rect.position
	var s := rect.size
	var pts := PackedVector2Array()
	match shape:
		Shape.CIRCLE:
			var c := p + s * 0.5
			var r := minf(s.x, s.y) * 0.5
			for i in 40:
				var a := TAU * i / 40.0
				pts.append(c + Vector2(cos(a), sin(a)) * r)
		Shape.HEX:
			var k := minf(cuts.x, s.x * 0.5)
			pts.append(p + Vector2(k, 0))
			pts.append(p + Vector2(s.x - k, 0))
			pts.append(p + Vector2(s.x, s.y * 0.5))
			pts.append(p + Vector2(s.x - k, s.y))
			pts.append(p + Vector2(k, s.y))
			pts.append(p + Vector2(0, s.y * 0.5))
		_:
			pts.append(p + Vector2(cuts.x, 0))
			pts.append(p + Vector2(s.x - cuts.y, 0))
			pts.append(p + Vector2(s.x, cuts.y))
			pts.append(p + Vector2(s.x, s.y - cuts.z))
			pts.append(p + Vector2(s.x - cuts.z, s.y))
			pts.append(p + Vector2(cuts.w, s.y))
			pts.append(p + Vector2(0, s.y - cuts.w))
			pts.append(p + Vector2(0, cuts.x))
	return pts


## Filled polygon + layered soft glow + thin neon edge. `intensity` scales the glow (hover/pressed/disabled).
static func draw_panel(ci: CanvasItem, pts: PackedVector2Array, fill: Color, edge: Color, intensity: float = 1.0, border_w: float = BORDER_W) -> void:
	ci.draw_colored_polygon(pts, fill)
	var closed := pts.duplicate()
	closed.append(pts[0])
	for layer in GLOW_LAYERS:
		ci.draw_polyline(closed, Color(edge, layer[1] * intensity), layer[0], true)
	ci.draw_polyline(closed, edge, border_w, true)


## Icon strokes. `kind`: back | info | hint | reset | pause. Drawn into a square of side `s` centred in `rect`.
static func draw_icon(ci: CanvasItem, kind: String, rect: Rect2, color: Color, halo: bool = true) -> void:
	var s := minf(rect.size.x, rect.size.y)
	var c := rect.position + rect.size * 0.5
	var w := maxf(2.5, s * 0.105)
	var passes: Array = [[w * 2.6, 0.12], [w, 1.0]] if halo else [[w, 1.0]]
	for pass_def in passes:
		var lw: float = pass_def[0]
		var col := Color(color, color.a * float(pass_def[1]))
		match kind:
			"back":
				var tip := c + Vector2(-s * 0.36, 0)
				ci.draw_line(tip, c + Vector2(s * 0.36, 0), col, lw, true)
				ci.draw_line(tip, tip + Vector2(s * 0.26, -s * 0.26), col, lw, true)
				ci.draw_line(tip, tip + Vector2(s * 0.26, s * 0.26), col, lw, true)
			"info":
				ci.draw_line(c + Vector2(0, -s * 0.02), c + Vector2(0, s * 0.30), col, lw, true)
				ci.draw_circle(c + Vector2(0, -s * 0.26), lw * 0.62, col)
			"hint":
				var bc := c + Vector2(0, -s * 0.10)
				ci.draw_arc(bc, s * 0.27, deg_to_rad(125), deg_to_rad(415), 28, col, lw, true)
				ci.draw_line(c + Vector2(-s * 0.15, s * 0.27), c + Vector2(s * 0.15, s * 0.27), col, lw, true)
				ci.draw_line(c + Vector2(-s * 0.10, s * 0.38), c + Vector2(s * 0.10, s * 0.38), col, lw, true)
				ci.draw_line(c + Vector2(-s * 0.15, s * 0.16), c + Vector2(-s * 0.15, s * 0.27), col, lw, true)
				ci.draw_line(c + Vector2(s * 0.15, s * 0.16), c + Vector2(s * 0.15, s * 0.27), col, lw, true)
			"reset":
				var end_a := deg_to_rad(235)
				ci.draw_arc(c, s * 0.32, deg_to_rad(-40), end_a, 32, col, lw, true)
				var p := c + Vector2(cos(end_a), sin(end_a)) * s * 0.32
				var t := Vector2(-sin(end_a), cos(end_a))
				var n := Vector2(-t.y, t.x)
				var hl := s * 0.17
				ci.draw_colored_polygon(PackedVector2Array([p + t * hl, p - t * hl * 0.2 + n * hl * 0.85, p - t * hl * 0.2 - n * hl * 0.85]), col)
			"pause":
				for dx in [-s * 0.15, s * 0.15]:
					ci.draw_line(c + Vector2(dx, -s * 0.30), c + Vector2(dx, s * 0.30), col, lw * 1.25, true)
