extends TestCase
## Tier 2 gameplay features: daily puzzle, Perfect, progressive hints (nudge -> tile -> ghost),
## achievements and the RECORDS screen.

const GRID_SCENE := preload("res://scenes/gameplay/grid.tscn")


func before_each() -> void:
	Engine.time_scale = 1.0


func after_each() -> void:
	Engine.time_scale = 1.0
	runner.get_tree().paused = false
	GameManager.is_daily_mode = false
	reset_scene()


func _wait_popup(game: Node) -> void:
	Engine.time_scale = 30.0
	var t0 := Time.get_ticks_msec()
	while not game._complete_popup.visible and Time.get_ticks_msec() - t0 < 6000:
		await frames(1)
	Engine.time_scale = 1.0


# --- Daily ------------------------------------------------------------------------------------

func test_daily_key_and_level_are_deterministic() -> void:
	eq(DailyPuzzle.today_key({"year": 2026, "month": 3, "day": 7}), "2026-03-07")
	var a := DailyPuzzle.level_for_key("2026-11-21")
	eq(DailyPuzzle.level_for_key("2026-11-21"), a, "same date, same level")
	ok(a >= DailyPuzzle.LEVEL_MIN and a <= DailyPuzzle.LEVEL_MAX)
	var distinct := {}
	for d in range(1, 29):
		distinct[DailyPuzzle.level_for_key("2026-02-%02d" % d)] = true
	ok(distinct.size() >= 20, "dates spread across the range (%d distinct of 28)" % distinct.size())
	eq(DailyPuzzle.day_number("2026-11-22") - DailyPuzzle.day_number("2026-11-21"), 1)
	eq(DailyPuzzle.day_number("2027-01-01") - DailyPuzzle.day_number("2026-12-31"), 1)
	eq(DailyPuzzle.short_label("2026-11-21"), "NOV 21")
	eq(DailyPuzzle.short_label("bad"), "bad")
	eq(DailyPuzzle.resume_identity("2026-11-21", 4), "2026-11-21|4")


func test_daily_streak_rules() -> void:
	var d1 := DailyPuzzle.day_number("2026-05-01")
	SaveManager.record_daily_result("2026-05-01", d1, 10, 2)
	eq(SaveManager.daily_streak, 1)
	SaveManager.record_daily_result("2026-05-01", d1, 8, 3) # replay same day: better stars kept, streak unchanged
	eq(SaveManager.daily_streak, 1)
	eq(SaveManager.get_daily_stars("2026-05-01"), 3)
	SaveManager.record_daily_result("2026-05-01", d1, 30, 1)
	eq(SaveManager.get_daily_stars("2026-05-01"), 3, "a worse replay never lowers the day's result")
	SaveManager.record_daily_result("2026-05-02", d1 + 1, 9, 3)
	eq(SaveManager.daily_streak, 2)
	eq(SaveManager.current_daily_streak(d1 + 2), 2, "alive the day after")
	eq(SaveManager.current_daily_streak(d1 + 3), 0, "broken after a missed day")
	SaveManager.record_daily_result("2026-05-05", d1 + 4, 9, 3)
	eq(SaveManager.daily_streak, 1, "a gap restarts the streak")
	eq(SaveManager.daily_best_streak, 2)
	ok(SaveManager.is_daily_completed("2026-05-02"))
	ok(not SaveManager.is_daily_completed("2026-05-03"))


