extends TestCase
## Three UI/gameplay improvements: (A) Tutorial Lesson Complete art buttons, (B) animated Hint arrow,
## (C) rewarded Hint/Reset confirmation art. Rewarded-flow behaviour itself (once-only grant, cancel,
## failure, duplicate taps, blocker) is covered in test_families.gd / test_reset_ads.gd.

var _online: bool
var _gate: bool
var _backend_before: Variant


func before_each() -> void:
	_online = InternetManager.is_online
	_gate = InternetManager.gate_passed
	InternetManager.is_online = true
	InternetManager.gate_passed = true
	_backend_before = AdManager._backend


func after_each() -> void:
	InternetManager.is_online = _online
	InternetManager.gate_passed = _gate
	AdManager._backend = _backend_before
	AdManager._sdk_ready = false
	AdManager._rewarded_ready = false
	AdManager.state = AdManager.State.IDLE
	runner.get_tree().paused = false
	reset_scene()


# --- A: Tutorial Lesson Complete ----------------------------------------------------------------------------

func _popup() -> Control:
	var t: Control = load("res://scenes/ui/tutorial_complete_popup.tscn").instantiate()
	runner.add_child(t)
	await frames(2)
	return t


func test_tutorial_complete_uses_the_supplied_art() -> void:
	var t := await _popup()
	t.show_result(false)
	await frames(2)
	var expect := {
		t._next_button: "bs_btn_tutorial_next.png",
		t._retry_button: "bs_btn_tutorial_retry.png",
		t._tutorial_select_button: "bs_btn_tutorial_select.png",
	}
	for b: SettingsArtButton in expect:
		eq(b.art.resource_path, "res://assets/ui/tutorial_complete/" + expect[b])
		eq(b.text, "", "no Button text over the baked label")
		eq(b.label_text, "", "no drawn label over the baked label")
		ok(b.size.y >= UIConstants.MIN_TOUCH_TARGET, "touch target")
		ok(b.get_global_rect().end.x <= t.get_viewport().get_visible_rect().size.x, "inside the screen")
		ok(t.get_node("SafeMargin/Center/Panel").get_global_rect().encloses(b.get_global_rect()), "inside the panel")
		for c in b.get_children():
			if c is Control:
				eq(c.mouse_filter, Control.MOUSE_FILTER_IGNORE, "decoration never steals taps")
	# Same display width, same art aspect -> identical visible size, no distortion.
	eq(t._next_button.size, t._retry_button.size)
	eq(t._retry_button.size, t._tutorial_select_button.size)
	for b: SettingsArtButton in expect:
		var tex_ratio: float = b.art.get_width() / float(b.art.get_height())
		near(b._art_rect.size.x / b._art_rect.size.y, tex_ratio, 0.001, "art never stretched")
	t.queue_free()


func test_tutorial_complete_signals_and_final_tutorial() -> void:
	var t := await _popup()
	var nx := watch(t.next_tutorial_pressed)
	var rt := watch(t.retry_pressed)
	var sl := watch(t.tutorial_select_pressed)
	var cp := watch(t.campaign_pressed)
	t.show_result(false)
	ok(t._next_button.visible and not t._campaign_button.visible)
	t._next_button.pressed.emit()
	t._retry_button.pressed.emit()
	t._tutorial_select_button.pressed.emit()
	eq([nx.size(), rt.size(), sl.size(), cp.size()], [1, 1, 1, 0])
	t.show_result(true)
	ok(not t._next_button.visible and t._campaign_button.visible, "final tutorial: PLAY instead of NEXT")
	eq(t._campaign_button.text, "PLAY", "the final PLAY button keeps its text (no art supplied)")
	t._campaign_button.pressed.emit()
	eq(cp.size(), 1)
	t.queue_free()


func test_tutorial_complete_is_wired_by_the_game() -> void:
	GameManager.start_tutorial(1)
	await frames(4)
	var game: Node = current_scene()
	var pop: Node = game._tutorial_complete_popup
	ok(pop.next_tutorial_pressed.is_connected(game._on_tutorial_next_pressed))
	ok(pop.retry_pressed.is_connected(game._on_tutorial_retry_pressed))
	ok(pop.tutorial_select_pressed.is_connected(game._on_tutorial_select_pressed))
	ok(pop.campaign_pressed.is_connected(game._on_tutorial_campaign_pressed))


