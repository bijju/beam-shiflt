extends Control
## RECORDS (Tier 2): the player's stats (daily streak, Perfect solves, 3-star count) and every
## achievement with its progress. Built in code from Achievements.CATALOG (no per-achievement art -
## the same flat blue/cyan panel style as About/Account, since every panel texture bakes its own title).
## Reached only from the Main Menu; Back and the Android back gesture return there.

const COLOR_HEADING := Color(0.36, 0.85, 1.0, 1)
const COLOR_TEXT := Color(0.94, 0.97, 1, 1)
const COLOR_DIM := Color(0.62, 0.78, 0.9, 1)
const COLOR_DONE := Color(1, 0.84, 0.35, 1)
const COLOR_LOCKED := Color(0.45, 0.55, 0.66, 1)
const PANEL_PADDING := 40

@onready var _back_button: Button = %BackButton
@onready var _content: VBoxContainer = %Content


func _ready() -> void:
	# Opening the screen also records anything already earned (e.g. progress adopted from the cloud).
	Achievements.evaluate()
	_back_button.pressed.connect(AudioManager.play_ui_back)
	_back_button.pressed.connect(GameManager.go_to_main_menu)
	_content.add_child(_build_stats_panel())
	_content.add_child(_build_achievements_panel())


func _build_stats_panel() -> PanelContainer:
	var today := DailyPuzzle.day_number(DailyPuzzle.today_key())
	var rows: Array[Control] = [
		_stat_row("Gems", str(SaveManager.gems)),
		_stat_row("Daily streak", str(SaveManager.current_daily_streak(today))),
		_stat_row("Best daily streak", str(SaveManager.daily_best_streak)),
		_stat_row("Dailies solved", str(SaveManager.daily_results.size())),
		_stat_row("Perfect solves", str(SaveManager.perfect_count())),
		_stat_row("3-star puzzles", str(Achievements.stat_value("three_stars"))),
		_stat_row("Puzzles solved", str(Achievements.stat_value("solves"))),
	]
	return _panel("STATS", rows)


func _build_achievements_panel() -> PanelContainer:
	var rows: Array[Control] = []
	for entry: Dictionary in Achievements.CATALOG:
		rows.append(_achievement_row(entry))
	return _panel("ACHIEVEMENTS  %d / %d" % [Achievements.unlocked_count(), Achievements.CATALOG.size()], rows)


func _achievement_row(entry: Dictionary) -> Control:
	var done := SaveManager.is_achievement_unlocked(entry["id"])
	var goal := int(entry["goal"])
	var value := mini(Achievements.stat_value(entry["stat"]), goal)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 4)
	var top := HBoxContainer.new()
	var title := _label(entry["title"], 34, COLOR_DONE if done else COLOR_TEXT, HORIZONTAL_ALIGNMENT_LEFT)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	top.add_child(title)
	top.add_child(_label("DONE" if done else "%d / %d" % [value, goal], 28, COLOR_DONE if done else COLOR_LOCKED, HORIZONTAL_ALIGNMENT_RIGHT))
	box.add_child(top)
	box.add_child(_label(entry["desc"], 24, COLOR_DIM, HORIZONTAL_ALIGNMENT_LEFT))
	var bar := ProgressBar.new()
	bar.max_value = goal
	bar.value = value
	bar.show_percentage = false
	bar.custom_minimum_size = Vector2(0, 10)
	var fill := StyleBoxFlat.new()
	fill.bg_color = COLOR_DONE if done else COLOR_HEADING
	fill.set_corner_radius_all(5)
	var bg := StyleBoxFlat.new()
	bg.bg_color = Color(0.1, 0.16, 0.25, 1)
	bg.set_corner_radius_all(5)
	bar.add_theme_stylebox_override("fill", fill)
	bar.add_theme_stylebox_override("background", bg)
	box.add_child(bar)
	return box


func _stat_row(name: String, value: String) -> Control:
	var row := HBoxContainer.new()
	var l := _label(name, 30, COLOR_DIM, HORIZONTAL_ALIGNMENT_LEFT)
	l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(l)
	row.add_child(_label(value, 34, COLOR_TEXT, HORIZONTAL_ALIGNMENT_RIGHT))
	return row


func _panel(heading: String, rows: Array[Control]) -> PanelContainer:
	var panel := PanelContainer.new()
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.035, 0.07, 0.125, 0.92)
	style.set_border_width_all(3)
	style.border_color = Color(0.28, 0.72, 0.95, 0.85)
	style.set_corner_radius_all(18)
	style.shadow_color = Color(0.1, 0.55, 0.9, 0.35)
	style.shadow_size = 10
	style.set_content_margin_all(PANEL_PADDING)
	panel.add_theme_stylebox_override("panel", style)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 22)
	panel.add_child(box)
	box.add_child(_label(heading, 40, COLOR_HEADING, HORIZONTAL_ALIGNMENT_CENTER))
	var rule := ColorRect.new()
	rule.color = Color(0.28, 0.72, 0.95, 0.45)
	rule.custom_minimum_size = Vector2(0, 2)
	box.add_child(rule)
	for r in rows:
		box.add_child(r)
	return panel


func _label(text: String, size: int, color: Color, align: HorizontalAlignment) -> Label:
	var label := Label.new()
	label.text = text
	label.horizontal_alignment = align
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART if align != HORIZONTAL_ALIGNMENT_RIGHT else TextServer.AUTOWRAP_OFF
	label.add_theme_font_size_override("font_size", size)
	label.add_theme_color_override("font_color", color)
	return label


## project.godot's quit_on_go_back=false: every top-level screen handles the system Back itself.
func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_GO_BACK_REQUEST:
		GameManager.go_to_main_menu()
