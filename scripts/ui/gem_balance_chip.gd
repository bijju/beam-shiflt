class_name GemBalanceChip
extends HBoxContainer
## HUD gem balance: icon + number, right-aligned. Follows SaveManager.gems_changed itself, so a spend or an
## award updates it without game.gd touching it. Input-transparent (never competes with HUD buttons).

signal shop_requested

var _label: Label


func _ready() -> void:
	name = "GemChip"
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	alignment = BoxContainer.ALIGNMENT_END
	add_theme_constant_override("separation", 8)
	var icon := GemIcon.new()
	icon.custom_minimum_size = Vector2(42, 42)
	add_child(icon)
	_label = Label.new()
	_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_label.add_theme_color_override("font_color", HudShapes.TEXT_MAIN)
	_label.add_theme_font_override("font", BeamUI.FONT_BOLD)
	_label.add_theme_font_size_override("font_size", 38)
	_label.add_theme_constant_override("outline_size", 0)
	_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	add_child(_label)
	var plus := GemPlusButton.new() # the only interactive child; the chip itself stays input-transparent
	plus.pressed.connect(func() -> void: shop_requested.emit())
	add_child(plus)
	SaveManager.gems_changed.connect(_on_gems_changed)
	_on_gems_changed(SaveManager.gems)


func _on_gems_changed(balance: int) -> void:
	_label.text = str(balance)
