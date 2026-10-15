class_name GemShop
extends Control
## Gem Shop (M1): full-screen modal listing the proposed gem packs, plus a Windows-only MOCK checkout. UI only.
## Reads the balance from SaveManager.gems (the one wallet) and NEVER writes it: no purchase path in M1 credits gems,
## saves a transaction or calls a store SDK. Billing sits behind GemPurchaseBackend (see GEM_SHOP.md for M2-M4).
## Owners (game.gd, main_menu.gd) open it through GemShop.open() and react to `closed`; only one instance can exist.

signal closed

const NODE_NAME := "GemShop"
const PACK_ICON_PX := [72.0, 88.0, 104.0, 120.0]
const ORANGE := Color(1.0, 0.62, 0.2)

static var _instance: GemShop = null

var backend: GemPurchaseBackend
var coordinator: GemPurchaseCoordinator
var _done := false
var _balance_label: Label
var _checkout: Control = null
var _checkout_is_mock := false
var _checkout_pack: Dictionary = {}
var _notice_label: Label


## Opens the shop above everything currently in `parent`. Returns null if one is already open (no duplicates) or the
## connectivity gate is up.
static func open(parent: Node, backend_override: GemPurchaseBackend = null) -> GemShop:
	if is_open() or InternetManager.is_blocking():
		return null
	var shop := GemShop.new()
	shop.backend = backend_override if backend_override != null else GemPurchaseBackend.create()
	shop.coordinator = GemPurchaseCoordinator.acquire(shop.backend)
	parent.add_child(shop) # last child: above HUD, dialogs and pause menu
	return shop


static func is_open() -> bool:
	return is_instance_valid(_instance) and not _instance._done and not _instance.is_queued_for_deletion()


static func format_number(n: int) -> String:
	var s := str(n)
	var out := ""
	for i in s.length():
		if i > 0 and (s.length() - i) % 3 == 0:
			out += ","
		out += s[i]
	return out


func _ready() -> void:
	_instance = self
	name = NODE_NAME
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	var bg := ColorRect.new()
	bg.name = "Dim"
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	bg.color = Color(0.015, 0.025, 0.05, 1.0)
	bg.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(bg)
	var safe := SafeAreaMargin.new()
	safe.horizontal_margin_override = BeamUI.SCREEN_MARGIN
	safe.vertical_margin_override = 24.0
	safe.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	safe.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(safe)
	var col := VBoxContainer.new()
	col.mouse_filter = Control.MOUSE_FILTER_IGNORE
	col.add_theme_constant_override("separation", 22)
	safe.add_child(col)
	col.add_child(_build_header())
	col.add_child(_build_balance_panel())
	_notice_label = _text("Notice", "", 28, ORANGE)
	_notice_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_notice_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	col.add_child(_notice_label)
	var scroll := ScrollContainer.new()
	scroll.name = "Scroll"
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	col.add_child(scroll)
	var list := VBoxContainer.new()
	list.name = "Packs"
	list.mouse_filter = Control.MOUSE_FILTER_IGNORE
	list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	list.add_theme_constant_override("separation", 24)
	scroll.add_child(list)
	for i in GemPackCatalog.PACKS.size():
		var pack: Dictionary = GemPackCatalog.PACKS[i]
		var live := coordinator.localized_price(pack["id"])
		var card := GemPackCard.new()
		card.setup(pack, live if live != "" else pack["placeholder_price"], live == "", PACK_ICON_PX[i])
		card.pressed.connect(_on_pack_pressed.bind(pack["id"]))
		list.add_child(card)
	var foot := _text("Footnote", "Sample prices and pack labels are shop-design placeholders. Final prices will come from Google Play / the App Store.", 24, Color(0.62, 0.72, 0.84))
	foot.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	foot.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	col.add_child(foot)
	backend.purchase_pending.connect(_on_purchase_pending)
	backend.purchase_cancelled.connect(_on_purchase_cancelled)
	if backend is GemPurchaseBackendSim:
		(backend as GemPurchaseBackendSim).simulated_result.connect(_on_simulated_result)
	coordinator.purchase_failed.connect(_on_purchase_failed)
	coordinator.purchase_rejected.connect(_on_purchase_rejected)
	coordinator.recovery_required.connect(_on_recovery_required)
	coordinator.purchase_completed.connect(_on_purchase_completed)
	coordinator.state_changed.connect(_on_coordinator_state)
	if coordinator.state == GemPurchaseState.S.IDLE:
		coordinator.load_products()
	_refresh_notice()
	SaveManager.gems_changed.connect(_on_gems_changed)
	AudioManager.play_ui_popup()


