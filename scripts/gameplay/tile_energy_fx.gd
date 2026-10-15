class_name TileEnergyFX
extends Node2D
## Laser-energized tile feedback: a cyan edge glow on every cell the active beam
## traverses plus a small yellow-white contact glow on each shared cell edge the beam
## crosses. Purely cosmetic and fed by GridManager from the ALREADY-computed
## simulation result (set_energy()); it never reads or writes gameplay state.
## One node, one _draw(); it only processes while a fade/pulse is running, and
## VfxSettings gates the extras (OFF: static glow, no contacts/animation; REDUCED:
## no pulse and no soft shadow; FULL: everything).

const FADE_IN := 0.12
const FADE_OUT := 0.25
const PULSE_AMPLITUDE := 0.07
const PULSE_HZ := 0.6
const EDGE_COLOR := Color(0.35, 0.9, 1.0)
const CONTACT_COLOR := Color(1.0, 0.93, 0.62)

var cell_size: float = 64.0
var origin: Vector2 = Vector2.ZERO

var _levels: Dictionary = {} # Vector2i cell -> current intensity 0..1
var _targets: Dictionary = {} # Vector2i cell -> 1.0 while energized
var _contact_levels: Dictionary = {} # "ax,ay|bx,by" -> intensity
var _contact_pos: Dictionary = {} # same key -> Vector2 in grid units (cell centre = +0.5)
var _contact_targets: Dictionary = {}
var _time: float = 0.0
var _style: StyleBoxFlat


func _ready() -> void:
	var mat := CanvasItemMaterial.new()
	mat.blend_mode = CanvasItemMaterial.BLEND_MODE_ADD
	material = mat
	_style = StyleBoxFlat.new()
	_style.draw_center = false
	set_process(false)


## `cells`: Array[Vector2i] traversed in order per path - `paths` is Array of Array[Vector2i]
## (one entry per beam segment, already expanded to every cell). Contacts are the shared
## edges between consecutive cells of a path.
func set_energy(paths: Array, valid: Callable) -> void:
	_targets.clear()
	_contact_targets.clear()
	for path in paths:
		var prev := Vector2i(-9999, -9999)
		for cell in path:
			var ok: bool = valid.call(cell)
			if ok:
				_targets[cell] = 1.0
			if ok and prev.x != -9999:
				var key := _edge_key(prev, cell)
				_contact_targets[key] = 1.0
				_contact_pos[key] = (Vector2(prev) + Vector2(cell)) * 0.5 + Vector2(0.5, 0.5)
			prev = cell if ok else Vector2i(-9999, -9999)
	_sync_levels()


func clear_now() -> void:
	_targets.clear()
	_contact_targets.clear()
	_levels.clear()
	_contact_levels.clear()
	_contact_pos.clear()
	set_process(false)
	queue_redraw()


func set_geometry(new_origin: Vector2, new_cell_size: float) -> void:
	if origin != new_origin or cell_size != new_cell_size:
		origin = new_origin
		cell_size = new_cell_size
		queue_redraw()


## Cells whose glow is on or fading in/out (test hook).
func energized_cells() -> Array:
	return _targets.keys()


func level_of(cell: Vector2i) -> float:
	return _levels.get(cell, 0.0)


func contact_count() -> int:
	return _contact_targets.size()


func contact_positions() -> Array:
	var out: Array = []
	for key in _contact_targets:
		out.append(_contact_pos[key])
	return out


func _edge_key(a: Vector2i, b: Vector2i) -> String:
	if a.x > b.x or (a.x == b.x and a.y > b.y):
		var t := a
		a = b
		b = t
	return "%d,%d|%d,%d" % [a.x, a.y, b.x, b.y]


func _sync_levels() -> void:
	if VfxSettings.level == VfxSettings.Level.OFF:
		# Essential feedback stays: static edge glow, no fade, no contacts.
		_levels = _targets.duplicate()
		_contact_levels.clear()
		set_process(false)
		queue_redraw()
		return
	for cell in _targets:
		if not _levels.has(cell):
			_levels[cell] = 0.0
	for key in _contact_targets:
		if not _contact_levels.has(key):
			_contact_levels[key] = 0.0
	set_process(not (_levels.is_empty() and _contact_levels.is_empty()))
	queue_redraw()


func _process(delta: float) -> void:
	_time += delta
	var busy := _step(_levels, _targets, delta)
	busy = _step(_contact_levels, _contact_targets, delta) or busy
	var pulsing := VfxSettings.level == VfxSettings.Level.FULL and not _targets.is_empty()
	if not busy and not pulsing:
		set_process(false)
	queue_redraw()


## Moves every level toward its target; erases the ones that finished fading out.
## Returns true while anything is still in transition.
func _step(levels: Dictionary, targets: Dictionary, delta: float) -> bool:
	var busy := false
	for key in levels.keys():
		var want: float = targets.get(key, 0.0)
		var cur: float = levels[key]
		if cur == want:
			continue
		var rate := delta / (FADE_IN if want > cur else FADE_OUT)
		cur = move_toward(cur, want, rate)
		if cur <= 0.0 and want == 0.0:
			levels.erase(key)
		else:
			levels[key] = cur
			busy = true
	return busy


func _draw() -> void:
	if _levels.is_empty() and _contact_levels.is_empty():
		return
	var full := VfxSettings.level == VfxSettings.Level.FULL
	var pulse := 1.0 + (sin(_time * TAU * PULSE_HZ) * PULSE_AMPLITUDE if full else 0.0)
	var inset := cell_size * 0.03
	_style.set_border_width_all(maxi(2, roundi(cell_size * 0.035)))
	_style.set_corner_radius_all(roundi(cell_size * 0.1))
	_style.shadow_size = roundi(cell_size * 0.08) if VfxSettings.level != VfxSettings.Level.REDUCED else 0
	for cell in _levels:
		var a: float = _levels[cell] * pulse
		_style.border_color = Color(EDGE_COLOR.r, EDGE_COLOR.g, EDGE_COLOR.b, 0.85 * a)
		_style.shadow_color = Color(EDGE_COLOR.r, EDGE_COLOR.g, EDGE_COLOR.b, 0.35 * a)
		var rect := Rect2(origin + Vector2(cell) * cell_size, Vector2(cell_size, cell_size)).grow(-inset)
		draw_style_box(_style, rect)
	var r := cell_size * 0.11
	for key in _contact_levels:
		var a: float = _contact_levels[key]
		var p: Vector2 = origin + (_contact_pos[key] as Vector2) * cell_size
		draw_circle(p, r, Color(CONTACT_COLOR.r, CONTACT_COLOR.g, CONTACT_COLOR.b, 0.16 * a))
		draw_circle(p, r * 0.62, Color(CONTACT_COLOR.r, CONTACT_COLOR.g, CONTACT_COLOR.b, 0.30 * a))
		draw_circle(p, r * 0.3, Color(1.0, 1.0, 0.9, 0.55 * a))
