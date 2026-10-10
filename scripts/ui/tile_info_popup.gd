class_name TileInfoPopup
extends Control
## "TILE INFORMATION" legend. Built from the level that is loaded at the moment it opens (see
## TileInfoRegistry.entries_for_level), so it can never show stale or future-level tiles. Purely
## presentational: modal (the dim swallows every tap), emits `closed`, and never touches GridManager
## state, moves, saves, hints or ads. game.gd owns its lifecycle (one instance at a time).
## Sits in the normal scene tree, so the InternetBlocker covers it; handlers refuse while it is active.

signal closed

const CLOSE_ART := preload("res://assets/ui/tile_info/bs_btn_tile_info_close.png")
## Alpha-visible bounds of the PNG (normalized, alpha > 16).
const CLOSE_RECT := Rect2(0.0429, 0.0416, 0.9135, 0.9152)
const CLOSE_SIZE := 120.0
const PANEL_WIDTH := 960.0
const PREVIEW_PX := 100.0
## Font sizes (was title 52 / name 40 / description 32; +12% / +20% / +28% for Android legibility).
const TITLE_FONT := 58
const NAME_FONT := 48
const DESC_FONT := 41
## Fraction of the logical viewport height the panel may occupy; the list scrolls beyond it.
const MAX_HEIGHT_FRACTION := 0.82

var _level: LevelData
var _done := false
var _scroll: ScrollContainer
var _list: VBoxContainer
var _header: Control
var _panel: PanelContainer


func setup(level: LevelData) -> void:
	_level = level


func _ready() -> void:
	name = "TileInfoPopup"
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	var dim := ColorRect.new()
	dim.name = "Dim"
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.color = Color(0, 0.02, 0.08, 0.8)
	dim.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(dim)
	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(center)
	_panel = PanelContainer.new()
	_panel.name = "Panel"
	_panel.theme_type_variation = &"DialogPanel"
	_panel.custom_minimum_size = Vector2(minf(PANEL_WIDTH, get_viewport_rect().size.x - 2.0 * BeamUI.SCREEN_MARGIN), 0)
	center.add_child(_panel)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 18)
	_panel.add_child(box)

	_header = HBoxContainer.new()
	_header.name = "Header"
	box.add_child(_header)
	var pad := Control.new() # balances the close button so the title stays optically centred
	pad.custom_minimum_size = Vector2(CLOSE_SIZE, 0)
	pad.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_header.add_child(pad)
	var title := Label.new()
	title.name = "Title"
	title.text = "TILE INFORMATION"
	title.theme_type_variation = &"TitleLabel"
	title.add_theme_font_size_override("font_size", TITLE_FONT)
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title.autowrap_mode = TextServer.AUTOWRAP_OFF
	title.clip_text = true
	_header.add_child(title)
	var close := SettingsArtButton.new()
	close.name = "CloseButton"
	close.art = CLOSE_ART
	close.content_rect = CLOSE_RECT
	close.display_width = CLOSE_SIZE
	close.min_height = CLOSE_SIZE
	close.accessibility_name = "Close"
	close.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	close.pressed.connect(request_close)
	_header.add_child(close)
	BeamButtonGlow.attach(close)

	_scroll = ScrollContainer.new()
	_scroll.name = "Scroll"
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	box.add_child(_scroll)
	_list = VBoxContainer.new()
	_list.name = "List"
	_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_list.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_list.add_theme_constant_override("separation", 0)
	_scroll.add_child(_list)
	_populate()
	_list.minimum_size_changed.connect(_fit_scroll)
	get_viewport().size_changed.connect(_fit_scroll)
	_fit_scroll()


func _populate() -> void:
	var entries := TileInfoRegistry.entries_for_level(_level)
	for i in entries.size():
		if i > 0:
			var line := ColorRect.new()
			line.name = "Divider"
			line.color = Color(BeamUI.CYAN.r, BeamUI.CYAN.g, BeamUI.CYAN.b, 0.28)
			line.custom_minimum_size = Vector2(0, 2)
			line.mouse_filter = Control.MOUSE_FILTER_IGNORE
			_list.add_child(line)
		_list.add_child(_make_row(entries[i]))


func _make_row(entry: Dictionary) -> Control:
	var row := HBoxContainer.new()
	row.name = "Row_%s" % entry["name"]
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_theme_constant_override("separation", 26)
	var margin := MarginContainer.new()
	margin.mouse_filter = Control.MOUSE_FILTER_IGNORE
	margin.add_theme_constant_override("margin_top", 22)
	margin.add_theme_constant_override("margin_bottom", 22)
	margin.add_child(row)
	margin.name = "RowMargin"
	margin.set_meta("tile_type", entry["type"])
	var holder := Control.new()
	holder.name = "Preview"
	holder.custom_minimum_size = Vector2(PREVIEW_PX, PREVIEW_PX)
	holder.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	holder.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(holder)
	var preview := TileInfoRegistry.make_preview(entry["sample"], PREVIEW_PX)
	if preview != null:
		holder.add_child(preview)
	else:
		push_warning("TileInfoPopup: no preview for tile type %d" % entry["type"])
	var texts := VBoxContainer.new()
	texts.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	texts.mouse_filter = Control.MOUSE_FILTER_IGNORE
	texts.add_theme_constant_override("separation", 6)
	row.add_child(texts)
	var name_label := Label.new()
	name_label.name = "Name"
	name_label.text = entry["name"]
	name_label.add_theme_font_override("font", BeamUI.FONT_BOLD)
	name_label.add_theme_font_size_override("font_size", NAME_FONT)
	name_label.add_theme_color_override("font_color", BeamUI.CYAN_BRIGHT)
	texts.add_child(name_label)
	var desc := Label.new()
	desc.name = "Description"
	desc.text = entry["text"]
	desc.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	desc.add_theme_font_size_override("font_size", DESC_FONT)
	desc.add_theme_constant_override("line_spacing", 6)
	desc.add_theme_color_override("font_color", BeamUI.TEXT)
	desc.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	texts.add_child(desc)
	return margin


## Grows the list viewport to its content, capped so the panel (header + list) stays inside the screen.
func _fit_scroll() -> void:
	if _scroll == null or _list == null:
		return
	var screen_h := get_viewport_rect().size.y
	var header_h := _header.get_combined_minimum_size().y
	var chrome := header_h + 18.0 + 2.0 * 40.0 # separation + panel content margins (generous)
	var max_h := maxf(200.0, screen_h * MAX_HEIGHT_FRACTION - chrome)
	_scroll.custom_minimum_size.y = minf(_list.get_combined_minimum_size().y, max_h)


## Back / Escape / CLOSE. Idempotent; refuses while the connectivity gate is up.
func request_close() -> void:
	if _done or InternetManager.is_blocking():
		return
	_done = true
	AudioManager.play_ui_back()
	closed.emit()


func _input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_cancel"):
		get_viewport().set_input_as_handled()
		request_close()


## Number of legend rows (test/diagnostic helper).
func row_count() -> int:
	var n := 0
	for c in _list.get_children():
		if c.has_meta("tile_type"):
			n += 1
	return n


func scroll_container() -> ScrollContainer:
	return _scroll