func test_daily_session_plays_resumes_and_completes() -> void:
	var key := "2026-11-21"
	var main_level_before := SaveManager.procedural_current_level
	GameManager.start_daily(key)
	await frames(4)
	var game := current_scene()
	var grid: GridManager = game.get_node("%PuzzleGrid")
	ok(GameManager.is_daily_mode and not GameManager.is_procedural_mode)
	ok(String(game._level_label.text).begins_with("DAILY"))
	ok(not game._qa_next_button.visible)
	var level := DailyPuzzle.level_for_key(key)
	var r := LevelManager.get_procedural_generation_result(level, DailyPuzzle.generator_version_for(level))
	eq(SaveManager.daily_resume_key, DailyPuzzle.resume_identity(key, DailyPuzzle.generator_version_for(level)))
	# one move, then leave and come back: exact resume
	var pos: Vector2i = r["solution_orientations"].keys()[0]
	var guard := 0
	while grid.tile_orientations[pos] == r["solution_orientations"][pos] and guard < 4:
		pos = r["solution_orientations"].keys()[guard % r["solution_orientations"].size()]
		guard += 1
	grid._on_orientable_tile_clicked(pos)
	var saved_orientation: int = grid.tile_orientations[pos]
	eq(SaveManager.daily_resume_move_count, 1)
	GameManager.start_daily(key)
	await frames(4)
	game = current_scene()
	grid = game.get_node("%PuzzleGrid")
	eq(game.moves_used, 1, "resumed move count")
	eq(grid.tile_orientations[pos], saved_orientation, "resumed board")
	solve_by_taps(grid, r["solution_orientations"])
	await _wait_popup(game)
	ok(SaveManager.is_daily_completed(key))
	ok(not game._complete_popup._next_button.visible, "no Next on a daily")
	eq(SaveManager.procedural_current_level, main_level_before, "the main run is untouched")
	eq(SaveManager.procedural_best_stars.size(), 0)
	ok(SaveManager.is_achievement_unlocked("daily_first"))
	ok(String(game._complete_popup._notes_label.text).contains("Daily Habit"))
	game._on_level_select_pressed()
	await frames(3)
	ok(not GameManager.is_daily_mode, "main menu clears the daily flag")


func test_main_menu_daily_and_records_buttons() -> void:
	GameManager.go_to_main_menu()
	await frames(4)
	var menu := current_scene()
	var daily: Button = menu.get_node("%DailyButton")
	eq(daily.text, "DAILY")
	SaveManager.record_daily_result(DailyPuzzle.today_key(), DailyPuzzle.day_number(DailyPuzzle.today_key()), 5, 3)
	menu._refresh_daily_button()
	eq(daily.text, "DAILY DONE")
	ok(daily.custom_minimum_size.y < menu.get_node("%PlayButton").custom_minimum_size.y, "half-height row")
	menu.get_node("%RecordsButton").pressed.emit()
	await frames(4)
	var records := current_scene()
	eq(String(records.name), "AchievementsScreen")
	ok(records.get_node("%Content").get_child_count() == 2)
	records._notification(Node.NOTIFICATION_WM_GO_BACK_REQUEST)
	await frames(3)
	menu = current_scene()
	menu.get_node("%DailyButton").pressed.emit()
	await frames(4)
	ok(GameManager.is_daily_mode)


# --- Perfect ----------------------------------------------------------------------------------

func test_perfect_rule() -> void:
	ok(StarScoring.is_perfect(5, 5, false))
	ok(StarScoring.is_perfect(5, 4, false), "below a proven optimum still counts (never punished)")
	ok(not StarScoring.is_perfect(5, 6, false))
	ok(not StarScoring.is_perfect(5, 5, true), "a hint forfeits Perfect")
	ok(not StarScoring.is_perfect(-1, 1, false), "no proven optimum, no Perfect")
	var lv := LevelData.new()
	lv.optimal_moves = 7
	eq(StarScoring.verified_optimal(lv), 7, "handcrafted levels are solver-verified")
	eq(StarScoring.verified_optimal(lv, {"verified_optimal_moves": -1, "intended_moves": 9}), -1, "intended_moves is not proof")
	eq(StarScoring.verified_optimal(lv, {"verified_optimal_moves": 6}), 6)
	eq(StarScoring.verified_optimal(null), -1)
	ok(SaveManager.record_perfect("c1"))
	ok(not SaveManager.record_perfect("c1"))
	SaveManager.record_perfect("p5|4")
	eq(SaveManager.perfect_count(), 2)
	SaveManager.reset_main_progress_for_new_game()
	eq(SaveManager.perfect_levels.keys(), ["c1"], "NEW GAME drops only procedural Perfect marks")