func _exit_tree() -> void:
	if _instance == self:
		_instance = null


func _build_header() -> Control:
	var header := HBoxContainer.new()
	header.name = "Header"
	header.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var back := HudButton.new()
	back.name = "BackButton"
	back.icon_kind = "back"
	back.icon_fraction = 0.55
	back.custom_minimum_size = Vector2(UIConstants.MIN_TOUCH_TARGET, UIConstants.MIN_TOUCH_TARGET)
	back.pressed.connect(request_back)
	header.add_child(back)
	var title := Label.new()
	title.name = "Title"
	title.text = "GEM SHOP"
	title.theme_type_variation = &"TitleLabel"
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	header.add_child(title)
	var pad := Control.new()
	pad.mouse_filter = Control.MOUSE_FILTER_IGNORE
	pad.custom_minimum_size = back.custom_minimum_size
	header.add_child(pad)
	return header


func _build_balance_panel() -> Control:
	var panel := HudPanel.new()
	panel.name = "BalancePanel"
	panel.custom_minimum_size = Vector2(0, 110)
	var row := HBoxContainer.new()
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	row.add_theme_constant_override("separation", 16)
	panel.add_child(row)
	row.add_child(_text("BalanceCaption", "YOUR GEMS", 34, HudShapes.TEXT_CYAN))
	var icon := GemIcon.new()
	icon.name = "BalanceIcon"
	icon.custom_minimum_size = Vector2(60, 60)
	row.add_child(icon)
	_balance_label = _text("BalanceLabel", format_number(SaveManager.gems), 58, HudShapes.TEXT_MAIN)
	row.add_child(_balance_label)
	return panel


func _text(node_name: String, value: String, size_px: int, color: Color) -> Label:
	var l := Label.new()
	l.name = node_name
	l.text = value
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	l.add_theme_font_override("font", BeamUI.FONT_BOLD)
	l.add_theme_font_size_override("font_size", size_px)
	l.add_theme_color_override("font_color", color)
	l.add_theme_constant_override("outline_size", 0)
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	return l


func _on_gems_changed(balance: int) -> void:
	_balance_label.text = format_number(balance)


func _on_pack_pressed(product_id: String) -> void:
	if _done or _checkout != null or InternetManager.is_blocking():
		return
	AudioManager.play_ui_button_press()
	_checkout_pack = GemPackCatalog.pack(product_id)
	coordinator.request_purchase(product_id)


# --- mock checkout / result overlay (one at a time) --------------------------------------------------------

func _on_purchase_pending(_id: String) -> void:
	_show_checkout()


func _on_purchase_failed(_id: String, reason: String) -> void:
	if reason == "billing_disabled":
		_show_message("NOT AVAILABLE YET", "Gem purchases are not available yet. Nothing was charged.", false)
	else:
		_show_message("PURCHASE FAILED", "The purchase could not be completed. If you were charged it will be finalized automatically.", false)


## A duplicate tap ("busy") is ignored silently; an unfinished earlier purchase is explained.
func _on_purchase_rejected(_id: String, reason: String) -> void:
	if reason == "recovery_pending":
		_show_message("FINALIZING PURCHASE", "A previous purchase is still being finalized. Please try again shortly.", false)


func _on_recovery_required(_key: String, _reason: String) -> void:
	_show_message("FINALIZING PURCHASE", "Your purchase is being finalized. Gems appear once it is confirmed.", false)


func _on_purchase_completed(_id: String, simulated: bool) -> void:
	if not simulated:
		_show_message("PURCHASE COMPLETE", "Thank you! Your gem balance is shown above.", false)


func _on_coordinator_state(_old: GemPurchaseState.S, _new: GemPurchaseState.S) -> void:
	_refresh_notice()


func _refresh_notice() -> void:
	var s := coordinator.state
	var text := ""
	if backend.is_simulation():
		text = "DEV ONLY - SIMULATED CHECKOUT\nNo real payment. No gems are added."
	elif not coordinator.adapter.is_enabled():
		text = "Gem purchases are not available yet."
	elif s == GemPurchaseState.S.LOADING_PRODUCTS:
		text = "Loading store..."
	elif s in [GemPurchaseState.S.PURCHASING, GemPurchaseState.S.PENDING, GemPurchaseState.S.VERIFYING, GemPurchaseState.S.DELIVERING]:
		text = "Processing your purchase..."
	elif s == GemPurchaseState.S.RECOVERY_REQUIRED:
		text = "A previous purchase is being finalized."
	_notice_label.text = text
	_notice_label.visible = text != ""


