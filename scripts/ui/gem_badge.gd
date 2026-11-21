class_name GemBadge
extends Control
## Gem balance badge drawn on the Undo button (D119). Procedural drawing only: there is no gem art,
## and generated art is never used. Input-transparent; game.gd sets `count`/`affordable`.

const GEM_COLOR := Color(0.38, 0.92, 1.0)
const GEM_EDGE := Color(0.85, 1.0, 1.0)
const LOW_COLOR := Color(1.0, 0.42, 0.42)
const PILL_COLOR := Color(0.03, 0.06, 0.12, 0.88)

var count: int = 0:
	set(v):
		count = v
		queue_redraw()
var affordable: bool = true:
	set(v):
		affordable = v
		queue_redraw()

var _shake_tween: Tween
## Drawing offset only, so a shake never fights the anchor layout.
var _shake_x: float = 0.0:
	set(v):
		_shake_x = v
		queue_redraw()


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	resized.connect(queue_redraw)


func _draw() -> void:
	draw_set_transform(Vector2(_shake_x, 0.0))
	var h := size.y
	var rect := Rect2(Vector2.ZERO, size)
	var accent := GEM_COLOR if affordable else LOW_COLOR
	draw_style_box(_pill(accent), rect)
	var c := Vector2(h * 0.55, h * 0.5)
	var r := h * 0.3
	var gem := PackedVector2Array([c + Vector2(0, -r), c + Vector2(r * 0.8, 0), c + Vector2(0, r), c + Vector2(-r * 0.8, 0)])
	draw_colored_polygon(gem, accent)
	draw_polyline(PackedVector2Array([gem[0], gem[1], gem[2], gem[3], gem[0]]), GEM_EDGE, maxf(1.0, h * 0.04), true)
	var font := get_theme_default_font()
	var fs := int(h * 0.6)
	var text := str(count)
	var tw := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x
	var left := h * 1.0
	var x := left + maxf(0.0, (size.x - left - h * 0.25 - tw) * 0.5)
	draw_string(font, Vector2(x, h * 0.5 + fs * 0.36), text, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, Color.WHITE if affordable else LOW_COLOR)


func _pill(accent: Color) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = PILL_COLOR
	sb.border_color = accent
	sb.set_border_width_all(maxi(1, int(size.y * 0.06)))
	sb.set_corner_radius_all(int(size.y * 0.5))
	return sb


## "Not enough gems": a short horizontal shake.
func shake() -> void:
	if _shake_tween != null and _shake_tween.is_valid():
		_shake_tween.kill()
	_shake_tween = create_tween()
	for dx in [10.0, -10.0, 6.0, -6.0, 0.0]:
		_shake_tween.tween_property(self, "_shake_x", dx, 0.045)
