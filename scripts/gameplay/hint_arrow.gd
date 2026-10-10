class_name HintArrow
extends Control
## Cyan "tap this tile" arrow shown above the Hint ring. Purely a view: GridManager owns the single
## instance and feeds it the authoritative hint cell from show_hint_cell()/_position_hint(); it never
## decides which tile is hinted. Input-transparent. One Tween, killed before every restart, so repeated
## hints can never stack animations.

const ART := preload("res://assets/ui/hints/bs_hint_arrow_down.png")
## Visible (alpha) vertical extent of the art, normalized: top 0.0391, bottom 0.9582 of the image height.
const ART_BOTTOM := 0.9582
const ART_VISIBLE_FRACTION := 0.92
## Displayed art width as a fraction of the hinted tile's width (65-75% target), aspect preserved.
const WIDTH_FRACTION := 0.68
const TRAVEL := 18.0
const CYCLE_SEC := 0.7
const GAP := 4.0
const MIN_HEIGHT := 60.0
const MAX_HEIGHT := 160.0
const MIN_TRAVEL := 6.0
const GLOW_LOW := Color(1, 1, 1, 0.76)
const GLOW_HIGH := Color(1.4, 1.45, 1.5, 1)

## Recolours the cyan art to yellow by luminance (a plain modulate would turn cyan green). COLOR already
## carries texture * modulate, so the glow pulse feeds the luminance.
const YELLOW_SHADER := """
shader_type canvas_item;
uniform vec3 tint : source_color = vec3(1.0, 0.85, 0.15);
void fragment() {
	float l = dot(COLOR.rgb, vec3(0.299, 0.587, 0.114)) * 1.5;
	COLOR = vec4(mix(tint * min(l, 1.0), vec3(1.0, 0.97, 0.7), smoothstep(0.75, 1.1, l)), COLOR.a);
}
"""

var _art: TextureRect
var _tween: Tween
var _base_y := 0.0
var _travel := TRAVEL


func _init() -> void:
	name = "HintArrow"
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	visible = false
	_art = TextureRect.new()
	_art.name = "Art"
	_art.texture = ART
	_art.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_art.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_art.stretch_mode = TextureRect.STRETCH_SCALE
	var shader := Shader.new()
	shader.code = YELLOW_SHADER
	var mat := ShaderMaterial.new()
	mat.shader = shader
	_art.material = mat
	add_child(_art)


## `cell_top_center`: top-centre of the hinted cell in the parent's local space; `clearance`: distance from
## the cell top the arrow tip must stay above (the ring's own padding); `min_y`: top of the parent's rect.
## A top-row tile on a height-bound board has little room above it: first the bob travel shrinks, then the
## arrow, then it is clamped to `min_y` (the HUD plate is drawn over anything above it) and overlaps the
## tile's empty top frame instead.
func place(cell_top_center: Vector2, cell_size: float, clearance: float, min_y: float) -> void:
	var visible_h := clampf(cell_size * WIDTH_FRACTION * float(ART.get_height()) / ART.get_width() * ART_VISIBLE_FRACTION, MIN_HEIGHT, MAX_HEIGHT)
	_travel = TRAVEL
	var room := cell_top_center.y - clearance - GAP - min_y
	if room < visible_h + _travel:
		_travel = clampf(room - visible_h, MIN_TRAVEL, TRAVEL)
	if room < visible_h + _travel:
		visible_h = maxf(MIN_HEIGHT, room - _travel)
	var h := visible_h / ART_VISIBLE_FRACTION
	var w := h * ART.get_width() / ART.get_height()
	_art.size = Vector2(w, h)
	var top_y := cell_top_center.y - clearance - GAP - ART_BOTTOM * h - _travel
	top_y = maxf(top_y, min_y)
	var new_base := top_y
	var restart := _tween == null or not _tween.is_valid() or not is_equal_approx(new_base, _base_y) or not visible
	_base_y = new_base
	position = Vector2(cell_top_center.x - w * 0.5, 0.0)
	visible = true
	if restart:
		_art.position = Vector2(0.0, _base_y)
		_art.modulate = GLOW_LOW
		_start_tween()


func hide_arrow() -> void:
	_kill_tween()
	visible = false


func is_animating() -> bool:
	return _tween != null and _tween.is_valid() and _tween.is_running()


func _start_tween() -> void:
	_kill_tween()
	var half := CYCLE_SEC * 0.5
	_tween = create_tween().set_loops().set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	_tween.tween_property(_art, "position:y", _base_y + _travel, half)
	_tween.parallel().tween_property(_art, "modulate", GLOW_HIGH, half)
	_tween.tween_property(_art, "position:y", _base_y, half)
	_tween.parallel().tween_property(_art, "modulate", GLOW_LOW, half)


func _kill_tween() -> void:
	if _tween != null and _tween.is_valid():
		_tween.kill()
	_tween = null


func _exit_tree() -> void:
	_kill_tween()
