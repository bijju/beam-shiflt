class_name Haptics
extends RefCounted
## Short vibration feedback for real gameplay events. Static, stateless, never an autoload.
## Called ONLY from GridManager's accepted-tap branch (the same `play_impacts` gate audio uses), so
## load/restore/Reset/undo/generation are silent by construction. Off on desktop/editor, off when the
## player disabled it (SaveManager.haptics_enabled), and a failure here can never affect gameplay.

const TARGET_MS := 18
const HAZARD_MS := 40
const SOLVED_MS := 70

## Test seam: while record_only is true, pulses are appended here (duration ms) instead of vibrating.
static var recorder: Array = []
static var record_only := false


static func is_supported() -> bool:
	return OS.has_feature("mobile")


static func is_enabled() -> bool:
	return SaveManager.haptics_enabled


static func target_activated() -> void:
	_pulse(TARGET_MS)


static func hazard_hit() -> void:
	_pulse(HAZARD_MS)


static func puzzle_solved() -> void:
	_pulse(SOLVED_MS)


static func _pulse(duration_ms: int) -> void:
	if not is_enabled():
		return
	if record_only:
		recorder.append(duration_ms)
		return
	if is_supported():
		Input.vibrate_handheld(duration_ms)
