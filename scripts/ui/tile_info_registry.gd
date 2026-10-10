class_name TileInfoRegistry
extends RefCounted
## Tile Information legend data: the ONE place that maps a canonical GridTypes.TileType to its
## player-facing name + description, plus the detection of which types a loaded level contains and the
## miniature preview builder. Presentation only - it reads LevelData.tiles (the same authoritative list
## GridManager.load_level() builds the board from) and never touches simulation or grid state.
##
## Previews reuse the REAL tile scenes (GridManager.*_SCENE), so procedural-_draw() tiles stay accurate
## with no duplicate art. A preview node is a throw-away view: input-transparent, never connected to
## GridManager, so it cannot rotate, count a move, or play a gameplay sound.

## Display order (also the completeness contract: every TileType except EMPTY must appear here AND in
## DEFINITIONS - test_tile_info.gd enforces it, so a newly added mechanic cannot ship without a legend entry).
const ORDER: Array[int] = [
	GridTypes.TileType.EMITTER,
	GridTypes.TileType.REMOTE_EMITTER,
	GridTypes.TileType.MIRROR,
	GridTypes.TileType.SPLITTER,
	GridTypes.TileType.ONE_WAY_REFLECTOR,
	GridTypes.TileType.SPLITTER_SELECTOR,
	GridTypes.TileType.PHASE_SHIFTER,
	GridTypes.TileType.PRISM,
	GridTypes.TileType.FUSION,
	GridTypes.TileType.FILTER,
	GridTypes.TileType.PORTAL,
	GridTypes.TileType.TARGET,
	GridTypes.TileType.SWITCH,
	GridTypes.TileType.GATE,
	GridTypes.TileType.BEAM_RECEIVER,
	GridTypes.TileType.BLOCKER,
	GridTypes.TileType.HAZARD,
]

## Rotatable types whose fixed instances draw a padlock (see each tile script's LOCK_ICON).
const _LOCK_NOTE_TYPES: Array[int] = [
	GridTypes.TileType.MIRROR,
	GridTypes.TileType.ONE_WAY_REFLECTOR,
	GridTypes.TileType.SPLITTER_SELECTOR,
	GridTypes.TileType.PHASE_SHIFTER,
	GridTypes.TileType.FUSION,
]
const LOCK_NOTE := " A padlock means that tile is fixed and cannot be rotated."

const DEFINITIONS := {
	GridTypes.TileType.EMITTER: {
		"name": "EMITTER",
		"text": "Fires a laser beam in the direction it faces. It is fixed and cannot be moved.",
	},
	GridTypes.TileType.REMOTE_EMITTER: {
		"name": "REMOTE EMITTER",
		"text": "Stays dark until a Beam Receiver with the same link is hit by a beam. Then it fires its own beam.",
	},
	GridTypes.TileType.MIRROR: {
		"name": "MIRROR",
		"text": "Reflects the laser at a right angle. Tap to rotate it and change the beam's direction.",
	},
	GridTypes.TileType.SPLITTER: {
		"name": "SPLITTER",
		"text": "Lets the beam continue straight and also sends a second beam off at a reflected angle. Tap to rotate which way the second beam goes.",
	},
	GridTypes.TileType.ONE_WAY_REFLECTOR: {
		"name": "ONE-WAY REFLECTOR",
		"text": "Reflects a beam only from two of its sides; a beam from the other sides passes straight through. Tap to rotate it and change which sides reflect.",
	},
	GridTypes.TileType.SPLITTER_SELECTOR: {
		"name": "SPLITTER SELECTOR",
		"text": "Sends the incoming beam out of exactly one selected side. Tap to select the next output side. A beam arriving through the output side is absorbed.",
	},
	GridTypes.TileType.PHASE_SHIFTER: {
		"name": "PHASE SHIFTER",
		"text": "Alternates each time a beam touches it: the first beam passes straight through, the next is reflected, and so on. Tap to flip its reflection angle.",
	},
	GridTypes.TileType.PRISM: {
		"name": "PRISM",
		"text": "Splits a white beam into red, green and blue beams that leave in three different directions. A red, green or blue beam follows only its own color's path.",
	},
	GridTypes.TileType.FUSION: {
		"name": "FUSION NODE",
		"text": "Absorbs beams that reach it and combines different red, green and blue inputs into one new beam from its output side. Tap to turn the output side.",
	},
	GridTypes.TileType.FILTER: {
		"name": "FILTER",
		"text": "Changes the beam passing through it to the filter's color. The beam keeps going in the same direction.",
	},
	GridTypes.TileType.PORTAL: {
		"name": "PORTAL",
		"text": "Moves the beam to its linked portal. The beam leaves the partner portal in the same direction it arrived.",
	},
	GridTypes.TileType.TARGET: {
		"name": "TARGET",
		"text": "Lights up when an accepted laser color reaches it. Light every required target to complete the level. The beam continues past it.",
	},
	GridTypes.TileType.SWITCH: {
		"name": "SWITCH",
		"text": "Opens its linked gate while a beam is hitting it. The beam continues past it.",
	},
	GridTypes.TileType.GATE: {
		"name": "GATE",
		"text": "Blocks the laser while closed. It opens while its linked switch is being hit by a beam.",
	},
	GridTypes.TileType.BEAM_RECEIVER: {
		"name": "BEAM RECEIVER",
		"text": "Powers its linked Remote Emitter when a beam reaches it. The beam continues past it.",
	},
	GridTypes.TileType.BLOCKER: {
		"name": "BLOCKER",
		"text": "A solid wall. It stops any laser that hits it.",
	},
	GridTypes.TileType.HAZARD: {
		"name": "HAZARD",
		"text": "Stops the laser. The level cannot be completed while a beam is hitting a hazard.",
	},
}

