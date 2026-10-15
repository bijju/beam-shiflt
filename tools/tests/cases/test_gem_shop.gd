extends TestCase
## Gem Shop M1: three entry points, navigation, catalog, Windows-only mock checkout that never touches the wallet,
## and the unavailable state on mobile. See GEM_SHOP.md.

var _online: bool
var _gate: bool
var _backend_before: Variant
var _store_before: Variant


func before_each() -> void:
	_online = InternetManager.is_online
	_gate = InternetManager.gate_passed
	InternetManager.is_online = true
	InternetManager.gate_passed = true
	_backend_before = AdManager._backend
	_store_before = StoreManager._backend


func after_each() -> void:
	InternetManager.is_online = _online
	InternetManager.gate_passed = _gate
	AdManager._backend = _backend_before
	StoreManager._backend = _store_before
	AdManager._sdk_ready = false
	AdManager._rewarded_ready = false
	AdManager._interstitial_ready = false
	AdManager.state = AdManager.State.IDLE
	SaveManager.set_entitlement(StoreConfig.NO_FORCED_ADS, false)
	runner.get_tree().paused = false
	if is_instance_valid(GemShop._instance):
		GemShop._instance.free()
		GemShop._instance = null
	reset_scene()


func _ad_game(level := 3) -> Array:
	var fake := AdBackendFake.new()
	AdManager.use_backend(fake)
	AdManager._sdk_ready = true
	fake.load_rewarded()
	await frames(2)
	AdManager._rewarded_ready = true
	GameManager.start_procedural_level(level)
	await frames(4)
	return [current_scene(), fake]


func _menu() -> Control:
	var s: Control = load("res://scenes/ui/main_menu.tscn").instantiate()
	runner.add_child(s)
	await frames(3)
	return s


func _plus(game: Node) -> Button:
	return game.get_node("SafeMargin/Layout/TopBar/RightSlot/GemChip/ShopButton")


func _texts(root: Node) -> Array[String]:
	var out: Array[String] = []
	for n in root.find_children("*", "Label", true, false):
		out.append(n.text)
	return out


func _grid(game: Node) -> GridManager:
	return game.get_node("%PuzzleGrid")


# --- catalog ---------------------------------------------------------------------------------------------------

func test_pack_quantities_ids_and_badges() -> void:
	var gems: Array[int] = []
	var ids := PackedStringArray()
	for p in GemPackCatalog.PACKS:
		gems.append(p["gems"])
		ids.append(p["id"])
	eq(gems, [100, 300, 750, 1600] as Array[int])
	eq(ids, PackedStringArray(["beamshift_gems_100", "beamshift_gems_300", "beamshift_gems_750", "beamshift_gems_1600"]))
	eq(GemPackCatalog.pack(GemPackCatalog.POWER)["badge"], "POPULAR")
	eq(GemPackCatalog.pack(GemPackCatalog.MEGA)["badge"], "BEST VALUE")
	eq(GemPackCatalog.pack(GemPackCatalog.STARTER)["badge"], "")
	ok(GemPackCatalog.pack("nope").is_empty())
	for id in GemPackCatalog.product_ids():
		ok(not StoreConfig.sells(id), "%s must not reach StoreManager in M1" % id)
	eq(GemShop.format_number(1600), "1,600")
	eq(GemShop.format_number(100), "100")


# --- entry points ----------------------------------------------------------------------------------------------

func test_shop_opens_from_gameplay_and_returns_to_same_state() -> void:
	SaveManager.gems = 45
	var pair := await _ad_game()
	var game: Node = pair[0]
	var before := _grid(game).tile_orientations.duplicate()
	var moves: int = game.moves_used
	_plus(game).pressed.emit()
	await frames(2)
	ok(GemShop.is_open() and game._gem_shop != null)
	ok(game.get_child(game.get_child_count() - 1) is GemShop, "shop is the topmost child")
	game._gem_shop.request_back()
	await frames(3)
	ok(not GemShop.is_open() and game._gem_shop == null)
	eq(_grid(game).tile_orientations, before, "board untouched")
	eq(game.moves_used, moves)
	eq(SaveManager.gems, 45)


