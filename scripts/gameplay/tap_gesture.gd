class_name TapGesture
extends RefCounted
## Tap vs long-press for the 4-state tiles (Fusion, Splitter Selector). A short press is the normal
## clockwise tap; holding past LONG_PRESS_SECONDS rotates counter-clockwise instead. Two-state tiles
## (mirror/splitter/one-way) never use this - for them clockwise and counter-clockwise are the same
## move, so they keep their instant on-press tap.
##
## The decision is made on RELEASE for a short press (so a held finger never also fires a tap) and
## by a one-shot timer for a long press (so the player feels the rotation while still holding).

const LONG_PRESS_SECONDS := 0.45

var _owner: Control
var _on_tap: Callable
var _on_long_press: Callable
var _press_serial := 0
var _pressed := false
var _long_fired := false


func _init(owner: Control, on_tap: Callable, on_long_press: Callable) -> void:
	_owner = owner
	_on_tap = on_tap
	_on_long_press = on_long_press


## Feed every _gui_input event here. Returns true when the event belonged to the gesture.
func handle(event: InputEvent) -> bool:
	if not (event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT):
		return false
	if event.pressed:
		_pressed = true
		_long_fired = false
		_press_serial += 1
		var serial := _press_serial
		if _owner.is_inside_tree():
			_owner.get_tree().create_timer(LONG_PRESS_SECONDS).timeout.connect(_on_timer.bind(serial))
		return true
	if not _pressed:
		return true
	_pressed = false
	if not _long_fired:
		_on_tap.call()
	return true


func _on_timer(serial: int) -> void:
	if serial != _press_serial or not _pressed or _long_fired:
		return
	_long_fired = true
	_on_long_press.call()