# --- B: Hint arrow -------------------------------------------------------------------------------------------

func _game() -> Node:
	GameManager.start_procedural_level(3)
	await frames(4)
	return current_scene()


func _wrong_cell(game: Node, idx := 0) -> Vector2i:
	var cells: Array = []
	for pos in game._hint.solution:
		if game._grid.has_orientable_tile(pos) and game._grid.tile_orientations.get(pos, -1) != game._hint.solution[pos]:
			cells.append(pos)
	cells.sort()
	return cells[mini(idx, cells.size() - 1)]


func _arrows(grid: Node) -> int:
	return grid.find_children("*", "HintArrow", true, false).size()


func test_arrow_hidden_until_a_hint_is_granted() -> void:
	var game := await _game()
	var arrow: HintArrow = game._grid.get_hint_arrow()
	ok(arrow != null and not arrow.visible and not arrow.is_animating())
	ok(game._hint.grant_hint())
	await frames(2)
	ok(arrow.visible and arrow.is_animating())


func test_arrow_sits_above_the_authoritative_hint_cell() -> void:
	var game := await _game()
	var grid: GridManager = game._grid
	var pos := _wrong_cell(game)
	game._hint.show_hint(pos)
	await frames(2)
	var arrow: HintArrow = grid.get_hint_arrow()
	eq(grid.get_hint_cell(), pos)
	var cell_rect := Rect2(grid.global_position + grid.grid_origin + Vector2(pos) * grid.cell_size, Vector2(grid.cell_size, grid.cell_size))
	var art_rect := arrow._art.get_global_rect()
	near(art_rect.get_center().x, cell_rect.get_center().x, 1.0, "centred over the tile")
	ok(art_rect.size.y * 0.9582 + art_rect.position.y <= cell_rect.position.y + 0.5 + arrow._travel + HintArrow.TRAVEL, "tip stays at/above the tile")
	ok(art_rect.position.y >= grid.global_position.y - 0.5, "inside the gameplay rectangle")
	ok(art_rect.size.y <= HintArrow.MAX_HEIGHT / HintArrow.ART_VISIBLE_FRACTION + 0.5)


func test_arrow_never_intercepts_input() -> void:
	var game := await _game()
	game._hint.show_hint(_wrong_cell(game))
	await frames(2)
	var arrow: HintArrow = game._grid.get_hint_arrow()
	eq(arrow.mouse_filter, Control.MOUSE_FILTER_IGNORE)
	for c in arrow.find_children("*", "Control", true, false):
		eq(c.mouse_filter, Control.MOUSE_FILTER_IGNORE)
	# The tile under the arrow still takes a tap.
	var before: int = game.moves_used
	var pos := _wrong_cell(game)
	game._grid._on_orientable_tile_clicked(pos)
	eq(game.moves_used, before + 1)


func test_arrow_animates_within_its_travel_and_does_not_stack() -> void:
	var game := await _game()
	var grid: GridManager = game._grid
	var tree := runner.get_tree()
	game._hint.show_hint(_wrong_cell(game, 0))
	await frames(2)
	var arrow: HintArrow = grid.get_hint_arrow()
	var base: float = arrow._base_y
	var ys: Array[float] = []
	for i in 6:
		ys.append(arrow._art.position.y)
		await get_tree_timer(0.12)
	var lo: float = ys.min()
	var hi: float = ys.max()
	ok(hi - lo > 2.0, "it moves")
	ok(lo >= base - 0.01 and hi <= base + arrow._travel + 0.01, "bounded by the travel")
	ok(arrow._travel <= 18.0 and arrow._travel >= 6.0 and HintArrow.CYCLE_SEC > 0.6 and HintArrow.CYCLE_SEC < 0.8)
	var tweens_before: int = tree.get_processed_tweens().size()
	for i in 6:
		game._hint.show_hint(_wrong_cell(game, i))
		await frames(1)
	eq(_arrows(grid), 1, "one arrow however many hints")
	eq(tree.get_processed_tweens().size(), tweens_before, "no tween accumulation")
	ok(arrow.is_animating())


func get_tree_timer(sec: float) -> void:
	await runner.get_tree().create_timer(sec).timeout


