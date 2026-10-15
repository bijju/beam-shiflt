class_name GemPackCard
extends Button
## One purchasable gem pack in the shop: angular HUD-style plate (HudShapes), gem icon, name, quantity, price and an
## optional design badge. The whole card is the touch target; children are input-transparent.

const ORANGE := Color(1.0, 0.62, 0.2)
const HEIGHT := 232.0

var pack_id := ""
var _badge := ""
var _hover := false


func setup(pack: Dictionary, price_text: String, price_is_placeholder: bool, icon_px: float) -> void:
	pack_id = pack["id"]
	_badge = pack["badge"]
	name = "Pack_%s" % pack_id
	custom_minimum_size = Vector2(0, HEIGHT)
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	flat = true
	text = ""
	focus_mode = Control.FOCUS_NONE
	var empty := StyleBoxEmpty.new()
	for s in ["normal", "hover", "pressed", "disabled", "focus", "hover_pressed"]:
		add_theme_stylebox_override(s, empty)
	var row := HBoxContainer.new()
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	row.offset_left = 30.0
	row.offset_right = -30.0
	row.add_theme_constant_override("separation", 26)
	add_child(row)
	var icon_box := CenterContainer.new()
	icon_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	icon_box.custom_minimum_size = Vector2(128, 0)
	row.add_child(icon_box)
	var icon := GemIcon.new()
	icon.name = "Icon"
	icon.custom_minimum_size = Vector2(icon_px, icon_px)
	icon_box.add_child(icon)
	var texts := VBoxContainer.new()
	texts.mouse_filter = Control.MOUSE_FILTER_IGNORE
	texts.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	texts.alignment = BoxContainer.ALIGNMENT_CENTER
	texts.add_theme_constant_override("separation", 0)
	row.add_child(texts)
	texts.add_child(_label("Name", String(pack["name"]).to_upper(), 34, HudShapes.TEXT_CYAN))
	texts.add_child(_label("Gems", "%s GEMS" % GemShop.format_number(pack["gems"]), 58, HudShapes.TEXT_MAIN))
	var price_col := VBoxContainer.new()
	price_col.mouse_filter = Control.MOUSE_FILTER_IGNORE
	price_col.alignment = BoxContainer.ALIGNMENT_CENTER
	price_col.add_theme_constant_override("separation", 0)
	row.add_child(price_col)
	var price := _label("Price", price_text, 52, ORANGE)
	price.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	price_col.add_child(price)
	if price_is_placeholder:
		var note := _label("PriceNote", "SAMPLE PRICE", 22, Color(ORANGE, 0.75))
		note.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		price_col.add_child(note)
	if _badge != "":
		var tag := _label("Badge", _badge, 24, Color(0.05, 0.07, 0.12))
		tag.set_anchors_preset(Control.PRESET_TOP_RIGHT)
		tag.grow_horizontal = Control.GROW_DIRECTION_BEGIN
		tag.offset_top = 12.0
		tag.offset_right = -44.0
		tag.add_theme_stylebox_override("normal", _badge_box())
		add_child(tag)
	resized.connect(queue_redraw)
	mouse_entered.connect(_set_hover.bind(true))
	mouse_exited.connect(_set_hover.bind(false))
	button_down.connect(queue_redraw)
	button_up.connect(queue_redraw)


func _set_hover(v: bool) -> void:
	_hover = v
	queue_redraw()


func _label(node_name: String, text_value: String, size_px: int, color: Color) -> Label:
	var l := Label.new()
	l.name = node_name
	l.text = text_value
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	l.add_theme_font_override("font", BeamUI.FONT_BOLD)
	l.add_theme_font_size_override("font_size", size_px)
	l.add_theme_color_override("font_color", color)
	l.add_theme_constant_override("outline_size", 0)
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	return l


func _badge_box() -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = ORANGE
	sb.set_corner_radius_all(4)
	sb.content_margin_left = 14
	sb.content_margin_right = 14
	sb.content_margin_top = 2
	sb.content_margin_bottom = 2
	return sb


func _draw() -> void:
	var inset := HudShapes.BORDER_W
	var r := Rect2(Vector2(inset, inset), size - Vector2(inset, inset) * 2.0)
	var c := r.size.y * 0.2
	var pts := HudShapes.polygon(HudShapes.Shape.CHAMFER, r, Vector4(c, c * 0.5, c, c * 0.5))
	var fill := HudShapes.FILL_PRESSED if is_pressed() else (HudShapes.FILL_HOVER if _hover else HudShapes.FILL)
	var edge := ORANGE if _badge != "" else HudShapes.EDGE
	HudShapes.draw_panel(self, pts, Color(fill, 0.94), edge, 1.2 if _badge != "" else 0.8)
