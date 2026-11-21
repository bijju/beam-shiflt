class_name ColorGlyph
extends RefCounted
## Colour Assist (colour-blind support). Beam colour is real simulation data (CLAUDE.md rule 8), so
## when the player turns Colour Assist on every colour-bearing element also carries a LETTER:
## R G B Y M C. WHITE never gets a glyph (it is the neutral/default colour). Drawing only - nothing
## here is read by LaserSystem or GridManager's state.

## Set by game.gd (from SaveManager.color_assist_enabled) before a level loads, and by Settings.
static var enabled := false

const LETTERS := {
	GridTypes.BeamColor.RED: "R",
	GridTypes.BeamColor.GREEN: "G",
	GridTypes.BeamColor.BLUE: "B",
	GridTypes.BeamColor.YELLOW: "Y",
	GridTypes.BeamColor.MAGENTA: "M",
	GridTypes.BeamColor.CYAN: "C",
}


static func letter_for(color: int) -> String:
	return LETTERS.get(color, "")


## A dark disc with a white letter and a ring in the colour itself: readable on any tile art and for
## any kind of colour vision (the letter carries the meaning, the ring is only a bonus).
static func draw(ci: CanvasItem, color: int, center: Vector2, diameter: float) -> void:
	if not enabled:
		return
	var letter := letter_for(color)
	if letter == "":
		return
	var r := diameter * 0.5
	ci.draw_circle(center, r, Color(0.03, 0.04, 0.07, 0.88))
	ci.draw_arc(center, r, 0.0, TAU, 24, GridTypes.beam_color_to_render_color(color), maxf(1.5, diameter * 0.09), true)
	var font: Font = ThemeDB.fallback_font
	var font_size := maxi(8, int(diameter * 0.62))
	var text_size := font.get_string_size(letter, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size)
	var baseline := center + Vector2(-text_size.x * 0.5, font.get_ascent(font_size) * 0.5 - font.get_descent(font_size) * 0.25)
	ci.draw_string(font, baseline, letter, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, Color.WHITE)
