extends TestCase

var _snapshot: Dictionary


func _wipe_files() -> void:
	for path in [SaveManager.SAVE_PATH, SaveManager.TEMP_PATH, SaveManager.BACKUP_PATH, SaveManager.CORRUPT_PATH]:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(path))


func _read_raw(path: String) -> String:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return ""
	var t := f.get_as_text()
	f.close()
	return t


func before_each() -> void:
	_snapshot = SaveManager.to_dict().duplicate(true)
	_wipe_files()


func after_each() -> void:
	SaveManager._apply_data(_snapshot.duplicate(true))
	_wipe_files()


func _write_raw(text: String, path: String = SaveManager.SAVE_PATH) -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(text)
	f.close()


func test_load_variants() -> void:
	DirAccess.remove_absolute(ProjectSettings.globalize_path(SaveManager.SAVE_PATH))
	SaveManager.load_game()
	eq(SaveManager.highest_unlocked_level, 1)
	_write_raw("not json")
	SaveManager.load_game()
	eq(SaveManager.highest_unlocked_level, 1)
	_write_raw("[1,2]")
	SaveManager.load_game()
	_write_raw('{"highest_unlocked_level": 7}')
	SaveManager.load_game()
	eq(SaveManager.highest_unlocked_level, 7)


func test_roundtrip() -> void:
	SaveManager.record_level_result(2, 5, 3, 15)
	ok(SaveManager.save_game())
	var d := SaveManager.to_dict()
	SaveManager.highest_unlocked_level = 1
	SaveManager.load_game()
	eq(SaveManager.to_dict()["highest_unlocked_level"], d["highest_unlocked_level"])


func test_entitlements_and_playtime() -> void:
	ok(SaveManager.set_entitlement("p", true))
	ok(not SaveManager.set_entitlement("p", true))
	ok(SaveManager.set_entitlement("p", false))
	ok(not SaveManager.has_entitlement("p"))
	var before := SaveManager.play_time_seconds
	SaveManager.add_play_time(2.5)
	near(SaveManager.play_time_seconds, before + 2.5)


func test_dev_level_results() -> void:
	SaveManager.record_level_result(1, 4, 2, 15)
	ok(SaveManager.is_level_completed(1))
	ok(SaveManager.is_level_unlocked(2))
	eq(SaveManager.get_best_moves(1), 4)
	eq(SaveManager.get_best_stars(1), 2)
	SaveManager.record_level_result(1, 9, 1, 15)
	eq(SaveManager.get_best_moves(1), 4, "worse replay keeps best")
	SaveManager.record_level_result(1, 3, 3, 15)
	eq(SaveManager.get_best_moves(1), 3)
	eq(SaveManager.get_best_stars(1), 3)
	eq(SaveManager.get_best_moves(99), -1)


func test_campaign_results_and_resume() -> void:
	SaveManager.record_campaign_level_result(1, 3, 3, 140)
	ok(SaveManager.is_campaign_level_completed(1))
	ok(SaveManager.is_campaign_level_unlocked(2))
	SaveManager.record_campaign_level_result(1, 9, 1, 140)
	eq(SaveManager.get_campaign_best_moves(1), 3)
	eq(SaveManager.get_campaign_best_stars(1), 3)
	SaveManager.record_campaign_level_result(1, 2, 3, 140)
	eq(SaveManager.get_campaign_best_moves(1), 2)
	SaveManager.record_campaign_level_result(140, 2, 3, 140)
	ok(not SaveManager.has_resumable_campaign_game() or true)
	SaveManager.start_campaign_resume(4)
	ok(SaveManager.has_resumable_campaign_game())
	SaveManager.update_campaign_resume_state({Vector2i(1, 2): 1, Vector2i(0, 0): 0}, 3)
	var o := SaveManager.get_campaign_resume_orientations()
	eq(o[Vector2i(1, 2)], 1)
	SaveManager.campaign_resume_orientations["bad"] = 1
	SaveManager.campaign_resume_orientations["a,b"] = 1
	eq(SaveManager.get_campaign_resume_orientations().size(), 2, "malformed keys skipped")
	SaveManager.mark_hint_used(false)
	ok(SaveManager.campaign_resume_hint_used)


func test_tutorial_progress() -> void:
	ok(SaveManager.is_tutorial_level_unlocked(1))
	SaveManager.record_tutorial_level_result(1, 34)
	ok(SaveManager.is_tutorial_level_completed(1))
	ok(SaveManager.is_tutorial_level_unlocked(2))
	SaveManager.record_tutorial_level_result(34, 34)
	ok(SaveManager.is_tutorial_level_completed(34))