func _on_purchase_cancelled(_id: String) -> void:
	_show_message("PURCHASE CANCELLED", "Simulated purchase cancelled. No gems were added.", true)


func _on_simulated_result(_id: String, success: bool) -> void:
	if success:
		_show_message("SIMULATED SUCCESS", "This was a test only. No gems were added and nothing was saved.", true)


func _open_overlay(title_text: String, dev_tag: bool) -> VBoxContainer:
	_close_checkout()
	_checkout = Control.new()
	_checkout.name = "Checkout"
	_checkout.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_checkout.mouse_filter = Control.MOUSE_FILTER_STOP
	var dim := ColorRect.new()
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.color = Color(0, 0.02, 0.08, 0.85)
	dim.mouse_filter = Control.MOUSE_FILTER_STOP
	_checkout.add_child(dim)
	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_checkout.add_child(center)
	var panel := PanelContainer.new()
	panel.theme_type_variation = &"DialogPanel"
	panel.custom_minimum_size = Vector2(minf(900.0, get_viewport_rect().size.x - 2.0 * BeamUI.SCREEN_MARGIN), 0)
	center.add_child(panel)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 22)
	panel.add_child(box)
	var title := Label.new()
	title.name = "Title"
	title.text = title_text
	title.theme_type_variation = &"TitleLabel"
	title.add_theme_font_size_override("font_size", 52)
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	box.add_child(title)
	if dev_tag:
		var tag := _text("DevTag", "DEV ONLY - NOT A REAL PURCHASE", 28, ORANGE)
		tag.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		box.add_child(tag)
	add_child(_checkout)
	return box


func _show_checkout() -> void:
	var box := _open_overlay("MOCK CHECKOUT", true)
	_checkout_is_mock = true
	var line := _text("PackLine", "%s\n%s GEMS" % [_checkout_pack["name"], format_number(_checkout_pack["gems"])], 44, HudShapes.TEXT_MAIN)
	line.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	box.add_child(line)
	var price := _text("PriceLine", "%s  (sample price)" % _checkout_pack["placeholder_price"], 34, ORANGE)
	price.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	box.add_child(price)
	var ok := _button("SimulateSuccessButton", "SIMULATE SUCCESS", &"")
	ok.pressed.connect(_on_simulate.bind(true))
	box.add_child(ok)
	var cancel := _button("CancelButton", "CANCEL", &"SecondaryButton")
	cancel.pressed.connect(_on_simulate.bind(false))
	box.add_child(cancel)


func _show_message(title_text: String, body: String, dev_tag: bool) -> void:
	var box := _open_overlay(title_text, dev_tag)
	_checkout_is_mock = false
	var l := _text("Message", body, 34, HudShapes.TEXT_MAIN)
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(l)
	var ok := _button("OkButton", "OK", &"")
	ok.pressed.connect(_close_checkout)
	box.add_child(ok)


func _button(node_name: String, label: String, variation: StringName) -> Button:
	var b := Button.new()
	b.name = node_name
	b.text = label
	if variation != &"":
		b.theme_type_variation = variation
	b.custom_minimum_size = Vector2(0, UIConstants.MIN_TOUCH_TARGET)
	b.add_theme_font_size_override("font_size", 40)
	return b


func _on_simulate(success: bool) -> void:
	if InternetManager.is_blocking() or not (backend is GemPurchaseBackendSim):
		return
	AudioManager.play_ui_button_press()
	(backend as GemPurchaseBackendSim).finish(success)


func _close_checkout() -> void:
	if _checkout != null:
		remove_child(_checkout) # detach now so a replacement overlay can take the "Checkout" name
		_checkout.queue_free()
		_checkout = null
		_checkout_is_mock = false


## Android Back / Escape / header Back: an open mock checkout is cancelled, any other overlay is dismissed, and only
## with no overlay does the shop itself close.
func request_back() -> void:
	if _done or InternetManager.is_blocking():
		return
	if _checkout != null:
		if _checkout_is_mock and backend is GemPurchaseBackendSim:
			(backend as GemPurchaseBackendSim).finish(false)
		else:
			_close_checkout()
		return
	_done = true
	AudioManager.play_ui_back()
	closed.emit()
	queue_free()


func _input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_cancel"):
		get_viewport().set_input_as_handled()
		request_back()


func has_checkout() -> bool:
	return _checkout != null
