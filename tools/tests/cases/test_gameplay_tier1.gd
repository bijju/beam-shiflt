extends TestCase
## Tier 1 gameplay features: undo, long-press counter-clockwise rotation, Colour Assist glyphs,
## target beam inspection, haptics gating, and their settings.

const GRID_SCENE := preload("res://scenes/gameplay/grid.tscn")

var _grid: GridManager


func before_each() -> void:
	Haptics.record_only = true
	Haptics.recorder.clear()
	SaveManager.haptics_enabled = true
	ColorGlyph.enabled = false
	_grid = GRID_SCENE.instantiate()
	_grid.size = Vector2(600, 600)
	runner.add_child(_grid)


func after_each() -> void:
	Haptics.record_only = false
	Haptics.recorder.clear()
	ColorGlyph.enabled = false
	SaveManager.color_assist_enabled = false
	if is_instance_valid(_grid):
		_grid.queue_free()
	runner.get_tree().paused = false
	reset_scene()


## RED emitter -> Selector at (2,2) (starts routing RIGHT) -> RED target above it at (2,0).
## Solved = selector output UP: 3 clockwise taps or 1 counter-clockwise long press.
func _selector_level() -> LevelData:
	var lv := LevelData.new()
	lv.grid_width = 5
	lv.grid_height = 5
	lv.optimal_moves = 1
	lv.tiles = [
		TilePlacement.make_emitter(Vector2i(0, 2), GridTypes.Direction.RIGHT, GridTypes.BeamColor.RED),
		TilePlacement.make_splitter_selector(Vector2i(2, 2), GridTypes.Direction.RIGHT),
		TilePlacement.make_target(Vector2i(2, 0), GridTypes.BeamColor.RED),
	]
	return lv


## White emitter -> mirror at (3,0) (starts "/" = beam leaves upward) -> target at (3,3).
func _mirror_level() -> LevelData:
	var lv := LevelData.new()
	lv.grid_width = 5
	lv.grid_height = 5
	lv.tiles = [
		TilePlacement.make_emitter(Vector2i(0, 0), GridTypes.Direction.RIGHT),
		TilePlacement.make_mirror(Vector2i(3, 0), GridTypes.MirrorOrientation.SLASH),
		TilePlacement.make_mirror(Vector2i(1, 4), GridTypes.MirrorOrientation.SLASH),
		TilePlacement.make_target(Vector2i(3, 3)),
	]
	return lv


func test_undo_restores_tile_and_is_never_a_move() -> void:
	_grid.load_level(_mirror_level())
	var moves := watch(_grid.move_made)
	var undos := watch(_grid.move_undone)
	ok(not _grid.can_undo(), "nothing to undo on a fresh load")
	eq(_grid.undo_last_move(), false)
	_grid._on_orientable_tile_clicked(Vector2i(1, 4))
	_grid._on_orientable_tile_clicked(Vector2i(1, 4))
	eq(_grid.get_undo_depth(), 2)
	eq(moves.size(), 2)
	ok(_grid.undo_last_move())
	eq(_grid.tile_orientations[Vector2i(1, 4)], GridTypes.MirrorOrientation.BACKSLASH, "undo restores the previous orientation")
	eq(moves.size(), 2, "undo never emits move_made")
	eq(undos.size(), 1)
	ok(_grid.undo_last_move())
	eq(_grid.tile_orientations[Vector2i(1, 4)], GridTypes.MirrorOrientation.SLASH)
	ok(not _grid.can_undo())
	# Locked/restricted input (tutorial steps) disables undo.
	_grid._on_orientable_tile_clicked(Vector2i(1, 4))
	_grid.interaction_locked = true
	ok(not _grid.can_undo())
	_grid.interaction_locked = false
	_grid.interaction_restricted_to = Vector2i(1, 4)
	ok(not _grid.can_undo())
	_grid.interaction_restricted_to = null
	# Restore clears history (Continue never undoes into a previous session).
	_grid.restore_orientations({Vector2i(1, 4): GridTypes.MirrorOrientation.SLASH})
	ok(not _grid.can_undo())


func test_undo_unavailable_after_solve_and_silent() -> void:
	_grid.load_level(_mirror_level())
	_grid._on_orientable_tile_clicked(Vector2i(3, 0))
	ok(_grid.is_solved, "BACKSLASH sends the beam down into the target")
	ok(not _grid.can_undo(), "a solve can never be taken back")
	eq(_grid.undo_last_move(), false)
	eq(Haptics.recorder, [Haptics.TARGET_MS, Haptics.SOLVED_MS], "one target pulse + one solved pulse")


