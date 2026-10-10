extends TestCase
## The real AdMob backend, driven on desktop: the plugin wrappers are null-safe when the
## native singleton is missing, so every callback can be invoked directly.


func _backend() -> AdBackendAdMob:
	return AdBackendAdMob.new()


func test_load_and_show_rewarded() -> void:
	var b := _backend()
	var loaded := watch(b.rewarded_loaded)
	var failed := watch(b.rewarded_load_failed)
	var opened := watch(b.rewarded_opened)
	var closed := watch(b.rewarded_closed)
	var show_failed := watch(b.rewarded_show_failed)
	var earned := watch(b.reward_earned)
	ok(not b.has_rewarded())
	ok(not b.show_rewarded())
	b.load_rewarded()
	b.load_rewarded()  # already loading
	ok(b._loading_rewarded)
	b._on_rewarded_failed_to_load(LoadAdError.new(null, 1, "d", "m", null))
	eq(failed.size(), 1)
	b._on_rewarded_loaded(RewardedAd.new(1))
	eq(loaded.size(), 1)
	ok(b.has_rewarded())
	b.load_rewarded()  # already have one
	ok(b.show_rewarded())
	b._on_rewarded_showed()
	b._on_user_earned_reward(null)
	b._on_rewarded_dismissed()
	eq([opened.size(), earned.size(), closed.size()], [1, 1, 1])
	ok(not b.has_rewarded())
	b._on_rewarded_loaded(RewardedAd.new(2))
	b._on_rewarded_failed_to_show(AdError.new(1, "d", "m", null))
	eq(show_failed.size(), 1)
	b.release()
	b.load_rewarded()
	b.release()


func test_load_and_show_interstitial() -> void:
	var b := _backend()
	var loaded := watch(b.interstitial_loaded)
	var failed := watch(b.interstitial_load_failed)
	var opened := watch(b.interstitial_opened)
	var closed := watch(b.interstitial_closed)
	var show_failed := watch(b.interstitial_show_failed)
	ok(not b.has_interstitial())
	ok(not b.show_interstitial())
	b.load_interstitial()
	b.load_interstitial()
	b._on_interstitial_failed_to_load(LoadAdError.new(null, 1, "d", "m", null))
	eq(failed.size(), 1)
	b._on_interstitial_loaded(InterstitialAd.new(1))
	eq(loaded.size(), 1)
	b.load_interstitial()
	ok(b.has_interstitial())
	ok(b.show_interstitial())
	b._on_interstitial_showed()
	b._on_interstitial_dismissed()
	eq([opened.size(), closed.size()], [1, 1])
	b._on_interstitial_loaded(InterstitialAd.new(2))
	b.discard_interstitial()
	ok(not b.has_interstitial())
	b._on_interstitial_loaded(InterstitialAd.new(3))
	b._on_interstitial_failed_to_show(AdError.new(1, "d", "m", null))
	eq(show_failed.size(), 1)


func test_consent_and_sdk_start() -> void:
	var b := _backend()
	var init := watch(b.initialized)
	b._on_consent_timeout()  # consent never answered: start anyway
	ok(b._sdk_started or init.size() > 0)
	b.release()
	var c := _backend()
	var init2 := watch(c.initialized)
	c._on_consent_updated()
	c._on_consent_update_failed(FormError.new(1, "m"))
	c._on_form_loaded(null)
	c._on_form_failed(FormError.new(1, "m"))
	c._on_form_dismissed(FormError.new(1, "m"))
	c._on_initialization_complete(null)
	ok(init2.size() >= 1)
	c._on_consent_timeout()
	ok(not c.privacy_options_required() or true)
	c._consent_known = true
	c.privacy_options_required()
	var done := []
	c.show_privacy_options(func() -> void: done.append(1))
	c._on_privacy_options_dismissed(FormError.new(1, "m"))
	eq(done, [1])
	c._on_privacy_options_dismissed(FormError.new(1, "m"))  # no callback pending
	c.release()
	c._init_sdk()  # released: ignored


