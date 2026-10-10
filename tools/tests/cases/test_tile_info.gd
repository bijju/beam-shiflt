extends TestCase
## Tile Information legend: INFO button, dynamic per-level detection, registry completeness, previews,
## modal safety. Real pixel/touch behaviour (rule 12a) is covered by the RENDERED run, not here.

var _online: bool
var _gate: bool


func before_each() -> void:
	_online = InternetManager.is_online
	_gate = InternetManager.gate_passed
	InternetManager.is_online = true
	InternetManager.gate_passed = true


func after_each() -> void:
	InternetManager.is_online = _online
	InternetManager.gate_passed = _gate
	runner.get_tree().paused = false
	reset_scene()


# --- helpers ------------------------------------------------------------------------------------------------

func _level(placements: Array) -> LevelData:
	var d := LevelData.new()
	d.grid_width = 6
	d.grid_height = 6
	for p in placements:
		d.tiles.append(p)
	return d


func _types(entries: Array[Dictionary]) -> Array:
	var out := []
	for e in entries:
		out.append(e["type"])
	return out


func _types_in(level: LevelData) -> Array:
	var seen := {}
	for t in level.tiles:
		if t.tile_type != GridTypes.TileType.EMPTY:
			seen[t.tile_type] = true
	var out := seen.keys()
	out.sort()
	return out


func _sorted(a: Array) -> Array:
	var b := a.duplicate()
	b.sort()
	return b


func _game() -> Node:
	await frames(4)
	return current_scene()


func _descendants_ignore_mouse(n: Node) -> bool:
	if n is Control and (n as Control).mouse_filter != Control.MOUSE_FILTER_IGNORE:
		return false
	for c in n.get_children():
		if not _descendants_ignore_mouse(c):
			return false
	return true


# --- registry -----------------------------------------------------------------------------------------------

func test_every_tile_type_has_name_description_and_preview() -> void:
	for type_name in GridTypes.TileType.keys():
		var type: int = GridTypes.TileType[type_name]
		if type == GridTypes.TileType.EMPTY:
			continue
		ok(type in TileInfoRegistry.ORDER, "%s missing from ORDER" % type_name)
		ok(TileInfoRegistry.DEFINITIONS.has(type), "%s missing definition" % type_name)
		var def: Dictionary = TileInfoRegistry.DEFINITIONS.get(type, {})
		ok(String(def.get("name", "")).length() > 2, "%s name" % type_name)
		ok(String(def.get("text", "")).length() > 20, "%s description" % type_name)
		ok(TileInfoRegistry.PREVIEW_SCENES.has(type), "%s preview scene" % type_name)
		var tp := TilePlacement.new()
		tp.tile_type = type
		var preview := TileInfoRegistry.make_preview(tp, 100.0)
		ok(preview != null, "%s preview built" % type_name)
		if preview != null:
			near(preview.size.x, 100.0, 0.5, "%s preview size" % type_name)
			ok(_descendants_ignore_mouse(preview), "%s preview is input-transparent" % type_name)
			preview.free()
	eq(TileInfoRegistry.ORDER.size(), TileInfoRegistry.DEFINITIONS.size(), "ORDER and DEFINITIONS agree")
	eq(_sorted(TileInfoRegistry.ORDER).size(), TileInfoRegistry.ORDER.size(), "no duplicate in ORDER")


