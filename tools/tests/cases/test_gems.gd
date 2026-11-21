extends TestCase
## Gem economy (D119): wallet, premium Undo, first-clear rewards, daily rewards, no farming.


func before_each() -> void:
	Engine.time_scale = 1.0


func after_each() -> void:
	Engine.time_scale = 1.0
	runner.get_tree().paused = false
	GameManager.is_daily_mode = false
	GameManager.is_editor_playtest = false
	reset_scene()


func _wait_popup(game: Node) -> void:
	Engine.time_scale = 30.0
	var t0 := Time.get_ticks_msec()
	while not game._complete_popup.visible and Time.get_ticks_msec() - t0 < 6000:
		await frames(1)
	Engine.time_scale = 1.0


func test_wallet_rules_and_persistence() -> void:
	eq(SaveManager.gems, GemEconomy.STARTING_GEMS, "a new player starts with the starting balance")
	var changes := watch(SaveManager.gems_changed)
	ok(SaveManager.spend_gems(3))
	eq(SaveManager.gems, GemEconomy.STARTING_GEMS - 3)
	ok(not SaveManager.spend_gems(1000), "cannot overspend")
	eq(SaveManager.gems, GemEconomy.STARTING_GEMS - 3, "a refused spend changes nothing")
	SaveManager.add_gems(5)
	SaveManager.add_gems(-4)
	eq(SaveManager.gems, GemEconomy.STARTING_GEMS + 2)
	eq(changes.size(), 2, "only real changes are signalled")
	var d := SaveManager.to_dict()
	eq(int(d["gems"]), GemEconomy.STARTING_GEMS + 2)
	# A save from before gems existed starts with the starting balance; a negative value is clamped.
	d.erase("gems")
	SaveManager._apply_data(d)
	eq(SaveManager.gems, GemEconomy.STARTING_GEMS)
	d["gems"] = -7
	SaveManager._apply_data(d)
	eq(SaveManager.gems, 0)


func test_reward_amounts() -> void:
	eq(GemEconomy.level_reward(1), GemEconomy.LEVEL_FIRST_CLEAR)
	eq(GemEconomy.level_reward(3), GemEconomy.LEVEL_FIRST_CLEAR + GemEconomy.THREE_STAR_BONUS)
	eq(GemEconomy.daily_reward(1), GemEconomy.DAILY_FIRST_CLEAR)
	eq(GemEconomy.daily_reward(GemEconomy.STREAK_MILESTONE_DAYS), GemEconomy.DAILY_FIRST_CLEAR + GemEconomy.STREAK_MILESTONE_GEMS)
	eq(GemEconomy.daily_reward(GemEconomy.STREAK_MILESTONE_DAYS + 1), GemEconomy.DAILY_FIRST_CLEAR)


func test_procedural_first_clear_pays_once_and_survives_new_game() -> void:
	eq(SaveManager.reward_procedural_first_clear(1, 2), 2)
	eq(SaveManager.reward_procedural_first_clear(1, 2), 0, "a replay pays nothing")
	eq(SaveManager.reward_procedural_first_clear(2, 1), 1)
	var after := SaveManager.gems
	SaveManager.procedural_current_level = 3
	ok(SaveManager.reset_main_progress_for_new_game())
	eq(SaveManager.gems, after, "NEW GAME keeps the wallet")
	eq(SaveManager.reward_procedural_first_clear(1, 2), 0, "re-clearing after NEW GAME cannot farm gems")
	eq(SaveManager.reward_procedural_first_clear(3, 1), 1)


func test_undo_costs_a_gem_and_never_refunds_the_move() -> void:
	GameManager.start_procedural_level(3)
	await frames(4)
	var game := current_scene()
	var grid: GridManager = game.get_node("%PuzzleGrid")
	var badge: GemBadge = game.get_node("%GemBadge")
	ok(badge.visible, "normal play shows the gem badge")
	eq(badge.count, GemEconomy.STARTING_GEMS)
	var pos: Vector2i = grid.tile_orientations.keys()[0]
	var before: int = grid.tile_orientations[pos]
	grid._on_orientable_tile_clicked(pos)
	if grid.is_solved:
		return
	game._on_undo_pressed()
	eq(grid.tile_orientations[pos], before)
	eq(SaveManager.gems, GemEconomy.STARTING_GEMS - GemEconomy.UNDO_COST, "undo is charged")
	eq(badge.count, SaveManager.gems, "badge follows the balance")
	eq(game.moves_used, 1, "undo never refunds the move")
	# Pressing with nothing to undo charges nothing.
	game._on_undo_pressed()
	eq(SaveManager.gems, GemEconomy.STARTING_GEMS - GemEconomy.UNDO_COST)