func test_arrow_follows_a_new_hint_and_a_relayout() -> void:
	var game := await _game()
	var grid: GridManager = game._grid
	var arrow: HintArrow = grid.get_hint_arrow()
	var a := _wrong_cell(game, 0)
	game._hint.show_hint(a)
	await frames(2)
	var x0: float = arrow.position.x
	var b := _wrong_cell(game, 99)
	if a == b:
		return
	game._hint.show_hint(b)
	await frames(2)
	eq(grid.get_hint_cell(), b)
	ok(not is_equal_approx(arrow.position.x, x0) or a.x == b.x)
	var cx_before: float = arrow._art.get_global_rect().get_center().x
	grid._recalculate_layout()
	await frames(1)
	near(arrow._art.get_global_rect().get_center().x, cx_before, 0.5, "same cell, same place after a relayout")
	eq(_arrows(grid), 1)


func test_arrow_cleared_with_the_hint_the_tap_a_reset_and_a_new_level() -> void:
	var game := await _game()
	var grid: GridManager = game._grid
	var arrow: HintArrow = grid.get_hint_arrow()
	game._hint.show_hint(_wrong_cell(game))
	await frames(2)
	game._hint.clear_hint()
	ok(not arrow.visible and not arrow.is_animating(), "hint cleared")
	var pos := _wrong_cell(game)
	game._hint.show_hint(pos)
	grid._on_orientable_tile_clicked(pos)
	await frames(2)
	ok(not arrow.visible and not arrow.is_animating(), "hinted tile tapped")
	game._hint.show_hint(_wrong_cell(game))
	await frames(2)
	ok(arrow.visible)
	game._perform_reset()
	await frames(3)
	ok(not game._grid.get_hint_arrow().visible, "reset")
	game._hint.show_hint(_wrong_cell(game))
	await frames(2)
	game._advance_to_next_level()
	await frames(4)
	ok(not game._grid.get_hint_arrow().visible, "new puzzle")


func test_hint_persists_until_any_accepted_tap() -> void:
	var game := await _game()
	var grid: GridManager = game._grid
	var arrow: HintArrow = grid.get_hint_arrow()
	var pos := _wrong_cell(game)
	game._hint.show_hint(pos)
	await get_tree_timer(7.0)
	ok(arrow.visible and arrow.is_animating() and grid.get_hint_cell() == pos, "no timeout")
	game._hint.show_hint(pos)
	game._hint.show_hint(pos)
	eq(_arrows(grid), 1)
	var other := Vector2i(-1, -1)
	for p in grid.tile_orientations:
		if p != pos and grid.has_orientable_tile(p):
			other = p
			break
	if other != Vector2i(-1, -1):
		grid._on_orientable_tile_clicked(other)
		ok(not arrow.visible, "tapping a different interactive tile clears it")
	else:
		grid._on_orientable_tile_clicked(pos)
		ok(not arrow.visible)


func test_arrow_dies_with_the_scene() -> void:
	var game := await _game()
	game._hint.show_hint(_wrong_cell(game))
	await frames(2)
	var arrow: HintArrow = game._grid.get_hint_arrow()
	var tween: Tween = arrow._tween
	game.queue_free()
	await frames(3)
	ok(not is_instance_valid(arrow), "freed with the grid")
	ok(not tween.is_valid() or not tween.is_running(), "its tween is gone")


func test_top_row_arrow_stays_inside_the_board_rect() -> void:
	var game := await _game()
	var grid: GridManager = game._grid
	var best: Vector2i = _wrong_cell(game)
	for pos in game._hint.solution:
		if grid.has_orientable_tile(pos) and pos.y < best.y:
			best = pos
	game._hint.show_hint(best)
	await frames(2)
	var arrow: HintArrow = grid.get_hint_arrow()
	ok(arrow._art.get_global_rect().position.y >= grid.global_position.y - 0.5, "never under the HUD plate")
	ok(arrow._art.size.y * HintArrow.ART_VISIBLE_FRACTION >= HintArrow.MIN_HEIGHT - 0.5, "still readable")


# --- C: rewarded confirmation art ----------------------------------------------------------------------------