func test_shop_opens_from_main_menu_and_closes_back_to_it() -> void:
	var m := await _menu()
	ok(m._shop_button != null and m._shop_button.find_child("Caption", true, false).text == "SHOP")
	for want in ["ContinueButton", "PlayButton", "TutorialButton", "SettingsButton", "AboutButton"]:
		ok(m.find_child(want, true, false) != null, "%s preserved" % want)
	m._shop_button.pressed.emit()
	await frames(2)
	ok(GemShop.is_open() and m._gem_shop != null)
	m._notification(Node.NOTIFICATION_WM_GO_BACK_REQUEST) # Android Back closes the shop, not the app
	await frames(3)
	ok(not GemShop.is_open())
	ok(is_instance_valid(m) and m.is_inside_tree(), "still on the main menu")
	m.queue_free()


func test_main_menu_plates_have_equal_visible_gaps_and_own_their_taps() -> void:
	var m := await _menu()
	var plates: Array[MenuArtButton] = [m._continue_button, m._play_button, m._tutorial_button, m._shop_button]
	var vis: Array[Rect2] = []
	for b in plates:
		var v := b.visible_rect()
		vis.append(Rect2(b.global_position + v.position, v.size))
	var about_v: Rect2 = m._about_button.visible_rect()
	var footer_top: float = m._about_button.global_position.y + about_v.position.y
	var gaps: Array[float] = []
	for i in range(1, plates.size()):
		gaps.append(vis[i].position.y - vis[i - 1].end.y)
	gaps.append(footer_top - vis[plates.size() - 1].end.y)
	for g in gaps:
		ok(absf(g - gaps[0]) <= 1.5 and g > 0.0, "equal visible gaps %s" % [gaps])
	for i in range(1, plates.size()):
		ok(absf(vis[i].size.x - vis[0].size.x) <= vis[0].size.x * 0.01 and absf(vis[i].size.y - vis[0].size.y) <= vis[0].size.y * 0.01, "same visible size %s vs %s" % [vis[i].size, vis[0].size])
		ok(absf(vis[i].get_center().x - vis[0].get_center().x) <= 1.5, "same centre line")
		# plates overlap only transparent padding: the painted bottom edge of the upper plate is never taken by the lower one
		var p := Vector2(vis[i - 1].get_center().x, vis[i - 1].end.y - 2.0)
		ok(plates[i - 1]._has_point(p - plates[i - 1].global_position), "upper plate keeps its own bottom edge")
		ok(not plates[i]._has_point(p - plates[i].global_position), "lower plate does not steal it")
	m.queue_free()


func test_shop_opens_from_insufficient_hint_gems_and_restores_dialog() -> void:
	SaveManager.gems = 5
	var pair := await _ad_game()
	var game: Node = pair[0]
	game._on_hint_pressed()
	await frames(2)
	var dlg: HintAdDialog = game._hint_dialog
	ok(dlg._get_gems_button.visible and dlg._gems_button.disabled)
	ok(not dlg._watch_button.disabled, "rewarded option kept")
	dlg._get_gems_button.pressed.emit()
	await frames(2)
	ok(GemShop.is_open())
	ok(not dlg.visible, "dialog hidden underneath")
	ok(game._hint_dialog == dlg, "dialog state kept")
	game._gem_shop.request_back()
	await frames(3)
	ok(not GemShop.is_open())
	ok(game._hint_dialog == dlg and dlg.visible, "same dialog restored")
	eq(SaveManager.gems, 5, "nothing spent or granted")
	ok(not game._hint_used_this_attempt, "no hint was shown")
	ok(not dlg._watch_button.disabled)


func test_shop_opens_from_insufficient_reset_gems_and_restores_dialog() -> void:
	SaveManager.gems = 10
	var pair := await _ad_game()
	var game: Node = pair[0]
	var grid := _grid(game)
	for i in 2:
		grid._on_orientable_tile_clicked(grid.level_data.get_rotatable_tiles()[0].position)
		game._on_reset_pressed()
	await frames(2)
	var dlg: HintAdDialog = game._reset_dialog
	ok(dlg != null and dlg._get_gems_button.visible)
	var moves: int = game.moves_used
	dlg._get_gems_button.pressed.emit()
	await frames(2)
	ok(GemShop.is_open() and not dlg.visible)
	game._notification(Node.NOTIFICATION_WM_GO_BACK_REQUEST) # Back goes to the shop first
	await frames(3)
	ok(not GemShop.is_open())
	ok(game._reset_dialog == dlg and dlg.visible)
	eq(game.moves_used, moves, "no reset happened")
	eq(SaveManager.gems, 10)
	dlg.cancelled.emit()
	await frames(2)
	ok(game._reset_dialog == null)


