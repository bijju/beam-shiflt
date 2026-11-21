class_name DailyPuzzle
extends RefCounted
## Daily puzzle (Tier 2 gameplay pass). One board per LOCAL calendar date, the same for every player on
## that date: the date picks a procedural level number deterministically and the EXISTING generator builds
## it (same (level, version) -> same board, PROCEDURAL_GENERATION.md). No new generation code, no seed
## path, nothing in V1-V5 changes. Static and stateless; persistence lives in SaveManager.daily_*.
##
## The level is drawn from LEVEL_MIN..LEVEL_MAX: past the early-game bands (a real puzzle) and inside the
## 1-2000 certified range. Fusion can appear (it is a production mechanic with its own tutorial pack);
## Selector levels (2001+) cannot.

const LEVEL_MIN := 101
const LEVEL_MAX := 1000


## "YYYY-MM-DD" for the device's local date (or the given Time date dict, for tests).
static func today_key(date: Dictionary = {}) -> String:
	var d := date if not date.is_empty() else Time.get_date_dict_from_system()
	return "%04d-%02d-%02d" % [int(d["year"]), int(d["month"]), int(d["day"])]


## Whole days since 1970-01-01 for a date key (used for streaks: consecutive keys differ by exactly 1).
static func day_number(key: String) -> int:
	return int(Time.get_unix_time_from_datetime_string(key + "T00:00:00") / 86400)


## FNV-1a over the key's bytes: stable across platforms and engine versions (String.hash() is not
## documented as stable), so every device picks the same level for the same date.
static func level_for_key(key: String) -> int:
	var h := 2166136261
	for b in key.to_utf8_buffer():
		h = ((h ^ b) * 16777619) & 0xFFFFFFFF
	return LEVEL_MIN + posmod(h, LEVEL_MAX - LEVEL_MIN + 1)


static func generator_version_for(level: int) -> int:
	return LevelManager.procedural_generator_version_for_new_play(level)


## The resume identity: the date AND the generator version, so an app update that changes the
## default generator mid-day can never restore one board's orientations onto another.
static func resume_identity(key: String, version: int) -> String:
	return "%s|%d" % [key, version]


## "Nov 21" for the HUD.
static func short_label(key: String) -> String:
	const MONTHS := ["JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC"]
	var parts := key.split("-")
	if parts.size() != 3:
		return key
	return "%s %d" % [MONTHS[clampi(int(parts[1]) - 1, 0, 11)], int(parts[2])]
