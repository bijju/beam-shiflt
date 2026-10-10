class_name BoardCelebrationFX
extends Node2D
## VFX-4: short level-completion celebration - an energy band sweeping down the
## board plus a soft halo around every activated Target. Cosmetic only: spawned by
## GridManager exactly once per solve (the same `is_solved` edge that emits
## level_solved), positioned at the board origin, input-transparent, one _draw()
## + one Tween, frees itself. It runs INSIDE game.gd's existing
## LEVEL_COMPLETE_DELAY window, so it never delays the popup, saves or progression.
## A Target that has just played its VFX-2 activation effect on the solving tap
## gets its halo only after that effect has finished (never two overlapping effects).

const DURATION_FULL := 0.75
const DURATION_REDUCED := 0.6
const TARGET_FX_DURATION := 0.45 # TileImpactFX.DURATION[TARGET]
const HALO_LIFE := 0.5 # seconds

var cell_size: float = 64.0
var board_size: Vector2 = Vector2.ZERO
## {pos: Vector2 (local centre), color: Color, delay: float seconds}
var targets: Array = []

var progress: float = 0.0:
	set(value):
		progress = value
		queue_redraw()

var duration: float = DURATION_FULL


static func duration_for_current_level() -> float:
	return DURATION_REDUCED if VfxSettings.level == VfxSettings.Level.REDUCED else DURATION_FULL


func _ready() -> void:
	var mat := CanvasItemMaterial.new()
	mat.blend_mode = CanvasItemMaterial.BLEND_MODE_ADD
	material = mat
	duration = duration_for_current_level()
	var tween := create_tween()
	tween.tween_property(self, "progress", 1.0, duration)
	tween.tween_callback(queue_free)


func _draw() -> void:
	var t := progress
	_draw_sweep(t)
	_draw_halos(t)


func _draw_sweep(t: float) -> void:
	var sweep_t := clampf(t / 0.7, 0.0, 1.0)
	var fade := 1.0 - smoothstep(0.7, 1.0, t)
	if fade <= 0.0 or board_size.y <= 0.0:
		return
	var half := cell_size * 1.1
	var centre_y := lerpf(-half, board_size.y + half, 1.0 - pow(1.0 - sweep_t, 2.0))
	var strips := 4 if VfxSettings.level == VfxSettings.Level.REDUCED else 10
	var strip_h := half * 2.0 / strips
	for i in strips:
		var u := (i + 0.5) / strips * 2.0 - 1.0 # -1..1 across the band
		var y0 := clampf(centre_y - half + i * strip_h, 0.0, board_size.y)
		var y1 := clampf(centre_y - half + (i + 1) * strip_h, 0.0, board_size.y)
		if y1 - y0 <= 0.0:
			continue
		var a := pow(1.0 - absf(u), 1.6) * 0.22 * fade
		draw_rect(Rect2(0.0, y0, board_size.x, y1 - y0), Color(0.45, 0.9, 1.0, a))
	if centre_y >= 0.0 and centre_y <= board_size.y:
		draw_line(Vector2(0, centre_y), Vector2(board_size.x, centre_y), Color(0.85, 1.0, 1.0, 0.35 * fade), maxf(2.0, cell_size * 0.03), true)


func _draw_halos(t: float) -> void:
	var elapsed := t * duration
	for entry in targets:
		var local := (elapsed - float(entry["delay"])) / HALO_LIFE
		if local <= 0.0 or local >= 1.0:
			continue
		var env := sin(local * PI)
		var c: Color = entry["color"].lerp(Color.WHITE, 0.3)
		var centre: Vector2 = entry["pos"]
		draw_circle(centre, cell_size * 0.72, Color(c.r, c.g, c.b, 0.07 * env))
		if VfxSettings.level != VfxSettings.Level.REDUCED:
			draw_circle(centre, cell_size * 0.52, Color(c.r, c.g, c.b, 0.10 * env))
		draw_circle(centre, cell_size * 0.34, Color(c.r, c.g, c.b, 0.12 * env))
