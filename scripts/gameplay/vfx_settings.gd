class_name VfxSettings
extends RefCounted
## Central intensity switch for every cosmetic impact effect (mirror bursts,
## splitter/blocker/target FX, Era 2 activations). Runtime-only: it is never
## saved and never read by the simulation, so it cannot affect puzzles,
## progress or hints. A future Settings toggle only needs to set `level`.

enum Level { OFF, REDUCED, FULL }

## Low-end Android devices start in REDUCED; everything else in FULL.
static var level: Level = _default_level()


static func _default_level() -> Level:
	if OS.has_feature("mobile") and OS.get_processor_count() <= 4:
		return Level.REDUCED
	return Level.FULL


static func enabled() -> bool:
	return level != Level.OFF


## Multiplier for particle/spark counts and the effect cap.
static func density() -> float:
	return 0.5 if level == Level.REDUCED else 1.0