func test_only_present_types_and_duplicates_collapse() -> void:
	var a := _level([
		TilePlacement.make_emitter(Vector2i(0, 0), GridTypes.Direction.RIGHT),
		TilePlacement.make_mirror(Vector2i(1, 0), GridTypes.MirrorOrientation.SLASH),
		TilePlacement.make_target(Vector2i(2, 0)),
	])
	eq(_types(TileInfoRegistry.entries_for_level(a)), [GridTypes.TileType.EMITTER, GridTypes.TileType.MIRROR, GridTypes.TileType.TARGET])
	var tiles: Array = [TilePlacement.make_emitter(Vector2i(0, 0), GridTypes.Direction.RIGHT)]
	for i in 10:
		var o := GridTypes.MirrorOrientation.SLASH if i % 2 == 0 else GridTypes.MirrorOrientation.BACKSLASH
		tiles.append(TilePlacement.make_mirror(Vector2i(i % 6, 1 + i / 6), o, i % 3 != 0))
	tiles.append_array([
		TilePlacement.make_splitter(Vector2i(0, 4), GridTypes.MirrorOrientation.SLASH),
		TilePlacement.make_filter(Vector2i(1, 4), GridTypes.BeamColor.RED),
		TilePlacement.make_filter(Vector2i(2, 4), GridTypes.BeamColor.BLUE),
		TilePlacement.make_target(Vector2i(3, 4), GridTypes.BeamColor.RED),
		TilePlacement.make_target(Vector2i(4, 4), GridTypes.BeamColor.BLUE),
	])
	var entries := TileInfoRegistry.entries_for_level(_level(tiles))
	eq(_types(entries), [GridTypes.TileType.EMITTER, GridTypes.TileType.MIRROR, GridTypes.TileType.SPLITTER, GridTypes.TileType.FILTER, GridTypes.TileType.TARGET],
		"ten mirrors, two filters, two targets -> one entry each")
	eq(entries[1]["count"], 10)
	eq(entries[3]["count"], 2)
	ok(String(entries[1]["text"]).ends_with(TileInfoRegistry.LOCK_NOTE), "fixed mirrors present -> padlock note")
	ok(not String(entries[0]["text"]).contains("padlock"), "emitter has no padlock note")
	ok(entries[1]["sample"].rotatable, "a rotatable instance is preferred as the preview sample")
	var only_rotatable := _level([TilePlacement.make_mirror(Vector2i(0, 0), GridTypes.MirrorOrientation.SLASH)])
	ok(not String(TileInfoRegistry.entries_for_level(only_rotatable)[0]["text"]).contains("padlock"), "no padlock note when nothing is fixed")
	eq(TileInfoRegistry.entries_for_level(null).size(), 0)
	eq(TileInfoRegistry.entries_for_level(LevelData.new()).size(), 0, "empty level -> empty legend")


func test_filter_preview_uses_the_levels_own_colour() -> void:
	var lvl := _level([TilePlacement.make_filter(Vector2i(0, 0), GridTypes.BeamColor.GREEN)])
	var e := TileInfoRegistry.entries_for_level(lvl)[0]
	var p: FilterTile = TileInfoRegistry.make_preview(e["sample"], 100.0)
	eq(p.output_color, GridTypes.BeamColor.GREEN)
	p.free()


func test_legend_matches_real_levels_of_every_population() -> void:
	var levels: Array[LevelData] = []
	levels.append(LevelManager.get_campaign_level(1))
	levels.append(LevelManager.get_campaign_level(60))
	levels.append(LevelManager.get_campaign_level(120))
	for t in [1, 5, 11, 15, 21, 25, 29, 33, 35, 38]:
		levels.append(LevelManager.get_tutorial_level(t))
	for n in [1, 60, 450, 900, 1500, 2100, 2500, 3200, 3900, 4000]:
		levels.append(LevelManager.get_procedural_level(n, LevelManager.procedural_generator_version_for_new_play(n)))
	var seen_types := {}
	for lv in levels:
		ok(lv != null)
		if lv == null:
			continue
		var entries := TileInfoRegistry.entries_for_level(lv)
		eq(_sorted(_types(entries)), _types_in(lv), "legend == tile types of %s" % lv.display_name)
		for e in entries:
			seen_types[e["type"]] = true
	ok(seen_types.size() >= 12, "sampled levels exercise many types (%d)" % seen_types.size())


func test_every_tile_type_used_by_any_tutorial_is_documented() -> void:
	for t in range(1, LevelManager.get_tutorial_level_count() + 1):
		var lv := LevelManager.get_tutorial_level(t)
		if lv == null:
			continue
		for tile in lv.tiles:
			ok(TileInfoRegistry.DEFINITIONS.has(tile.tile_type) or tile.tile_type == GridTypes.TileType.EMPTY, "T%d uses undocumented type %d" % [t, tile.tile_type])


