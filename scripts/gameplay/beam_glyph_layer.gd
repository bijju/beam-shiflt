class_name BeamGlyphLayer
extends Control
## Colour Assist on the beams themselves: one letter glyph at the middle of each straight beam run
## that is at least MIN_RUN_CELLS long, so a recoloured beam (filter, prism channel, fusion output)
## is identifiable along its path, not only at its source/target. Reads GridManager's
## already-computed simulation result; input-transparent; draws nothing while Colour Assist is off.

const MIN_RUN_CELLS := 2
const MAX_GLYPHS := 60

var _points: Array = [] # [{pos: Vector2 (px), color: int}]
var _diameter := 24.0


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	set_anchors_preset(Control.PRESET_FULL_RECT)


func update_beams(result: Dictionary, grid_origin: Vector2, cell_size: float) -> void:
	_points.clear()
	_diameter = clampf(cell_size * 0.30, 14.0, 40.0)
	if ColorGlyph.enabled and not result.is_empty():
		var seen: Dictionary = {}
		for beam in result.get("beams", []):
			var color: int = beam["color"]
			if ColorGlyph.letter_for(color) == "":
				continue
			for segment in beam["segments"]:
				for i in range(segment.size() - 1):
					var a: Vector2i = segment[i]
					var b: Vector2i = segment[i + 1]
					if (b - a).abs().x + (b - a).abs().y < MIN_RUN_CELLS:
						continue
					var mid := (Vector2(a) + Vector2(b)) * 0.5
					var key := "%s|%d" % [mid, color]
					if seen.has(key) or _points.size() >= MAX_GLYPHS:
						continue
					seen[key] = true
					_points.append({"pos": grid_origin + (mid + Vector2(0.5, 0.5)) * cell_size, "color": color})
	queue_redraw()


func glyph_count() -> int:
	return _points.size()


func _draw() -> void:
	for p in _points:
		ColorGlyph.draw(self, p["color"], p["pos"], _diameter)
