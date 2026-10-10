extends Node
## PlatformAccount - the optional, platform-native player identity (autoload).
##
## Android: Google Play Games Services. iOS: Sign in with Apple. Desktop/editor: none.
## It is identity DISPLAY only: progress always lives in the local SaveManager profile,
## nothing is uploaded or synced anywhere, and a failed/cancelled/unavailable sign-in
## never blocks play. Android and iOS progression are intentionally separate.
##
## Android + Families: Play Games never starts until the player chose an age range on the neutral age
## screen, and never for "12 or younger" (AgeGroup.play_games_allowed). Gameplay never depends on it.
##
## Apple has no "sign out" API: signing out only forgets the stored Apple identity here.

signal changed

enum Platform { NONE, ANDROID, IOS }

const SESSION_PATH := "user://platform_account.json"
const APPLE_AUTH_CLASS := "ASAuthorizationController"

var platform: Platform = Platform.NONE
## True once the platform identity is established (Play Games authenticated / Apple signed in).
var connected := false
var display_name := ""
## True while a sign-in attempt is in flight.
var busy := false
## Short, player-safe text for the last failed attempt ("" when none).
var last_message := ""

## How many times the Play Games startup path ran (tests assert it stays 0 until the age range allows it).
var play_games_setup_attempts := 0

var _sign_in: PlayGamesSignInClient
var _players: PlayGamesPlayersClient
var _apple_auth: Object = null


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	match OS.get_name():
		"Android":
			platform = Platform.ANDROID
			apply_age_group()
		"iOS":
			platform = Platform.IOS
			_load_apple_session()


## True when this platform has a native identity to offer at all.
func is_supported() -> bool:
	if platform == Platform.ANDROID:
		return AgeGroup.play_games_allowed(SaveManager.age_group)
	return platform != Platform.NONE


## Called at launch and right after the age screen: starts Play Games (silent check) only when the
## saved age range allows it. A no-op for UNKNOWN / 12-or-younger, and when already started.
func apply_age_group() -> void:
	if platform == Platform.ANDROID and AgeGroup.play_games_allowed(SaveManager.age_group) and play_games_setup_attempts == 0:
		_setup_play_games()
	changed.emit()


func service_name() -> String:
	match platform:
		Platform.ANDROID:
			return "Google Play Games"
		Platform.IOS:
			return "Sign in with Apple"
	return ""


## Connect (Android) / Sign in (iOS). Always safe to call; failures only set last_message.
func sign_in() -> void:
	if busy or connected:
		return
	if not is_supported():
		return
	last_message = ""
	match platform:
		Platform.ANDROID:
			if _sign_in == null:
				_fail("Google Play Games is unavailable on this device.")
				return
			_set_busy(true)
			_sign_in.sign_in()
		Platform.IOS:
			var auth := _apple_auth_instance()
			if auth == null:
				_fail("Sign in with Apple is unavailable on this build.")
				return
			_set_busy(true)
			auth.call("signin_with_scopes", ["email", "full_name"])


## iOS only: forget the stored Apple identity (local progress is untouched).
func sign_out() -> void:
	if platform != Platform.IOS:
		return
	connected = false
	display_name = ""
	DirAccess.remove_absolute(ProjectSettings.globalize_path(SESSION_PATH))
	changed.emit()


## ---- Android: Play Games ----

func _setup_play_games() -> void:
	play_games_setup_attempts += 1
	if GodotPlayGameServices.initialize() != GodotPlayGameServices.PlayGamesPluginError.OK:
		return
	_sign_in = PlayGamesSignInClient.new()
	_players = PlayGamesPlayersClient.new()
	add_child(_sign_in)
	add_child(_players)
	_sign_in.user_authenticated.connect(_on_play_authenticated)
	_players.current_player_loaded.connect(_on_player_loaded)
	_sign_in.is_authenticated() # asks without prompting; answers via user_authenticated


func _on_play_authenticated(authenticated: bool) -> void:
	var was_busy := busy
	_set_busy(false)
	connected = authenticated
	if authenticated:
		last_message = ""
		if _players != null:
			_players.load_current_player(false)
	else:
		display_name = ""
		if was_busy:
			last_message = "Could not connect to Google Play Games."
	changed.emit()


func _on_player_loaded(player: PlayGamesPlayer) -> void:
	if player != null:
		display_name = player.display_name
		changed.emit()


## ---- iOS: Sign in with Apple ----

func _apple_auth_instance() -> Object:
	if _apple_auth == null and platform == Platform.IOS and ClassDB.class_exists(APPLE_AUTH_CLASS):
		_apple_auth = ClassDB.instantiate(APPLE_AUTH_CLASS)
		if _apple_auth != null:
			# SwiftGodot calls back off the main thread - always deferred.
			_apple_auth.connect("authorization_completed", _on_apple_completed, CONNECT_DEFERRED)
			_apple_auth.connect("authorization_failed", _on_apple_failed, CONNECT_DEFERRED)
	return _apple_auth


## credential is an ASAuthorizationAppleIDCredential; checked structurally so this script
## compiles where the extension is absent. Tokens are never read, stored or logged.
func _on_apple_completed(credential: Object) -> void:
	_set_busy(false)
	if credential == null or not credential.has_method("get_identity_token"):
		_fail("Sign in with Apple failed. Please try again.")
		return
	var name_text := _name_from(credential.get("full_name"))
	# Apple only returns the name on the FIRST authorization; keep a previously stored one.
	if name_text == "":
		name_text = display_name
	display_name = name_text
	connected = true
	last_message = ""
	_save_apple_session()
	changed.emit()


## The plugin's `full_name` is a Dictionary (GodotApplePlugins PersonNameComponents.toGodotDictionary:
## given_name / family_name ...); an object exposing the same properties is accepted too.
static func _name_from(full_name: Variant) -> String:
	var given: Variant = null
	var family: Variant = null
	if typeof(full_name) == TYPE_DICTIONARY:
		given = full_name.get("given_name")
		family = full_name.get("family_name")
	elif typeof(full_name) == TYPE_OBJECT and full_name != null:
		given = full_name.get("given_name")
		family = full_name.get("family_name")
	return ("%s %s" % [given if given != null else "", family if family != null else ""]).strip_edges()


## The plugin reports cancellation through the same failed signal, with Error.localizedDescription as
## the message. Apple's cancel is ASAuthorizationError.canceled = code 1001, whose description is
## "...AuthorizationError error 1001." (no word "cancel"); both spellings count. Not device-verified.
static func is_apple_cancel(error_message: String) -> bool:
	var lower := error_message.to_lower()
	return lower.contains("cancel") or lower.contains("error 1001") or lower.contains("code=1001")


## Apple reports cancellation through the same failed signal: a cancel is not an error to show.
func _on_apple_failed(error_message: String) -> void:
	_set_busy(false)
	if is_apple_cancel(error_message):
		last_message = ""
		changed.emit()
		return
	_fail("Sign in with Apple failed. Please try again.")


func _save_apple_session() -> void:
	var file := FileAccess.open(SESSION_PATH, FileAccess.WRITE)
	if file != null:
		file.store_string(JSON.stringify({"apple": true, "name": display_name}))


func _load_apple_session() -> void:
	if not FileAccess.file_exists(SESSION_PATH):
		return
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(SESSION_PATH))
	if typeof(parsed) == TYPE_DICTIONARY and bool(parsed.get("apple", false)):
		connected = true
		display_name = str(parsed.get("name", ""))


func _set_busy(value: bool) -> void:
	busy = value
	changed.emit()


func _fail(message: String) -> void:
	busy = false
	last_message = message
	changed.emit()