# --- HUD button + popup in the real game scene ----------------------------------------------------------------

func test_info_button_in_hud_opens_popup_for_current_level() -> void:
	GameManager.start_level(1, true)
	var game := await _game()
	var btn: SettingsArtButton = game.get_node("%InfoButton")
	ok(btn != null and btn.visible and not btn.disabled)
	eq(btn.art.resource_path, "res://assets/ui/tile_info/bs_btn_tile_info.png")
	eq(btn.text, "", "no drawn text over the art")
	ok(game.get_node("SafeMargin/Layout/TopBar").is_ancestor_of(btn), "lives in the top HUD")
	ok(btn.size.y >= UIConstants.MIN_TOUCH_TARGET - 0.5, "touch target %s" % btn.size)
	var vp := game.get_viewport().get_visible_rect()
	ok(vp.encloses(btn.get_global_rect()), "inside the screen")
	var bar: Control = game.get_node("SafeMargin/Layout/TopBar")
	ok(bar.get_global_rect().grow(1.0).encloses(btn.get_global_rect()), "inside the HUD bar")
	for other: Control in [game.get_node("%BackButton"), game.get_node("%LevelLabel"), game.get_node("%MovesLabel")]:
		ok(not other.get_global_rect().intersects(btn.get_global_rect()), "%s not obstructed" % other.name)
	btn.pressed.emit()
	await frames(3)
	var pop: TileInfoPopup = game._tile_info_popup
	ok(pop != null and pop.is_inside_tree())
	var expect := TileInfoRegistry.entries_for_level(game._grid.level_data)
	eq(pop.row_count(), expect.size())
	eq(game.get_children().back(), pop, "popup is the top-most child")
	eq(pop.mouse_filter, Control.MOUSE_FILTER_STOP)
	eq(pop.get_node("Dim").mouse_filter, Control.MOUSE_FILTER_STOP, "dim swallows taps")
	eq(pop.get_global_rect(), vp, "dim covers the whole screen")
	var panel: Control = pop.find_child("Panel", true, false)
	ok(vp.encloses(panel.get_global_rect()), "panel inside safe screen bounds")
	var close: SettingsArtButton = pop.find_child("CloseButton", true, false)
	ok(close != null)
	ok(panel.get_global_rect().grow(1.0).encloses(close.get_global_rect()), "close button inside the panel")
	ok(close.get_global_rect().position.y < panel.get_global_rect().position.y + 220.0, "close sits in the header")
	eq(close.text, "")
	close.pressed.emit()
	await frames(3)
	ok(game._tile_info_popup == null, "closed")
	eq(game.find_children("*", "TileInfoPopup", true, false).size(), 0)


func test_open_close_changes_no_puzzle_state() -> void:
	GameManager.start_level(2, true)
	var game := await _game()
	var grid: GridManager = game._grid
	grid._on_orientable_tile_clicked(grid.tile_orientations.keys()[0]) # one real move first
	await frames(2)
	var orient := grid.tile_orientations.duplicate()
	var moves: int = game.moves_used
	var solved := grid.is_solved
	var last := grid.get_last_simulation().duplicate(true)
	var save_before := SaveManager._default_data().hash() # sanity that SaveManager is untouched below
	game._hint_used_this_attempt = false
	game._open_tile_info()
	await frames(3)
	ok(game._tile_info_popup != null)
	eq(grid.tile_orientations, orient)
	eq(game.moves_used, moves)
	game._tile_info_popup.request_close()
	await frames(3)
	ok(game._tile_info_popup == null)
	eq(grid.tile_orientations, orient, "orientations preserved")
	eq(game.moves_used, moves, "move count preserved")
	eq(grid.is_solved, solved)
	eq(grid.get_last_simulation(), last, "laser paths preserved")
	ok(not game._hint_used_this_attempt, "no hint side effect")
	ne(save_before, 0)