func test_undo_refused_without_gems() -> void:
	SaveManager.gems = 0
	GameManager.start_procedural_level(3)
	await frames(4)
	var game := current_scene()
	var grid: GridManager = game.get_node("%PuzzleGrid")
	var undo: Button = game.get_node("%UndoButton")
	var badge: GemBadge = game.get_node("%GemBadge")
	var pos: Vector2i = grid.tile_orientations.keys()[0]
	grid._on_orientable_tile_clicked(pos)
	if grid.is_solved:
		return
	var after_tap: int = grid.tile_orientations[pos]
	ok(not undo.disabled, "stays pressable so the press can explain itself")
	ok(not badge.affordable)
	game._on_undo_pressed()
	eq(grid.tile_orientations[pos], after_tap, "no gems = no undo")
	eq(SaveManager.gems, 0)
	eq(grid.get_undo_depth(), 1, "history is kept for when gems arrive")
	SaveManager.add_gems(1)
	ok(badge.affordable, "earning a gem re-enables it live")
	game._on_undo_pressed()
	ne(grid.tile_orientations[pos], after_tap)
	eq(SaveManager.gems, 0)


func test_qa_sessions_undo_free() -> void:
	SaveManager.gems = 0
	# Editor playtest never writes the save in any build mode (the TEST sessions only exist with QA tools on).
	GameManager.start_editor_playtest(LevelManager.get_campaign_level(1))
	await frames(4)
	var game := current_scene()
	ok(game._undo_is_free(), "editor playtest never touches the save, so undo is free")
	ok(not game.get_node("%GemBadge").visible, "no badge where undo is free")
	var grid: GridManager = game.get_node("%PuzzleGrid")
	var pos: Vector2i = grid.tile_orientations.keys()[0]
	var before: int = grid.tile_orientations[pos]
	grid._on_orientable_tile_clicked(pos)
	if grid.is_solved:
		return
	game._on_undo_pressed()
	eq(grid.tile_orientations[pos], before)
	eq(SaveManager.gems, 0)
	GameManager.is_editor_playtest = false


func test_campaign_first_clear_pays_and_level_select_does_not() -> void:
	GameManager.start_level(1)
	await frames(4)
	var game := current_scene()
	var grid: GridManager = game.get_node("%PuzzleGrid")
	var sol := HintManager.table_solution("c1")
	solve_by_taps(grid, sol)
	await _wait_popup(game)
	ok(game._complete_popup.visible)
	var paid := SaveManager.gems - GemEconomy.STARTING_GEMS
	ok(paid == GemEconomy.level_reward(1) or paid == GemEconomy.level_reward(3), "first campaign clear pays")
	ok(String(game._complete_popup._notes_label.text).contains("+%d GEM" % paid))
	# Replay of the same level: nothing more.
	GameManager.start_level(1)
	await frames(4)
	game = current_scene()
	solve_by_taps(game.get_node("%PuzzleGrid"), sol)
	await _wait_popup(game)
	eq(SaveManager.gems, GemEconomy.STARTING_GEMS + paid, "a replay pays nothing")
	# QA Level Select first clears pay nothing either.
	GameManager.start_level(2, true)
	await frames(4)
	game = current_scene()
	solve_by_taps(game.get_node("%PuzzleGrid"), HintManager.table_solution("c2"))
	await _wait_popup(game)
	eq(SaveManager.gems, GemEconomy.STARTING_GEMS + paid, "Level Select (QA) never pays")


func test_daily_first_clear_pays() -> void:
	var key := "2026-11-21"
	GameManager.start_daily(key)
	await frames(4)
	var game := current_scene()
	var grid: GridManager = game.get_node("%PuzzleGrid")
	var level := DailyPuzzle.level_for_key(key)
	var r := LevelManager.get_procedural_generation_result(level, DailyPuzzle.generator_version_for(level))
	solve_by_taps(grid, r["solution_orientations"])
	await _wait_popup(game)
	eq(SaveManager.gems, GemEconomy.STARTING_GEMS + GemEconomy.daily_reward(SaveManager.daily_streak))
	ok(String(game._complete_popup._notes_label.text).contains("GEM"))
