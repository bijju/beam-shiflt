class_name Achievements
extends RefCounted
## Achievements (Tier 2 gameplay pass). Static and stateless - not an autoload (rule 6): every
## achievement is DERIVED from data SaveManager already keeps (progression, best stars, Perfect marks,
## tutorial completion, daily results), so there is no second set of counters that could drift.
## SaveManager.achievements only remembers WHEN each one was first earned (for "newly unlocked" toasts
## and so an unlock survives a NEW GAME that resets the counters it was derived from).
##
## In-game on every platform. Google Play Games reporting is a seam (AchievementConfig.PLAY_GAMES_IDS,
## empty until the owner creates the achievements in Play Console); iOS Game Center is not wired (its
## entitlement was dropped from the iOS build, see git e8f3e77).

## stat ids for CATALOG entries -> see stat_value().
const CATALOG := [
	{"id": "first_light", "title": "First Light", "desc": "Solve your first puzzle.", "stat": "solves", "goal": 1},
	{"id": "apprentice", "title": "Apprentice", "desc": "Solve 50 puzzles.", "stat": "solves", "goal": 50},
	{"id": "adept", "title": "Adept", "desc": "Solve 250 puzzles.", "stat": "solves", "goal": 250},
	{"id": "master", "title": "Beam Master", "desc": "Solve 1000 puzzles.", "stat": "solves", "goal": 1000},
	{"id": "grandmaster", "title": "Grandmaster", "desc": "Solve 2000 puzzles.", "stat": "solves", "goal": 2000},
	{"id": "star_collector", "title": "Star Collector", "desc": "Earn 3 stars on 25 puzzles.", "stat": "three_stars", "goal": 25},
	{"id": "star_hoarder", "title": "Constellation", "desc": "Earn 3 stars on 250 puzzles.", "stat": "three_stars", "goal": 250},
	{"id": "flawless", "title": "Flawless", "desc": "Solve a puzzle in the proven minimum moves, no hint.", "stat": "perfects", "goal": 1},
	{"id": "perfectionist", "title": "Perfectionist", "desc": "Get 25 Perfect solves.", "stat": "perfects", "goal": 25},
	{"id": "graduate", "title": "Graduate", "desc": "Finish tutorials T01-T10.", "stat": "tutorials_basic", "goal": 10},
	{"id": "refractor", "title": "Refractor", "desc": "Finish tutorials T11-T20.", "stat": "tutorials_era2", "goal": 10},
	{"id": "fusionist", "title": "Fusionist", "desc": "Finish the Fusion tutorials.", "stat": "tutorials_fusion", "goal": 8},
	{"id": "switchboard", "title": "Switchboard", "desc": "Finish the Selector tutorials.", "stat": "tutorials_selector", "goal": 6},
	{"id": "lab_graduate", "title": "Lab Graduate", "desc": "Finish the Lab tutorials (T35-T40).", "stat": "tutorials_lab", "goal": 6},
	{"id": "daily_first", "title": "Daily Habit", "desc": "Solve a daily puzzle.", "stat": "dailies", "goal": 1},
	{"id": "daily_week", "title": "Week of Light", "desc": "Reach a 7-day daily streak.", "stat": "daily_best_streak", "goal": 7},
	{"id": "daily_month", "title": "Devoted", "desc": "Solve 30 daily puzzles.", "stat": "dailies", "goal": 30},
]


static func stat_value(stat: String) -> int:
	match stat:
		"solves":
			return maxi(SaveManager.procedural_current_level - 1, 0) + SaveManager.campaign_completed_levels.size()
		"three_stars":
			var n := 0
			for v in SaveManager.procedural_best_stars.values():
				n += 1 if int(v) >= 3 else 0
			for v in SaveManager.campaign_best_stars_per_level.values():
				n += 1 if int(v) >= 3 else 0
			return n
		"perfects":
			return SaveManager.perfect_count()
		"tutorials_basic":
			return _tutorials_done(1, 10)
		"tutorials_era2":
			return _tutorials_done(11, 20)
		"tutorials_fusion":
			return _tutorials_done(LevelManager.FUSION_TUTORIAL_FIRST, LevelManager.FUSION_TUTORIAL_LAST)
		"tutorials_selector":
			return _tutorials_done(LevelManager.SELECTOR_TUTORIAL_FIRST, LevelManager.SELECTOR_TUTORIAL_LAST)
		"tutorials_lab":
			return _tutorials_done(LevelManager.LAB_TUTORIAL_FIRST, LevelManager.LAB_TUTORIAL_LAST)
		"dailies":
			return SaveManager.daily_results.size()
		"daily_best_streak":
			return SaveManager.daily_best_streak
	return 0


static func _tutorials_done(first: int, last: int) -> int:
	var n := 0
	for i in range(first, last + 1):
		n += 1 if SaveManager.is_tutorial_level_completed(i) else 0
	return n


static func find(id: String) -> Dictionary:
	for a in CATALOG:
		if a["id"] == id:
			return a
	return {}


static func is_met(entry: Dictionary) -> bool:
	return stat_value(entry["stat"]) >= int(entry["goal"])


## Records every achievement whose goal is now met but which was never recorded, and returns their
## catalog entries (newest unlocks, for a toast). Cheap: a handful of dictionary scans.
static func evaluate() -> Array:
	var unlocked: Array = []
	var now := int(Time.get_unix_time_from_system())
	for entry in CATALOG:
		if SaveManager.is_achievement_unlocked(entry["id"]) or not is_met(entry):
			continue
		if SaveManager.unlock_achievement(entry["id"], now):
			unlocked.append(entry)
			AchievementConfig.report_platform(entry["id"])
	return unlocked


static func unlocked_count() -> int:
	var n := 0
	for entry in CATALOG:
		n += 1 if SaveManager.is_achievement_unlocked(entry["id"]) else 0
	return n