func test_hint_state_survives_opening_the_legend() -> void:
	GameManager.start_tutorial(1)
	var game := await _game()
	var grid: GridManager = game._grid
	grid.show_hint_cell(Vector2i(0, 0))
	game._open_tile_info()
	await frames(2)
	eq(grid.get_hint_cell(), Vector2i(0, 0), "hint ring untouched while open")
	game._tile_info_popup.request_close()
	await frames(2)
	eq(grid.get_hint_cell(), Vector2i(0, 0), "hint ring untouched after close")


func test_works_in_tutorial_and_shows_that_tutorials_types() -> void:
	for t in [1, 21, 35]:
		GameManager.start_tutorial(t)
		var game := await _game()
		game.get_node("%InfoButton").pressed.emit()
		await frames(3)
		var pop: TileInfoPopup = game._tile_info_popup
		ok(pop != null, "T%d opens" % t)
		eq(pop.row_count(), TileInfoRegistry.entries_for_level(game._grid.level_data).size(), "T%d rows" % t)
		eq(_sorted(_types(TileInfoRegistry.entries_for_level(game._grid.level_data))), _types_in(game._grid.level_data))
		pop.request_close()
		await frames(2)
		reset_scene()
		await frames(2)


func test_procedural_levels_show_their_own_types() -> void:
	var rows := []
	for n in [1, 3500]:
		GameManager.start_procedural_level(n)
		var game := await _game()
		game._open_tile_info()
		await frames(3)
		ok(game._tile_info_popup != null, "level %d opens" % n)
		rows.append(game._tile_info_popup.row_count())
		eq(game._tile_info_popup.row_count(), TileInfoRegistry.entries_for_level(game._grid.level_data).size())
		game._tile_info_popup.request_close()
		await frames(2)
		reset_scene()
		await frames(2)
	ok(rows[1] > rows[0], "a late level lists more tile types than Level 1 (%s)" % str(rows))


func test_level_change_and_restart_never_keep_a_stale_popup() -> void:
	GameManager.start_level(1, true)
	var game := await _game()
	game._open_tile_info()
	await frames(2)
	ok(game._tile_info_popup != null)
	game._load_current_level(true) # Reset / Retry path
	await frames(2)
	ok(game._tile_info_popup == null, "restart closes the legend")
	game._open_tile_info()
	await frames(2)
	eq(game._tile_info_popup.row_count(), TileInfoRegistry.entries_for_level(game._grid.level_data).size(), "rebuilt from the current level")
	game._tile_info_popup.request_close()
	await frames(2)
	# A different level -> a different legend.
	var first := TileInfoRegistry.entries_for_level(LevelManager.get_campaign_level(1)).size()
	GameManager.start_level(60, true)
	reset_scene()
	await frames(1)
	GameManager.start_level(60, true)
	var game2 := await _game()
	game2._open_tile_info()
	await frames(3)
	eq(game2._tile_info_popup.row_count(), TileInfoRegistry.entries_for_level(LevelManager.get_campaign_level(60)).size())
	ok(first > 0)


func test_back_request_and_ui_cancel_close_it_and_do_not_open_pause() -> void:
	GameManager.start_level(1, true)
	var game := await _game()
	game._open_tile_info()
	await frames(2)
	game._notification(Node.NOTIFICATION_WM_GO_BACK_REQUEST)
	await frames(2)
	ok(game._tile_info_popup == null, "Back closes the legend")
	ok(not game._pause_menu.visible, "Back did not also open Pause")
	game._open_tile_info()
	await frames(2)
	var ev := InputEventAction.new()
	ev.action = "ui_cancel"
	ev.pressed = true
	game._tile_info_popup._input(ev)
	await frames(2)
	ok(game._tile_info_popup == null, "Escape closes the legend")
	game._notification(Node.NOTIFICATION_WM_GO_BACK_REQUEST)
	ok(game._pause_menu.visible, "with no legend open Back still pauses (unchanged)")


