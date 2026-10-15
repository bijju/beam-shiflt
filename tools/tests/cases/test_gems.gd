extends TestCase
## Gems Economy: wallet, reward ledger, save compatibility/recovery, level rewards, and the two-option paid Reset
## (gems vs rewarded ad). Platform-neutral by construction (asserted below).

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
	_remove_dir_if_any(SaveManager.TEMP_PATH)
	runner.get_tree().paused = false
	reset_scene()


func _remove_dir_if_any(path: String) -> void:
	var g := ProjectSettings.globalize_path(path)
	if DirAccess.dir_exists_absolute(g):
		DirAccess.remove_absolute(g)


func _wipe_files() -> void:
	for path in [SaveManager.SAVE_PATH, SaveManager.TEMP_PATH, SaveManager.BACKUP_PATH, SaveManager.CORRUPT_PATH]:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(path))


func _write_raw(text: String, path: String = SaveManager.SAVE_PATH) -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(text)
	f.close()


# --- wallet ---------------------------------------------------------------------------------------

func test_new_player_wallet_is_empty() -> void:
	eq(SaveManager.gems, 0)
	ok(SaveManager.gem_rewarded_levels.is_empty())
	ok(not SaveManager.can_afford_gems(GemEconomy.RESET_COST))
	ok(not SaveManager.spend_gems(1), "nothing to spend")
	eq(SaveManager.gems, 0, "never negative")


func test_earning_and_spending() -> void:
	var seen := watch(SaveManager.gems_changed)
	eq(SaveManager.award_level_gems("c|1", GemEconomy.LEVEL_REWARD), 10)
	eq(SaveManager.award_level_gems("p|1|6", GemEconomy.LEVEL_REWARD), 10)
	eq(SaveManager.award_level_gems("p|2|6", 20), 20)
	eq(SaveManager.gems, 40)
	ok(SaveManager.can_afford_gems(30))
	ok(SaveManager.spend_gems(30))
	eq(SaveManager.gems, 10, "balance after spending")
	ok(not SaveManager.spend_gems(30), "short balance refused")
	eq(SaveManager.gems, 10, "refused spend changes nothing")
	ok(not SaveManager.spend_gems(0) and not SaveManager.spend_gems(-5), "invalid costs refused")
	eq(SaveManager.gems, 10)
	eq(seen.size(), 4, "gems_changed fires on each real change only")
	eq(SaveManager.award_level_gems("", 10), 0, "empty key pays nothing")
	eq(SaveManager.award_level_gems("p|9|6", 0), 0)
	eq(SaveManager.award_level_gems("p|9|6", -10), 0)
	eq(SaveManager.gems, 10)


func test_duplicate_reward_is_impossible() -> void:
	eq(SaveManager.award_level_gems("p|7|6", 10), 10)
	for i in 5:
		eq(SaveManager.award_level_gems("p|7|6", 10), 0)
	eq(SaveManager.gems, 10)
	# the same level number under another generator version is a different puzzle identity
	eq(SaveManager.award_level_gems(SaveManager.procedural_gem_key(7, 5), 10), 10)
	eq(SaveManager.gems, 20)


func test_balance_is_capped() -> void:
	SaveManager.gems = GemEconomy.MAX_BALANCE - 3
	eq(SaveManager.award_level_gems("p|1|6", 10), 10)
	eq(SaveManager.gems, GemEconomy.MAX_BALANCE)


# --- save compatibility, persistence, recovery ---------------------------------------------------------

func test_old_save_without_gems_loads_and_keeps_progress() -> void:
	_wipe_files()
	_write_raw(JSON.stringify({"version": 5, "procedural_current_level": 42, "campaign_highest_unlocked_level": 7, "sound_enabled": false}))
	SaveManager.load_game()
	eq(SaveManager.gems, 0)
	ok(SaveManager.gem_rewarded_levels.is_empty())
	eq(SaveManager.procedural_current_level, 42, "progress preserved")
	eq(SaveManager.campaign_highest_unlocked_level, 7)
	ok(not SaveManager.sound_enabled)
	eq(SaveManager.award_level_gems("p|42|6", 10), 10, "wallet works on a migrated save")
	var raw: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(SaveManager.SAVE_PATH))
	eq(int(raw["gems"]), 10)
	eq(int(raw["procedural_current_level"]), 42)


