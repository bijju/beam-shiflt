extends TutorialLevelData
## Tutorial T35 — "Linked Pair" (Tier 3 Lab pack). Introduces linked mirrors: the two mirrors marked
## with the same letter turn TOGETHER, one tap = one move. Both start "/"; one tap turns both to "\"
## and the beam runs down through the first and right through the second into the target.

func _init() -> void:
	level_id = 35
	display_name = "Linked Pair"
	grid_width = 5
	grid_height = 5
	tiles = [
		TilePlacement.make_emitter(Vector2i(0, 1), GridTypes.Direction.RIGHT),
		TilePlacement.make_linked_mirror(Vector2i(2, 1), GridTypes.MirrorOrientation.SLASH, "a"),
		TilePlacement.make_linked_mirror(Vector2i(2, 3), GridTypes.MirrorOrientation.SLASH, "a"),
		TilePlacement.make_target(Vector2i(4, 3)),
	]
	steps = [
		TutorialStepData.message("These two mirrors are LINKED - see the matching letter.", Vector2i(2, 1)),
		TutorialStepData.message("Turning one turns the other. It still counts as one move.", Vector2i(2, 3)),
		TutorialStepData.require_tap(Vector2i(2, 1), "Tap either mirror of the pair."),
		TutorialStepData.wait_for_solved(""),
		TutorialStepData.message("Linked mirrors move as one. Plan for both of them."),
	]
