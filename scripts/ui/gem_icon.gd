class_name GemIcon
extends TextureRect
## The one gem glyph (final art: assets/ui/bs_icon_gem.png). HUD chip, reset dialog and level-complete row all
## instantiate this, so the texture path and filtering live here only. Purely visual and input-transparent.

const TEXTURE_PATH := "res://assets/ui/bs_icon_gem.png"


func _init() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	custom_minimum_size = Vector2(40, 40)
	expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	texture = load_texture()


## Null (plus a loud error) if the asset is missing/invalid: the icon is then blank, never a crash.
static func load_texture() -> Texture2D:
	if not ResourceLoader.exists(TEXTURE_PATH):
		push_error("GemIcon: missing texture %s" % TEXTURE_PATH)
		return null
	return load(TEXTURE_PATH) as Texture2D