func test_loaded_gem_values_are_validated() -> void:
	for bad in ["abc", -50, null, true, [3], {"a": 1}, 1.0e30, -1.0e30]:
		_wipe_files()
		_write_raw(JSON.stringify({"gems": bad, "gem_rewarded_levels": 5}))
		SaveManager.load_game()
		ok(SaveManager.gems >= 0 and SaveManager.gems <= GemEconomy.MAX_BALANCE, "range for %s" % str(bad))
		eq(typeof(SaveManager.gem_rewarded_levels), TYPE_DICTIONARY, "ledger type for %s" % str(bad))
	_wipe_files()
	_write_raw(JSON.stringify({"gems": 55.0}))
	SaveManager.load_game()
	eq(SaveManager.gems, 55)


func test_restart_persistence() -> void:
	_wipe_files()
	SaveManager.award_level_gems("p|3|6", 10)
	SaveManager.award_level_gems("c|4", 10)
	SaveManager.spend_gems(5)
	SaveManager.gems = 0
	SaveManager.gem_rewarded_levels = {}
	SaveManager.load_game()
	eq(SaveManager.gems, 15)
	ok(SaveManager.has_gem_reward_been_paid("p|3|6") and SaveManager.has_gem_reward_been_paid("c|4"))
	eq(SaveManager.award_level_gems("p|3|6", 10), 0, "kill + restart cannot re-pay")


func test_backup_recovery_keeps_wallet_and_ledger_consistent() -> void:
	_wipe_files()
	SaveManager.award_level_gems("p|1|6", 10)
	SaveManager.award_level_gems("p|2|6", 10)  # backup now holds the state after level 1
	_write_raw("{\"gems\": 20, \"gem_rewa")  # primary torn mid-write
	SaveManager.gems = 0
	SaveManager.gem_rewarded_levels = {}
	SaveManager.load_game()
	eq(SaveManager.last_load_source, SaveManager.SOURCE_BACKUP)
	eq(SaveManager.gems, 10)
	ok(SaveManager.has_gem_reward_been_paid("p|1|6") and not SaveManager.has_gem_reward_been_paid("p|2|6"), "ledger and balance come from the same generation")
	eq(SaveManager.award_level_gems("p|2|6", 10), 10, "the lost level may be re-earned exactly once")
	eq(SaveManager.award_level_gems("p|2|6", 10), 0)


func test_truncated_temp_keeps_primary_wallet() -> void:
	_wipe_files()
	SaveManager.award_level_gems("p|1|6", 10)
	var good := FileAccess.get_file_as_string(SaveManager.SAVE_PATH)
	_write_raw(good.substr(0, good.length() / 2), SaveManager.TEMP_PATH)
	SaveManager.gems = 0
	SaveManager.load_game()
	eq(SaveManager.gems, 10)


func test_failed_write_rolls_back_a_spend_but_keeps_an_earned_reward() -> void:
	SaveManager.award_level_gems("p|1|6", 30)
	DirAccess.make_dir_absolute(ProjectSettings.globalize_path(SaveManager.TEMP_PATH))  # makes every write fail
	ok(not SaveManager.save_game())
	ok(not SaveManager.spend_gems(30), "an unpersistable spend is refused")
	eq(SaveManager.gems, 30, "rolled back")
	eq(SaveManager.award_level_gems("p|2|6", 10), 10, "an earned reward is never denied")
	eq(SaveManager.gems, 40)
	_remove_dir_if_any(SaveManager.TEMP_PATH)
	ok(SaveManager.save_game())
	SaveManager.gems = 0
	SaveManager.load_game()
	eq(SaveManager.gems, 40, "persisted by the next good write")


func test_new_game_keeps_wallet_and_ledger() -> void:
	SaveManager.procedural_current_level = 50
	SaveManager.award_level_gems("p|3|6", 10)
	ok(SaveManager.reset_main_progress_for_new_game())
	eq(SaveManager.procedural_current_level, 1)
	eq(SaveManager.gems, 10)
	eq(SaveManager.award_level_gems("p|3|6", 10), 0, "NEW GAME cannot be used to farm already-paid levels")


# --- level rewards in the real game ------------------------------------------------------------------

func _grid(game: Node) -> GridManager:
	return game.get_node("%PuzzleGrid")