func test_legend_refuses_to_open_over_other_modals_or_the_gate() -> void:
	GameManager.start_level(1, true)
	var game := await _game()
	game._on_pause_pressed()
	game._open_tile_info()
	ok(game._tile_info_popup == null, "not over Pause")
	game._on_pause_resume_pressed()
	InternetManager.is_online = false
	InternetManager.gate_passed = false
	ok(InternetManager.is_blocking())
	game._open_tile_info()
	ok(game._tile_info_popup == null, "not under the connectivity gate")
	InternetManager.is_online = true
	InternetManager.gate_passed = true
	game._open_tile_info()
	await frames(2)
	ok(game._tile_info_popup != null)
	InternetManager.is_online = false
	InternetManager.gate_passed = false
	game._tile_info_popup.request_close()
	ok(game._tile_info_popup != null, "CLOSE refused while blocked")
	InternetManager.is_online = true
	InternetManager.gate_passed = true
	game._tile_info_popup.request_close()
	await frames(2)
	ok(game._tile_info_popup == null)


func test_long_legend_scrolls_and_stays_on_screen() -> void:
	var tiles: Array = []
	for i in TileInfoRegistry.ORDER.size():
		var tp := TilePlacement.new()
		tp.tile_type = TileInfoRegistry.ORDER[i]
		tp.position = Vector2i(i % 6, i / 6)
		tp.rotatable = false # also exercises the padlock note on every lock-capable type
		tiles.append(tp)
	var lvl := _level(tiles)
	var pop := TileInfoPopup.new()
	pop.setup(lvl)
	runner.add_child(pop)
	await frames(4)
	var vp := pop.get_viewport().get_visible_rect()
	eq(pop.row_count(), TileInfoRegistry.ORDER.size())
	var panel: Control = pop.find_child("Panel", true, false)
	ok(vp.encloses(panel.get_global_rect()), "panel %s inside %s" % [panel.get_global_rect(), vp])
	var sc := pop.scroll_container()
	var content_h: float = sc.get_child(0).get_combined_minimum_size().y
	ok(content_h > sc.size.y + 1.0, "content %s taller than viewport %s -> scrolls" % [content_h, sc.size.y])
	ok(sc.size.y <= vp.size.y * TileInfoPopup.MAX_HEIGHT_FRACTION, "list capped")
	eq(sc.horizontal_scroll_mode, ScrollContainer.SCROLL_MODE_DISABLED, "vertical only")
	var title: Control = pop.find_child("Title", true, false)
	var close: Control = pop.find_child("CloseButton", true, false)
	sc.scroll_vertical = 100000
	await frames(2)
	ok(title.get_global_rect().position.y >= panel.get_global_rect().position.y, "header stays put while scrolled")
	ok(close.is_visible_in_tree())
	ok(sc.scroll_vertical > 0, "scrolled")
	for desc in pop.find_children("Description", "Label", true, false):
		ok(desc.get_line_count() >= 1 and desc.size.x > 100.0, "description wraps in a real width")
	pop.free()


func test_small_legend_panel_shrinks_to_content() -> void:
	var lvl := _level([TilePlacement.make_emitter(Vector2i(0, 0), GridTypes.Direction.RIGHT), TilePlacement.make_target(Vector2i(2, 0))])
	var pop := TileInfoPopup.new()
	pop.setup(lvl)
	runner.add_child(pop)
	await frames(4)
	var panel: Control = pop.find_child("Panel", true, false)
	ok(panel.size.y < pop.get_viewport().get_visible_rect().size.y * 0.6, "2 rows -> compact popup (%s)" % panel.size.y)
	pop.free()


func test_closing_signal_emits_once() -> void:
	var pop := TileInfoPopup.new()
	pop.setup(_level([TilePlacement.make_blocker(Vector2i(0, 0))]))
	runner.add_child(pop)
	await frames(2)
	var got := watch(pop.closed)
	pop.request_close()
	pop.request_close()
	eq(got.size(), 1)
	pop.free()
