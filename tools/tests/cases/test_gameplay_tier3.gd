extends TestCase
## Tier 3 mechanics: linked mirrors, multi-beam targets, chain Fusion - their simulation rules, the
## opt-in guarantee (defaults reproduce the old behaviour), solver/validator support, the views, and
## an exhaustive uniqueness proof for every Lab tutorial (T35-T40).

const GRID_SCENE := preload("res://scenes/gameplay/grid.tscn")


func after_each() -> void:
	reset_scene()


func _lv(w: int, h: int, tiles: Array[TilePlacement]) -> LevelData:
	var lv := LevelData.new()
	lv.grid_width = w
	lv.grid_height = h
	lv.tiles = tiles
	return lv


# --- Simulation rules --------------------------------------------------------------------------

func test_multi_beam_target_counts_distinct_sides() -> void:
	# Two emitters into one 2-beam target, from the left and from above.
	var both := _lv(5, 5, [
		TilePlacement.make_emitter(Vector2i(0, 2), GridTypes.Direction.RIGHT),
		TilePlacement.make_emitter(Vector2i(2, 0), GridTypes.Direction.DOWN),
		TilePlacement.make_multi_target(Vector2i(2, 2), 2),
	])
	var r := LaserSystem.simulate_until_stable(both, {})
	ok(r["solved"])
	eq(r["target_beam_counts"][Vector2i(2, 2)], 2)
	# One beam only: not activated, count 1.
	var one := _lv(5, 5, [
		TilePlacement.make_emitter(Vector2i(0, 2), GridTypes.Direction.RIGHT),
		TilePlacement.make_multi_target(Vector2i(2, 2), 2),
	])
	r = LaserSystem.simulate_until_stable(one, {})
	ok(not r["solved"])
	eq(r["target_beam_counts"][Vector2i(2, 2)], 1)
	# Two beams from the SAME side count once: the splitter's branch and the straight beam both enter
	# the target from the left.
	var same := _lv(5, 5, [
		TilePlacement.make_emitter(Vector2i(0, 2), GridTypes.Direction.RIGHT),
		TilePlacement.make_emitter(Vector2i(3, 0), GridTypes.Direction.DOWN),
		TilePlacement.make_splitter(Vector2i(3, 2), GridTypes.MirrorOrientation.BACKSLASH, false),
		TilePlacement.make_multi_target(Vector2i(4, 2), 2),
	])
	r = LaserSystem.simulate_until_stable(same, {})
	eq(r["target_beam_counts"][Vector2i(4, 2)], 1, "one side, however many beams")
	ok(not r["solved"])
	# A wrong colour never counts.
	var color := _lv(5, 5, [
		TilePlacement.make_emitter(Vector2i(0, 2), GridTypes.Direction.RIGHT, GridTypes.BeamColor.RED),
		TilePlacement.make_emitter(Vector2i(2, 0), GridTypes.Direction.DOWN, GridTypes.BeamColor.BLUE),
		TilePlacement.make_multi_target(Vector2i(2, 2), 2, GridTypes.BeamColor.RED),
	])
	r = LaserSystem.simulate_until_stable(color, {})
	ok(not r["solved"])
	# Classic targets never appear in target_beam_counts (old code path, byte-identical).
	var classic := _lv(5, 5, [
		TilePlacement.make_emitter(Vector2i(0, 2), GridTypes.Direction.RIGHT),
		TilePlacement.make_target(Vector2i(3, 2)),
	])
	r = LaserSystem.simulate_until_stable(classic, {})
	ok(r["solved"])
	eq(r["target_beam_counts"], {})


func test_chain_fusion_channels() -> void:
	var Y := GridTypes.BeamColor.YELLOW
	var B := GridTypes.BeamColor.BLUE
	eq(GridTypes.combine_beam_channels([Y, B]), GridTypes.BeamColor.WHITE)
	eq(GridTypes.combine_beam_channels([GridTypes.BeamColor.CYAN, GridTypes.BeamColor.RED]), GridTypes.BeamColor.WHITE)
	eq(GridTypes.combine_beam_channels([GridTypes.BeamColor.MAGENTA, GridTypes.BeamColor.RED]), GridTypes.BeamColor.MAGENTA)
	eq(GridTypes.combine_beam_channels([GridTypes.BeamColor.RED, GridTypes.BeamColor.GREEN]), Y)
	eq(GridTypes.combine_beam_channels([Y, Y]), -1, "one distinct colour is not a fusion")
	eq(GridTypes.combine_beam_channels([GridTypes.BeamColor.WHITE, Y]), -1, "WHITE is never an input")
	ok(GridTypes.is_chain_fusion_input_color(Y))
	ok(not GridTypes.is_chain_fusion_input_color(GridTypes.BeamColor.WHITE))
	eq(GridTypes.combine_beam_colors([Y, B]), -1, "the frozen classic rule is unchanged")


