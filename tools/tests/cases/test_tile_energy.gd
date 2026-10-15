extends TestCase
## Laser-energized tile glow + Orange Tech gameplay background. Asserts data/lifecycle/layering; how it LOOKS is a RENDERED check.

const BG_PATH := "res://assets/backgrounds/BS_BG_TechOrange_01.png"
const GAME_SCENE := preload("res://scenes/gameplay/game.tscn")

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


func _fx(g: GridManager) -> TileEnergyFX:
	return g.get_node("TileEnergy")


## Independent of GridManager.traversed_cell_paths: a cell is on the beam if it lies on an
## axis-aligned segment between two consecutive recorded points, and is in-grid.
func _on_path(g: GridManager, cell: Vector2i) -> bool:
	for beam in g.get_last_simulation()["beams"]:
		for seg in beam["segments"]:
			for i in range(seg.size()):
				var a: Vector2i = seg[i]
				var b: Vector2i = seg[maxi(i - 1, 0)]
				if cell.x >= mini(a.x, b.x) and cell.x <= maxi(a.x, b.x) and cell.y >= mini(a.y, b.y) and cell.y <= maxi(a.y, b.y):
					return true
	return false


func _basic() -> GridManager:
	return _board([
		TilePlacement.make_emitter(Vector2i(1, 0), GridTypes.Direction.DOWN),
		TilePlacement.make_mirror(Vector2i(1, 2), GridTypes.MirrorOrientation.SLASH),
		TilePlacement.make_target(Vector2i(5, 2)),
	])


func test_background_resource_and_layering() -> void:
	ok(ResourceLoader.exists(BG_PATH), "new background imported")
	ok(FileAccess.file_exists("res://assets/backgrounds/gameplay/bs_bg_gameplay.png.import"), "legacy background kept for rollback")
	var game: Control = GAME_SCENE.instantiate()
	runner.add_child(game)
	await frames(3)
	var bg: TextureRect = game.get_node("%Background")
	eq(bg.texture.resource_path, BG_PATH, "game background is the Orange Tech asset")
	eq(game.DEFAULT_GAMEPLAY_BACKGROUND.resource_path, BG_PATH, "era fallback is the same asset")
	ne(bg.mouse_filter, Control.MOUSE_FILTER_STOP, "background never intercepts input")
	eq(bg.stretch_mode, TextureRect.STRETCH_KEEP_ASPECT_COVERED, "cover-crop, no distortion")
	eq(bg.get_index(), 0, "background is the bottom-most layer")
	game.queue_free()


func test_layer_order_tiles_energy_beams() -> void:
	var g := _basic()
	ok(_fx(g).get_index() > g.get_node("Tiles").get_index(), "glow above tiles")
	ok(_fx(g).get_index() < g.get_node("Beams").get_index(), "glow below beams")
	ok(_fx(g) is Node2D, "Node2D overlay has no input hitbox")


func test_energized_cells_match_authoritative_path() -> void:
	var g := _basic()
	await frames(2)
	var fx := _fx(g)
	for y in 6:
		for x in 6:
			var c := Vector2i(x, y)
			eq(fx.energized_cells().has(c), _on_path(g, c), "cell %s" % c)
	ok(fx.energized_cells().has(Vector2i(1, 0)), "emitter energized")
	ok(fx.energized_cells().has(Vector2i(1, 1)), "empty cell crossed by the beam energized")
	ok(fx.energized_cells().has(Vector2i(1, 2)), "mirror energized")
	ok(not fx.energized_cells().has(Vector2i(3, 4)), "untouched cell is not energized")


func test_rotation_updates_and_old_cells_fade_out() -> void:
	var g := _basic()
	await frames(2)
	var fx := _fx(g)
	var before := fx.energized_cells().duplicate()
	g._on_orientable_tile_clicked(Vector2i(1, 2))
	await frames(2)
	for y in 6:
		for x in 6:
			var c := Vector2i(x, y)
			eq(fx.energized_cells().has(c), _on_path(g, c), "after rotate, cell %s" % c)
	var dropped: Array = before.filter(func(c): return not fx.energized_cells().has(c))
	ok(dropped.size() > 0, "rotation removed some cells from the beam")
	var any_fading := false
	for c in dropped:
		any_fading = any_fading or fx.level_of(c) > 0.0
	ok(any_fading, "a removed cell is still fading just after the move")
	await runner.get_tree().create_timer(0.5).timeout
	for c in dropped:
		eq(fx.level_of(c), 0.0, "removed cell %s fully faded" % c)
	for c in fx.energized_cells():
		near(fx.level_of(c), 1.0, 0.2, "kept cell %s stays lit (pulse tolerance irrelevant: level is un-pulsed)" % c)