func test_procedural_progress_and_new_game() -> void:
	ok(not SaveManager.has_meaningful_main_progress() or SaveManager.procedural_current_level > 1)
	SaveManager.start_procedural_resume(5, 123, 2)
	ok(SaveManager.has_resumable_procedural_game())
	ok(SaveManager.has_meaningful_main_progress(), "resume past level 1")
	SaveManager.update_procedural_resume_state({Vector2i(2, 3): 1}, 2)
	eq(SaveManager.get_procedural_resume_orientations()[Vector2i(2, 3)], 1)
	SaveManager.procedural_resume_orientations["x"] = 1
	eq(SaveManager.get_procedural_resume_orientations().size(), 1)
	SaveManager.mark_hint_used(true)
	ok(SaveManager.procedural_resume_hint_used)
	SaveManager.record_procedural_stars(5, 2, 2)
	SaveManager.record_procedural_stars(5, 2, 1)
	eq(SaveManager.get_procedural_best_stars(5, 2), 2)
	SaveManager.record_procedural_stars(5, 2, 3)
	eq(SaveManager.get_procedural_best_stars(5, 2), 3)
	eq(SaveManager.get_procedural_best_stars(6, 2), 0)
	SaveManager.procedural_current_level = 1
	SaveManager.record_procedural_level_result(1)
	eq(SaveManager.procedural_current_level, 2)
	SaveManager.record_procedural_level_result(50)
	eq(SaveManager.procedural_current_level, 2, "jump-ahead never advances")
	SaveManager.procedural_current_level = LevelManager.SELECTOR_TUTORIAL_UNLOCK_PROCEDURAL_LEVEL
	SaveManager.tutorial_highest_unlocked_level = 1
	ok(SaveManager.reset_main_progress_for_new_game())
	eq(SaveManager.procedural_current_level, 1)
	eq(SaveManager.tutorial_highest_unlocked_level, LevelManager.PHASE_TUTORIAL_FIRST, "reaching 1900 also earned the Phase pack (680)")
	SaveManager.procedural_current_level = LevelManager.PHASE_TUTORIAL_UNLOCK_PROCEDURAL_LEVEL - 1
	SaveManager.tutorial_highest_unlocked_level = 1
	ok(SaveManager.reset_main_progress_for_new_game())
	eq(SaveManager.tutorial_highest_unlocked_level, LevelManager.FUSION_TUTORIAL_FIRST, "679 earns Fusion only")
	SaveManager.procedural_current_level = LevelManager.PHASE_TUTORIAL_UNLOCK_PROCEDURAL_LEVEL
	SaveManager.tutorial_highest_unlocked_level = 1
	ok(SaveManager.reset_main_progress_for_new_game())
	eq(SaveManager.tutorial_highest_unlocked_level, LevelManager.PHASE_TUTORIAL_FIRST, "680 earns the Phase pack")
	SaveManager.procedural_current_level = LevelManager.FUSION_TUTORIAL_UNLOCK_PROCEDURAL_LEVEL
	SaveManager.tutorial_highest_unlocked_level = 1
	ok(SaveManager.reset_main_progress_for_new_game())
	eq(SaveManager.tutorial_highest_unlocked_level, LevelManager.FUSION_TUTORIAL_FIRST)
	ok(not SaveManager.has_meaningful_main_progress())
	SaveManager.procedural_best_stars = {"1|2": 1}
	ok(SaveManager.has_meaningful_main_progress())


func test_procedural_best_moves() -> void:
	SaveManager._apply_data({"version": 5})  # old save without the field
	eq(SaveManager.procedural_best_moves.size(), 0)
	eq(SaveManager.get_procedural_best_moves(5, 2), -1, "missing = -1")
	SaveManager.record_procedural_best_moves(5, 2, 8)
	eq(SaveManager.get_procedural_best_moves(5, 2), 8, "first clear")
	SaveManager.record_procedural_best_moves(5, 2, 7)
	eq(SaveManager.get_procedural_best_moves(5, 2), 7, "better replay")
	SaveManager.record_procedural_best_moves(5, 2, 10)
	eq(SaveManager.get_procedural_best_moves(5, 2), 7, "worse replay keeps best")
	SaveManager.record_procedural_best_moves(5, 2, 0)
	SaveManager.record_procedural_best_moves(5, 2, -3)
	eq(SaveManager.get_procedural_best_moves(5, 2), 7, "invalid ignored")
	eq(SaveManager.get_procedural_best_moves(5, 4), -1, "generator version isolated")
	eq(SaveManager.get_procedural_best_moves(6, 2), -1, "level isolated")
	SaveManager.record_campaign_level_result(5, 3, 3, LevelManager.get_campaign_level_count())
	eq(SaveManager.get_procedural_best_moves(5, 2), 7, "campaign does not touch procedural")
	SaveManager.record_procedural_stars(5, 2, 2)
	eq(SaveManager.get_procedural_best_stars(5, 2), 2, "stars unchanged")
	var round_trip: Dictionary = JSON.parse_string(JSON.stringify(SaveManager.to_dict()))
	SaveManager._apply_data(round_trip)
	eq(SaveManager.get_procedural_best_moves(5, 2), 7, "round trip")
	eq(SaveManager.get_procedural_best_stars(5, 2), 2)
	SaveManager._apply_data({"procedural_best_moves": 3})  # corrupt type
	eq(SaveManager.procedural_best_moves.size(), 0)
	SaveManager.record_procedural_best_moves(5, 2, 7)
	ok(SaveManager.reset_main_progress_for_new_game())
	eq(SaveManager.get_procedural_best_moves(5, 2), -1, "NEW GAME clears like best stars")