func test_get_gems_hidden_when_affordable_and_prices_unchanged() -> void:
	SaveManager.gems = 45
	var pair := await _ad_game()
	var game: Node = pair[0]
	game._on_hint_pressed()
	await frames(2)
	ok(not game._hint_dialog._get_gems_button.visible)
	eq(GemEconomy.HINT_COST, 20)
	eq(GemEconomy.RESET_COST, 30)


func test_rewarded_ad_still_works_after_shop_round_trip() -> void:
	SaveManager.gems = 0
	var pair := await _ad_game()
	var game: Node = pair[0]
	var fake: AdBackendFake = pair[1]
	game._on_hint_pressed()
	await frames(2)
	var dlg: HintAdDialog = game._hint_dialog
	dlg._get_gems_button.pressed.emit()
	await frames(2)
	game._gem_shop.request_back()
	await frames(3)
	dlg._watch_button.pressed.emit()
	await frames(3)
	eq(fake.rewarded_shows, 1, "WATCH AD still starts the rewarded flow")
	eq(SaveManager.gems, 0)


# --- navigation guards -----------------------------------------------------------------------------------------

func test_shop_cannot_open_twice_and_blocks_gameplay_actions() -> void:
	var pair := await _ad_game()
	var game: Node = pair[0]
	_plus(game).pressed.emit()
	_plus(game).pressed.emit()
	game._open_gem_shop()
	await frames(2)
	var shops := game.get_children().filter(func(c: Node) -> bool: return c is GemShop)
	eq(shops.size(), 1, "single instance")
	ok(GemShop.open(game) == null, "static guard refuses a second open")
	var before := _grid(game).tile_orientations.duplicate()
	game._on_hint_pressed()
	game._request_reset()
	game._open_tile_info()
	game._on_pause_pressed()
	await frames(2)
	ok(game._hint_dialog == null and game._reset_dialog == null and game._tile_info_popup == null)
	ok(not runner.get_tree().paused, "no pause")
	eq(_grid(game).tile_orientations, before)
	var shop: GemShop = game._gem_shop
	eq(shop.mouse_filter, Control.MOUSE_FILTER_STOP)
	eq((shop.get_node("Dim") as Control).mouse_filter, Control.MOUSE_FILTER_STOP)
	ok(shop.get_global_rect().encloses(game.get_viewport_rect()), "covers the whole screen")


func test_escape_closes_checkout_then_shop() -> void:
	var m := await _menu()
	m._shop_button.pressed.emit()
	await frames(2)
	var shop: GemShop = m._gem_shop
	shop.find_child("Pack_beamshift_gems_100", true, false).pressed.emit()
	await frames(2)
	ok(shop.has_checkout())
	var esc := InputEventAction.new()
	esc.action = "ui_cancel"
	esc.pressed = true
	shop._input(esc)
	await frames(2)
	ok(shop.has_checkout() and _texts(shop.get_node("Checkout")).has("PURCHASE CANCELLED"), "Escape cancels the mock checkout (message shown)")
	shop._input(esc)
	await frames(2)
	ok(not shop.has_checkout() and GemShop.is_open(), "second Escape dismisses the message")
	shop._input(esc)
	await frames(3)
	ok(not GemShop.is_open(), "third Escape closes the shop")
	m.queue_free()


func test_back_ignored_while_internet_blocked() -> void:
	var m := await _menu()
	m._shop_button.pressed.emit()
	await frames(2)
	InternetManager.is_online = false
	InternetManager.gate_passed = true
	if InternetManager.is_blocking():
		m._gem_shop.request_back()
		ok(GemShop.is_open())
	InternetManager.is_online = true
	m.queue_free()


# --- shop content ----------------------------------------------------------------------------------------------

