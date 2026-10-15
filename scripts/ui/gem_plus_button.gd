class_name GemPlusButton
extends Button
## Compact "+" beside the HUD gem balance (opens the Gem Shop). Drawn natively in the Design 1 style; the button rect is
## wider than the glyph so the touch area stays comfortable inside the slim header.

const GLYPH := 40.0


func _init() -> void:
	name = "ShopButton"
	text = ""
	flat = true
	focus_mode = Control.FOCUS_NONE
	custom_minimum_size = Vector2(64, 50)
	var empty := StyleBoxEmpty.new()
	for s in ["normal", "hover", "pressed", "disabled", "focus", "hover_pressed"]:
		add_theme_stylebox_override(s, empty)
	resized.connect(queue_redraw)
	button_down.connect(queue_redraw)
	button_up.connect(queue_redraw)


func _draw() -> void:
	var r := Rect2((size - Vector2(GLYPH, GLYPH)) * 0.5, Vector2(GLYPH, GLYPH))
	var c := GLYPH * 0.28
	var pts := HudShapes.polygon(HudShapes.Shape.CHAMFER, r, Vector4(c, c * 0.5, c, c * 0.5))
	var fill := HudShapes.FILL_PRESSED if is_pressed() else HudShapes.FILL
	HudShapes.draw_panel(self, pts, fill, Color(1.0, 0.62, 0.2), 0.8, 2.0)
	var mid := r.get_center()
	var arm := GLYPH * 0.24
	draw_line(mid + Vector2(-arm, 0), mid + Vector2(arm, 0), HudShapes.TEXT_MAIN, 4.0, true)
	draw_line(mid + Vector2(0, -arm), mid + Vector2(0, arm), HudShapes.TEXT_MAIN, 4.0, true)
