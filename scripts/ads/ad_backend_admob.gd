class_name AdBackendAdMob
extends AdBackend
## Google Mobile Ads through the Poing Studios Godot AdMob plugin (v5.1.0, addons/admob).
## Only instantiated on Android/iOS. Consent (UMP) runs first every launch; the SDK starts
## when UMP answers or after AdConfig.CONSENT_TIMEOUT_SECONDS (UMP can fail to call back
## on some devices). Every ad object is destroyed on dismiss/failure (plugin requirement).
## Ad-unit IDs come from AdConfig only.
##
## Audience: BeamShift's audience includes children, so EVERY request is child-directed
## (TFCD + TFUA, max rating G) - non-personalised ads only, no consent form, no IDFA/ATT.
## See ADS_MONETIZATION.md "Child-directed configuration" before changing this.
##
## Every callback handed to the plugin is a NAMED method, never a lambda: the plugin keeps
## some in static slots that Godot 4.7 clears only after this script is freed, and a late-
## destroyed lambda reads freed memory and aborts iOS on swipe-away. release() empties
## those slots while this object is still alive (AdManager calls it from _exit_tree).

var _rewarded: RewardedAd
var _interstitial: InterstitialAd
var _loading_rewarded := false
var _loading_interstitial := false
## Loads the caller abandoned whose SDK callbacks may still arrive: a late failure is
## swallowed (it must not clear the flag of the NEW request), a late success is kept.
var _stale_rewarded := 0
var _stale_interstitial := 0
var _sdk_started := false
var _consent_known := false
var _consent_form: ConsentForm
var _privacy_done: Callable = Callable()
var _released := false


## Native singletons the SDK cannot start without. The plugin's GDScript wrappers are null-safe,
## so a missing one makes every call a SILENT no-op (no ad, no error, `initialized` never fires) -
## on iOS that is the plausible shape of "ads never worked" and nothing else would say so.
const REQUIRED_SINGLETONS := ["PoingGodotAdMob"]
const OPTIONAL_SINGLETONS := [
	"PoingGodotAdMobRewardedAd",
	"PoingGodotAdMobInterstitialAd",
	"PoingGodotAdMobUserMessagingPlatform",
	"PoingGodotAdMobConsentInformation",
]


## Names from `names` that `has_singleton` (a Callable(String) -> bool) does not know. Injectable so tests
## can simulate a build whose native plugin did not register.
static func missing_singletons(names: Array, has_singleton: Callable = Callable()) -> PackedStringArray:
	var out := PackedStringArray()
	for n in names:
		var present: bool = has_singleton.call(n) if has_singleton.is_valid() else Engine.has_singleton(n)
		if not present:
			out.append(n)
	return out


func initialize() -> void:
	if not _preflight():
		initialized.emit(false)
		return
	var params := ConsentRequestParameters.new()
	params.tag_for_under_age_of_consent = AdConfig.CHILD_DIRECTED
	UserMessagingPlatform.consent_information.update(params, _on_consent_updated, _on_consent_update_failed)
	var tree := Engine.get_main_loop() as SceneTree
	if tree != null:
		tree.create_timer(AdConfig.CONSENT_TIMEOUT_SECONDS, true, false, true).timeout.connect(_on_consent_timeout)


## False when the native AdMob plugin is absent from this build (ads cannot work; logged loudly).
func _preflight() -> bool:
	var missing := missing_singletons(REQUIRED_SINGLETONS)
	if not missing.is_empty():
		push_error("[Ads] AdMob native plugin missing from this %s build (%s): ads are OFF." % [AdConfig.platform(), ", ".join(missing)])
		return false
	var optional := missing_singletons(OPTIONAL_SINGLETONS)
	if not optional.is_empty():
		push_warning("[Ads] AdMob optional singletons missing: %s" % ", ".join(optional))
	print("[Ads] AdMob plugin present on %s (child-directed=%s, test ids=%s)" % [AdConfig.platform(), str(AdConfig.CHILD_DIRECTED), str(AdConfig.USE_TEST_IDS)])
	return true


## "domain/code: message" - the SDK code is what tells "no fill" from "bad unit id" from "network".
static func describe_error(domain: String, code: int, message: String) -> String:
	return "%s/%d: %s" % [domain, code, message]


func _on_consent_updated() -> void:
	_consent_known = true
	print("[Ads] consent info updated: status=%d form_available=%s" % [UserMessagingPlatform.consent_information.get_consent_status(), str(UserMessagingPlatform.consent_information.get_is_consent_form_available())])
	if UserMessagingPlatform.consent_information.get_is_consent_form_available():
		UserMessagingPlatform.load_consent_form(_on_form_loaded, _on_form_failed)
	else:
		_init_sdk()


