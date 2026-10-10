extends TestCase
## VFX-3: animated beam flow. Asserts lifecycle / settings / geometry reuse; how it LOOKS is a RENDERED check.

var _saved_level: VfxSettings.Level


func before_each() -> void:
	_saved_level = VfxSettings.level
	VfxSettings.level = VfxSettings.Level.FULL


func after_each() -> void:
	VfxSettings.level = _saved_level
	reset_scene()


func _board(tiles: Array[TilePlacement], w := 6, h := 6) -> GridManager:
	var d := LevelData.new()
	d.grid_width = w
	d.grid_height = h
	d.tiles = tiles
	var g := GridManager.new()
	g.size = Vector2(600, 800)
	runner.add_child(g)
	g.load_level(d)
	return g


func _flow(g: GridManager) -> BeamFlowFX:
	return g.get_node("BeamFlow")


func _basic() -> GridManager:
	return _board([
		TilePlacement.make_emitter(Vector2i(1, 0), GridTypes.Direction.DOWN),
		TilePlacement.make_mirror(Vector2i(1, 2), GridTypes.MirrorOrientation.SLASH),
		TilePlacement.make_splitter(Vector2i(3, 2), GridTypes.MirrorOrientation.SLASH, false),
		TilePlacement.make_target(Vector2i(5, 2)),
	])


func test_flow_follows_beam_geometry_and_animates() -> void:
	var g := _basic()
	await frames(3)
	var f := _flow(g)
	ok(f.is_animating(), "active beam animates")
	eq(f._paths.size(), g._beam_line_pool.size(), "one flow path per Line2D segment, no extra nodes")
	for i in f._paths.size():
		eq(f._paths[i]["pts"], g._beam_line_pool[i]["core"].points, "same pixel geometry as the beam")
	var before: float = f._phase
	await frames(4)
	ok(f._phase > before, "phase advances")
	eq(f.get_child_count(), 0, "no per-segment child nodes")


func test_flow_stops_when_beam_disappears_and_on_reload() -> void:
	var g := _basic()
	await frames(3)
	g._on_orientable_tile_clicked(Vector2i(1, 2)) # beam now leaves toward the right
	await frames(2)
	ok(_flow(g).is_animating())
	g.load_level(LevelData.new())
	await frames(2)
	ok(not _flow(g).is_animating(), "no beam -> no processing")
	eq(_flow(g)._paths.size(), 0)


func test_off_disables_and_reduced_throttles() -> void:
	var g := _basic()
	await frames(3)
	VfxSettings.level = VfxSettings.Level.OFF
	g._on_orientable_tile_clicked(Vector2i(1, 2))
	await frames(2)
	ok(not _flow(g).is_animating(), "OFF: no animation")
	VfxSettings.level = VfxSettings.Level.REDUCED
	g._redraw_beams() # the solving tap above locks further taps; re-present under REDUCED
	await frames(1)
	var f := _flow(g)
	ok(f.is_animating())
	f._accum = 0.0
	var p: float = f._phase
	f._process(0.001) # below the 15 Hz step: skipped
	eq(f._phase, p, "REDUCED skips sub-step frames")


func test_rapid_rotations_and_many_splitters_stay_bounded() -> void:
	var tiles: Array[TilePlacement] = [TilePlacement.make_emitter(Vector2i(0, 0), GridTypes.Direction.RIGHT)]
	for x in range(1, 8):
		tiles.append(TilePlacement.make_splitter(Vector2i(x, 0), GridTypes.MirrorOrientation.SLASH, false))
	for y in range(1, 8):
		tiles.append(TilePlacement.make_mirror(Vector2i(3, y), GridTypes.MirrorOrientation.SLASH))
	var g := _board(tiles, 8, 8)
	await frames(3)
	for i in 30:
		g._on_orientable_tile_clicked(Vector2i(3, 1 + i % 7))
	await frames(2)
	var f := _flow(g)
	eq(f._paths.size(), g._beam_line_pool.size())
	eq(f.get_child_count(), 0)
	f.queue_redraw()
	await frames(2)
	ok(f.is_animating())
