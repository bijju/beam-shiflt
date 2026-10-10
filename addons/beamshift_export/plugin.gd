@tool
extends EditorPlugin

# BeamShift is a mixed/child-directed audience (CLAUDE.md "Store release rules"): it must not carry the
# advertising-ID permission. The ad SDK AARs merge it in, so the only reliable place to remove it is the
# main manifest via the manifest merger (tools:node="remove"), injected here so it survives the gitignored
# android/ template being regenerated.
const AD_ID_PERMISSIONS := [
	"android.permission.AD_ID",
	"com.google.android.gms.permission.AD_ID",
]

var _export_plugin: BeamShiftExportPlugin


func _enter_tree() -> void:
	_export_plugin = BeamShiftExportPlugin.new()
	add_export_plugin(_export_plugin)


func _exit_tree() -> void:
	remove_export_plugin(_export_plugin)
	_export_plugin = null


static func manifest_removals() -> String:
	var xml := ""
	for permission: String in AD_ID_PERMISSIONS:
		xml += '<uses-permission android:name="%s" tools:node="remove" />\n' % permission
	return xml


class BeamShiftExportPlugin extends EditorExportPlugin:
	func _get_name() -> String:
		return "BeamShiftExport"

	func _supports_platform(platform: EditorExportPlatform) -> bool:
		return platform is EditorExportPlatformAndroid

	func _get_android_manifest_element_contents(_platform: EditorExportPlatform, _debug: bool) -> String:
		return preload("res://addons/beamshift_export/plugin.gd").manifest_removals()
