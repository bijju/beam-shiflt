extends TutorialLevelData
## Tutorial T39 — "Chain Fusion" (Tier 3 Lab pack). Introduces the chain node (double ring): unlike a
## classic node it also takes mixed colours. The fixed classic node makes YELLOW (RED + GREEN); the
## chain node adds BLUE and makes WHITE. It starts facing UP (already glowing WHITE, aimed at nothing);
## one tap turns its output RIGHT into the target.

func _init() -> void:
	level_id = 39
	display_name = "Chain Fusion"
	grid_width = 7
	grid_height = 5
	tiles = [
		TilePlacement.make_emitter(Vector2i(0, 1), GridTypes.Direction.RIGHT, GridTypes.BeamColor.RED),
		TilePlacement.make_emitter(Vector2i(2, 3), GridTypes.Direction.UP, GridTypes.BeamColor.GREEN),
		TilePlacement.make_fusion(Vector2i(2, 1), GridTypes.Direction.RIGHT, false),
		TilePlacement.make_emitter(Vector2i(4, 4), GridTypes.Direction.UP, GridTypes.BeamColor.BLUE),
		TilePlacement.make_chain_fusion(Vector2i(4, 1), GridTypes.Direction.UP),
		TilePlacement.make_target(Vector2i(6, 1)),
	]
	steps = [
		TutorialStepData.message("The double ring marks a CHAIN node.", Vector2i(4, 1)),
		TutorialStepData.message("It also mixes mixed colours: YELLOW + BLUE = WHITE.", Vector2i(4, 1)),
		TutorialStepData.require_tap(Vector2i(4, 1), "Tap the chain node to aim it at the target."),
		TutorialStepData.wait_for_solved(""),
		TutorialStepData.message("Chain nodes add colour channels together: Y = R + G, so Y + B = WHITE."),
	]
