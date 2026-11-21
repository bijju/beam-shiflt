extends TutorialLevelData
## Tutorial T36 — "Shared Turn" (Tier 3 Lab pack). A linked pair serves TWO beams at once: the top
## beam needs the first mirror of the pair, the bottom beam travels up through BOTH of them. The pair
## has only one useful state ("/"); the free mirror at the right edge finishes the second route.
## Solution: tap the pair once, tap the free mirror once (2 moves, the only solved state of 4).

func _init() -> void:
	level_id = 36
	display_name = "Shared Turn"
	grid_width = 6
	grid_height = 6
	tiles = [
		TilePlacement.make_emitter(Vector2i(0, 1), GridTypes.Direction.RIGHT),
		TilePlacement.make_emitter(Vector2i(0, 4), GridTypes.Direction.RIGHT),
		TilePlacement.make_linked_mirror(Vector2i(3, 1), GridTypes.MirrorOrientation.BACKSLASH, "a"),
		TilePlacement.make_linked_mirror(Vector2i(3, 4), GridTypes.MirrorOrientation.BACKSLASH, "a"),
		TilePlacement.make_mirror(Vector2i(5, 1), GridTypes.MirrorOrientation.BACKSLASH),
		TilePlacement.make_target(Vector2i(3, 0)),
		TilePlacement.make_target(Vector2i(5, 0)),
	]
	steps = [
		TutorialStepData.message("A linked pair can carry more than one beam.", Vector2i(3, 4)),
		TutorialStepData.message("Find the one setting that works for BOTH beams, then finish the route.", Vector2i(3, 1)),
		TutorialStepData.wait_for_solved(""),
		TutorialStepData.message("When mirrors are linked, every beam they touch must agree."),
	]
