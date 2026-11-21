extends TutorialLevelData
## Tutorial T37 — "Twin Beams" (Tier 3 Lab pack). Introduces the multi-beam target: the pips show how
## many beams it needs, from DIFFERENT sides. One beam already arrives from the left; one tap on the
## mirror brings the second beam down from above.

func _init() -> void:
	level_id = 37
	display_name = "Twin Beams"
	grid_width = 5
	grid_height = 5
	tiles = [
		TilePlacement.make_emitter(Vector2i(0, 2), GridTypes.Direction.RIGHT),
		TilePlacement.make_emitter(Vector2i(4, 0), GridTypes.Direction.LEFT),
		TilePlacement.make_mirror(Vector2i(2, 0), GridTypes.MirrorOrientation.BACKSLASH),
		TilePlacement.make_multi_target(Vector2i(2, 2), 2),
	]
	steps = [
		TutorialStepData.message("This target needs TWO beams - count the pips.", Vector2i(2, 2)),
		TutorialStepData.message("They must arrive from different sides. One is already here.", Vector2i(2, 2)),
		TutorialStepData.require_tap(Vector2i(2, 0), "Tap the mirror to send the second beam."),
		TutorialStepData.wait_for_solved(""),
		TutorialStepData.message("Both pips lit: two beams, two sides."),
	]
