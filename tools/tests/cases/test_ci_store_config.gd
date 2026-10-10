extends TestCase
## tools/ci/stamp_store_config.sh, iOS lane: production AdMob ids reach the build without ever being
## committed, partial/invalid input never produces a half-configured build, and a missing set means
## ads OFF (never Google's sample ids). Runs the real script against a scratch copy of the layout.

var _dir := ""
var _bash := ""


func before_each() -> void:
	_dir = ProjectSettings.globalize_path("user://store_cfg_test").replace("\\", "/")
	DirAccess.make_dir_recursive_absolute(_dir + "/tools/ci")
	DirAccess.make_dir_recursive_absolute(_dir + "/scripts/managers")
	for pair in [["res://tools/ci/stamp_store_config.sh", "/tools/ci/stamp_store_config.sh"], ["res://scripts/managers/build_config.gd", "/scripts/managers/build_config.gd"], ["res://project.godot", "/project.godot"]]:
		var text := FileAccess.get_file_as_string(pair[0]).replace("\r\n", "\n")
		var o := FileAccess.open(_dir + pair[1], FileAccess.WRITE)
		o.store_string(text)
	var out := []
	_bash = "bash" if OS.execute("bash", ["-c", "echo ok"], out) == 0 and str(out).contains("ok") else ""


func after_each() -> void:
	OS.move_to_trash(_dir)


func _run(env: String, lane: String = "ios") -> Array:
	var out := []
	var code := OS.execute(_bash, ["-c", "%s bash '%s/tools/ci/stamp_store_config.sh' %s" % [env, _dir, lane]], out, true)
	return [code, str(out)]


const FULL := "ADMOB_IOS_APP_ID='ca-app-pub-1~2' ADMOB_IOS_REWARDED_ID='ca-app-pub-1/3' ADMOB_IOS_INTERSTITIAL_ID='ca-app-pub-1/4'"


func test_ios_ids_are_written_for_ios_only() -> void:
	if _bash == "":
		return
	var r := _run(FULL)
	eq(r[0], 0, "stamp ok: " + r[1])
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(_dir + "/config/ad_ids.local.json"))
	eq(parsed, {"ios": {"app": "ca-app-pub-1~2", "rewarded": "ca-app-pub-1/3", "interstitial": "ca-app-pub-1/4"}})
	var project := FileAccess.get_file_as_string(_dir + "/project.godot")
	ok(project.contains('[admob]') and project.contains('general/ios/app_id="ca-app-pub-1~2"'), "export App ID (-> GADApplicationIdentifier)")
	ok(not project.contains("general/android/app_id"), "the iOS lane never writes the Android App ID")


func test_missing_ids_mean_ads_off_not_failure_unless_required() -> void:
	if _bash == "":
		return
	var r := _run("")
	eq(r[0], 0, "no ids: warns, ships ads OFF")
	ok(not FileAccess.file_exists(_dir + "/config/ad_ids.local.json"), "no file -> AdConfig.ads_active() false")
	var partial := _run("ADMOB_IOS_APP_ID='ca-app-pub-1~2'")
	eq(partial[0], 0)
	ok(not FileAccess.file_exists(_dir + "/config/ad_ids.local.json"), "partial ids are never written")
	ne(_run("REQUIRE_ADMOB=1")[0], 0, "a release tag requires the ids")


func test_hostile_or_malformed_values_are_rejected() -> void:
	if _bash == "":
		return
	ne(_run("ADMOB_IOS_APP_ID='x\"y' ADMOB_IOS_REWARDED_ID='a/1' ADMOB_IOS_INTERSTITIAL_ID='a/2'")[0], 0)
	ne(_run(FULL, "bogus")[0], 0)
