class_name BeamFlowFX
extends Node2D
## VFX-3: subtle energy dashes travelling along the active beam paths. Purely
## cosmetic and fed by GridManager._redraw_beams() with the SAME pixel polylines
## the Line2D beams use - it never reads or alters the simulation. One node, one
## _draw() for the whole board (no Tween/particle/Line2D per segment); it only
## processes while there is something to draw and the VfxSettings level allows it.
## FULL redraws every frame; REDUCED redraws at ~15 Hz with sparser dashes.

const SPEED_CELLS_PER_SEC := 1.4
const REDUCED_STEP := 1.0 / 15.0
const MAX_DASHES := 120

var cell_size: float = 64.0
var _paths: Array = [] # {pts: PackedVector2Array, cum: PackedFloat32Array, color: Color}
var _phase: float = 0.0
var _accum: float = 0.0


func _ready() -> void:
	var mat := CanvasItemMaterial.new()
	mat.blend_mode = CanvasItemMaterial.BLEND_MODE_ADD
	material = mat
	set_process(false)


## `segments`: Array of {points: PackedVector2Array (pixels), color: Color}.
func set_paths(segments: Array, new_cell_size: float) -> void:
	cell_size = new_cell_size
	_paths.clear()
	if VfxSettings.enabled():
		for s in segments:
			var pts: PackedVector2Array = s["points"]
			if pts.size() < 2:
				continue
			var cum := PackedFloat32Array([0.0])
			for i in range(1, pts.size()):
				cum.append(cum[i - 1] + pts[i].distance_to(pts[i - 1]))
			_paths.append({"pts": pts, "cum": cum, "color": s["color"]})
	set_process(not _paths.is_empty())
	queue_redraw()


func clear() -> void:
	_paths.clear()
	set_process(false)
	queue_redraw()


func is_animating() -> bool:
	return is_processing()


func _process(delta: float) -> void:
	if not VfxSettings.enabled():
		clear()
		return
	_accum += delta
	if VfxSettings.level == VfxSettings.Level.REDUCED and _accum < REDUCED_STEP:
		return
	_phase += _accum * SPEED_CELLS_PER_SEC * cell_size * (0.7 if VfxSettings.level == VfxSettings.Level.REDUCED else 1.0)
	_accum = 0.0
	queue_redraw()


func _draw() -> void:
	if _paths.is_empty() or not VfxSettings.enabled():
		return
	var reduced := VfxSettings.level == VfxSettings.Level.REDUCED
	var spacing := cell_size * (1.6 if reduced else 1.0)
	var dash_len := cell_size * (0.3 if reduced else 0.34)
	var width := maxf(2.0, cell_size * 0.04)
	var total := 0.0
	for p in _paths:
		total += p["cum"][p["cum"].size() - 1]
	var cap := roundi(MAX_DASHES * VfxSettings.density())
	if total / spacing > cap:
		spacing = total / cap
	for p in _paths:
		_draw_path(p, spacing, dash_len, width)


func _draw_path(p: Dictionary, spacing: float, dash_len: float, width: float) -> void:
	var pts: PackedVector2Array = p["pts"]
	var cum: PackedFloat32Array = p["cum"]
	var length: float = cum[cum.size() - 1]
	var col: Color = p["color"].lerp(Color.WHITE, 0.55)
	var fade := cell_size * 0.35
	var s := fposmod(_phase, spacing)
	var seg := 1
	while s < length:
		var e := minf(s + dash_len, length)
		# Fade near both ends so dashes never pop at an emitter or a dead end.
		var mid := (s + e) * 0.5
		var a := clampf(minf(mid, length - mid) / fade, 0.0, 1.0) * 0.55
		if a > 0.02 and e > s:
			while seg < pts.size() - 1 and cum[seg] <= s:
				seg += 1
			var poly := PackedVector2Array([_point_at(pts, cum, seg, s)])
			var k := seg
			while k < pts.size() - 1 and cum[k] < e:
				poly.append(pts[k])
				k += 1
			poly.append(_point_at(pts, cum, k, e))
			draw_polyline(poly, Color(col.r, col.g, col.b, a), width, true)
		s += spacing


## Point at path distance `d`, where `i` is the first vertex with cum[i] >= d (or the last).
func _point_at(pts: PackedVector2Array, cum: PackedFloat32Array, i: int, d: float) -> Vector2:
	i = clampi(i, 1, pts.size() - 1)
	var seg_len: float = cum[i] - cum[i - 1]
	if seg_len <= 0.0:
		return pts[i]
	return pts[i - 1].lerp(pts[i], clampf((d - cum[i - 1]) / seg_len, 0.0, 1.0))
