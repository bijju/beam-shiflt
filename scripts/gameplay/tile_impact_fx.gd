class_name TileImpactFX
extends Node2D
## One-shot cosmetic effect for splitter, blocker and target hits - same
## architecture as LaserMirrorImpactFX / Era2ActivationFX (CLAUDE.md rule 14):
## GridManager decides when/where to spawn it from the ALREADY-computed
## simulation result; this node only draws, is input-transparent and frees
## itself. One _draw() + one Tween, no textures, no particle nodes.
##   SPLITTER: two opposing-ish energy streaks along the pass-through and
##             the branch direction, with a short contact flash.
##   BLOCKER:  a flat flash on the face the beam hit, fading quickly.
##   TARGET:   a stronger ring plus radiating star sparkles.
##   PULSE:    VFX-2 activation pulse - a soft expanding ring with a brief
##             central glow, for Switch / Gate / Fusion / Beam Receiver. TARGET
##             draws the very same ring (_draw_pulse) and adds its sparkles on
##             top, so every activation reads as one family of animation.

enum Kind { SPLITTER, BLOCKER, TARGET, PULSE }

const DURATION := {Kind.SPLITTER: 0.30, Kind.BLOCKER: 0.22, Kind.TARGET: 0.45, Kind.PULSE: 0.40}
const CYAN := Color(0.55, 0.95, 1.0)

var cell_size: float = 64.0
var kind: Kind = Kind.SPLITTER
var beam_color: GridTypes.BeamColor = GridTypes.BeamColor.WHITE
## Unit-axis directions used by SPLITTER (both outputs) and BLOCKER (index 0 = beam travel direction).
var directions: Array[Vector2] = []

var progress: float = 0.0:
	set(value):
		progress = value
		queue_redraw()

var _color: Color
var _sparkle_count: int = 6


func _ready() -> void:
	var mat := CanvasItemMaterial.new()
	mat.blend_mode = CanvasItemMaterial.BLEND_MODE_ADD
	material = mat
	_color = GridTypes.beam_color_to_render_color(beam_color).lerp(Color.WHITE, 0.35)
	_sparkle_count = maxi(3, roundi(6 * VfxSettings.density()))
	var tween := create_tween()
	tween.tween_property(self, "progress", 1.0, DURATION[kind])
	tween.tween_callback(queue_free)


func _draw() -> void:
	var t := progress
	var out_t := 1.0 - pow(1.0 - t, 3.0)
	match kind:
		Kind.SPLITTER:
			_draw_splitter(t, out_t)
		Kind.BLOCKER:
			_draw_blocker(t, out_t)
		Kind.TARGET:
			_draw_target(t, out_t)
		Kind.PULSE:
			_draw_pulse(t, out_t, 0.40)


func _flash(radius: float, life: float) -> void:
	if life <= 0.0:
		return
	var a := life * life
	draw_circle(Vector2.ZERO, radius, Color(_color.r, _color.g, _color.b, 0.22 * a))
	draw_circle(Vector2.ZERO, radius * 0.5, Color(_color.r, _color.g, _color.b, 0.5 * a))
	draw_circle(Vector2.ZERO, radius * 0.22, Color(1, 1, 1, 0.9 * a))


func _draw_splitter(t: float, out_t: float) -> void:
	_flash(cell_size * 0.2, clampf(1.0 - t / 0.4, 0.0, 1.0))
	var alpha := pow(1.0 - t, 1.2)
	var width := maxf(2.0, cell_size * 0.06)
	for dir in directions:
		var head := dir * cell_size * lerpf(0.08, 0.42, out_t)
		var tail := dir * cell_size * lerpf(0.0, 0.2, out_t)
		draw_line(tail, head, Color(_color.r, _color.g, _color.b, alpha * 0.35), width * 2.4, true)
		draw_line(tail, head, Color(CYAN.r, CYAN.g, CYAN.b, alpha), width, true)
		draw_circle(head, width * 0.8, Color(1, 1, 1, alpha))


func _draw_blocker(t: float, out_t: float) -> void:
	# Drawn at the cell centre; the flat bar sits on the face the beam hit.
	var travel: Vector2 = directions[0] if not directions.is_empty() else Vector2.ZERO
	var alpha := pow(1.0 - t, 1.6)
	if alpha <= 0.01:
		return
	var face := -travel * cell_size * 0.4
	var along := travel.orthogonal() * cell_size * lerpf(0.18, 0.34, out_t)
	var width := maxf(3.0, cell_size * 0.07)
	draw_line(face - along, face + along, Color(_color.r, _color.g, _color.b, alpha * 0.4), width * 2.2, true)
	draw_line(face - along, face + along, Color(1, 1, 1, alpha * 0.85), width, true)
	_flash_at(face, cell_size * 0.12, alpha)


func _flash_at(center: Vector2, radius: float, a: float) -> void:
	draw_circle(center, radius, Color(_color.r, _color.g, _color.b, 0.35 * a))
	draw_circle(center, radius * 0.45, Color(1, 1, 1, 0.8 * a))


## Shared by PULSE and TARGET: central glow that fades by 35%, one ring that
## expands to `max_r` cell-fractions (inside the cell, so the tile symbol is
## never covered for long - the glow is gone before the ring is wide).
func _draw_pulse(t: float, out_t: float, max_r: float) -> void:
	_flash(cell_size * 0.26, clampf(1.0 - t / 0.35, 0.0, 1.0))
	var alpha := pow(1.0 - t, 1.2)
	var radius := cell_size * lerpf(0.1, max_r, out_t)
	var width := maxf(2.5, cell_size * lerpf(0.08, 0.02, t))
	draw_arc(Vector2.ZERO, radius, 0.0, TAU, 40, Color(_color.r, _color.g, _color.b, alpha), width, true)
	draw_arc(Vector2.ZERO, radius, 0.0, TAU, 40, Color(1, 1, 1, alpha * 0.3), width * 2.4, true)


func _draw_target(t: float, out_t: float) -> void:
	_draw_pulse(t, out_t, 0.46)
	var alpha := pow(1.0 - t, 1.2)
	# Four-point star sparkles: rotate slowly so the burst reads as twinkling.
	var star_len := cell_size * 0.09 * (1.0 - t * 0.5)
	for i in _sparkle_count:
		var angle := TAU * i / _sparkle_count + t * 0.8
		var c := Vector2.from_angle(angle) * cell_size * lerpf(0.12, 0.4, out_t)
		var col := Color(1, 1, 1, alpha) if i % 2 == 0 else Color(_color.r, _color.g, _color.b, alpha)
		draw_line(c - Vector2(star_len, 0), c + Vector2(star_len, 0), col, 2.0, true)
		draw_line(c - Vector2(0, star_len), c + Vector2(0, star_len), col, 2.0, true)
