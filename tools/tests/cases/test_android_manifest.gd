extends TestCase
## The tracked export plugin must strip BOTH advertising-ID permissions that the ad SDK AARs merge in,
## and must stay enabled; the Android presets must not request them back.

const PLUGIN := "res://addons/beamshift_export/plugin.gd"


func _read(path: String) -> String:
	var f := FileAccess.open(path, FileAccess.READ)
	return f.get_as_text() if f != null else ""


func test_removals_cover_both_ad_id_permissions() -> void:
	var xml: String = load(PLUGIN).manifest_removals()
	for name in ["android.permission.AD_ID", "com.google.android.gms.permission.AD_ID"]:
		ok(xml.contains('<uses-permission android:name="%s" tools:node="remove" />' % name), "removes " + name)


func test_plugin_is_enabled_in_project() -> void:
	ok(_read("res://project.godot").contains("res://addons/beamshift_export/plugin.cfg"), "plugin enabled")
	ok(FileAccess.file_exists("res://addons/beamshift_export/plugin.cfg"), "plugin.cfg present")


func test_presets_do_not_request_ad_id_and_keep_admob() -> void:
	var presets := _read("res://export_presets.cfg")
	ok(not presets.contains("AD_ID"), "presets must not add AD_ID back")
	ok(not presets.contains("addons/beamshift_export"), "export plugin must not be filtered out")
	ok(FileAccess.file_exists("res://addons/admob/plugin.cfg"), "AdMob stays installed")