func _solve_procedural(game: Node, level: int) -> void:
	var v: int = game._procedural_generator_version
	var r := LevelManager.get_procedural_generation_result(level, v)
	solve_by_taps(_grid(game), r["solution_orientations"])


func test_procedural_completion_pays_once_and_replay_pays_nothing() -> void:
	GameManager.start_procedural_level(1)
	await frames(4)
	var game := current_scene()
	_solve_procedural(game, 1)
	eq(SaveManager.gems, GemEconomy.LEVEL_REWARD)
	game._on_level_solved()  # repeated completion callback
	game._on_level_solved()
	eq(SaveManager.gems, GemEconomy.LEVEL_REWARD, "duplicate callbacks pay nothing")
	# reload + re-solve the same level (replay / Retry)
	game._load_current_level(true)
	await frames(2)
	_solve_procedural(game, 1)
	eq(SaveManager.gems, GemEconomy.LEVEL_REWARD, "replay pays nothing")
	# kill + restart, then replay again
	SaveManager.gems = 0
	SaveManager.gem_rewarded_levels = {}
	SaveManager.load_game()
	eq(SaveManager.gems, GemEconomy.LEVEL_REWARD)
	game._load_current_level(true)
	await frames(2)
	_solve_procedural(game, 1)
	eq(SaveManager.gems, GemEconomy.LEVEL_REWARD, "save/restart exploit closed")
	# popup reflects the reward
	await frames(2)
	game._complete_popup.show_gem_reward(0, SaveManager.gems)
	ok(game._complete_popup._gem_label.text.contains("ALREADY"))
	game._complete_popup.show_gem_reward(10, 10)
	ok(game._complete_popup._gem_label.text.begins_with("+10 GEMS"))
	game._complete_popup.show_gem_reward(-1, 10)
	ok(not game._complete_popup._gem_row.visible)


func test_second_distinct_level_pays_again() -> void:
	GameManager.start_procedural_level(1)
	await frames(4)
	var game := current_scene()
	_solve_procedural(game, 1)
	GameManager.current_procedural_level = 2
	game._load_current_level()
	await frames(2)
	_solve_procedural(game, 2)
	eq(SaveManager.gems, 2 * GemEconomy.LEVEL_REWARD)


func test_campaign_completion_pays_once() -> void:
	GameManager.start_level(3, false)
	await frames(4)
	var game := current_scene()
	solve_by_taps(_grid(game), HintManager.table_solution("c3"))
	eq(SaveManager.gems, GemEconomy.LEVEL_REWARD)
	game._on_level_solved()
	eq(SaveManager.gems, GemEconomy.LEVEL_REWARD)
	ok(SaveManager.has_gem_reward_been_paid(SaveManager.campaign_gem_key(3)))


func test_tutorial_pays_no_gems() -> void:
	GameManager.start_tutorial(1)
	await frames(4)
	var game := current_scene()
	game._on_level_solved()
	eq(SaveManager.gems, 0)
	ok(SaveManager.gem_rewarded_levels.is_empty())
	ok(not game.get_node("SafeMargin/Layout/TopBar/RightSlot/GemChip").visible, "no gem chip in a tutorial")


# --- HUD ------------------------------------------------------------------------------------------------

func test_hud_chip_shows_balance_without_overlap() -> void:
	SaveManager.award_level_gems("p|1|6", 10)
	GameManager.start_procedural_level(3)
	await frames(4)
	var game := current_scene()
	var chip: Control = game.get_node("SafeMargin/Layout/TopBar/RightSlot/GemChip")
	ok(chip.visible)
	eq((chip.get_child(1) as Label).text, "10")
	SaveManager.award_level_gems("p|2|6", 10)
	eq((chip.get_child(1) as Label).text, "20", "chip follows the wallet")
	ok(chip.mouse_filter == Control.MOUSE_FILTER_IGNORE)
	var rect := chip.get_global_rect()
	var bar: Control = game.get_node("SafeMargin/Layout/TopBar")
	ok(bar.get_global_rect().encloses(rect), "inside the top HUD")
	for n in ["%BackButton", "%InfoButton", "%LevelLabel", "%MovesLabel"]:
		var other: Control = game.get_node(n)
		ok(not rect.intersects(other.get_global_rect()), "gem chip does not overlap %s" % n)