func _on_consent_update_failed(error: FormError) -> void:
	print("[Ads] consent info update FAILED: ", error.message if error != null else "(no error)")
	_init_sdk() # _init_sdk() still refuses when consent is known to be REQUIRED


func _on_consent_timeout() -> void:
	if not _consent_known:
		print("[Ads] consent callback never arrived (%ds): starting the SDK anyway" % int(AdConfig.CONSENT_TIMEOUT_SECONDS))
		_init_sdk()


func _on_form_loaded(form: ConsentForm) -> void:
	_consent_form = form
	if UserMessagingPlatform.consent_information.get_consent_status() == ConsentInformation.ConsentStatus.REQUIRED:
		form.show(_on_form_dismissed)
	else:
		_init_sdk()


func _on_form_failed(_error: FormError) -> void:
	_init_sdk()


func _on_form_dismissed(_error: FormError) -> void:
	_consent_form = null
	_init_sdk()


func _init_sdk() -> void:
	if _sdk_started or _released:
		return
	if UserMessagingPlatform.consent_information.get_consent_status() == ConsentInformation.ConsentStatus.REQUIRED:
		push_warning("[Ads] consent status is REQUIRED and unanswered: SDK NOT started, ads are OFF this session")
		initialized.emit(false) # consent still required (form dismissed unanswered): no ads
		return
	_sdk_started = true
	var config := RequestConfiguration.new()
	if AdConfig.CHILD_DIRECTED:
		config.tag_for_child_directed_treatment = RequestConfiguration.TagForChildDirectedTreatment.TRUE
		config.tag_for_under_age_of_consent = RequestConfiguration.TagForUnderAgeOfConsent.TRUE
		config.max_ad_content_rating = RequestConfiguration.MAX_AD_CONTENT_RATING_G
	for id in AdConfig.test_device_ids():
		config.test_device_ids.append(id)
	MobileAds.set_request_configuration(config)
	print("[Ads] AdMob test devices configured: %d" % config.test_device_ids.size())
	var listener := OnInitializationCompleteListener.new()
	listener.on_initialization_complete = _on_initialization_complete
	MobileAds.initialize(listener)


func _on_initialization_complete(status: InitializationStatus) -> void:
	if status != null:
		print("[Ads] AdMob initialisation complete: adapters=", status.adapter_status_map.keys())
	initialized.emit(true)


# --- Rewarded ---------------------------------------------------------------------------

func load_rewarded() -> void:
	if _loading_rewarded or _rewarded != null or _released:
		return
	_loading_rewarded = true
	var cb := RewardedAdLoadCallback.new()
	cb.on_ad_loaded = _on_rewarded_loaded
	cb.on_ad_failed_to_load = _on_rewarded_failed_to_load
	RewardedAdLoader.new().load(AdConfig.unit_id("rewarded"), AdRequest.new(), cb)


func _on_rewarded_loaded(ad: RewardedAd) -> void:
	_stale_rewarded = maxi(_stale_rewarded - 1, 0) if not _loading_rewarded else _stale_rewarded
	_loading_rewarded = false
	if _rewarded != null or _released:
		ad.destroy() # duplicate/late success: keep the ad we already hold
		return
	_rewarded = ad
	var fs := FullScreenContentCallback.new()
	fs.on_ad_showed_full_screen_content = _on_rewarded_showed
	fs.on_ad_dismissed_full_screen_content = _on_rewarded_dismissed
	fs.on_ad_failed_to_show_full_screen_content = _on_rewarded_failed_to_show
	ad.full_screen_content_callback = fs
	rewarded_loaded.emit()


func _on_rewarded_failed_to_load(e: LoadAdError) -> void:
	if _stale_rewarded > 0:
		_stale_rewarded -= 1
		print("[Ads] stale rewarded load failure ignored: ", e.message)
		return
	_loading_rewarded = false
	rewarded_load_failed.emit(describe_error(e.domain, e.code, e.message))


func _on_rewarded_showed() -> void:
	rewarded_opened.emit()


func _on_rewarded_dismissed() -> void:
	_destroy_rewarded()
	rewarded_closed.emit()


func _on_rewarded_failed_to_show(e: AdError) -> void:
	_destroy_rewarded()
	rewarded_show_failed.emit(e.message)


func _on_user_earned_reward(_item: RewardedItem) -> void:
	reward_earned.emit()


func has_rewarded() -> bool:
	return _rewarded != null


func show_rewarded() -> bool:
	if _rewarded == null:
		return false
	var listener := OnUserEarnedRewardListener.new()
	listener.on_user_earned_reward = _on_user_earned_reward
	_rewarded.show(listener)
	return true


func _destroy_rewarded() -> void:
	if _rewarded:
		_rewarded.destroy()
		_rewarded = null


# --- Interstitial -----------------------------------------------------------------------

