extends TestCase
## VFX-1: splitter / blocker / target impact effects and the central intensity setting.
## Placement, lifecycle and de-duplication are asserted here; how it LOOKS is a RENDERED check.

const GRID_SCENE := preload("res://scenes/gameplay/game.tscn")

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
	d.tiles.append(TilePlacement.make_splitter(Vector2i(2, 2), GridTypes.MirrorOrientation.SLASH, false))
	d.tiles.append(TilePlacement.make_target(Vector2i(3, 2)))
	d.tiles.append(TilePlacement.make_blocker(Vector2i(4, 2)))
	var g := GridManager.new()
	g.size = Vector2(600, 800)
	runner.add_child(g)
	g.load_level(d)
	return g


func _fx(g: GridManager) -> Array:
	return g.get_node("ImpactFX").get_children().filter(func(n): return n is TileImpactFX)


func _kinds(g: GridManager) -> Array:
	var out := []
	for n in _fx(g):
		out.append(n.kind)
	out.sort()
	return out


func test_load_is_silent_and_tap_spawns_each_kind_once() -> void:
	var g := _grid()
	await frames(3)
	eq(_fx(g).size(), 0, "level load must not spawn tile FX")
	g._on_orientable_tile_clicked(Vector2i(1, 2)) # beam now runs right along row 2
	await frames(1)
	eq(_kinds(g), [TileImpactFX.Kind.SPLITTER, TileImpactFX.Kind.BLOCKER, TileImpactFX.Kind.TARGET])
	for n in _fx(g):
		ok(n.position.x > 0.0 and n.position.y > 0.0)


func test_effects_self_free_and_rapid_taps_do_not_stack() -> void:
	var g := _grid()
	await frames(3)
	for i in 6:
		g._on_orientable_tile_clicked(Vector2i(1, 2))
	await frames(1)
	ok(g.get_node("ImpactFX").get_child_count() <= GridManager.IMPACT_FX_MAX_COUNT)
	await runner.get_tree().create_timer(0.8).timeout
	eq(g.get_node("ImpactFX").get_child_count(), 0, "all effects freed after their lifetime")


func test_target_sparkle_only_on_transition() -> void:
	var g := _grid()
	await frames(3)
	g._on_orientable_tile_clicked(Vector2i(1, 2))
	g._on_orientable_tile_clicked(Vector2i(1, 2)) # beam leaves the row
	g._on_orientable_tile_clicked(Vector2i(1, 2)) # and returns: a fresh activation
	await frames(1)
	eq(_kinds(g).count(TileImpactFX.Kind.TARGET), 1)


func test_off_spawns_nothing_and_reduced_caps() -> void:
	var g := _grid()
	await frames(3)
	VfxSettings.level = VfxSettings.Level.OFF
	g._on_orientable_tile_clicked(Vector2i(1, 2))
	await frames(1)
	eq(g.get_node("ImpactFX").get_child_count(), 0)
	VfxSettings.level = VfxSettings.Level.REDUCED
	eq(g._impact_fx_cap(), GridManager.IMPACT_FX_MAX_COUNT / 2)


func test_reset_and_reload_clear_effects() -> void:
	var g := _grid()
	await frames(3)
	g._on_orientable_tile_clicked(Vector2i(1, 2))
	await frames(1)
	ok(_fx(g).size() > 0)
	g.load_level(g.level_data)
	await frames(1)
	eq(_fx(g).size(), 0, "reload leaves no stale effects")


# ---- VFX-2: activation pulses (switch / gate / receiver / fusion) ----

func _board(tiles: Array[TilePlacement]) -> GridManager:
	var d := LevelData.new()
	d.grid_width = 5
	d.grid_height = 5
	d.tiles = tiles
	var g := GridManager.new()
	g.size = Vector2(600, 800)
	runner.add_child(g)
	g.load_level(d)
	return g


func _pulses(g: GridManager) -> Array:
	return g.get_node("ImpactFX").get_children().filter(func(n): return n is TileImpactFX and n.kind == TileImpactFX.Kind.PULSE)


func _pulse_cells(g: GridManager) -> Array:
	var out := []
	for n in _pulses(g):
		out.append(Vector2i(((n.position - g.grid_origin) / g.cell_size - Vector2(0.5, 0.5)).round()))
	out.sort()
	return out


func _switch_board() -> GridManager:
	return _board([
		TilePlacement.make_emitter(Vector2i(1, 0), GridTypes.Direction.DOWN),
		TilePlacement.make_mirror(Vector2i(1, 2), GridTypes.MirrorOrientation.SLASH),
		TilePlacement.make_mirror(Vector2i(0, 4), GridTypes.MirrorOrientation.SLASH),
		TilePlacement.make_switch(Vector2i(3, 2), "g"),
		TilePlacement.make_gate(Vector2i(3, 4), "g"),
	])