# --- paid Reset: gems vs ad ----------------------------------------------------------------------------

func _ad_game(show_mode := "reward", level := 3) -> Array:
	var fake := AdBackendFake.new()
	fake.show_mode = show_mode
	AdManager.use_backend(fake)
	AdManager._sdk_ready = true
	fake.load_rewarded()
	await frames(2)
	AdManager._rewarded_ready = true
	GameManager.start_procedural_level(level)
	await frames(4)
	return [current_scene(), fake]


func _tap_one(game: Node) -> void:
	var grid := _grid(game)
	grid._on_orientable_tile_clicked(grid.level_data.get_rotatable_tiles()[0].position)


## First (free) reset used, one move made, paid dialog open.
func _open_paid_reset(game: Node) -> void:
	_tap_one(game)
	game._on_reset_pressed()
	_tap_one(game)
	game._on_reset_pressed()
	await frames(2)


func test_dialog_offers_both_options_with_balance() -> void:
	SaveManager.gems = 45
	var pair := await _ad_game()
	var game: Node = pair[0]
	await _open_paid_reset(game)
	var dlg: HintAdDialog = game._reset_dialog
	ok(dlg != null and not dlg.info_only)
	ok(dlg._gems_button != null and dlg._watch_button != null)
	ok(not dlg._gems_button.disabled and not dlg._watch_button.disabled)
	var texts: Array[String] = []
	for n in dlg.find_children("*", "Label", true, false):
		texts.append(n.text)
	ok(texts.has("Your gems: 45"), "shows the balance")
	ok(texts.has("USE 30 GEMS"), "shows the price")


func test_use_gems_resets_without_an_ad_and_spends_once() -> void:
	SaveManager.gems = 100
	var pair := await _ad_game()
	var game: Node = pair[0]
	var fake: AdBackendFake = pair[1]
	var grid := _grid(game)
	var before := grid.tile_orientations.duplicate()
	await _open_paid_reset(game)
	var dlg: HintAdDialog = game._reset_dialog
	for i in 4:  # rapid taps
		dlg._gems_button.pressed.emit()
	await frames(3)
	eq(SaveManager.gems, 70, "charged exactly once")
	eq(game.moves_used, 0)
	eq(grid.tile_orientations, before)
	eq(fake.rewarded_shows, 0, "no ad")
	eq(game._reset_count, 2)
	ok(game._reset_dialog == null)
	var raw: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(SaveManager.SAVE_PATH))
	eq(int(raw["gems"]), 70, "spend persisted")


func test_insufficient_gems_disables_option_and_charges_nothing() -> void:
	SaveManager.gems = 29
	var pair := await _ad_game()
	var game: Node = pair[0]
	await _open_paid_reset(game)
	var dlg: HintAdDialog = game._reset_dialog
	ok(dlg._gems_button.disabled)
	ok(dlg._status_label.visible and dlg._status_label.text.contains("Not enough gems"))
	dlg._gems_button.pressed.emit()
	await frames(2)
	eq(SaveManager.gems, 29)
	eq(game.moves_used, 1, "nothing reset")
	ok(game._reset_dialog == dlg, "dialog stays")
	dlg._close_button.pressed.emit()
	await frames(2)
	eq(SaveManager.gems, 29)
	eq(game.moves_used, 1)


func test_watch_ad_resets_and_never_charges_gems() -> void:
	SaveManager.gems = 100
	var pair := await _ad_game()
	var game: Node = pair[0]
	var fake: AdBackendFake = pair[1]
	await _open_paid_reset(game)
	game._reset_dialog._watch_button.pressed.emit()
	await frames(5)
	eq(fake.rewarded_shows, 1)
	eq(game.moves_used, 0)
	eq(SaveManager.gems, 100, "ad path is free of gems")
	ok(not game._reset_button.disabled and not game._reset_ad_pending)


func test_failed_or_cancelled_ad_neither_resets_nor_charges() -> void:
	for mode in ["close_no_reward", "fail"]:
		SaveManager.gems = 100
		var pair := await _ad_game(mode)
		var game: Node = pair[0]
		await _open_paid_reset(game)
		game._reset_dialog._watch_button.pressed.emit()
		await frames(5)
		eq(game.moves_used, 1, "%s: no reset" % mode)
		eq(SaveManager.gems, 100, "%s: no charge" % mode)
		ok(not game._reset_button.disabled, "%s: button usable again" % mode)
		reset_scene()