func test_campaign_perfect_and_notes() -> void:
	GameManager.start_level(1, true)
	await frames(4)
	var game := current_scene()
	var grid: GridManager = game.get_node("%PuzzleGrid")
	solve_by_taps(grid, HintManager.table_solution("c1"))
	await _wait_popup(game)
	if game.moves_used <= LevelManager.get_campaign_level(1).optimal_moves:
		ok(SaveManager.perfect_levels.has("c1"))
		ok(String(game._complete_popup._notes_label.text).begins_with("PERFECT!"))
	ok(SaveManager.is_achievement_unlocked("first_light"))


# --- Progressive hints ------------------------------------------------------------------------

func _hint_level() -> LevelData:
	var lv := LevelData.new()
	lv.grid_width = 5
	lv.grid_height = 5
	lv.tiles = [
		TilePlacement.make_emitter(Vector2i(0, 0), GridTypes.Direction.RIGHT),
		TilePlacement.make_mirror(Vector2i(3, 0), GridTypes.MirrorOrientation.SLASH),
		TilePlacement.make_target(Vector2i(3, 3)),
		TilePlacement.make_emitter(Vector2i(0, 4), GridTypes.Direction.RIGHT, GridTypes.BeamColor.RED),
		TilePlacement.make_splitter_selector(Vector2i(1, 4), GridTypes.Direction.RIGHT),
		TilePlacement.make_target(Vector2i(1, 2), GridTypes.BeamColor.RED),
	]
	return lv


func test_hint_ladder_nudge_tile_ghost() -> void:
	var grid: GridManager = GRID_SCENE.instantiate()
	grid.size = Vector2(500, 500)
	runner.add_child(grid)
	grid.load_level(_hint_level())
	var hm := HintManager.new()
	hm.bind(grid)
	hm.progressive = true
	hm.configure({Vector2i(3, 0): GridTypes.MirrorOrientation.BACKSLASH, Vector2i(1, 4): GridTypes.Direction.UP})
	var nudges := watch(hm.target_nudged)
	var tiles := watch(hm.hint_shown)
	var ghosts := watch(hm.ghost_shown)
	eq(grid.get_unlit_required_targets().size(), 2)
	ok(hm.request_hint())
	eq(nudges.size(), 1, "1st press: free target nudge")
	eq(tiles.size(), 0, "a nudge is not a tile hint (no star cap)")
	eq(hm.stage, HintManager.Stage.NUDGED)
	var nudged: Vector2i = nudges[0][0]
	ok(nudged in [Vector2i(3, 3), Vector2i(1, 2)])
	eq(grid._hint_node.color, TutorialHighlight.NUDGE_COLOR)
	ok(hm.request_hint())
	eq(tiles.size(), 1, "2nd press: the tile")
	eq(grid._hint_node.color, TutorialHighlight.HIGHLIGHT_COLOR)
	var tile: Vector2i = tiles[0][0]
	ok(hm.request_hint())
	eq(ghosts.size(), 1, "3rd press: the solved orientation")
	ok(grid.has_hint_ghost())
	eq(grid._hint_ghost.four_state, grid.is_four_state_tile(tile))
	grid.queue_redraw()
	await frames(2)
	# A move resets the ladder to the nudge.
	grid._on_orientable_tile_clicked(tile)
	eq(hm.stage, HintManager.Stage.NONE)
	ok(not grid.has_hint_ghost())
	hm.request_hint()
	eq(nudges.size(), 2)
	# Permission path: the TILE step waits for the provider, nudge/ghost never ask.
	var asks := [0]
	hm.permission_provider = func(_h: HintManager) -> void: asks[0] += 1
	hm.configure(hm.solution)
	hm.request_hint()
	eq(asks[0], 0, "the nudge never asks for permission")
	hm.request_hint()
	eq(asks[0], 1, "the tile asks")
	hm.grant_hint()
	hm.request_hint()
	eq(asks[0], 1, "the ghost never asks")
	# Non-progressive (tutorials) keeps Phase 1: first press = tile.
	hm.permission_provider = Callable()
	hm.progressive = false
	hm.configure(hm.solution)
	var before := tiles.size()
	hm.request_hint()
	eq(tiles.size(), before + 1)
	# No unlit target -> the ladder skips straight to the tile.
	hm.progressive = true
	hm.configure({Vector2i(3, 0): GridTypes.MirrorOrientation.BACKSLASH})
	var lit := LevelData.new()
	lit.grid_width = 3
	lit.grid_height = 1
	lit.tiles = [
		TilePlacement.make_emitter(Vector2i(0, 0), GridTypes.Direction.RIGHT),
		TilePlacement.make_mirror(Vector2i(1, 0), GridTypes.MirrorOrientation.SLASH),
		TilePlacement.make_target(Vector2i(2, 0), GridTypes.BeamColor.WHITE, false),
	]
	grid.load_level(lit)
	eq(hm.get_nudge_target(), null)
	grid.queue_free()