func test_contacts_sit_on_shared_cell_edges() -> void:
	var g := _basic()
	await frames(2)
	var fx := _fx(g)
	# Emitter (1,0) -> (1,1) -> mirror (1,2): edges at (1,0.5) and (1,1.5) in cell units, +0.5 centre offset.
	var pts := fx.contact_positions()
	ok(pts.has(Vector2(1.5, 1.0)), "contact between emitter and next cell")
	ok(pts.has(Vector2(1.5, 2.0)), "contact between crossed cell and mirror")
	for p in pts:
		var on_edge: bool = is_equal_approx(fposmod(p.x, 1.0), 0.0) or is_equal_approx(fposmod(p.y, 1.0), 0.0)
		ok(on_edge, "contact %s lies on a cell edge, not a centre" % p)


func test_blocker_hazard_and_closed_gate_are_not_energized() -> void:
	var g := _board([
		TilePlacement.make_emitter(Vector2i(0, 0), GridTypes.Direction.RIGHT),
		TilePlacement.make_gate(Vector2i(2, 0), "g", false),
		TilePlacement.make_emitter(Vector2i(0, 2), GridTypes.Direction.RIGHT),
		TilePlacement.make_blocker(Vector2i(3, 2)),
		TilePlacement.make_emitter(Vector2i(0, 4), GridTypes.Direction.RIGHT),
		TilePlacement.make_hazard(Vector2i(3, 4)),
		TilePlacement.make_target(Vector2i(5, 5)),
	])
	await frames(2)
	var fx := _fx(g)
	ok(fx.energized_cells().has(Vector2i(1, 0)), "cell before closed gate energized")
	ok(not fx.energized_cells().has(Vector2i(2, 0)), "closed gate not energized")
	ok(fx.energized_cells().has(Vector2i(2, 2)) and not fx.energized_cells().has(Vector2i(3, 2)), "blocker not energized")
	ok(fx.energized_cells().has(Vector2i(2, 4)) and not fx.energized_cells().has(Vector2i(3, 4)), "hazard not energized")
	ok(not fx.energized_cells().has(Vector2i(4, 2)), "nothing past a blocker")


func test_off_grid_and_empty_results_are_safe() -> void:
	ok(GridManager.traversed_cell_paths({}).is_empty(), "empty result -> no paths")
	var g := _basic()
	g._on_orientable_tile_clicked(Vector2i(1, 2))
	await frames(2)
	for c in _fx(g).energized_cells():
		ok(c.x >= 0 and c.y >= 0 and c.x < 6 and c.y < 6, "in-grid only: %s" % c)
	g.load_level(g.level_data)


func test_visual_layer_never_changes_gameplay() -> void:
	var g := _basic()
	await frames(2)
	var fresh := LaserSystem.simulate_until_stable(g.level_data, g.tile_orientations)
	eq(g.get_last_simulation()["beams"], fresh["beams"], "simulation output identical to a fresh run")
	eq(g.get_last_simulation()["solved"], fresh["solved"], "solved flag identical")
	var orient := g.tile_orientations.duplicate()
	_fx(g).set_geometry(Vector2(7, 9), 33.0)
	eq(g.tile_orientations, orient, "glow geometry changes touch no orientation")


func test_vfx_off_keeps_static_glow_without_contacts_or_processing() -> void:
	VfxSettings.level = VfxSettings.Level.OFF
	var g := _basic()
	await frames(2)
	var fx := _fx(g)
	ok(fx.energized_cells().size() > 0, "essential path feedback still present at OFF")
	for c in fx.energized_cells():
		eq(fx.level_of(c), 1.0, "static full level at OFF")
	ok(fx._contact_levels.is_empty(), "no contact glows at OFF")
	ok(not fx.is_processing(), "no per-frame processing at OFF")


func test_reduced_idles_after_fade_in() -> void:
	VfxSettings.level = VfxSettings.Level.REDUCED
	var g := _basic()
	await runner.get_tree().create_timer(0.4).timeout
	ok(not _fx(g).is_processing(), "REDUCED stops processing once settled (no pulse)")


func test_full_pulses_only_while_energized() -> void:
	var g := _basic()
	await runner.get_tree().create_timer(0.4).timeout
	ok(_fx(g).is_processing(), "FULL keeps the subtle pulse while lit")
	g.load_level(g.level_data)
	g._energy.clear_now()
	ok(not _fx(g).is_processing(), "no processing with nothing energized")