func test_classic_node_still_ignores_composites() -> void:
	# The same board with a classic node in place of the chain node: YELLOW is absorbed, no output.
	var tiles: Array[TilePlacement] = [
		TilePlacement.make_emitter(Vector2i(0, 1), GridTypes.Direction.RIGHT, GridTypes.BeamColor.RED),
		TilePlacement.make_emitter(Vector2i(2, 3), GridTypes.Direction.UP, GridTypes.BeamColor.GREEN),
		TilePlacement.make_fusion(Vector2i(2, 1), GridTypes.Direction.RIGHT, false),
		TilePlacement.make_emitter(Vector2i(4, 4), GridTypes.Direction.UP, GridTypes.BeamColor.BLUE),
		TilePlacement.make_fusion(Vector2i(4, 1), GridTypes.Direction.RIGHT),
		TilePlacement.make_target(Vector2i(6, 1)),
	]
	var r := LaserSystem.simulate_until_stable(_lv(7, 5, tiles), {})
	ok(not r["solved"])
	ok(not r["fusion_colors"].has(Vector2i(4, 1)))
	tiles[4] = TilePlacement.make_chain_fusion(Vector2i(4, 1), GridTypes.Direction.RIGHT)
	r = LaserSystem.simulate_until_stable(_lv(7, 5, tiles), {})
	ok(r["solved"])
	eq(r["fusion_colors"][Vector2i(4, 1)], GridTypes.BeamColor.WHITE)
	ok(r["converged"])


# --- Linked mirrors: grid, undo, solver, validator --------------------------------------------

func test_linked_mirrors_rotate_together() -> void:
	var grid: GridManager = GRID_SCENE.instantiate()
	grid.size = Vector2(500, 500)
	runner.add_child(grid)
	grid.load_level(LevelManager.get_tutorial_level(35))
	var moves := watch(grid.move_made)
	eq(grid.get_linked_tiles(Vector2i(2, 1)), [Vector2i(2, 1), Vector2i(2, 3)])
	eq(grid.get_linked_tiles(Vector2i(4, 3)), [Vector2i(4, 3)])
	grid._on_orientable_tile_clicked(Vector2i(2, 3))
	eq(moves.size(), 1, "one tap on a linked pair is one move")
	eq(grid.tile_orientations[Vector2i(2, 1)], GridTypes.MirrorOrientation.BACKSLASH)
	eq(grid.tile_orientations[Vector2i(2, 3)], GridTypes.MirrorOrientation.BACKSLASH)
	ok(grid.is_solved)
	grid.load_level(LevelManager.get_tutorial_level(36))
	grid._on_orientable_tile_clicked(Vector2i(3, 4))
	ok(grid.undo_last_move())
	eq(grid.tile_orientations[Vector2i(3, 1)], GridTypes.MirrorOrientation.BACKSLASH, "undo restores every member")
	eq(grid.tile_orientations[Vector2i(3, 4)], GridTypes.MirrorOrientation.BACKSLASH)
	var labels := []
	for c in grid.get_node("Tiles").get_children():
		if c is MirrorTile and c.link_label != "" and not c.is_queued_for_deletion():
			labels.append(c.link_label)
	eq(labels, ["A", "A"])
	await frames(2)
	grid.queue_free()


func test_solver_treats_link_group_as_one_move() -> void:
	var t35 := LevelManager.get_tutorial_level(35)
	var r := LevelSolver.analyze(t35)
	eq(r["status"], "SOLVABLE")
	eq(r["optimal_moves"], 1, "the pair is one move, not two")
	var t36 := LevelManager.get_tutorial_level(36)
	r = LevelSolver.analyze(t36)
	eq(r["optimal_moves"], 2)
	eq(r["shortest_solution_count"], 1)
	for lv in [t35, t36, LevelManager.get_tutorial_level(37), LevelManager.get_tutorial_level(38), LevelManager.get_tutorial_level(39), LevelManager.get_tutorial_level(40)]:
		eq(LevelValidator.validate(lv)["errors"], [], lv.display_name)