func test_switch_and_gate_pulse_once_on_transition() -> void:
	var g := _switch_board()
	await frames(3)
	eq(_pulses(g).size(), 0, "load is silent")
	g._on_orientable_tile_clicked(Vector2i(1, 2))
	await frames(1)
	eq(_pulse_cells(g), [Vector2i(3, 2), Vector2i(3, 4)], "switch activates, gate opens")
	g._on_orientable_tile_clicked(Vector2i(0, 4)) # unrelated tap, states unchanged
	await frames(1)
	eq(_pulses(g).size(), 0, "unchanged states never pulse")
	g._on_orientable_tile_clicked(Vector2i(1, 2)) # beam leaves: deactivation is not an activation
	await frames(1)
	eq(_pulses(g).size(), 0, "deactivation never pulses")
	g._on_orientable_tile_clicked(Vector2i(1, 2)) # re-activation is a fresh transition
	await frames(1)
	eq(_pulses(g).size(), 2)


func test_receiver_pulse_replaces_era2_receiver_burst() -> void:
	var g := _board([
		TilePlacement.make_emitter(Vector2i(1, 0), GridTypes.Direction.DOWN),
		TilePlacement.make_mirror(Vector2i(1, 2), GridTypes.MirrorOrientation.SLASH),
		TilePlacement.make_beam_receiver(Vector2i(3, 2), "r"),
		TilePlacement.make_remote_emitter(Vector2i(0, 4), GridTypes.Direction.RIGHT, "r"),
	])
	await frames(3)
	g._on_orientable_tile_clicked(Vector2i(1, 2))
	await frames(1)
	ok(Vector2i(3, 2) in _pulse_cells(g), "receiver pulses on activation")
	var era2_receiver := g.get_node("ImpactFX").get_children().filter(func(n): return n is Era2ActivationFX and n.kind == Era2ActivationFX.Kind.RECEIVER)
	eq(era2_receiver.size(), 0, "no duplicate Era 2 burst on the same activation")


func test_fusion_pulse_uses_fused_colour_once() -> void:
	var g := _board([
		TilePlacement.make_emitter(Vector2i(0, 2), GridTypes.Direction.RIGHT, GridTypes.BeamColor.RED),
		TilePlacement.make_emitter(Vector2i(4, 1), GridTypes.Direction.LEFT, GridTypes.BeamColor.GREEN),
		TilePlacement.make_mirror(Vector2i(2, 1), GridTypes.MirrorOrientation.BACKSLASH),
		TilePlacement.make_fusion(Vector2i(2, 2), GridTypes.Direction.DOWN),
	])
	await frames(3)
	eq(_pulses(g).size(), 0)
	g._on_orientable_tile_clicked(Vector2i(2, 1)) # green now reaches the node
	await frames(1)
	eq(_pulse_cells(g), [Vector2i(2, 2)])
	eq(_pulses(g)[0].beam_color, GridTypes.BeamColor.YELLOW)


func test_target_has_single_effect_no_extra_pulse() -> void:
	var g := _grid()
	await frames(3)
	g._on_orientable_tile_clicked(Vector2i(1, 2))
	await frames(1)
	eq(_pulses(g).size(), 0, "target keeps its one VFX-1 effect (same ring + sparkles)")
	eq(_kinds(g).count(TileImpactFX.Kind.TARGET), 1)


func test_pulse_off_reduced_rapid_taps_and_cleanup() -> void:
	var g := _switch_board()
	await frames(3)
	VfxSettings.level = VfxSettings.Level.OFF
	g._on_orientable_tile_clicked(Vector2i(1, 2))
	await frames(1)
	eq(g.get_node("ImpactFX").get_child_count(), 0, "OFF: no activation effects")
	VfxSettings.level = VfxSettings.Level.REDUCED
	for i in 7:
		g._on_orientable_tile_clicked(Vector2i(1, 2))
	await frames(1)
	ok(g.get_node("ImpactFX").get_child_count() <= g._impact_fx_cap())
	g.load_level(g.level_data)
	eq(g.get_node("ImpactFX").get_child_count(), 0, "reload clears pulses")
	g._on_orientable_tile_clicked(Vector2i(1, 2))
	await runner.get_tree().create_timer(0.8).timeout
	eq(g.get_node("ImpactFX").get_child_count(), 0, "pulses self-free")