func test_confirmation_copy_and_art_for_both_modes() -> void:
	var hint := HintAdDialog.new()
	var reset := HintAdDialog.new()
	reset.title_text = HintAdDialog.RESET_TITLE
	reset.body_text = HintAdDialog.RESET_BODY
	runner.add_child(hint)
	runner.add_child(reset)
	await frames(2)
	eq(hint.title_text, "HINT")
	eq(hint.body_text, HintAdDialog.HINT_BODY)
	eq(reset.title_text, "RESET MOVES")
	eq(reset.body_text, HintAdDialog.RESET_BODY)
	for d: HintAdDialog in [hint, reset]:
		eq(d._watch_button.art.resource_path, "res://assets/ui/ad_confirmation/bs_btn_watch_ad.png")
		eq(d._close_button.art.resource_path, "res://assets/ui/tile_info/bs_btn_tile_info_close.png")
		for b: SettingsArtButton in [d._watch_button, d._close_button]:
			eq(b.text, "")
			eq(b.label_text, "")
			ok(b.size.y >= UIConstants.MIN_TOUCH_TARGET)
		ok(d.get_viewport().get_visible_rect().encloses(d._watch_button.get_global_rect()))
		ok(d.get_viewport().get_visible_rect().encloses(d._close_button.get_global_rect()))
		ok(not d._watch_button.get_global_rect().intersects(d._close_button.get_global_rect()), "buttons do not overlap")
	hint.queue_free()
	reset.queue_free()


func test_game_reset_dialog_uses_the_new_copy_and_free_reset_stays_free() -> void:
	var fake := AdBackendFake.new()
	AdManager.use_backend(fake)
	AdManager._sdk_ready = true
	fake.load_rewarded()
	await frames(2)
	AdManager._rewarded_ready = true
	GameManager.start_procedural_level(3)
	await frames(4)
	var game: Node = current_scene()
	game._on_reset_pressed()
	await frames(3)
	ok(game._reset_dialog == null, "first reset is free: no confirmation")
	eq(fake.rewarded_shows, 0)
	game._on_reset_pressed()
	await frames(3)
	ok(game._reset_dialog != null, "second reset asks")
	eq(game._reset_dialog.title_text, "RESET MOVES")
	eq(game._reset_dialog.body_text, HintAdDialog.RESET_CHOICE_BODY)
	eq(fake.rewarded_shows, 0, "no ad before WATCH AD")
	game._reset_dialog._close_button.pressed.emit()
	await frames(2)
	ok(game._reset_dialog == null)
	eq(fake.rewarded_shows, 0)


func test_hint_ring_blinks_and_tile_pulses_until_tile_interaction() -> void:
	var game := await _game()
	var grid: GridManager = game._grid
	var pos := _wrong_cell(game)
	game._hint.show_hint(pos)
	await frames(3)
	var ring: HintRing = grid.get_hint_ring()
	ok(ring.visible and ring.is_blinking(), "ring blinks")
	ok(grid.is_hint_pulsing(), "tile pulse running")
	var tile: Control = grid._orientable_nodes[pos]
	var rest := tile.position
	var seen_min := 10.0
	var seen_max := 0.0
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 4000:
		await frames(1)
		seen_min = minf(seen_min, tile.scale.x)
		seen_max = maxf(seen_max, tile.scale.x)
	ok(ring.visible and ring.is_blinking(), "ring still blinking after 3 s")
	ok(grid.is_hint_pulsing(), "pulse still running after 3 s")
	ok(seen_max > 1.03 and seen_min < 0.99, "scale kept cycling (%f..%f)" % [seen_min, seen_max])
	ok(seen_max <= 1.07 and seen_min >= 0.96, "scale stays in range")
	eq(tile.position, rest, "position untouched")
	for p in grid._orientable_nodes:
		if p != pos:
			eq(grid._orientable_nodes[p].scale, Vector2.ONE, "neighbours unaffected")
	game._open_tile_info()
	await frames(3)
	ok(ring.visible and grid.is_hint_pulsing(), "unrelated HUD popup does not stop the hint")
	game._close_tile_info()
	await frames(2)
	game._hint.show_hint(pos)
	game._hint.show_hint(pos)
	await frames(2)
	ok(grid.is_hint_pulsing(), "repeat hint restarts, no stacking")
	var other := pos
	for p in grid._orientable_nodes:
		if p != pos:
			other = p
			break
	grid._on_orientable_tile_clicked(other)
	await frames(2)
	ok(not grid.is_hint_pulsing(), "pulse stopped by ANY tile interaction")
	eq(tile.scale, Vector2.ONE, "scale restored")
	ok(not ring.visible, "square removed")
	ok(not grid.get_hint_arrow().visible, "arrow removed with it")
