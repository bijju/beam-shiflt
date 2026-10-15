extends TestCase
## Desktop / editor UI parity: with no injected backend (the real desktop default) AdManager runs the simulated
## backend, so Hint and the paid Reset open the same gem/ad popups as mobile. Simulated ads never charge gems and
## grant only from the reward callback. Mobile selection is asserted structurally (platform gate).

var _online: bool
var _gate: bool
var _backend_before: Variant


func before_each() -> void:
	_online = InternetManager.is_online
	_gate = InternetManager.gate_passed
	InternetManager.is_online = true
	InternetManager.gate_passed = true
	_backend_before = AdManager._backend


func after_each() -> void:
	InternetManager.is_online = _online
	InternetManager.gate_passed = _gate
	AdManager._backend = _backend_before
	AdManager._sdk_ready = false
	AdManager._rewarded_ready = false
	AdManager._interstitial_ready = false
	AdManager.state = AdManager.State.IDLE
	SaveManager.set_entitlement(StoreConfig.NO_FORCED_ADS, false)
	runner.get_tree().paused = false
	reset_scene()


## Fresh simulated backend exactly as AdManager._ready builds it on desktop, loaded and ready.
func _sim_game(scenario := "reward", level := 3) -> Array:
	var sim := AdBackendDesktopSim.new()
	sim.set_scenario(scenario)
	AdManager.use_backend(sim)
	AdManager.initialize_ads()
	await frames(3)
	GameManager.start_procedural_level(level)
	await frames(4)
	return [current_scene(), sim]


func _tap_one(game: Node) -> void:
	var grid: GridManager = game.get_node("%PuzzleGrid")
	grid._on_orientable_tile_clicked(grid.level_data.get_rotatable_tiles()[0].position)


func _open_paid_reset(game: Node) -> void:
	_tap_one(game)
	game._on_reset_pressed() # the first Reset is free
	_tap_one(game)
	game._on_reset_pressed()
	await frames(2)


func _texts(node: Node) -> Array[String]:
	var out: Array[String] = []
	for n in node.find_children("*", "Label", true, false):
		out.append(n.text)
	return out


func test_desktop_default_backend_is_the_simulation() -> void:
	eq(AdConfig.platform(), "", "tests run on desktop")
	ok(AdConfig.desktop_simulation_active())
	ok(AdManager._backend is AdBackendDesktopSim, "AdManager._ready selected the simulated backend")
	ok(AdManager.hint_requires_ad() and AdManager.reset_requires_ad())


func test_mobile_never_selects_the_simulation() -> void:
	# desktop_simulation_active() is gated on platform() == "", which Android/iOS never satisfy.
	var src := FileAccess.get_file_as_string("res://scripts/ads/ad_config.gd")
	ok(src.contains('platform() == ""'))
	var mgr := FileAccess.get_file_as_string("res://scripts/managers/ad_manager.gd")
	ok(mgr.contains("AdBackendAdMob.new()"), "mobile backend line unchanged")
	eq(mgr.count("AdBackendDesktopSim.new()"), 1)
	ok(mgr.find("desktop_simulation_active()") < mgr.find("AdBackendAdMob.new()"))


func test_hint_popup_appears_on_desktop() -> void:
	SaveManager.gems = 45
	var pair := await _sim_game()
	var game: Node = pair[0]
	game._on_hint_pressed()
	await frames(2)
	var dlg: HintAdDialog = game._hint_dialog
	ok(dlg != null, "Hint opens the popup, not a free hint")
	var t := _texts(dlg)
	ok(t.has("HINT") and t.has("Your gems: 45") and t.has("USE 20 GEMS"), str(t))
	ok(dlg._watch_button != null and not dlg._watch_button.disabled)
	ok(dlg._close_button != null)


func test_paid_reset_popup_appears_and_first_reset_is_free() -> void:
	SaveManager.gems = 100
	var pair := await _sim_game()
	var game: Node = pair[0]
	_tap_one(game)
	game._on_reset_pressed()
	ok(game._reset_dialog == null, "first Reset is free")
	eq(game.moves_used, 0)
	_tap_one(game)
	game._on_reset_pressed()
	await frames(2)
	var dlg: HintAdDialog = game._reset_dialog
	ok(dlg != null)
	var t := _texts(dlg)
	ok(t.has("RESET MOVES") and t.has("Your gems: 100") and t.has("USE 30 GEMS"), str(t))


