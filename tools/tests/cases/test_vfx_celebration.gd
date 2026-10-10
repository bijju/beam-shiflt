extends TestCase
## VFX-4: level-completion celebration. Lifecycle, de-duplication, settings and
## the "never delays the popup" timing contract; how it LOOKS is a RENDERED check.

const GAME_SCRIPT := preload("res://scripts/gameplay/game.gd")

var _saved_level: VfxSettings.Level


func before_each() -> void:
	_saved_level = VfxSettings.level
	VfxSettings.level = VfxSettings.Level.FULL


func after_each() -> void:
	VfxSettings.level = _saved_level
	reset_scene()


func _grid() -> GridManager:
	var d := LevelData.new()
	d.grid_width = 5
	d.grid_height = 5
	d.tiles.append(TilePlacement.make_emitter(Vector2i(1, 0), GridTypes.Direction.DOWN))
	d.tiles.append(TilePlacement.make_mirror(Vector2i(1, 2), GridTypes.MirrorOrientation.SLASH))
	d.tiles.append(TilePlacement.make_mirror(Vector2i(0, 4), GridTypes.MirrorOrientation.SLASH))
	d.tiles.append(TilePlacement.make_target(Vector2i(3, 2)))
	var g := GridManager.new()
	g.size = Vector2(600, 800)
	runner.add_child(g)
	g.load_level(d)
	return g


func _cel(g: GridManager) -> Array:
	return g.get_children().filter(func(n): return n is BoardCelebrationFX)


func test_load_is_silent_and_solving_tap_celebrates_once() -> void:
	var g := _grid()
	await frames(3)
	eq(_cel(g).size(), 0, "no celebration on load")
	g._on_orientable_tile_clicked(Vector2i(0, 4)) # unrelated, not solved
	await frames(1)
	eq(_cel(g).size(), 0, "no celebration before the solve")
	g._on_orientable_tile_clicked(Vector2i(1, 2))
	await frames(1)
	ok(g.is_solved)
	eq(_cel(g).size(), 1)
	var fx: BoardCelebrationFX = _cel(g)[0]
	eq(fx.targets.size(), 1)
	for i in 5: # solved board rejects further taps: no duplicate
		g._on_orientable_tile_clicked(Vector2i(1, 2))
	await frames(1)
	eq(_cel(g).size(), 1, "rapid taps after the solve never re-celebrate")


func test_fresh_target_halo_waits_for_vfx2_effect() -> void:
	var g := _grid()
	await frames(3)
	g._on_orientable_tile_clicked(Vector2i(1, 2))
	await frames(1)
	var fx: BoardCelebrationFX = _cel(g)[0]
	eq(fx.targets[0]["delay"], BoardCelebrationFX.TARGET_FX_DURATION, "halo starts only after the target's own activation effect")
	eq(TileImpactFX.DURATION[TileImpactFX.Kind.TARGET], BoardCelebrationFX.TARGET_FX_DURATION, "constant matches VFX-2/VFX-1 target effect")


func test_self_frees_and_fits_inside_existing_popup_delay() -> void:
	ok(BoardCelebrationFX.DURATION_FULL >= 0.6 and BoardCelebrationFX.DURATION_FULL <= 1.0)
	ok(BoardCelebrationFX.DURATION_REDUCED >= 0.6)
	ok(BoardCelebrationFX.DURATION_FULL <= GAME_SCRIPT.LEVEL_COMPLETE_DELAY, "never extends the existing completion delay")
	var g := _grid()
	await frames(3)
	g._on_orientable_tile_clicked(Vector2i(1, 2))
	await frames(1)
	await runner.get_tree().create_timer(BoardCelebrationFX.DURATION_FULL + 0.3).timeout
	eq(_cel(g).size(), 0, "celebration frees itself")


func test_off_spawns_nothing_and_reduced_is_shorter_or_equal() -> void:
	var g := _grid()
	await frames(3)
	VfxSettings.level = VfxSettings.Level.OFF
	g._on_orientable_tile_clicked(Vector2i(1, 2))
	await frames(1)
	ok(g.is_solved, "OFF still solves normally")
	eq(_cel(g).size(), 0)
	VfxSettings.level = VfxSettings.Level.REDUCED
	ok(BoardCelebrationFX.duration_for_current_level() <= BoardCelebrationFX.DURATION_FULL)


func test_reset_and_reload_clear_celebration() -> void:
	var g := _grid()
	await frames(3)
	g._on_orientable_tile_clicked(Vector2i(1, 2))
	await frames(1)
	eq(_cel(g).size(), 1)
	g.load_level(g.level_data) # Reset / Retry / Next Level path
	eq(_cel(g).size(), 0, "reload leaves no stale celebration")
	ok(not g.is_solved)
	g._on_orientable_tile_clicked(Vector2i(1, 2))
	await frames(1)
	eq(_cel(g).size(), 1, "a fresh solve after reset celebrates again")


func test_restore_of_solved_state_is_silent() -> void:
	var g := _grid()
	await frames(3)
	g.restore_orientations({Vector2i(1, 2): GridTypes.MirrorOrientation.BACKSLASH})
	await frames(1)
	eq(_cel(g).size(), 0, "resume/restore is not a player tap")