func test_validator_rejects_bad_tier3_data() -> void:
	var lone := TilePlacement.make_linked_mirror(Vector2i(1, 1), GridTypes.MirrorOrientation.SLASH, "solo")
	var bad_split := TilePlacement.make_splitter(Vector2i(2, 1), GridTypes.MirrorOrientation.SLASH)
	bad_split.rotation_link_id = "x"
	var bad_split2 := TilePlacement.make_splitter(Vector2i(3, 1), GridTypes.MirrorOrientation.SLASH)
	bad_split2.rotation_link_id = "x"
	var bad_beams := TilePlacement.make_emitter(Vector2i(0, 0), GridTypes.Direction.RIGHT)
	bad_beams.required_beams = 2
	var bad_chain := TilePlacement.make_mirror(Vector2i(0, 3), GridTypes.MirrorOrientation.SLASH)
	bad_chain.accepts_composite = true
	var lv := _lv(5, 5, [bad_beams, lone, bad_split, bad_split2, bad_chain, TilePlacement.make_target(Vector2i(4, 4))])
	var errors: Array = LevelValidator.validate(lv)["errors"]
	eq(errors.size(), 5, str(errors))


# --- Views ----------------------------------------------------------------------------------------

func test_tier3_views_draw() -> void:
	var grid: GridManager = GRID_SCENE.instantiate()
	grid.size = Vector2(500, 500)
	runner.add_child(grid)
	for id in [37, 39]:
		grid.load_level(LevelManager.get_tutorial_level(id))
		await frames(2)
	var target: TargetTile = null
	grid.load_level(LevelManager.get_tutorial_level(37))
	for c in grid.get_node("Tiles").get_children():
		if c is TargetTile and not c.is_queued_for_deletion():
			target = c
	eq(target.beams_needed, 2)
	eq(target.beams_arrived, 1, "one beam already arrives at the start")
	grid._on_orientable_tile_clicked(Vector2i(2, 0))
	eq(target.beams_arrived, 2)
	ok(grid.is_solved)
	grid.load_level(LevelManager.get_tutorial_level(39))
	var chains := grid.get_node("Tiles").get_children().filter(func(n: Node) -> bool: return n is FusionTile and n.chain and not n.is_queued_for_deletion())
	eq(chains.size(), 1)
	await frames(2)
	grid.queue_free()


# --- Lab tutorials: exhaustive uniqueness ------------------------------------------------------

## Every reachable board of a level: each unlinked orientable tile and each link group is one "unit";
## 2-state units take 2 values, 4-state (Fusion/Selector) units take 4. Returns
## {solved_states: Array[Dictionary], min_taps: int} where taps counts clockwise steps per unit.
func _enumerate(lv: LevelData) -> Dictionary:
	var units: Array = [] # [{positions: Array, states: int, start: int}]
	var by_link := {}
	for t in lv.tiles:
		if not t.rotatable:
			continue
		if t.tile_type in [GridTypes.TileType.MIRROR, GridTypes.TileType.SPLITTER, GridTypes.TileType.ONE_WAY_REFLECTOR]:
			if t.rotation_link_id != "" and by_link.has(t.rotation_link_id):
				units[by_link[t.rotation_link_id]]["positions"].append(t.position)
				units[by_link[t.rotation_link_id]]["starts"].append(t.mirror_orientation)
				continue
			if t.rotation_link_id != "":
				by_link[t.rotation_link_id] = units.size()
			units.append({"positions": [t.position], "starts": [t.mirror_orientation], "states": 2})
		elif t.tile_type in [GridTypes.TileType.FUSION, GridTypes.TileType.SPLITTER_SELECTOR]:
			units.append({"positions": [t.position], "starts": [t.direction], "states": 4})
	var base := lv.get_initial_tile_orientations()
	for t in lv.tiles:
		if t.tile_type in [GridTypes.TileType.FUSION, GridTypes.TileType.SPLITTER_SELECTOR]:
			base[t.position] = t.direction
	var total := 1
	for u in units:
		total *= int(u["states"])
	var solved: Array = []
	var min_taps := 1 << 30
	for code in range(total):
		var o := base.duplicate()
		var rest := code
		var taps := 0
		for u in units:
			var k := rest % int(u["states"])
			rest /= int(u["states"])
			taps += k
			for i in range(u["positions"].size()):
				o[u["positions"][i]] = posmod(int(u["starts"][i]) + k, int(u["states"])) if int(u["states"]) == 4 else (int(u["starts"][i]) ^ (k & 1))
		var r := LaserSystem.simulate_until_stable(lv, o)
		if r["solved"]:
			ok(r["converged"], "%s: solved state must settle" % lv.display_name)
			solved.append(o)
			min_taps = mini(min_taps, taps)
	return {"solved_states": solved, "min_taps": min_taps}