func test_gem_spend_on_desktop() -> void:
	SaveManager.gems = 50
	var pair := await _sim_game()
	var game: Node = pair[0]
	await _open_paid_reset(game)
	game._reset_dialog._gems_button.pressed.emit()
	await frames(3)
	eq(SaveManager.gems, 20)
	eq(game.moves_used, 0)
	game._on_hint_pressed()
	await frames(2)
	ok(not game._hint_dialog._gems_button.disabled, "20 gems left is exactly enough")
	game._hint_dialog._gems_button.pressed.emit()
	await frames(3)
	eq(SaveManager.gems, 0)


func test_simulated_reward_resets_and_never_charges_gems() -> void:
	SaveManager.gems = 40
	var pair := await _sim_game("reward")
	var game: Node = pair[0]
	var sim: AdBackendDesktopSim = pair[1]
	await _open_paid_reset(game)
	game._reset_dialog._watch_button.pressed.emit()
	await frames(5)
	eq(sim.rewarded_shows, 1)
	eq(game.moves_used, 0, "reward resets")
	eq(game._reset_count, 2)
	eq(SaveManager.gems, 40, "a simulated ad charges nothing")


func test_simulated_hint_reward_is_granted_once() -> void:
	var pair := await _sim_game("reward")
	var game: Node = pair[0]
	var shown := watch(game._hint.hint_shown)
	game._on_hint_pressed()
	await frames(2)
	game._hint_dialog._watch_button.pressed.emit()
	await frames(5)
	eq(shown.size(), 1, "exactly one hint")
	AdManager._on_reward_earned() # stray duplicate callback
	eq(shown.size(), 1)


func test_cancel_and_failure_grant_nothing() -> void:
	for scenario in ["cancel", "fail"]:
		SaveManager.gems = 40
		var pair := await _sim_game(scenario)
		var game: Node = pair[0]
		await _open_paid_reset(game)
		game._reset_dialog._watch_button.pressed.emit()
		await frames(5)
		eq(game.moves_used, 1, "%s: board untouched" % scenario)
		eq(game._reset_count, 1)
		eq(SaveManager.gems, 40)
		ok(not game._reset_ad_pending)
		reset_scene()
		await frames(2)
	var pair2 := await _sim_game("fail")
	var g: Node = pair2[0]
	var shown := watch(g._hint.hint_shown)
	g._on_hint_pressed()
	await frames(2)
	g._hint_dialog._watch_button.pressed.emit()
	await frames(5)
	eq(shown.size(), 0, "failed ad grants no hint")


func test_unavailable_scenario_disables_watch_ad() -> void:
	var pair := await _sim_game("unavailable")
	var game: Node = pair[0]
	game._on_hint_pressed()
	await frames(2)
	ok(game._hint_dialog._watch_button.disabled)
	ok(game._hint_dialog._status_label.text.contains("No ad is available"))


func test_escape_closes_the_popup() -> void:
	var pair := await _sim_game()
	var game: Node = pair[0]
	game._on_hint_pressed()
	await frames(2)
	var ev := InputEventAction.new()
	ev.action = "ui_cancel"
	ev.pressed = true
	Input.parse_input_event(ev)
	await frames(3)
	ok(game._hint_dialog == null, "Escape closes like the X")


func test_free_contexts_stay_free_on_desktop() -> void:
	# No Forced Ads: Reset free; the rewarded Hint stays (owner decision).
	SaveManager.set_entitlement(StoreConfig.NO_FORCED_ADS, true)
	var pair := await _sim_game()
	var game: Node = pair[0]
	for i in 3:
		_tap_one(game)
		game._on_reset_pressed()
		eq(game.moves_used, 0)
	ok(game._reset_dialog == null)
	SaveManager.set_entitlement(StoreConfig.NO_FORCED_ADS, false)
	reset_scene()
	# Tutorials: no dialog for Reset or Hint.
	GameManager.start_tutorial(1)
	await frames(4)
	var t := current_scene()
	for i in 3:
		t._on_reset_pressed()
	ok(t._reset_dialog == null and not t._reset_needs_ad())
	ok(not t._hint.permission_provider.is_valid(), "tutorial hint has no permission gate")
