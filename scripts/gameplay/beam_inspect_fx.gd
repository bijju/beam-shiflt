class_name BeamInspectFX
extends Control
## Short read-only flash shown when the player taps a target (GridManager.inspect_target()): the
## nearest beam's path brightens, and when that beam misses the target a dashed line marks the gap
## from its closest point to the target. Presentation only, input-transparent, self-freeing, lives
## under GridManager's ImpactFX container (cleared on the next move, like the impact bursts).

const DURATION := 1.1
const WIDTH := 9.0
const COLOR_MISS := Color(1.0, 1.0, 1.0, 0.85)

var _polylines: Array = [] # Array[PackedVector2Array] in px
var _gap_from := Vector2.ZERO
var _gap_to := Vector2.ZERO
var _has_gap := false
var _color := Color.WHITE


func setup(beam: Dictionary, found: Dictionary, grid_origin: Vector2, cell_size: float, target: Vector2i) -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_color = GridTypes.beam_color_to_render_color(beam["color"]).lerp(Color.WHITE, 0.45)
	var to_px := func(p: Vector2) -> Vector2: return grid_origin + (p + Vector2(0.5, 0.5)) * cell_size
	for segment in beam["segments"]:
		if segment.size() < 2:
			continue
		var line := PackedVector2Array()
		for gp in segment:
			line.append(to_px.call(Vector2(gp)))
		_polylines.append(line)
	_has_gap = float(found["distance"]) > 0.01 or not bool(found["accepted"])
	_gap_from = to_px.call(found["point"])
	_gap_to = to_px.call(Vector2(target))


func has_gap() -> bool:
	return _has_gap


func _ready() -> void:
	modulate.a = 0.0
	var tw := create_tween()
	tw.tween_property(self, "modulate:a", 1.0, 0.12)
	tw.tween_interval(DURATION - 0.42)
	tw.tween_property(self, "modulate:a", 0.0, 0.3)
	tw.tween_callback(queue_free)


func _draw() -> void:
	for line in _polylines:
		draw_polyline(line, _color, WIDTH, true)
	if _has_gap:
		if _gap_from.distance_to(_gap_to) > 1.0:
			draw_dashed_line(_gap_from, _gap_to, COLOR_MISS, 4.0, 12.0, true, true)
		draw_arc(_gap_to, 14.0, 0.0, TAU, 20, COLOR_MISS, 3.0, true)