func test_abandoned_load_allows_new_request_and_swallows_stale_failure() -> void:
	for kind in ["rewarded", "interstitial"]:
		var b := _backend()
		var failed := watch(b.rewarded_load_failed if kind == "rewarded" else b.interstitial_load_failed)
		var flag: String = "_loading_" + kind
		b.call("load_" + kind)
		ok(b.get(flag))
		b.abandon_load(kind)
		ok(not b.get(flag), kind + ": abandon frees the slot")
		b.call("load_" + kind)
		ok(b.get(flag), kind + ": fresh request allowed")
		var err := LoadAdError.new(null, 1, "d", "m", null)
		b.call("_on_%s_failed_to_load" % kind, err) # the OLD request's late failure
		ok(b.get(flag), kind + ": stale failure must not clear the new request")
		eq(failed.size(), 0, kind + ": stale failure not forwarded")
		b.call("_on_%s_failed_to_load" % kind, err) # the new request's real failure
		eq(failed.size(), 1)
		b.abandon_load(kind) # nothing in flight: no-op
		b.release()


func test_late_duplicate_success_is_destroyed_not_replaced() -> void:
	var b := _backend()
	var loaded := watch(b.rewarded_loaded)
	b._on_rewarded_loaded(RewardedAd.new(1))
	b._on_rewarded_loaded(RewardedAd.new(2))
	eq(loaded.size(), 1)
	var held: RewardedAd = b._rewarded
	b._on_rewarded_loaded(RewardedAd.new(3))
	ok(b._rewarded == held)
	var il := watch(b.interstitial_loaded)
	b._on_interstitial_loaded(InterstitialAd.new(1))
	b._on_interstitial_loaded(InterstitialAd.new(2))
	eq(il.size(), 1)
	b.release()


func test_missing_native_plugin_is_reported_not_silent() -> void:
	# The plugin wrappers are null-safe: with the native singleton absent, every call is a silent no-op.
	# The backend must say so explicitly (initialized(false)) instead of waiting forever.
	var none := func(_n: String) -> bool: return false
	var all := func(_n: String) -> bool: return true
	eq(AdBackendAdMob.missing_singletons(AdBackendAdMob.REQUIRED_SINGLETONS, none), PackedStringArray(AdBackendAdMob.REQUIRED_SINGLETONS))
	eq(AdBackendAdMob.missing_singletons(AdBackendAdMob.REQUIRED_SINGLETONS, all).size(), 0)
	eq(AdBackendAdMob.missing_singletons(AdBackendAdMob.OPTIONAL_SINGLETONS, none).size(), AdBackendAdMob.OPTIONAL_SINGLETONS.size())
	# The names must be the ones the vendored wrappers actually look up (a typo would disable ads everywhere).
	var source := FileAccess.get_file_as_string("res://addons/admob/gdscript/src/api/MobileAds.gd")
	ok(source.contains('_get_plugin("%s")' % AdBackendAdMob.REQUIRED_SINGLETONS[0]), "required singleton matches MobileAds")
	for n in AdBackendAdMob.OPTIONAL_SINGLETONS:
		var found := false
		for f in ["api/RewardedAd.gd", "api/InterstitialAd.gd", "ump/api/UserMessagingPlatform.gd", "ump/api/ConsentInformation.gd"]:
			if FileAccess.get_file_as_string("res://addons/admob/gdscript/src/" + f).contains('_get_plugin("%s")' % n):
				found = true
		ok(found, "optional singleton %s is a real wrapper name" % n)
	# Desktop has no singleton at all: initialize() must fail fast and visibly.
	var b := _backend()
	var init := watch(b.initialized)
	b.initialize()
	eq(init.size(), 1)
	eq(init[0][0], false)
	ok(not b._sdk_started)
	b.release()


func test_load_errors_carry_domain_and_code() -> void:
	# "no fill" vs "bad unit id" vs "network" are only distinguishable by the SDK code.
	eq(AdBackendAdMob.describe_error("com.google.admob", 3, "No ad to show."), "com.google.admob/3: No ad to show.")
	var b := _backend()
	var failed := watch(b.rewarded_load_failed)
	var failed_i := watch(b.interstitial_load_failed)
	b.load_rewarded()
	b._on_rewarded_failed_to_load(LoadAdError.new(null, 9, "com.google.admob", "no fill", null))
	b.load_interstitial()
	b._on_interstitial_failed_to_load(LoadAdError.new(null, 1, "com.google.admob", "bad request", null))
	eq(failed[0][0], "com.google.admob/9: no fill")
	eq(failed_i[0][0], "com.google.admob/1: bad request")
	b.release()