func test_ad_unavailable_but_gems_enough_still_offers_gems() -> void:
	SaveManager.gems = 30
	var pair := await _ad_game()
	var game: Node = pair[0]
	_tap_one(game)
	game._on_reset_pressed()
	_tap_one(game)
	AdManager._rewarded_ready = false
	game._on_reset_pressed()
	await frames(2)
	var dlg: HintAdDialog = game._reset_dialog
	ok(dlg != null and not dlg.info_only)
	ok(dlg._watch_button.disabled and not dlg._gems_button.disabled)
	ok(dlg._status_label.text.contains("No ad"))
	dlg._watch_button.pressed.emit()
	await frames(2)
	eq(game.moves_used, 1, "disabled ad option does nothing")
	dlg._gems_button.pressed.emit()
	await frames(3)
	eq(SaveManager.gems, 0)
	eq(game.moves_used, 0)


func test_no_ad_and_no_gems_disables_both_options() -> void:
	SaveManager.gems = 5
	var pair := await _ad_game()
	var game: Node = pair[0]
	_tap_one(game)
	game._on_reset_pressed()
	_tap_one(game)
	AdManager._rewarded_ready = false
	game._on_reset_pressed()
	await frames(2)
	var dlg: HintAdDialog = game._reset_dialog
	ok(not dlg.info_only and dlg._gems_button.disabled and dlg._watch_button.disabled)
	ok(dlg._status_label.text.contains("Not enough gems") and dlg._status_label.text.contains("No ad"))
	eq(SaveManager.gems, 5)


func test_failed_write_blocks_gem_reset_and_keeps_balance() -> void:
	SaveManager.gems = 60
	var pair := await _ad_game()
	var game: Node = pair[0]
	await _open_paid_reset(game)
	DirAccess.make_dir_absolute(ProjectSettings.globalize_path(SaveManager.TEMP_PATH))
	game._reset_dialog._gems_button.pressed.emit()
	await frames(2)
	eq(SaveManager.gems, 60, "not charged")
	eq(game.moves_used, 1, "not reset")
	ok(game._reset_dialog != null and game._reset_dialog.info_only, "player is told")
	_remove_dir_if_any(SaveManager.TEMP_PATH)


func test_no_forced_ads_keeps_reset_free_and_gems_untouched() -> void:
	SaveManager.set_entitlement(StoreConfig.NO_FORCED_ADS, true)
	SaveManager.gems = 100
	var pair := await _ad_game()
	var game: Node = pair[0]
	var fake: AdBackendFake = pair[1]
	for i in 4:
		_tap_one(game)
		game._on_reset_pressed()
		eq(game.moves_used, 0)
	ok(game._reset_dialog == null)
	eq(SaveManager.gems, 100)
	eq(fake.rewarded_shows, 0)


func test_free_first_reset_and_free_contexts_never_touch_gems() -> void:
	SaveManager.gems = 100
	var pair := await _ad_game()
	var game: Node = pair[0]
	_tap_one(game)
	game._on_reset_pressed()
	ok(game._reset_dialog == null)
	eq(SaveManager.gems, 100, "first reset is free")
	reset_scene()
	GameManager.start_level(2, true)  # campaign QA session: resets are free
	await frames(4)
	var c := current_scene()
	for i in 3:
		c._on_reset_pressed()
	ok(c._reset_dialog == null)
	eq(SaveManager.gems, 100)


func test_gem_code_has_no_platform_branches() -> void:
	for path in ["res://scripts/managers/gem_economy.gd", "res://scripts/ui/gem_icon.gd", "res://scripts/ui/gem_balance_chip.gd", "res://scripts/ui/hint_ad_dialog.gd"]:
		var text := FileAccess.get_file_as_string(path)
		ok(not text.contains("OS.get_name") and not text.contains("has_feature") and not text.contains("PlatformAccount"), "%s is platform-neutral (Android = iOS)" % path)
	var ads_cfg := FileAccess.get_file_as_string("res://scripts/ads/ad_config.gd")
	ok(not ads_cfg.to_lower().contains("gem"), "ad config/cadence untouched by gems")


# --- final gem art (replaces the code-drawn placeholder) --------------------------------------------------

