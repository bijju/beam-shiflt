class_name HintRing
extends TutorialHighlight
## Global Hint ring: the tutorial ring's square, but blinking fast between a bright cyan-blue and a dim
## blue with a soft outer glow for as long as the hint is visible (no timeout; GridManager.clear_hint_cell()
## hides it on the next tile interaction). Cosmetic only; input-transparent (inherited).

const BLINK_HZ := 3.5
const BRIGHT := Color(0.25, 0.85, 1.0, 1.0)
const DIM := Color(0.08, 0.3, 0.75, 0.55)

var _t0_msec := 0


func _notification(what: int) -> void:
	if what == NOTIFICATION_VISIBILITY_CHANGED and visible:
		_t0_msec = Time.get_ticks_msec()


## Restart the blink phase (a repeat Hint on the same cell).
func restart_anim() -> void:
	_t0_msec = Time.get_ticks_msec()


func is_blinking() -> bool:
	return visible


func _draw() -> void:
	var elapsed := (Time.get_ticks_msec() - _t0_msec) / 1000.0
	var k := 0.5 + 0.5 * sin(elapsed * TAU * BLINK_HZ)
	var col := DIM.lerp(BRIGHT, k)
	var half := BORDER_WIDTH * 0.5
	var rect := Rect2(Vector2(half, half), size - Vector2(BORDER_WIDTH, BORDER_WIDTH))
	# Glow: wider, fainter strokes underneath the crisp one (inward, so it stays inside the padded node).
	for i in 3:
		var w := BORDER_WIDTH + float(i + 1) * 3.0
		var r := rect.grow(-float(i + 1) * 1.5)
		draw_rect(r, Color(col.r, col.g, col.b, col.a * 0.16), false, w)
	draw_rect(rect, col, false, BORDER_WIDTH)