const PREVIEW_SCENES := {
	GridTypes.TileType.EMITTER: GridManager.EMITTER_SCENE,
	GridTypes.TileType.REMOTE_EMITTER: GridManager.REMOTE_EMITTER_SCENE,
	GridTypes.TileType.MIRROR: GridManager.MIRROR_SCENE,
	GridTypes.TileType.SPLITTER: GridManager.SPLITTER_SCENE,
	GridTypes.TileType.ONE_WAY_REFLECTOR: GridManager.ONE_WAY_REFLECTOR_SCENE,
	GridTypes.TileType.SPLITTER_SELECTOR: GridManager.SPLITTER_SELECTOR_SCENE,
	GridTypes.TileType.PHASE_SHIFTER: GridManager.PHASE_SHIFTER_SCENE,
	GridTypes.TileType.PRISM: GridManager.PRISM_SCENE,
	GridTypes.TileType.FUSION: GridManager.FUSION_SCENE,
	GridTypes.TileType.FILTER: GridManager.FILTER_SCENE,
	GridTypes.TileType.PORTAL: GridManager.PORTAL_SCENE,
	GridTypes.TileType.TARGET: GridManager.TARGET_SCENE,
	GridTypes.TileType.SWITCH: GridManager.SWITCH_SCENE,
	GridTypes.TileType.GATE: GridManager.GATE_SCENE,
	GridTypes.TileType.BEAM_RECEIVER: GridManager.BEAM_RECEIVER_SCENE,
	GridTypes.TileType.BLOCKER: GridManager.BLOCKER_SCENE,
	GridTypes.TileType.HAZARD: GridManager.HAZARD_SCENE,
}


## One entry per canonical tile type present in `data`, in ORDER. Each entry:
## {type, name, text, sample (the TilePlacement used for the preview), count}.
## Orientation, rotatable/fixed, and colour variants never create extra entries.
static func entries_for_level(data: LevelData) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if data == null:
		return out
	var seen := {} # type -> {sample, count, fixed}
	for tile in data.tiles:
		if tile == null or not DEFINITIONS.has(tile.tile_type):
			continue
		var rec: Dictionary = seen.get(tile.tile_type, {"sample": tile, "count": 0, "fixed": false})
		rec["count"] += 1
		# Prefer a rotatable instance as the preview sample so the legend shows the interactive form.
		if tile.rotatable and not _is_rotatable(rec["sample"]):
			rec["sample"] = tile
		if not tile.rotatable and tile.tile_type in _LOCK_NOTE_TYPES:
			rec["fixed"] = true
		seen[tile.tile_type] = rec
	for type in ORDER:
		if not seen.has(type):
			continue
		var rec: Dictionary = seen[type]
		var def: Dictionary = DEFINITIONS[type]
		var text: String = def["text"]
		if rec["fixed"]:
			text += LOCK_NOTE
		out.append({"type": type, "name": def["name"], "text": text, "sample": rec["sample"], "count": rec["count"]})
	return out


static func _is_rotatable(tile: TilePlacement) -> bool:
	return tile.rotatable


## A miniature of the real tile at `px` logical pixels, or null when the type has no preview scene.
## Pure view: mouse_filter is IGNORE on the whole subtree and nothing is connected to it.
static func make_preview(sample: TilePlacement, px: float) -> Control:
	var scene: PackedScene = PREVIEW_SCENES.get(sample.tile_type)
	if scene == null:
		return null
	var node: Control = scene.instantiate()
	match sample.tile_type:
		GridTypes.TileType.EMITTER, GridTypes.TileType.REMOTE_EMITTER:
			node.direction = GridTypes.Direction.RIGHT
			node.beam_color = sample.color
		GridTypes.TileType.MIRROR, GridTypes.TileType.SPLITTER, GridTypes.TileType.ONE_WAY_REFLECTOR, GridTypes.TileType.PHASE_SHIFTER:
			node.orientation = sample.mirror_orientation
			node.rotatable = sample.rotatable
		GridTypes.TileType.FUSION, GridTypes.TileType.SPLITTER_SELECTOR:
			node.orientation = sample.direction
			node.rotatable = sample.rotatable
		GridTypes.TileType.FILTER:
			node.output_color = sample.color
		GridTypes.TileType.TARGET:
			node.required_color = sample.color
			node.required = sample.required
		GridTypes.TileType.PORTAL:
			node.pair_id = sample.pair_id
	node.cell_size = px
	_make_inert(node)
	return node


static func _make_inert(node: Node) -> void:
	if node is Control:
		(node as Control).mouse_filter = Control.MOUSE_FILTER_IGNORE
		(node as Control).focus_mode = Control.FOCUS_NONE
	for child in node.get_children():
		_make_inert(child)
