class_name HudButton
extends Button
## Gameplay HUD button in the Clean Minimal Sci-Fi style (D137): natively drawn angular body (HudShapes) + a native
## icon, an optional caption and an optional INFORMATIONAL gem cost (never spends anything; the real spend stays in
## game.gd / the choice popup). Replaces the art-PNG buttons in the gameplay HUD. Touch target = the button rect.

@export var shape := HudShapes.Shape.CHAMFER
@export var icon_kind := ""
@export var icon_node_name := "Icon"
@export var caption := ""
## Gem cost shown under the caption; < 0 hides it. Informational only.
@export var cost := -1:
	set(v):
		cost = v
		if _cost_row != null:
			_cost_row.visible = cost >= 0
			_cost_label.text = str(cost)
## Icon-only buttons (Back / Info): icon side as a fraction of the button's short side.
@export var icon_fraction := 0.5

var glyph: HudIcon
var _content: HBoxContainer
var _caption_label: Label
var _cost_row: HBoxContainer
var _cost_label: Label
var _gem: GemIcon


func _ready() -> void:
	text = ""
	flat = true
	focus_mode = Control.FOCUS_NONE
	var empty := StyleBoxEmpty.new()
	for s in ["normal", "hover", "pressed", "disabled", "focus", "hover_pressed"]:
		add_theme_stylebox_override(s, empty)
	_content = HBoxContainer.new()
	_content.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_content.alignment = BoxContainer.ALIGNMENT_CENTER
	_content.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(_content)
	glyph = HudIcon.new()
	glyph.name = icon_node_name
	glyph.kind = icon_kind
	glyph.pivot_offset = Vector2.ZERO
	_content.add_child(glyph)
	if caption != "":
		var col := VBoxContainer.new()
		col.mouse_filter = Control.MOUSE_FILTER_IGNORE
		col.alignment = BoxContainer.ALIGNMENT_CENTER
		col.add_theme_constant_override("separation", 0)
		_content.add_child(col)
		_caption_label = _make_label(caption, HudShapes.TEXT_MAIN)
		col.add_child(_caption_label)
		_cost_row = HBoxContainer.new()
		_cost_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_cost_row.add_theme_constant_override("separation", 6)
		_cost_row.visible = cost >= 0
		col.add_child(_cost_row)
		_gem = GemIcon.new()
		_cost_row.add_child(_gem)
		_cost_label = _make_label(str(maxi(cost, 0)), HudShapes.TEXT_CYAN)
		_cost_row.add_child(_cost_label)
	resized.connect(_relayout)
	_relayout()


func _make_label(t: String, col: Color) -> Label:
	var l := Label.new()
	l.text = t
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	l.add_theme_font_override("font", BeamUI.FONT_BOLD)
	l.add_theme_color_override("font_color", col)
	l.add_theme_constant_override("outline_size", 0)
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	return l


func _relayout() -> void:
	var h := size.y
	if h <= 0.0 or glyph == null:
		return
	if caption == "":
		var side := minf(size.x, h) * icon_fraction
		glyph.custom_minimum_size = Vector2(side, side)
	else:
		glyph.custom_minimum_size = Vector2(h * 0.54, h * 0.54)
		_content.add_theme_constant_override("separation", int(h * 0.14))
		_caption_label.add_theme_font_size_override("font_size", int(h * 0.30))
		_cost_label.add_theme_font_size_override("font_size", int(h * 0.26))
		_gem.custom_minimum_size = Vector2(h * 0.26, h * 0.26)
	queue_redraw()


func _draw() -> void:
	var mode := get_draw_mode()
	var down := mode == DRAW_PRESSED or mode == DRAW_HOVER_PRESSED
	var hover := mode == DRAW_HOVER or mode == DRAW_HOVER_PRESSED
	var edge := HudShapes.EDGE_BRIGHT if (down or hover) else HudShapes.EDGE
	var fill := HudShapes.FILL_PRESSED if down else (HudShapes.FILL_HOVER if hover else HudShapes.FILL)
	if disabled:
		edge = Color(edge, 0.35)
		fill = Color(fill, 0.55)
	var inset := HudShapes.BORDER_W + 2.0
	var r := Rect2(Vector2(inset, inset), size - Vector2(inset, inset) * 2.0)
	var h := r.size.y
	var cuts := Vector4(h * 0.30, h * 0.30, h * 0.30, h * 0.30)
	if shape == HudShapes.Shape.HEX:
		cuts = Vector4(h * 0.34, 0, 0, 0)
	elif shape == HudShapes.Shape.CHAMFER:
		cuts = Vector4(h * 0.32, h * 0.18, h * 0.32, h * 0.18)
	HudShapes.draw_panel(self, HudShapes.polygon(shape, r, cuts), fill, edge, 1.6 if down else 1.0)