func test_shop_shows_four_packs_balance_and_gem_icon() -> void:
	SaveManager.gems = 1234
	var m := await _menu()
	m._shop_button.pressed.emit()
	await frames(2)
	var shop: GemShop = m._gem_shop
	var texts := _texts(shop)
	ok(texts.has("GEM SHOP"))
	ok(texts.has("1,234"), "balance mirrors SaveManager.gems")
	for want in ["100 GEMS", "300 GEMS", "750 GEMS", "1,600 GEMS", "POPULAR", "BEST VALUE", "STARTER PACK", "MEGA PACK"]:
		ok(texts.has(want), want)
	eq(shop.find_children("Pack_*", "Button", true, false).size(), 4)
	eq(shop.find_children("PriceNote", "Label", true, false).size(), 4, "every price is marked as a sample")
	ok(shop.find_child("BalanceIcon", true, false) is GemIcon)
	SaveManager.award_level_gems("p|9|6", 10)
	ok(_texts(shop).has("1,244"), "balance follows the wallet")
	m.queue_free()


# --- mock checkout ---------------------------------------------------------------------------------------------

func _sim_shop(m: Control) -> GemShop:
	m._shop_button.pressed.emit()
	await frames(2)
	return m._gem_shop


func _file_state() -> Array:
	var exists := FileAccess.file_exists(SaveManager.SAVE_PATH)
	return [exists, FileAccess.get_file_as_string(SaveManager.SAVE_PATH) if exists else "", SaveManager.gems, SaveManager.gem_rewarded_levels.duplicate(), SaveManager.entitlements.duplicate()]


func test_simulated_success_does_not_touch_wallet_save_or_billing() -> void:
	SaveManager.gems = 77
	SaveManager.save_game()
	var fake_store: Node = load("res://tools/tests/fakes/fake_store_backend.gd").new()
	StoreManager._backend = fake_store
	var state := _file_state()
	var m := await _menu()
	var shop := await _sim_shop(m)
	ok(shop.backend is GemPurchaseBackendSim and shop.backend.is_simulation())
	ok(_texts(shop).has("DEV ONLY - SIMULATED CHECKOUT\nNo real payment. No gems are added."))
	shop.find_child("Pack_beamshift_gems_750", true, false).pressed.emit()
	await frames(2)
	var checkout := shop.get_node("Checkout")
	var t := _texts(checkout)
	ok(t.has("MOCK CHECKOUT") and t.has("DEV ONLY - NOT A REAL PURCHASE"))
	ok(t.has("Power Pack\n750 GEMS"), "selected pack named")
	checkout.find_child("SimulateSuccessButton", true, false).pressed.emit()
	await frames(2)
	t = _texts(shop.get_node("Checkout"))
	ok(t.has("SIMULATED SUCCESS"), "success message")
	ok(t.has("DEV ONLY - NOT A REAL PURCHASE"))
	eq(SaveManager.gems, 77, "wallet unchanged")
	eq(_file_state(), state, "no save written, no transaction")
	eq(fake_store.purchases.size(), 0, "no StoreManager purchase")
	eq(fake_store.restores, 0)
	shop.get_node("Checkout").find_child("OkButton", true, false).pressed.emit()
	await frames(2)
	ok(not shop.has_checkout() and GemShop.is_open(), "back on the shop")
	fake_store.free()
	m.queue_free()


func test_simulated_cancel_does_not_touch_wallet() -> void:
	SaveManager.gems = 12
	SaveManager.save_game()
	var state := _file_state()
	var m := await _menu()
	var shop := await _sim_shop(m)
	shop.find_child("Pack_beamshift_gems_100", true, false).pressed.emit()
	await frames(2)
	shop.get_node("Checkout").find_child("CancelButton", true, false).pressed.emit()
	await frames(2)
	ok(_texts(shop.get_node("Checkout")).has("PURCHASE CANCELLED"))
	eq(SaveManager.gems, 12)
	eq(_file_state(), state)
	m.queue_free()


func test_checkout_blocks_second_pack_and_closes_with_back() -> void:
	var m := await _menu()
	var shop := await _sim_shop(m)
	var sim := shop.backend as GemPurchaseBackendSim
	shop.find_child("Pack_beamshift_gems_300", true, false).pressed.emit()
	await frames(2)
	shop._on_pack_pressed("beamshift_gems_1600")
	eq(shop._checkout_pack["gems"], 300, "second pack ignored while checkout is open")
	shop.request_back() # Back = cancel the mock
	await frames(2)
	ok(_texts(shop.get_node("Checkout")).has("PURCHASE CANCELLED"))
	ok(sim._pending == "")
	m.queue_free()