func test_long_press_rotates_counter_clockwise_as_one_move() -> void:
	_grid.load_level(_selector_level())
	var pos := Vector2i(2, 2)
	var moves := watch(_grid.move_made)
	ok(_grid.is_four_state_tile(pos))
	ok(not _grid.is_four_state_tile(Vector2i(0, 2)))
	_grid._on_orientable_tile_long_pressed(pos)
	eq(_grid.tile_orientations[pos], GridTypes.Direction.UP, "RIGHT -> UP is one counter-clockwise step")
	eq(moves.size(), 1)
	ok(_grid.is_solved)
	# A tutorial-pinned tile degrades a long press to the normal clockwise tap.
	_grid.load_level(_selector_level())
	_grid.interaction_restricted_to = pos
	_grid._on_orientable_tile_long_pressed(pos)
	eq(_grid.tile_orientations[pos], GridTypes.Direction.DOWN)
	# Undo also works for four-state tiles.
	_grid.interaction_restricted_to = null
	ok(_grid.undo_last_move())
	eq(_grid.tile_orientations[pos], GridTypes.Direction.RIGHT)


func test_tap_gesture_short_and_long() -> void:
	var host := Control.new()
	runner.add_child(host)
	var log: Array = []
	var g := TapGesture.new(host, func() -> void: log.append("tap"), func() -> void: log.append("long"))
	var down := InputEventMouseButton.new()
	down.button_index = MOUSE_BUTTON_LEFT
	down.pressed = true
	var up := InputEventMouseButton.new()
	up.button_index = MOUSE_BUTTON_LEFT
	up.pressed = false
	ok(not g.handle(InputEventKey.new()))
	ok(g.handle(up), "a stray release is swallowed")
	eq(log, [])
	g.handle(down)
	g.handle(up)
	eq(log, ["tap"], "short press = tap on release")
	g.handle(down)
	await runner.get_tree().create_timer(TapGesture.LONG_PRESS_SECONDS + 0.15).timeout
	eq(log, ["tap", "long"], "held = long press while still down")
	g.handle(up)
	eq(log, ["tap", "long"], "the release after a long press is not also a tap")
	# A quick tap after a long press: the earlier timer must not fire for the new press.
	g.handle(down)
	g.handle(up)
	await runner.get_tree().create_timer(TapGesture.LONG_PRESS_SECONDS + 0.15).timeout
	eq(log, ["tap", "long", "tap"])
	host.queue_free()


func test_selector_and_fusion_tiles_emit_long_press() -> void:
	for scene in ["res://scenes/tiles/splitter_selector.tscn", "res://scenes/tiles/fusion.tscn"]:
		var tile: Control = load(scene).instantiate()
		runner.add_child(tile)
		tile.set("grid_position", Vector2i(4, 1))
		var longs := watch(tile.tile_long_pressed)
		var taps := watch(tile.tile_clicked)
		var down := InputEventMouseButton.new()
		down.button_index = MOUSE_BUTTON_LEFT
		down.pressed = true
		tile._gui_input(down)
		await runner.get_tree().create_timer(TapGesture.LONG_PRESS_SECONDS + 0.15).timeout
		var up := down.duplicate()
		up.pressed = false
		tile._gui_input(up)
		eq(longs.size(), 1, scene)
		eq(longs[0][0], Vector2i(4, 1))
		eq(taps.size(), 0, "%s: no tap after a long press" % scene)
		tile.set("rotatable", false)
		tile._gui_input(down)
		tile._gui_input(up)
		eq(taps.size(), 0, "fixed tiles never emit")
		tile.queue_free()


func test_haptics_gate() -> void:
	_grid.load_level(_mirror_level())
	_grid.restore_orientations({Vector2i(3, 0): GridTypes.MirrorOrientation.SLASH})
	_grid.reset_level()
	eq(Haptics.recorder, [], "load/restore/reset never vibrate")
	SaveManager.haptics_enabled = false
	_grid._on_orientable_tile_clicked(Vector2i(3, 0))
	eq(Haptics.recorder, [], "disabled = silent")
	ok(not Haptics.is_supported(), "desktop test host is not a mobile device")
	Haptics.record_only = false
	SaveManager.haptics_enabled = true
	Haptics.hazard_hit() # desktop: a no-op, must not error


func test_hazard_haptic() -> void:
	var lv := LevelData.new()
	lv.grid_width = 4
	lv.grid_height = 3
	lv.tiles = [
		TilePlacement.make_emitter(Vector2i(0, 0), GridTypes.Direction.RIGHT),
		TilePlacement.make_mirror(Vector2i(2, 0), GridTypes.MirrorOrientation.SLASH),
		TilePlacement.make_hazard(Vector2i(2, 2)),
		TilePlacement.make_target(Vector2i(3, 0)),
	]
	_grid.load_level(lv)
	_grid._on_orientable_tile_clicked(Vector2i(2, 0))
	eq(Haptics.recorder, [Haptics.HAZARD_MS])


func test_color_glyphs() -> void:
	eq(ColorGlyph.letter_for(GridTypes.BeamColor.RED), "R")
	eq(ColorGlyph.letter_for(GridTypes.BeamColor.CYAN), "C")
	eq(ColorGlyph.letter_for(GridTypes.BeamColor.WHITE), "", "WHITE is neutral: no glyph")
	_grid.load_level(_selector_level())
	var layer: BeamGlyphLayer = _grid.get_node("BeamGlyphs")
	eq(layer.glyph_count(), 0, "Colour Assist off draws nothing")
	ColorGlyph.enabled = true
	_grid.reset_level()
	ok(layer.glyph_count() >= 1, "a RED run of >= 2 cells gets a letter")
	for child in _grid.get_node("Tiles").get_children():
		child.queue_redraw()
	layer.queue_redraw()
	await frames(2)


