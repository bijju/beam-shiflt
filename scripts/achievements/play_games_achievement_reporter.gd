extends Node
## Android-only: forwards an in-game achievement unlock to Google Play Games
## (GodotPlayGameServices' PlayGamesAchievementsClient). Loaded by path from AchievementConfig, only
## for ids the owner configured. Play Games needs a signed-in player; when the player is not signed
## in the plugin simply fails the call - the in-game unlock is already saved, so nothing is lost.
## MANUAL TEST REQUIRED on a device with real Play Console achievement ids.

var _client: PlayGamesAchievementsClient


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	if GodotPlayGameServices.initialize() != GodotPlayGameServices.PlayGamesPluginError.OK:
		return
	_client = PlayGamesAchievementsClient.new()
	add_child(_client)


func unlock(platform_id: String) -> void:
	if _client != null:
		_client.unlock_achievement(platform_id)
