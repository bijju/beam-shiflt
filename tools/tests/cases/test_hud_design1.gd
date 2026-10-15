extends TestCase
## Design 1 "Clean Minimal Sci-Fi" gameplay HUD (D137): native-drawn header + action bar, informational gem prices,
## input-transparent decoration, touch targets, and that pressing Hint/Reset themselves never spend gems.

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


func test_components_and_shapes() -> void:
	GameManager.start_procedural_level(3)
	await frames(4)
	var game := current_scene()
	ok(game.get_node("SafeMargin/Layout/TopBar/Plate") is HudPanel, "header plate is the native angular panel")
	for n in ["%BackButton", "%InfoButton", "%HintButton", "%ResetButton", "%PauseButton"]:
		ok(game.get_node(n) is HudButton, "%s is a HudButton" % n)
	eq(game.get_node("%InfoButton").shape, HudShapes.Shape.CIRCLE)
	eq(game.get_node("%ResetButton").shape, HudShapes.Shape.HEX)
	var poly := HudShapes.polygon(HudShapes.Shape.HEX, Rect2(0, 0, 100, 40), Vector4(14, 0, 0, 0))
	eq(poly.size(), 6, "hexagon")
	eq(HudShapes.polygon(HudShapes.Shape.CIRCLE, Rect2(0, 0, 40, 40), Vector4.ZERO).size(), 40)
	eq(HudShapes.polygon(HudShapes.Shape.CHAMFER, Rect2(0, 0, 100, 40), Vector4(8, 8, 8, 8)).size(), 8)


func test_prices_are_informational_and_input_never_blocked() -> void:
	GameManager.start_procedural_level(3)
	await frames(4)
	var game := current_scene()
	eq(game._hint_button.cost, GemEconomy.HINT_COST)
	eq(game._reset_button.cost, GemEconomy.RESET_COST)
	eq(game.get_node("%PauseButton").cost, -1, "Pause has no price")
	SaveManager.award_level_gems("p|1|6", 100)
	var before := SaveManager.gems
	game._on_reset_pressed() # first reset of a level is free
	await frames(2)
	eq(SaveManager.gems, before, "pressing Reset never charges by itself")
	for c in game.get_node("SafeMargin/Layout/TopBar").find_children("*", "Control", true, false):
		if c is Button or c is HudButton:
			continue
		ok(c.mouse_filter == Control.MOUSE_FILTER_IGNORE, "decoration %s ignores input" % c.name)
	for c in game.get_node("SafeMargin/Layout/BottomBar/Actions").find_children("*", "Control", true, false):
		if c is Button:
			continue
		ok(c.mouse_filter == Control.MOUSE_FILTER_IGNORE, "button content %s ignores input" % c.name)


func test_layout_touch_targets_and_board_clear() -> void:
	GameManager.start_procedural_level(3)
	await frames(4)
	var game := current_scene()
	var rects := {}
	for n in ["Back", "Info", "Reset", "Pause"]:
		var b: Control = game.get_node("%" + n + "Button")
		rects[n] = b.get_global_rect()
		ok(b.size.x >= 96.0 and b.size.y >= 96.0, "%s touch target %s" % [n, b.size])
	ok(not rects["Reset"].intersects(rects["Pause"]), "Reset/Pause do not overlap")
	ok(not rects["Back"].intersects(rects["Info"]))
	var board: Rect2 = game._grid.get_global_rect()
	var top: Rect2 = game.get_node("SafeMargin/Layout/TopBar").get_global_rect()
	var bottom: Rect2 = game.get_node("SafeMargin/Layout/BottomBar").get_global_rect()
	ok(not board.intersects(top.grow(-1.0)) and not board.intersects(bottom.grow(-1.0)), "board clear of both bars")
	var vp := game.get_viewport().get_visible_rect()
	ok(vp.encloses(top) and vp.encloses(bottom), "HUD inside the screen")


func test_costs_hidden_where_gems_do_not_exist() -> void:
	GameManager.start_tutorial(1)
	await frames(4)
	var game := current_scene()
	eq(game._hint_button.cost, -1, "no price in a tutorial")
	eq(game._reset_button.cost, -1)


func test_hint_pulse_uses_native_icon() -> void:
	GameManager.start_procedural_level(3)
	await frames(4)
	var game := current_scene()
	ok(game._hint_icon is HudIcon and game._hint_glow is HudIcon and game._hint_icon.is_ancestor_of(game._hint_glow))
	game._apply_hint_pulse(1.0)
	ok(game._hint_glow.visible and game._hint_glow.modulate.a > 0.0)
	game._apply_hint_pulse(0.0)
	ok(not game._hint_glow.visible)
