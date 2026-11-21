extends TutorialLevelData
## Tutorial T40 — "Chain Mix" (Tier 3 Lab pack). The target needs MAGENTA. The chain node at the
## centre receives RED from above, MAGENTA from the classic node (RED + BLUE) and, unless the mirror
## turns it away, GREEN - which would spoil the mix into WHITE. Unique solution (brute force): classic
## node RIGHT, chain node DOWN, mirror "\" - one tap each, 3 moves.

func _init() -> void:
	level_id = 40
	display_name = "Chain Mix"
	grid_width = 7
	grid_height = 7
	tiles = [
		TilePlacement.make_emitter(Vector2i(0, 3), GridTypes.Direction.RIGHT, GridTypes.BeamColor.RED),
		TilePlacement.make_emitter(Vector2i(1, 0), GridTypes.Direction.DOWN, GridTypes.BeamColor.BLUE),
		TilePlacement.make_fusion(Vector2i(1, 3), GridTypes.Direction.UP),
		TilePlacement.make_emitter(Vector2i(3, 0), GridTypes.Direction.DOWN, GridTypes.BeamColor.RED),
		TilePlacement.make_emitter(Vector2i(5, 0), GridTypes.Direction.DOWN, GridTypes.BeamColor.GREEN),
		TilePlacement.make_mirror(Vector2i(5, 3), GridTypes.MirrorOrientation.SLASH),
		TilePlacement.make_chain_fusion(Vector2i(3, 3), GridTypes.Direction.RIGHT),
		TilePlacement.make_target(Vector2i(3, 6), GridTypes.BeamColor.MAGENTA),
	]
	steps = [
		TutorialStepData.message("The target needs MAGENTA.", Vector2i(3, 6)),
		TutorialStepData.message("Every beam that enters the chain node joins the mix - keep the wrong colour out.", Vector2i(3, 3)),
		TutorialStepData.wait_for_solved(""),
		TutorialStepData.message("A chain node mixes everything it receives. Choose its inputs carefully."),
	]