func _assert_gem_icon(icon: Node, where: String) -> void:
	ok(icon is GemIcon and icon is TextureRect, "%s uses the shared GemIcon" % where)
	var tex := (icon as TextureRect).texture
	ok(tex != null, "%s has the gem texture" % where)
	if tex != null:
		eq(tex.resource_path, GemIcon.TEXTURE_PATH)
		ok(tex.get_width() <= 256 and absf(float(tex.get_width()) / tex.get_height() - 1.0) < 0.05, "%s texture is ~square and <= 256px" % where)
	ok((icon as Control).mouse_filter == Control.MOUSE_FILTER_IGNORE)
	eq((icon as TextureRect).stretch_mode, TextureRect.STRETCH_KEEP_ASPECT_CENTERED)


func test_gem_texture_asset_is_valid() -> void:
	ok(ResourceLoader.exists(GemIcon.TEXTURE_PATH), "bs_icon_gem.png imports")
	var tex := GemIcon.load_texture()
	ok(tex != null)
	var img := tex.get_image()
	eq(img.get_pixel(0, 0).a, 0.0, "corner is transparent")
	ok(not FileAccess.get_file_as_string("res://scripts/ui/gem_icon.gd").contains("_draw"), "placeholder drawing is gone")


func test_final_gem_art_in_chip_dialog_and_popup() -> void:
	SaveManager.gems = 45
	var pair := await _ad_game()
	var game: Node = pair[0]
	_assert_gem_icon(game.get_node("SafeMargin/Layout/TopBar/RightSlot/GemChip").get_child(0), "HUD chip")
	await _open_paid_reset(game)
	_assert_gem_icon(game._reset_dialog.find_child("BalanceRow", true, false).get_child(0), "reset dialog")
	game._complete_popup.show_gem_reward(10, 55)
	_assert_gem_icon(game._complete_popup._gem_row.get_child(0), "level complete popup")
	eq(game._complete_popup._gem_label.text, "+10 GEMS   (TOTAL 55)")


# --- Hint: USE 20 GEMS / WATCH AD / X ------------------------------------------------------------------

func test_hint_cost_is_configurable_in_gem_economy() -> void:
	eq(GemEconomy.HINT_COST, 20)
	eq(GemEconomy.RESET_COST, 30)


func test_hint_popup_offers_both_options_with_balance_and_x() -> void:
	SaveManager.gems = 45
	var pair := await _ad_game()
	var game: Node = pair[0]
	game._on_hint_pressed()
	await frames(2)
	var dlg: HintAdDialog = game._hint_dialog
	ok(dlg != null and not dlg.info_only)
	ok(not dlg._gems_button.disabled and not dlg._watch_button.disabled)
	var texts: Array[String] = []
	for n in dlg.find_children("*", "Label", true, false):
		texts.append(n.text)
	ok(texts.has("HINT") and texts.has("Your gems: 45") and texts.has("USE 20 GEMS"))
	_assert_gem_icon(dlg.find_child("BalanceRow", true, false).get_child(0), "hint dialog")


func test_hint_use_gems_charges_once_persists_and_shows_arrow() -> void:
	SaveManager.gems = 50
	var pair := await _ad_game()
	var game: Node = pair[0]
	var fake: AdBackendFake = pair[1]
	var shown := watch(game._hint.hint_shown)
	game._on_hint_pressed()
	await frames(2)
	var dlg: HintAdDialog = game._hint_dialog
	for i in 4:
		dlg._gems_button.pressed.emit()
	await frames(3)
	eq(SaveManager.gems, 30, "charged exactly once")
	eq(shown.size(), 1, "one hint")
	eq(fake.rewarded_shows, 0, "no ad")
	ok(game._hint_used_this_attempt, "star cap still applies")
	ok(game._hint_dialog == null)
	ok(_grid(game).get_hint_arrow() != null)
	var raw: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(SaveManager.SAVE_PATH))
	eq(int(raw["gems"]), 30, "spend persisted")


func test_hint_insufficient_gems_disables_option() -> void:
	SaveManager.gems = 19
	var pair := await _ad_game()
	var game: Node = pair[0]
	var shown := watch(game._hint.hint_shown)
	game._on_hint_pressed()
	await frames(2)
	var dlg: HintAdDialog = game._hint_dialog
	ok(dlg._gems_button.disabled and dlg._status_label.text.contains("Not enough gems"))
	dlg._gems_button.pressed.emit()
	await frames(2)
	eq(SaveManager.gems, 19)
	eq(shown.size(), 0)
	ok(game._hint_dialog == dlg)


