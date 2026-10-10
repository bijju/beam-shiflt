class_name RotationFeedbackFX
extends Node2D
## VFX-5: tile-rotation feedback - a short glow flash plus (FULL only) four corner
## brackets that contract past the cell frame and settle back (a "snap"). It is a
## separate overlay node: the tile itself (its hitbox, scale, rotation, art and
## orientation) is never touched. GridManager spawns it only from the accepted-tap
## path and keeps ONE node per cell - a repeated tap on the same cell restarts it
## instead of stacking Tweens.

const DURATION_FULL := 0.18
const DURATION_REDUCED := 0.12
const GLOW := Color(0.45, 0.92, 1.0)

var cell_size: float = 64.0

var progress: float = 1.0:
	set(value):
		progress = value
		queue_redraw()

var _tween: Tween


static func duration_for_current_level() -> float:
	return DURATION_REDUCED if VfxSettings.level == VfxSettings.Level.REDUCED else DURATION_FULL


func _ready() -> void:
	var mat := CanvasItemMaterial.new()
	mat.blend_mode = CanvasItemMaterial.BLEND_MODE_ADD
	material = mat


## Starts (or restarts) the effect; any previous Tween is killed first so rapid taps never stack.
func play() -> void:
	if _tween != null and _tween.is_valid():
		_tween.kill()
	progress = 0.0
	_tween = create_tween()
	_tween.tween_property(self, "progress", 1.0, duration_for_current_level())
	_tween.tween_callback(queue_free)


func _draw() -> void:
	var p := progress
	if p >= 1.0:
		return
	var fade := 1.0 - p
	var half := cell_size * 0.5
	# Glow flash: stays inside the cell and fades out fast so the tile symbol is never hidden.
	var inset := cell_size * 0.1
	draw_rect(Rect2(Vector2(-half + inset, -half + inset), Vector2(cell_size - inset * 2.0, cell_size - inset * 2.0)), Color(GLOW.r, GLOW.g, GLOW.b, 0.20 * fade * fade))
	draw_circle(Vector2.ZERO, cell_size * 0.22, Color(1, 1, 1, 0.16 * fade * fade))
	if VfxSettings.level == VfxSettings.Level.REDUCED:
		return
	# Snap: brackets start just outside the settled frame, overshoot inward, then rest.
	var back := 1.0 + 2.70158 * pow(p - 1.0, 3.0) + 1.70158 * pow(p - 1.0, 2.0) # easeOutBack
	var reach := half * 0.88 * lerpf(1.1, 1.0, back)
	var arm := cell_size * 0.2
	var width := maxf(2.0, cell_size * 0.03)
	var col := Color(GLOW.r, GLOW.g, GLOW.b, 0.85 * fade)
	for sx in [-1.0, 1.0]:
		for sy in [-1.0, 1.0]:
			var corner := Vector2(sx * reach, sy * reach)
			draw_line(corner, corner - Vector2(sx * arm, 0.0), col, width, true)
			draw_line(corner, corner - Vector2(0.0, sy * arm), col, width, true)
