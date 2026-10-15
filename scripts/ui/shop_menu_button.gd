class_name ShopMenuButton
extends MenuArtButton
## Main Menu SHOP entry. Reuses the TUTORIALS plate (frame, glow, press/disabled look from MenuArtButton) with its baked
## lettering removed (bs_btn_shop_blank.png); "SHOP" is a Label so the other three buttons stay untouched.
## Opens the Gem Shop through main_menu.gd.

const BLANK_ART := preload("res://assets/ui/buttons/bs_btn_shop_blank.png")
const LETTER_OUTLINE := Color(0.05, 0.22, 0.55, 0.95)

var _caption: Label


func _init() -> void:
	name = "ShopButton"
	art = BLANK_ART
	content_rect = Rect2(0.0148, 0.1497, 0.9704, 0.7170)


func _ready() -> void:
	super._ready()
	_caption = Label.new()
	_caption.name = "Caption"
	_caption.text = "SHOP"
	_caption.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_caption.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_caption.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_caption.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_caption.add_theme_font_override("font", BeamUI.FONT_BOLD)
	_caption.add_theme_color_override("font_color", Color.WHITE)
	_caption.add_theme_color_override("font_outline_color", LETTER_OUTLINE)
	_caption.add_theme_color_override("font_shadow_color", Color(0.3, 0.7, 1.0, 0.55))
	_caption.add_theme_constant_override("shadow_offset_y", 3)
	add_child(_caption)
	resized.connect(_fit_caption)
	button_down.connect(_sync_caption)
	button_up.connect(_sync_caption)
	_fit_caption()


func plate_height(width: float) -> float:
	return width / art_aspect()


func _fit_art() -> void:
	var extra := maxf(plate_height(size.x) - size.y, 0.0)
	_art_rect.offset_top = -extra * 0.5
	_art_rect.offset_bottom = extra * 0.5
	_art_rect.pivot_offset = _art_rect.size * 0.5


func _fit_caption() -> void:
	if _caption == null:
		return
	_fit_art()
	var h := plate_height(size.x) * content_rect.size.y
	_caption.add_theme_font_size_override("font_size", int(h * 0.50))
	_caption.add_theme_constant_override("outline_size", maxi(int(h * 0.05), 2))
	_caption.pivot_offset = _caption.size * 0.5
	_sync_caption()


func _sync_caption() -> void:
	if _caption == null:
		return
	var down := is_pressed()
	_caption.scale = Vector2.ONE * (PRESSED_SCALE if down else 1.0)
	_caption.modulate = PRESSED_MODULATE if down else Color.WHITE
