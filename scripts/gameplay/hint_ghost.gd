class_name HintGhost
extends Control
## Hint Phase 2 third step: a translucent drawing of a tile's SOLVED orientation over the tile.
## Two-state tiles (mirror/splitter/one-way) get the diagonal they must show ("/" or "\"); four-state
## tiles (Fusion/Selector) get an arrow toward the output side they must face. Drawing only,
## input-transparent, owned by GridManager (cleared with the hint ring).

const COLOR := Color(1.0, 0.95, 0.55, 0.9)

var orientation := 0
var four_state := false
var cell_size := 64.0:
	set(value):
		cell_size = value
		size = Vector2(value, value)
		queue_redraw()


func setup(solved_orientation: int, is_four_state: bool, cell: float) -> void:
	orientation = solved_orientation
	four_state = is_four_state
	cell_size = cell
	mouse_filter = Control.MOUSE_FILTER_IGNORE


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	set_process(true)


func _process(_delta: float) -> void:
	queue_redraw()


func _draw() -> void:
	var s := cell_size
	var c := Vector2(s, s) * 0.5
	var a: float = lerpf(0.55, 1.0, (sin(Time.get_ticks_msec() / 1000.0 * 3.2) + 1.0) * 0.5)
	var col := Color(COLOR.r, COLOR.g, COLOR.b, COLOR.a * a)
	var w := maxf(3.0, s * 0.06)
	if four_state:
		var v := Vector2(GridTypes.direction_vector(orientation))
		var perp := Vector2(-v.y, v.x)
		var tip := c + v * s * 0.42
		var base := c + v * s * 0.12
		draw_line(c - v * s * 0.18, base, col, w, true)
		draw_polygon(PackedVector2Array([tip, base + perp * s * 0.16, base - perp * s * 0.16]), PackedColorArray([col, col, col]))
	else:
		var inset := s * 0.18
		if orientation == GridTypes.MirrorOrientation.SLASH:
			draw_line(Vector2(inset, s - inset), Vector2(s - inset, inset), col, w, true)
		else:
			draw_line(Vector2(inset, inset), Vector2(s - inset, s - inset), col, w, true)