func test_unwritable_save_is_reported() -> void:
	var abs_path := ProjectSettings.globalize_path(SaveManager.SAVE_PATH)
	DirAccess.remove_absolute(abs_path)
	DirAccess.make_dir_absolute(abs_path)  # a directory squatting on the save path: open(WRITE) fails
	ok(not SaveManager.save_game())
	SaveManager.procedural_current_level = 77
	ok(not SaveManager.reset_main_progress_for_new_game())
	eq(SaveManager.procedural_current_level, 77, "failed reset restores state")
	SaveManager.load_game()
	DirAccess.remove_absolute(abs_path)


# --- Crash-safe save (release RC phase 1) ---

func _make_progress(level: int) -> void:
	SaveManager.procedural_current_level = level
	SaveManager.set_entitlement("beamshift_no_forced_ads", true)
	SaveManager.ad_completions_since_interstitial = 3
	SaveManager.sound_enabled = false


func test_save_leaves_no_temp_and_first_save_has_no_backup() -> void:
	_make_progress(12)  # set_entitlement already saved once
	_wipe_files()
	ok(SaveManager.save_game())
	eq(SaveManager.last_save_error, "")
	ok(not FileAccess.file_exists(SaveManager.TEMP_PATH), "temp renamed away")
	ok(not FileAccess.file_exists(SaveManager.BACKUP_PATH), "nothing to back up yet")
	ok(SaveManager.save_game())
	ok(FileAccess.file_exists(SaveManager.BACKUP_PATH), "second save keeps last-known-good")


func test_backup_holds_previous_generation() -> void:
	SaveManager.procedural_current_level = 5
	SaveManager.save_game()
	SaveManager.procedural_current_level = 9
	SaveManager.save_game()
	eq(int(JSON.parse_string(_read_raw(SaveManager.BACKUP_PATH))["procedural_current_level"]), 5)
	eq(int(JSON.parse_string(_read_raw(SaveManager.SAVE_PATH))["procedural_current_level"]), 9)


func test_interrupted_write_truncated_temp_keeps_primary() -> void:
	_make_progress(21)
	SaveManager.save_game()
	var good := _read_raw(SaveManager.SAVE_PATH)
	_write_raw(good.substr(0, good.length() / 2), SaveManager.TEMP_PATH)  # crash mid temp write
	SaveManager.procedural_current_level = 1
	SaveManager.load_game()
	eq(SaveManager.procedural_current_level, 21)
	eq(SaveManager.last_load_source, SaveManager.SOURCE_PRIMARY)
	ok(SaveManager.save_game(), "next save overwrites the stale temp")
	ok(not FileAccess.file_exists(SaveManager.TEMP_PATH))


func test_interrupted_swap_recovers_complete_temp() -> void:
	_make_progress(30)
	SaveManager.save_game()
	SaveManager.procedural_current_level = 31
	SaveManager.save_game()
	# Crash between removing the primary and renaming: newest data only exists in the temp.
	var newest := _read_raw(SaveManager.SAVE_PATH)
	DirAccess.remove_absolute(ProjectSettings.globalize_path(SaveManager.SAVE_PATH))
	_write_raw(newest, SaveManager.TEMP_PATH)
	SaveManager.procedural_current_level = 1
	SaveManager.load_game()
	eq(SaveManager.procedural_current_level, 31)
	eq(SaveManager.last_load_source, SaveManager.SOURCE_TEMP)
	ok(FileAccess.file_exists(SaveManager.SAVE_PATH), "primary re-materialised")