# --- mobile / production safety --------------------------------------------------------------------------------

func test_mobile_has_no_simulation_and_shows_unavailable() -> void:
	for os_name in ["Android", "iOS", "Linux", "macOS", "Web"]:
		var b := GemPurchaseBackend.create(os_name)
		ok(b is GemPurchaseBackendUnavailable, "%s -> unavailable" % os_name)
		ok(not b.is_simulation() and not b.is_available())
	ok(GemPurchaseBackend.create("Windows") is GemPurchaseBackendSim)
	SaveManager.gems = 33
	var state := _file_state()
	var m := await _menu()
	var shop := GemShop.open(m, GemPurchaseBackend.create("Android"))
	await frames(2)
	ok(_texts(shop).has("Gem purchases are not available yet."))
	ok(not _texts(shop).has("DEV ONLY - SIMULATED CHECKOUT\nNo real payment. No gems are added."))
	shop.find_child("Pack_beamshift_gems_100", true, false).pressed.emit()
	await frames(2)
	var checkout := shop.get_node("Checkout")
	ok(_texts(checkout).has("NOT AVAILABLE YET"))
	ok(checkout.find_child("SimulateSuccessButton", true, false) == null, "no simulation controls on mobile")
	ok(not _texts(checkout).has("DEV ONLY - NOT A REAL PURCHASE") and not _texts(checkout).has("SIMULATED SUCCESS"))
	eq(SaveManager.gems, 33)
	eq(_file_state(), state)
	m.queue_free()


func test_shop_code_never_credits_gems_or_calls_billing() -> void:
	var banned := ["award_level_gems", "spend_gems", "SaveManager.gems =", "SaveManager.gems +=", "save_game", "StoreManager", "AdManager",
			"PlayBilling", "StoreKit", "ClassDB", "Engine.get_singleton", "gems +="]
	for path in ["res://scripts/ui/gem_shop.gd", "res://scripts/ui/gem_pack_card.gd", "res://scripts/ui/gem_plus_button.gd",
			"res://scripts/store/gem_pack_catalog.gd", "res://scripts/store/gem_purchase_backend.gd",
			"res://scripts/store/gem_purchase_backend_sim.gd", "res://scripts/store/gem_purchase_backend_unavailable.gd"]:
		var code := ""
		for line in FileAccess.get_file_as_string(path).split("\n"):
			if not line.strip_edges().begins_with("##") and not line.strip_edges().begins_with("#"):
				code += line + "\n"
		for b in banned:
			ok(not code.contains(b), "%s must not contain %s" % [path, b])
	# The mock is only ever constructed by the factory's explicit Windows branch.
	for path in ["res://scripts/ui/main_menu.gd", "res://scripts/gameplay/game.gd", "res://scripts/ui/hint_ad_dialog.gd"]:
		ok(not FileAccess.get_file_as_string(path).contains("GemPurchaseBackendSim"), path)


# --- HUD -------------------------------------------------------------------------------------------------------

func test_hud_plus_button_has_no_overlap_and_chip_stays_transparent() -> void:
	SaveManager.gems = 45
	var pair := await _ad_game()
	var game: Node = pair[0]
	var chip: Control = game.get_node("SafeMargin/Layout/TopBar/RightSlot/GemChip")
	var plus := _plus(game)
	ok(chip.visible and plus.visible)
	eq(chip.mouse_filter, Control.MOUSE_FILTER_IGNORE)
	eq(plus.mouse_filter, Control.MOUSE_FILTER_STOP)
	var rect := chip.get_global_rect()
	ok(game.get_node("SafeMargin/Layout/TopBar").get_global_rect().encloses(rect), "inside the top HUD")
	ok(rect.encloses(plus.get_global_rect()), "plus inside the chip")
	for n in ["%BackButton", "%InfoButton", "%LevelLabel", "%MovesLabel"]:
		ok(not rect.intersects((game.get_node(n) as Control).get_global_rect()), "gem chip + plus do not overlap %s" % n)
	ok(plus.size.x >= 60.0 and plus.size.y >= 50.0, "comfortable hit area")


func test_no_plus_in_tutorial() -> void:
	GameManager.start_tutorial(1)
	await frames(4)
	ok(not _plus(current_scene()).is_visible_in_tree())
