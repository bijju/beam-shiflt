extends TutorialLevelData
## Tutorial T38 — "Converge" (Tier 3 Lab pack). A two-beam target between two mirrors: each mirror on
## its own lights only one pip; only both turned bring beams from above AND below. Unique solution:
## both mirrors "\" (2 moves).

func _init() -> void:
	level_id = 38
	display_name = "Converge"
	grid_width = 6
	grid_height = 6
	tiles = [
		TilePlacement.make_emitter(Vector2i(0, 1), GridTypes.Direction.RIGHT),
		TilePlacement.make_emitter(Vector2i(5, 5), GridTypes.Direction.LEFT, GridTypes.BeamColor.RED),
		TilePlacement.make_mirror(Vector2i(3, 1), GridTypes.MirrorOrientation.SLASH),
		TilePlacement.make_mirror(Vector2i(3, 5), GridTypes.MirrorOrientation.SLASH),
		TilePlacement.make_multi_target(Vector2i(3, 3), 2),
	]
	steps = [
		TutorialStepData.message("Bring two beams into the target from different sides.", Vector2i(3, 3)),
		TutorialStepData.wait_for_solved(""),
		TutorialStepData.message("A multi-beam target makes routes depend on each other."),
	]