func test_lab_tutorials_have_exactly_one_solution() -> void:
	var expected_taps := {35: 1, 36: 2, 37: 1, 38: 2, 39: 1, 40: 3}
	for id in range(LevelManager.LAB_TUTORIAL_FIRST, LevelManager.LAB_TUTORIAL_LAST + 1):
		var lv := LevelManager.get_tutorial_level(id)
		ok(lv != null, "T%d loads" % id)
		ok(lv.display_name.length() <= 13, "T%d name fits the HUD" % id)
		var e := _enumerate(lv)
		eq(e["solved_states"].size(), 1, "T%d has exactly one solved board" % id)
		eq(e["min_taps"], expected_taps[id], "T%d minimal clockwise taps" % id)
		# The hand-authored hint entry is exactly that solved board.
		var hint := HintManager.table_solution("t%d" % id)
		ok(not hint.is_empty(), "T%d has a hint entry" % id)
		for pos in hint:
			eq(int(e["solved_states"][0][pos]), hint[pos], "T%d hint at %s" % [id, pos])
		# The start board is not already solved.
		ok(not LaserSystem.simulate_until_stable(lv, lv.get_initial_tile_orientations())["solved"], "T%d not pre-solved" % id)


func test_lab_tutorial_unlock_rules() -> void:
	var first := LevelManager.LAB_TUTORIAL_FIRST
	if not LevelManager.UNLOCK_ALL_ERA_2_TUTORIALS_FOR_TESTING:
		ok(not LevelManager.is_tutorial_level_selectable(first), "locked on a fresh save")
		SaveManager.procedural_current_level = LevelManager.LAB_TUTORIAL_UNLOCK_PROCEDURAL_LEVEL
		ok(LevelManager.is_tutorial_level_selectable(first))
		ok(not LevelManager.is_tutorial_level_selectable(first + 1), "sequential after the first")
		SaveManager.record_tutorial_level_result(first, LevelManager.get_tutorial_level_count())
		ok(LevelManager.is_tutorial_level_selectable(first + 1))
	eq(LevelManager.get_tutorial_level_count(), LevelManager.LAB_TUTORIAL_LAST)
	for i in range(first, LevelManager.LAB_TUTORIAL_LAST + 1):
		SaveManager.tutorial_completed_levels[str(i)] = true
	ok("lab_graduate" in Achievements.evaluate().map(func(e: Dictionary) -> String: return e["id"]))


func test_lab_tutorials_play_through_in_game() -> void:
	for id in range(LevelManager.LAB_TUTORIAL_FIRST, LevelManager.LAB_TUTORIAL_LAST + 1):
		GameManager.start_tutorial(id)
		await frames(4)
		var game := current_scene()
		var grid: GridManager = game.get_node("%PuzzleGrid")
		var guard := 0
		while not grid.is_solved and guard < 30:
			guard += 1
			var step: TutorialStepData = game._tutorial.get_current_step()
			if step == null:
				break
			match step.step_type:
				TutorialStepData.StepType.MESSAGE:
					game._tutorial.advance()
				TutorialStepData.StepType.REQUIRE_TILE_TAP:
					grid._on_orientable_tile_clicked(step.target_position)
				_:
					solve_by_taps(grid, HintManager.table_solution("t%d" % id))
			await frames(1)
		ok(grid.is_solved, "T%d solvable through its own steps" % id)
		reset_scene()
