class_name HintAdDialog
extends Control
## Choice popup for the two paid actions (Hint, Reset Moves): USE N GEMS or WATCH AD, closed by the Tile
## Information X (no Cancel button). Purely presentational: it only emits `confirmed` (WATCH AD), `gems_confirmed`
## (USE GEMS) and `cancelled` (X / Android Back / the notice's OK); game.gd owns the wallet and the rewarded flow.
## Modal (the dim swallows every tap) and sits in the normal scene tree, so the InternetBlocker (layer 128)
## covers and pauses it; its handlers also refuse to act while the blocker is active.

signal confirmed
signal cancelled
signal gems_confirmed
## GET GEMS (shown only while the balance is short): the owner opens the Gem Shop and keeps this dialog suspended.
signal get_gems_requested

## Copy defaults to the Hint; the Reset (RESET_TITLE/RESET_CHOICE_BODY) and the "ad not available" notice
## (info_only: an OK button that emits `cancelled`) reuse it. gem_cost == 0 is the ad-only layout.
const HINT_TITLE := "HINT"
const HINT_BODY := "Reveal the next move with gems or by watching a short ad."
const RESET_TITLE := "RESET MOVES"
const RESET_BODY := "Watch a short ad to reset this level."
const RESET_CHOICE_BODY := "Reset your moves with gems or by watching a short ad."
const WATCH_ART := preload("res://assets/ui/ad_confirmation/bs_btn_watch_ad.png")
## Alpha-visible bounds of the PNG (normalized, alpha > 16).
const WATCH_RECT := Rect2(0.0525, 0.0677, 0.8936, 0.8909)
const DECISION_WIDTH := 400.0
const PANEL_WIDTH := 900.0
const ACTION_ART := preload("res://assets/ui/dialogs/bs_btn_dialog_action.png")
## Alpha-visible bounds of the PNG (normalized); the transparent glow padding is not part of the button.
const ACTION_RECT := Rect2(0.0170, 0.1561, 0.9650, 0.6713)
const ACTION_WIDTH := 390.0
const ACTION_ASPECT := 4.3

var title_text := HINT_TITLE
var body_text := HINT_BODY
var info_only := false
## Gem mode (gem_cost > 0): adds a USE GEMS option above WATCH AD. Each option is disabled, with a reason line, when
## it cannot be used (balance short / no ad ready); the dialog itself never touches the wallet or ads.
var gem_cost := 0
var gem_balance := 0
var ad_available := true

var _done := false
var _close_button: SettingsArtButton
var _ok_button: SettingsArtButton
var _watch_button: SettingsArtButton
var _gems_button: SettingsArtButton
var _get_gems_button: SettingsArtButton
var _balance_label: Label
var _suspended := false
var _status_label: Label


func _ready() -> void:
	name = "HintAdDialog"
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	var dim := ColorRect.new()
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.color = Color(0, 0.02, 0.08, 0.85)
	dim.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(dim)
	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(center)
	var panel := PanelContainer.new()
	panel.theme_type_variation = &"DialogPanel"
	panel.custom_minimum_size = Vector2(minf(PANEL_WIDTH, get_viewport_rect().size.x - 2.0 * BeamUI.SCREEN_MARGIN), 0)
	center.add_child(panel)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 24)
	panel.add_child(box)
	_build_header(box)
	var body := Label.new()
	body.text = body_text
	body.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	body.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	body.add_theme_font_size_override("font_size", 36)
	box.add_child(body)
	if info_only:
		_ok_button = _make_button("OK", _cancel)
		_ok_button.name = "OkButton"
		_ok_button.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
		box.add_child(_ok_button)
		BeamButtonGlow.attach(_ok_button)
		return
	if gem_cost > 0:
		_build_gem_option(box)
	_watch_button = SettingsArtButton.new()
	_watch_button.name = "WatchAdButton"
	_watch_button.art = WATCH_ART
	_watch_button.content_rect = WATCH_RECT
	_watch_button.display_width = DECISION_WIDTH
	_watch_button.accessibility_name = "WATCH AD" # baked-label art: no drawn text doubling it
	_watch_button.min_height = UIConstants.MIN_TOUCH_TARGET
	_watch_button.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	_watch_button.pressed.connect(_confirm)
	box.add_child(_watch_button)
	BeamButtonGlow.attach(_watch_button)
	if gem_cost > 0:
		_watch_button.disabled = not ad_available
		_build_status(box)
		_update_status()


## Title centred between a spacer and the Tile Information X (same art, size and position as that popup).
func _build_header(box: VBoxContainer) -> void:
	var header := HBoxContainer.new()
	header.name = "Header"
	box.add_child(header)
	var pad := Control.new()
	pad.custom_minimum_size = Vector2(TileInfoPopup.CLOSE_SIZE, 0)
	pad.mouse_filter = Control.MOUSE_FILTER_IGNORE
	header.add_child(pad)
	var title := Label.new()
	title.name = "Title"
	title.text = title_text
	title.theme_type_variation = &"TitleLabel"
	title.add_theme_font_size_override("font_size", 56)
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title.autowrap_mode = TextServer.AUTOWRAP_OFF
	title.clip_text = true
	header.add_child(title)
	_close_button = SettingsArtButton.new()
	_close_button.name = "CloseButton"
	_close_button.art = TileInfoPopup.CLOSE_ART
	_close_button.content_rect = TileInfoPopup.CLOSE_RECT
	_close_button.display_width = TileInfoPopup.CLOSE_SIZE
	_close_button.min_height = UIConstants.MIN_TOUCH_TARGET # art matches Tile Information; the tap area is touch-sized
	_close_button.accessibility_name = "Close"
	_close_button.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_close_button.pressed.connect(_cancel)
	header.add_child(_close_button)
	BeamButtonGlow.attach(_close_button)


