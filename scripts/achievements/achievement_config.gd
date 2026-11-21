class_name AchievementConfig
extends RefCounted
## Platform achievement ids live ONLY here (same centralization rule as AdConfig/StoreConfig).
## Every value is empty until the owner creates the matching achievement in Play Console
## (Play Games Services -> Achievements) and pastes its id. An empty id is never reported, so
## nothing platform-side runs today and nothing can fail.

const PLAY_GAMES_IDS := {
	"first_light": "",
	"apprentice": "",
	"adept": "",
	"master": "",
	"grandmaster": "",
	"star_collector": "",
	"star_hoarder": "",
	"flawless": "",
	"perfectionist": "",
	"graduate": "",
	"refractor": "",
	"fusionist": "",
	"switchboard": "",
	"lab_graduate": "",
	"daily_first": "",
	"daily_week": "",
	"daily_month": "",
}

const PLAY_GAMES_REPORTER := "res://scripts/achievements/play_games_achievement_reporter.gd"

static var _reporter: Node = null


static func platform_id(id: String) -> String:
	return str(PLAY_GAMES_IDS.get(id, ""))


## Fire-and-forget: Android only, configured ids only, loaded by path so desktop/iOS never touch the
## plugin classes (same pattern as CloudSave's native backends). Never blocks or fails gameplay.
static func report_platform(id: String) -> void:
	var pid := platform_id(id)
	if pid == "" or OS.get_name() != "Android":
		return
	if _reporter == null or not is_instance_valid(_reporter):
		var tree := Engine.get_main_loop() as SceneTree
		if tree == null or not ResourceLoader.exists(PLAY_GAMES_REPORTER):
			return
		_reporter = load(PLAY_GAMES_REPORTER).new()
		tree.root.add_child(_reporter)
	_reporter.call("unlock", pid)
