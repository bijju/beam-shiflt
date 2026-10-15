class_name HudIcon
extends Control
## One natively drawn HUD symbol (see HudShapes.draw_icon). A Control (not a texture) so the Hint attention pulse can
## scale it and add a second, additive copy as its halo. Input-transparent.

@export var kind := "hint":
	set(v):
		kind = v
		queue_redraw()
@export var color := HudShapes.EDGE_BRIGHT:
	set(v):
		color = v
		queue_redraw()
@export var halo := true


func _init() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	resized.connect(queue_redraw)


func _draw() -> void:
	HudShapes.draw_icon(self, kind, Rect2(Vector2.ZERO, size), color, halo)