func test_game_hint_ladder_caps_only_on_tile() -> void:
	GameManager.start_procedural_level(3)
	await frames(4)
	var game := current_scene()
	ok(game._hint.progressive)
	game._on_hint_pressed()
	ok(not game._hint_used_this_attempt, "a nudge never caps stars")
	game._on_hint_pressed()
	ok(game._hint_used_this_attempt, "the tile hint caps stars")


# --- Achievements -----------------------------------------------------------------------------

func test_achievements_derive_from_save() -> void:
	eq(Achievements.evaluate(), [], "fresh profile: nothing earned")
	eq(Achievements.unlocked_count(), 0)
	SaveManager.procedural_current_level = 51
	var got := Achievements.evaluate()
	var ids := got.map(func(e: Dictionary) -> String: return e["id"])
	ok("first_light" in ids and "apprentice" in ids)
	eq(Achievements.evaluate(), [], "never unlocked twice")
	SaveManager.reset_main_progress_for_new_game()
	ok(SaveManager.is_achievement_unlocked("apprentice"), "achievements survive NEW GAME")
	for i in range(1, 11):
		SaveManager.tutorial_completed_levels[str(i)] = true
	for i in range(25):
		SaveManager.procedural_best_stars["%d|4" % (i + 1)] = 3
	SaveManager.perfect_levels["c1"] = true
	SaveManager.daily_best_streak = 7
	SaveManager.daily_results = {"2026-01-01": {"stars": 3, "moves": 4}}
	ids = Achievements.evaluate().map(func(e: Dictionary) -> String: return e["id"])
	for want in ["graduate", "star_collector", "flawless", "daily_week", "daily_first"]:
		ok(want in ids, want)
	eq(Achievements.stat_value("nonsense"), 0)
	eq(Achievements.find("flawless")["goal"], 1)
	eq(Achievements.find("nope"), {})
	eq(AchievementConfig.platform_id("first_light"), "", "no Play Console ids configured yet")
	AchievementConfig.report_platform("first_light") # empty id: a no-op
	SaveManager._apply_data({})
	eq(SaveManager.achievements, {})


func test_tutorial_completion_records_achievements() -> void:
	for i in range(1, 10):
		SaveManager.tutorial_completed_levels[str(i)] = true
	GameManager.start_tutorial(10)
	await frames(4)
	var game := current_scene()
	game._on_tutorial_finished()
	await frames(2)
	ok(SaveManager.is_achievement_unlocked("graduate"))