func test_hint_ad_unavailable_disables_watch_but_gems_work() -> void:
	SaveManager.gems = 20
	var pair := await _ad_game()
	var game: Node = pair[0]
	var fake: AdBackendFake = pair[1]
	AdManager._rewarded_ready = false
	game._on_hint_pressed()
	await frames(2)
	var dlg: HintAdDialog = game._hint_dialog
	ok(dlg._watch_button.disabled and dlg._status_label.text.contains("No ad"))
	dlg._watch_button.pressed.emit()
	await frames(2)
	eq(fake.rewarded_shows, 0)
	ok(game._hint_dialog == dlg)
	dlg._gems_button.pressed.emit()
	await frames(3)
	eq(SaveManager.gems, 0)
	ok(game._hint_used_this_attempt)


func test_hint_x_closes_without_charge_ad_or_hint() -> void:
	SaveManager.gems = 50
	var pair := await _ad_game()
	var game: Node = pair[0]
	var fake: AdBackendFake = pair[1]
	var shown := watch(game._hint.hint_shown)
	game._on_hint_pressed()
	await frames(2)
	game._hint_dialog._close_button.pressed.emit()
	await frames(3)
	ok(game._hint_dialog == null)
	eq(SaveManager.gems, 50)
	eq(fake.rewarded_shows, 0)
	eq(shown.size(), 0)
	ok(not game._hint_used_this_attempt)


func test_hint_watch_ad_never_charges_gems_and_failure_is_safe() -> void:
	for mode in ["reward", "close_no_reward", "fail"]:
		SaveManager.gems = 50
		var pair := await _ad_game(mode)
		var game: Node = pair[0]
		var shown := watch(game._hint.hint_shown)
		game._on_hint_pressed()
		await frames(2)
		game._hint_dialog._watch_button.pressed.emit()
		await frames(5)
		eq(SaveManager.gems, 50, "%s: no gems charged" % mode)
		eq(shown.size(), 1 if mode == "reward" else 0, "%s: hint only from the reward callback" % mode)
		reset_scene()


func test_hint_unavailable_opens_no_dialog_and_charges_nothing() -> void:
	SaveManager.gems = 50
	var pair := await _ad_game()
	var game: Node = pair[0]
	game._hint.solution = {}
	var unavailable := watch(game._hint.hint_unavailable)
	game._on_hint_pressed()
	await frames(2)
	ok(game._hint_dialog == null)
	eq(unavailable.size(), 1)
	eq(SaveManager.gems, 50)


func test_hint_failed_write_does_not_charge_or_show() -> void:
	SaveManager.gems = 60
	var pair := await _ad_game()
	var game: Node = pair[0]
	var shown := watch(game._hint.hint_shown)
	game._on_hint_pressed()
	await frames(2)
	DirAccess.make_dir_absolute(ProjectSettings.globalize_path(SaveManager.TEMP_PATH))
	game._hint_dialog._gems_button.pressed.emit()
	await frames(2)
	eq(SaveManager.gems, 60)
	eq(shown.size(), 0)
	ok(game._hint_dialog != null and game._hint_dialog.info_only, "player is told")
	_remove_dir_if_any(SaveManager.TEMP_PATH)


func test_reset_x_closes_without_reset_charge_or_ad() -> void:
	SaveManager.gems = 100
	var pair := await _ad_game()
	var game: Node = pair[0]
	var fake: AdBackendFake = pair[1]
	await _open_paid_reset(game)
	game._reset_dialog._close_button.pressed.emit()
	await frames(2)
	ok(game._reset_dialog == null)
	eq(game.moves_used, 1)
	eq(SaveManager.gems, 100)
	eq(fake.rewarded_shows, 0)


func test_no_forced_ads_free_reset_has_no_dialog() -> void:
	SaveManager.set_entitlement(StoreConfig.NO_FORCED_ADS, true)
	var pair := await _ad_game()
	var game: Node = pair[0]
	await _open_paid_reset(game)
	ok(game._reset_dialog == null)