## Balance line + the USE GEMS button, above WATCH AD.
func _build_gem_option(box: VBoxContainer) -> void:
	var balance_row := HBoxContainer.new()
	balance_row.name = "BalanceRow"
	balance_row.alignment = BoxContainer.ALIGNMENT_CENTER
	balance_row.add_theme_constant_override("separation", 10)
	var icon := GemIcon.new()
	icon.custom_minimum_size = Vector2(44, 44)
	balance_row.add_child(icon)
	var bal := Label.new()
	bal.name = "BalanceLabel"
	bal.text = "Your gems: %d" % gem_balance
	_balance_label = bal
	bal.add_theme_font_size_override("font_size", 38)
	balance_row.add_child(bal)
	box.add_child(balance_row)
	_gems_button = _make_button("USE %d GEMS" % gem_cost, _use_gems)
	_gems_button.name = "UseGemsButton"
	_gems_button.accessibility_name = "USE GEMS"
	_gems_button.disabled = gem_balance < gem_cost
	_gems_button.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	box.add_child(_gems_button)
	BeamButtonGlow.attach(_gems_button)
	_get_gems_button = _make_button("GET GEMS", _request_gems)
	_get_gems_button.name = "GetGemsButton"
	_get_gems_button.accessibility_name = "GET GEMS"
	_get_gems_button.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	_get_gems_button.visible = gem_balance < gem_cost
	box.add_child(_get_gems_button)
	BeamButtonGlow.attach(_get_gems_button, BeamButtonGlow.RED_ORANGE)


func _build_status(box: VBoxContainer) -> void:
	_status_label = Label.new()
	_status_label.name = "StatusLabel"
	_status_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_status_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_status_label.add_theme_font_size_override("font_size", 30)
	_status_label.add_theme_color_override("font_color", Color(1.0, 0.78, 0.45, 1.0))
	box.add_child(_status_label)


func _update_status() -> void:
	if _status_label == null:
		return
	var lines: Array[String] = []
	if gem_balance < gem_cost:
		lines.append("Not enough gems - you need %d." % gem_cost)
	if not ad_available:
		lines.append("No ad is available right now.")
	_status_label.text = "\n".join(lines)
	_status_label.visible = not lines.is_empty()


## Art-backed action button with a drawn label. The button keeps a touch-sized height even though the visible art is
## shorter, so taps never need to hit the art.
func _make_button(text: String, handler: Callable) -> SettingsArtButton:
	var b := SettingsArtButton.new()
	b.art = ACTION_ART
	b.content_rect = ACTION_RECT
	b.display_width = ACTION_WIDTH
	b.label_text = text
	b.label_font_size = BeamUI.dialog_button_font_size(get_viewport().get_visible_rect().size.x, ACTION_WIDTH / ACTION_ASPECT)
	b.label_color = Color(0.92, 0.97, 1.0, 1.0)
	b.pressed.connect(handler)
	b.min_height = UIConstants.MIN_TOUCH_TARGET
	return b


func _request_gems() -> void:
	if _done or _suspended or InternetManager.is_blocking():
		return
	AudioManager.play_ui_button_press()
	get_gems_requested.emit()


## Hidden and input-dead while the Gem Shop is on top; everything else (state, choices, ad availability) is kept.
func set_suspended(value: bool) -> void:
	_suspended = value
	visible = not value


## After the shop closes: re-reads the wallet value the owner passes in. Never spends or retries anything.
func refresh_balance(balance: int) -> void:
	gem_balance = balance
	if _balance_label != null:
		_balance_label.text = "Your gems: %d" % gem_balance
		_gems_button.disabled = gem_balance < gem_cost
		_get_gems_button.visible = gem_balance < gem_cost
		_update_status()


func _use_gems() -> void:
	if _done or _suspended or InternetManager.is_blocking() or gem_cost <= 0 or gem_balance < gem_cost:
		return
	_done = true
	AudioManager.play_ui_button_press()
	gems_confirmed.emit()


func _confirm() -> void:
	if _done or _suspended or InternetManager.is_blocking() or (gem_cost > 0 and not ad_available):
		return
	_done = true
	AudioManager.play_ui_button_press()
	confirmed.emit()


func _cancel() -> void:
	if _done or _suspended or InternetManager.is_blocking():
		return
	_done = true
	AudioManager.play_ui_button_press()
	cancelled.emit()


## Escape (desktop) = the X, same as Tile Information.
func _input(event: InputEvent) -> void:
	if not _suspended and event.is_action_pressed("ui_cancel"):
		get_viewport().set_input_as_handled()
		_cancel()


## Android Back while the dialog is open = the X.
func request_cancel() -> void:
	_cancel()
