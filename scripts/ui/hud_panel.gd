class_name HudPanel
extends Control
## Angular, translucent HUD plate with a thin neon edge (the top header). Pure decoration: input-transparent.

@export var cut_fraction := 0.30 ## corner cut as a fraction of the plate height


func _init() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	resized.connect(queue_redraw)


func _draw() -> void:
	var inset := HudShapes.BORDER_W
	var r := Rect2(Vector2(inset, inset), size - Vector2(inset, inset) * 2.0)
	var c := r.size.y * cut_fraction
	HudShapes.draw_panel(self, HudShapes.polygon(HudShapes.Shape.CHAMFER, r, Vector4(c, c * 0.5, c, c * 0.5)), HudShapes.FILL, HudShapes.EDGE)