func load_interstitial() -> void:
	if _loading_interstitial or _interstitial != null or _released:
		return
	_loading_interstitial = true
	var cb := InterstitialAdLoadCallback.new()
	cb.on_ad_loaded = _on_interstitial_loaded
	cb.on_ad_failed_to_load = _on_interstitial_failed_to_load
	InterstitialAdLoader.new().load(AdConfig.unit_id("interstitial"), AdRequest.new(), cb)


func _on_interstitial_loaded(ad: InterstitialAd) -> void:
	_stale_interstitial = maxi(_stale_interstitial - 1, 0) if not _loading_interstitial else _stale_interstitial
	_loading_interstitial = false
	if _interstitial != null or _released:
		ad.destroy()
		return
	_interstitial = ad
	var fs := FullScreenContentCallback.new()
	fs.on_ad_showed_full_screen_content = _on_interstitial_showed
	fs.on_ad_dismissed_full_screen_content = _on_interstitial_dismissed
	fs.on_ad_failed_to_show_full_screen_content = _on_interstitial_failed_to_show
	ad.full_screen_content_callback = fs
	interstitial_loaded.emit()


func _on_interstitial_failed_to_load(e: LoadAdError) -> void:
	if _stale_interstitial > 0:
		_stale_interstitial -= 1
		print("[Ads] stale interstitial load failure ignored: ", e.message)
		return
	_loading_interstitial = false
	interstitial_load_failed.emit(describe_error(e.domain, e.code, e.message))


func _on_interstitial_showed() -> void:
	interstitial_opened.emit()


func _on_interstitial_dismissed() -> void:
	_destroy_interstitial()
	interstitial_closed.emit()


func _on_interstitial_failed_to_show(e: AdError) -> void:
	_destroy_interstitial()
	interstitial_show_failed.emit(e.message)


func has_interstitial() -> bool:
	return _interstitial != null


func show_interstitial() -> bool:
	if _interstitial == null:
		return false
	_interstitial.show()
	return true


func _destroy_interstitial() -> void:
	if _interstitial:
		_interstitial.destroy()
		_interstitial = null


## Drops a loaded interstitial (the player bought No Forced Ads).
func discard_interstitial() -> void:
	_destroy_interstitial()


func abandon_load(kind: String) -> void:
	if kind == "rewarded" and _loading_rewarded:
		_loading_rewarded = false
		_stale_rewarded = mini(_stale_rewarded + 1, 3)
	elif kind == "interstitial" and _loading_interstitial:
		_loading_interstitial = false
		_stale_interstitial = mini(_stale_interstitial + 1, 3)


# --- Privacy options (UMP) ----------------------------------------------------------------

## Only meaningful once UMP has answered; with child-directed tagging it is normally
## NOT_REQUIRED, so the Settings button stays hidden.
func privacy_options_required() -> bool:
	if not _consent_known:
		return false
	return UserMessagingPlatform.consent_information.get_privacy_options_requirement_status() == ConsentInformation.PrivacyOptionsRequirementStatus.REQUIRED


func show_privacy_options(on_done: Callable) -> void:
	_privacy_done = on_done
	UserMessagingPlatform.show_privacy_options_form(_on_privacy_options_dismissed)


func _on_privacy_options_dismissed(_error: FormError) -> void:
	# The new choice applies to the next request: drop ads loaded under the old one.
	_destroy_rewarded()
	_destroy_interstitial()
	var cb := _privacy_done
	_privacy_done = Callable()
	if cb.is_valid():
		cb.call()


# --- Teardown -----------------------------------------------------------------------------

func release() -> void:
	if _released:
		return
	_released = true
	_destroy_rewarded()
	_destroy_interstitial()
	_consent_form = null
	_privacy_done = Callable()
	for plugin in [MobileAds._plugin, UserMessagingPlatform._plugin, ConsentInformation._plugin, InterstitialAd._plugin, RewardedAd._plugin]:
		_disconnect_all(plugin)
	MobileAds._current_on_initialization_complete_listener = null
	MobileAds._current_on_ad_inspector_closed_listener = null
	UserMessagingPlatform.active_consent_form = null
	UserMessagingPlatform._on_consent_form_load_success_listener_callback = null
	UserMessagingPlatform._on_consent_form_load_failure_listener_callback = null
	UserMessagingPlatform._on_privacy_options_form_dismissed_callback = null
	var information := UserMessagingPlatform.consent_information
	if information != null:
		information._on_consent_info_updated_success_callback = null
		information._on_consent_info_updated_failure_callback = null


## Only the plugin's own signals: the ones every Node carries hold engine wiring, not ours.
static func _disconnect_all(plugin: Object) -> void:
	if plugin == null:
		return
	for sig in plugin.get_signal_list():
		if ClassDB.class_has_signal("Node", sig.name):
			continue
		for connection in plugin.get_signal_connection_list(sig.name):
			plugin.disconnect(sig.name, connection.callable)
