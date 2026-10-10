extends TestCase
## Source-level guard for the iPhone-only first iOS release (D133). Godot 4.7.1 enum:
## application/targeted_device_family 0 = iPhone, 1 = iPad, 2 = iPhone & iPad. The export
## template writes it into the Xcode build setting TARGETED_DEVICE_FAMILY ("1"), which Xcode
## turns into UIDeviceFamily = [1] in the built Info.plist.


func _ios_options() -> Dictionary:
	var cfg := ConfigFile.new()
	eq(cfg.load("res://export_presets.cfg"), OK)
	var out := {}
	for section in cfg.get_sections():
		if section.ends_with(".options"):
			continue
		if str(cfg.get_value(section, "platform", "")) == "iOS":
			for key in cfg.get_section_keys(section + ".options"):
				out[key] = cfg.get_value(section + ".options", key)
	return out


func test_ios_is_iphone_only() -> void:
	var o := _ios_options()
	ok(not o.is_empty(), "iOS preset found")
	eq(o.get("application/targeted_device_family"), 0, "iPhone only; iPad support is deferred")


func test_ios_identity_and_platform_settings_preserved() -> void:
	var o := _ios_options()
	eq(o.get("application/bundle_identifier"), "com.foursagez.beamshift")
	eq(o.get("application/min_ios_version"), "17.0")
	eq(o.get("application/code_sign_identity_release"), "Apple Distribution")
	eq(o.get("application/export_method_release"), 0, "App Store distribution")
	eq(o.get("entitlements/game_center"), false, "Sign in with Apple, never Game Center")
	ok(str(o.get("entitlements/additional", "")).contains("com.apple.developer.applesignin"))
	ok(str(o.get("application/additional_plist_content", "")).contains("UIRequiresFullScreen"))
	ok(o.get("architectures/arm64") == true)


func test_portrait_is_locked() -> void:
	eq(ProjectSettings.get_setting("display/window/handheld/orientation"), 1)


func test_android_preset_untouched_by_the_device_family_setting() -> void:
	var cfg := ConfigFile.new()
	cfg.load("res://export_presets.cfg")
	for section in cfg.get_sections():
		if section.ends_with(".options"):
			continue
		if str(cfg.get_value(section, "platform", "")) == "Android":
			ok(not cfg.has_section_key(section + ".options", "application/targeted_device_family"))
			eq(cfg.get_value(section + ".options", "package/unique_name"), "com.foursagez.beamshift")
