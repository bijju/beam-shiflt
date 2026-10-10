extends TestCase
## VFX-5: tile rotation feedback. Acceptance gating, one-overlay-per-cell, state
## untouched, settings and cleanup; how it LOOKS is a RENDERED check.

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
	d.tiles.append(TilePlacement.make_mirror(Vector2i(4, 4), GridTypes.MirrorOrientation.SLASH, false))
	d.tiles.append(TilePlacement.make_mirror(Vector2i(2, 4), GridTypes.MirrorOrientation.SLASH))
	d.tiles.append(TilePlacement.make_target(Vector2i(3, 2)))
	var g := GridManager.new()
	g.size = Vector2(600, 800)
	runner.add_child(g)
	g.load_level(d)
	return g


func _fx(g: GridManager) -> Array:
	return g.get_children().filter(func(n): return n is RotationFeedbackFX)


func test_only_accepted_taps_play_and_state_is_untouched() -> void:
	var g := _grid()
	await frames(3)
	eq(_fx(g).size(), 0, "load is silent")
	g.interaction_locked = true
	g._on_orientable_tile_clicked(Vector2i(0, 4))
	await frames(1)
	eq(_fx(g).size(), 0, "rejected tap: no feedback")
	g.interaction_locked = false
	var tile: Control = g._orientable_nodes[Vector2i(0, 4)]
	var scale_before := tile.scale
	var rot_before := tile.rotation
	var rect_before := tile.get_rect()
	g._on_orientable_tile_clicked(Vector2i(0, 4))
	await frames(2)
	eq(_fx(g).size(), 1)
	eq(g.tile_orientations[Vector2i(0, 4)], GridTypes.MirrorOrientation.BACKSLASH, "authoritative orientation toggled exactly once")
	eq(tile.scale, scale_before, "tile scale untouched")
	eq(tile.rotation, rot_before, "tile rotation untouched")
	eq(tile.get_rect(), rect_before, "tile hitbox untouched")
	var fx: RotationFeedbackFX = _fx(g)[0]
	ok(fx.position.is_equal_approx(g.grid_origin + (Vector2(0, 4) + Vector2(0.5, 0.5)) * g.cell_size))


func test_rapid_taps_reuse_one_overlay_per_cell() -> void:
	var g := _grid()
	await frames(3)
	for i in 5:
		g._on_orientable_tile_clicked(Vector2i(0, 4))
	await frames(1)
	eq(_fx(g).size(), 1, "same cell restarts, never stacks")
	g._on_orientable_tile_clicked(Vector2i(2, 4))
	await frames(1)
	eq(_fx(g).size(), 2, "a different cell gets its own overlay")
	await runner.get_tree().create_timer(RotationFeedbackFX.DURATION_FULL + 0.25).timeout
	eq(_fx(g).size(), 0, "all overlays free themselves")
	eq(g._rotation_fx.size(), 0, "bookkeeping cleared")
	g._on_orientable_tile_clicked(Vector2i(0, 4))
	await frames(1)
	eq(_fx(g).size(), 1, "a later tap spawns a fresh overlay")


func test_duration_window_and_settings() -> void:
	ok(RotationFeedbackFX.DURATION_FULL >= 0.12 and RotationFeedbackFX.DURATION_FULL <= 0.20)
	ok(RotationFeedbackFX.DURATION_REDUCED >= 0.12 and RotationFeedbackFX.DURATION_REDUCED <= RotationFeedbackFX.DURATION_FULL)
	var g := _grid()
	await frames(3)
	VfxSettings.level = VfxSettings.Level.OFF
	g._on_orientable_tile_clicked(Vector2i(0, 4))
	await frames(1)
	eq(_fx(g).size(), 0, "OFF: no feedback")
	eq(g.tile_orientations[Vector2i(0, 4)], GridTypes.MirrorOrientation.BACKSLASH, "OFF still rotates")
	VfxSettings.level = VfxSettings.Level.REDUCED
	g._on_orientable_tile_clicked(Vector2i(0, 4))
	await frames(1)
	eq(_fx(g).size(), 1)
	eq(RotationFeedbackFX.duration_for_current_level(), RotationFeedbackFX.DURATION_REDUCED)


func test_locked_tile_and_reload_cleanup() -> void:
	var g := _grid()
	await frames(3)
	g._on_orientable_tile_clicked(Vector2i(0, 4))
	await frames(1)
	eq(_fx(g).size(), 1)
	g.load_level(g.level_data)
	eq(_fx(g).size(), 0, "reload leaves no overlay")
	eq(g._rotation_fx.size(), 0)