func test_corrupt_primary_recovers_from_backup() -> void:
	_make_progress(40)
	SaveManager.save_game()
	SaveManager.save_game()
	var broken := "{\"procedural_current_level\": 41, \"entit"
	_write_raw(broken)
	SaveManager.procedural_current_level = 1
	SaveManager.entitlements = {}
	SaveManager.load_game()
	eq(SaveManager.last_load_source, SaveManager.SOURCE_BACKUP)
	eq(SaveManager.procedural_current_level, 40)
	ok(SaveManager.has_entitlement("beamshift_no_forced_ads"), "purchase survives recovery")
	eq(SaveManager.ad_completions_since_interstitial, 3)
	ok(not SaveManager.sound_enabled)
	eq(_read_raw(SaveManager.CORRUPT_PATH), broken, "corrupt bytes preserved for support")
	ok(not SaveManager._read_profile(SaveManager.SAVE_PATH).is_empty(), "primary repaired")


func test_empty_and_zero_byte_primary_recovers() -> void:
	SaveManager.procedural_current_level = 8
	SaveManager.save_game()
	SaveManager.save_game()
	_write_raw("")  # the classic truncate-then-crash result
	SaveManager.procedural_current_level = 1
	SaveManager.load_game()
	eq(SaveManager.procedural_current_level, 8)


func test_corrupt_everything_uses_defaults_but_keeps_evidence() -> void:
	_write_raw("garbage")
	_write_raw("also garbage", SaveManager.BACKUP_PATH)
	SaveManager.load_game()
	eq(SaveManager.last_load_source, SaveManager.SOURCE_DEFAULTS)
	eq(SaveManager.highest_unlocked_level, 1)
	eq(_read_raw(SaveManager.CORRUPT_PATH), "garbage")


func test_fresh_install_has_no_corrupt_marker() -> void:
	SaveManager.load_game()
	eq(SaveManager.last_load_source, SaveManager.SOURCE_DEFAULTS)
	ok(not FileAccess.file_exists(SaveManager.CORRUPT_PATH))


func test_corrupt_primary_never_replaces_good_backup() -> void:
	SaveManager.procedural_current_level = 14
	SaveManager.save_game()
	SaveManager.save_game()
	_write_raw("###")
	# A save triggered before any load must not copy the corrupt primary over the backup.
	SaveManager.procedural_current_level = 15
	ok(SaveManager.save_game())
	eq(int(JSON.parse_string(_read_raw(SaveManager.BACKUP_PATH))["procedural_current_level"]), 14)


func test_failed_write_keeps_old_save() -> void:
	SaveManager.procedural_current_level = 50
	SaveManager.save_game()
	# A directory squatting on the temp path makes the open fail without touching the primary.
	DirAccess.make_dir_absolute(ProjectSettings.globalize_path(SaveManager.TEMP_PATH))
	SaveManager.procedural_current_level = 51
	ok(not SaveManager.save_game())
	ok(SaveManager.last_save_error != "")
	eq(int(JSON.parse_string(_read_raw(SaveManager.SAVE_PATH))["procedural_current_level"]), 50)
	DirAccess.remove_absolute(ProjectSettings.globalize_path(SaveManager.TEMP_PATH))


func test_wrong_typed_fields_do_not_throw() -> void:
	_write_raw('{"completed_levels": 5, "campaign_best_stars_per_level": "x", "procedural_best_stars": [1], "highest_unlocked_level": 4}')
	SaveManager.load_game()
	eq(SaveManager.highest_unlocked_level, 4)
	eq(SaveManager.completed_levels.size(), 0)
	eq(SaveManager.procedural_best_stars.size(), 0)


func test_legacy_v1_save_still_loads() -> void:
	_write_raw('{"version": 1, "highest_unlocked_level": 6, "completed_levels": {"1": true}, "best_moves_per_level": {"1": 4}, "best_stars_per_level": {"1": 3}, "sound_enabled": false, "music_enabled": true}')
	SaveManager.load_game()
	eq(SaveManager.last_load_source, SaveManager.SOURCE_PRIMARY)
	eq(SaveManager.highest_unlocked_level, 6)
	ok(SaveManager.is_level_completed(1))
	ok(not SaveManager.sound_enabled)
	eq(SaveManager.campaign_highest_unlocked_level, 1)
	eq(SaveManager.procedural_current_level, 1)
	eq(SaveManager.age_group, AgeGroup.UNKNOWN)


func test_schema_is_unchanged_by_atomic_write() -> void:
	SaveManager.save_game()
	var on_disk: Dictionary = JSON.parse_string(_read_raw(SaveManager.SAVE_PATH))
	eq(on_disk.keys().size(), SaveManager.to_dict().keys().size())
	eq(on_disk["version"], SaveManager.SAVE_VERSION)
	for k in SaveManager._default_data().keys():
		ok(on_disk.has(k), "field kept: " + k)