func test_target_inspection_is_read_only() -> void:
	_grid.load_level(_selector_level())
	await frames(1)
	var before := _grid.tile_orientations.duplicate()
	var moves := watch(_grid.move_made)
	var inspected := watch(_grid.target_inspected)
	var miss := _grid.find_closest_beam(Vector2i(2, 0), GridTypes.BeamColor.RED)
	near(float(miss["distance"]), 2.0, 0.001, "beam passes two cells below the target")
	ok(bool(miss["accepted"]))
	_grid.inspect_target(Vector2i(2, 0))
	_grid.inspect_target(Vector2i(2, 0)) # a second tap replaces, never stacks
	var fx := _grid.get_node("ImpactFX").get_children().filter(func(n: Node) -> bool: return n is BeamInspectFX)
	eq(fx.size(), 1)
	ok(fx[0].has_gap())
	eq(inspected.size(), 2)
	eq(moves.size(), 0, "inspection is never a move")
	eq(_grid.tile_orientations, before)
	_grid.inspect_target(Vector2i(4, 4)) # not a target: ignored
	eq(inspected.size(), 2)
	_grid._on_orientable_tile_long_pressed(Vector2i(2, 2))
	var hit := _grid.find_closest_beam(Vector2i(2, 0), GridTypes.BeamColor.RED)
	near(float(hit["distance"]), 0.0)
	# Tapping the target tile view routes to inspection.
	var target_node: TargetTile = null
	for c in _grid.get_node("Tiles").get_children():
		if c is TargetTile:
			target_node = c
	var down := InputEventMouseButton.new()
	down.button_index = MOUSE_BUTTON_LEFT
	down.pressed = true
	target_node._gui_input(down)
	eq(inspected.size(), 3)
	await frames(2)


func test_settings_round_trip_and_cloud_keeps_device_values() -> void:
	SaveManager.haptics_enabled = false
	SaveManager.color_assist_enabled = true
	var d := SaveManager.to_dict()
	eq(d["haptics_enabled"], false)
	eq(d["color_assist_enabled"], true)
	var cloud := d.duplicate(true)
	cloud["haptics_enabled"] = true
	cloud["color_assist_enabled"] = false
	SaveManager.adopt_cloud_data(cloud)
	eq(SaveManager.haptics_enabled, false, "device setting never adopted from the cloud")
	eq(SaveManager.color_assist_enabled, true)
	SaveManager._apply_data({})
	eq(SaveManager.haptics_enabled, true, "default on")
	eq(SaveManager.color_assist_enabled, false, "default off")


func test_settings_menu_toggles() -> void:
	runner.get_tree().change_scene_to_file("res://scenes/ui/settings_menu.tscn")
	await frames(4)
	var menu := current_scene()
	var ca: Button = menu.get_node("%ColorAssistToggle")
	ca.button_pressed = true
	ok(SaveManager.color_assist_enabled)
	ok(ColorGlyph.enabled)
	var hp: Button = menu.get_node("%HapticsToggle")
	ok(not hp.get_parent().visible, "no vibration row on desktop")
	hp.button_pressed = false
	eq(SaveManager.haptics_enabled, false)
	hp.button_pressed = true
	eq(Haptics.recorder, [Haptics.TARGET_MS], "turning it on plays a sample pulse")
	ca.button_pressed = false
	ok(not ColorGlyph.enabled)


func test_game_hud_undo_flow() -> void:
	GameManager.start_procedural_level(3)
	await frames(4)
	var game := current_scene()
	var grid: GridManager = game.get_node("%PuzzleGrid")
	var undo: Button = game.get_node("%UndoButton")
	ok(undo.visible)
	ok(undo.disabled, "nothing to undo yet")
	var pos: Vector2i = grid.tile_orientations.keys()[0]
	var before: int = grid.tile_orientations[pos]
	grid._on_orientable_tile_clicked(pos)
	if grid.is_solved:
		return # a one-tap board solved itself; the undo contract is covered by the grid tests
	ok(not undo.disabled)
	eq(game.moves_used, 1)
	game._on_undo_pressed()
	eq(grid.tile_orientations[pos], before)
	eq(game.moves_used, 1, "undo never refunds the move")
	eq(SaveManager.procedural_resume_move_count, 1)
	eq(int(SaveManager.get_procedural_resume_orientations()[pos]), before, "resume state follows the undo")
	ok(undo.disabled)


func test_tutorial_hides_undo() -> void:
	GameManager.start_tutorial(1)
	await frames(4)
	var game := current_scene()
	ok(not game.get_node("%UndoButton").visible)
	game._on_undo_pressed() # ignored in tutorials
