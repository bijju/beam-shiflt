extends TestCase

var _snap: Dictionary
var _online: bool


func before_each() -> void:
	_snap = SaveManager.to_dict().duplicate(true)
	_online = InternetManager.is_online
	InternetManager.is_online = true


func after_each() -> void:
	SaveManager._apply_data(_snap.duplicate(true))
	InternetManager.is_online = _online


func _manager() -> Node:
	var am: Node = load("res://scripts/managers/ad_manager.gd").new()
	runner.add_child(am)
	var fake := AdBackendFake.new()
	am.use_backend(fake)
	return am


func test_ad_config() -> void:
	ok(AdConfig.platform() in ["", "android", "ios"])
	eq(AdConfig.unit_id("rewarded", ""), "")
	ok(AdConfig.unit_id("rewarded", "android") != "" or not AdConfig.USE_TEST_IDS)
	ok(AdConfig.unit_id("bogus", "android") == "")
	AdConfig.config_problem("android")
	AdConfig.ads_active("android")
	AdConfig.production_ids()
	AdConfig.test_device_ids()
	ok(AdConfig.TEST_IDS.has("ios"))


func test_base_backend_defaults() -> void:
	var b := AdBackend.new()
	var got := []
	b.initialized.connect(func(v: bool) -> void: got.append(v))
	b.rewarded_load_failed.connect(func(_m: String) -> void: got.append("rl"))
	b.interstitial_load_failed.connect(func(_m: String) -> void: got.append("il"))
	b.initialize()
	b.load_rewarded()
	b.load_interstitial()
	eq(got, [false, "rl", "il"])
	ok(not b.has_rewarded())
	ok(not b.show_rewarded())
	ok(not b.has_interstitial())
	ok(not b.show_interstitial())
	ok(not b.privacy_options_required())
	b.show_privacy_options(Callable())
	b.discard_interstitial()
	b.release()


func test_fake_backend() -> void:
	var f := AdBackendFake.new()
	f.initialize()
	f.load_rewarded()
	f.load_rewarded()
	ok(f.has_rewarded())
	for mode in ["reward", "close_no_reward", "fail"]:
		f.show_mode = mode
		f.load_rewarded()
		ok(f.show_rewarded())
	ok(not f.show_rewarded())
	f.load_interstitial()
	f.load_interstitial()
	ok(f.has_interstitial())
	f.discard_interstitial()
	ok(not f.has_interstitial())
	ok(not f.show_interstitial())
	f.load_interstitial()
	f.show_mode = "fail"
	ok(f.show_interstitial())
	f.show_mode = "reward"
	f.load_interstitial()
	ok(f.show_interstitial())
	f.load_ok = false
	f.load_rewarded()
	f.load_interstitial()
	await frames(2)


func test_rewarded_flow_success() -> void:
	var am := _manager()
	ok(am.is_supported())
	ok(am.hint_requires_ad())
	var res := []
	eq(am.show_rewarded_hint(func(g: bool) -> void: res.append(g)), "not_ready")
	am.initialize_ads()
	await frames(3)
	ok(am.is_rewarded_ready())
	eq(am.show_rewarded_hint(func(g: bool) -> void: res.append(g)), "started")
	ok(am.is_showing())
	eq(am.show_rewarded_hint(Callable()), "busy")
	await frames(3)
	eq(res, [true])
	ok(not am.is_showing())
	am.queue_free()


func test_rewarded_flow_no_reward_and_fail() -> void:
	var am := _manager()
	var fake: AdBackendFake = am._backend
	am.initialize_ads()
	await frames(3)
	fake.show_mode = "close_no_reward"
	var res := []
	am.show_rewarded_hint(func(g: bool) -> void: res.append(g))
	await frames(3)
	eq(res, [false])
	await frames(2)
	fake.show_mode = "fail"
	am.show_rewarded_hint(func(g: bool) -> void: res.append(g))
	await frames(3)
	eq(res, [false, false])
	# stray reward callbacks are ignored
	am._on_reward_earned()
	am._on_rewarded_opened()
	fake.load_ok = false
	am._rewarded_ready = false
	am.load_rewarded()
	await frames(2)
	am.queue_free()


func test_offline_load_is_skipped() -> void:
	var am := _manager()
	am.initialize_ads()
	await frames(2)
	InternetManager.is_online = false
	am._rewarded_ready = false
	am._interstitial_ready = false
	am.load_rewarded()
	am.load_interstitial()
	am.queue_free()


func test_interstitial_rules() -> void:
	var am := _manager()
	var t := [1000]
	am.time_source = func() -> int: return t[0]
	am.initialize_ads()
	await frames(3)
	SaveManager.ad_completions_since_interstitial = 0
	SaveManager.ad_last_interstitial_unix = 0
	SaveManager.ad_last_counted_level = 0
	eq(am.register_completion(5), 1)
	eq(am.register_completion(5), 1, "same level never double counts")
	ok(not am.is_interstitial_due())
	ok(not am.maybe_show_interstitial_after_completion(false, Callable()))
	am.register_completion(6)
	am.register_completion(7)
	am.register_completion(8)
	ok(am.is_interstitial_due())
	ok(not am.maybe_show_interstitial_after_completion(true, Callable()), "suppressed")
	var done := []
	ok(am.maybe_show_interstitial_after_completion(false, func() -> void: done.append(1)))
	ok(am.maybe_show_interstitial_after_completion(false, Callable()), "swallowed while showing")
	await frames(3)
	eq(done, [1])
	eq(SaveManager.ad_completions_since_interstitial, 0)
	for i in range(10, 14):
		am.register_completion(i)
	ok(not am.is_interstitial_due(), "cooldown")
	t[0] += 500
	ok(am.is_interstitial_due())
	# not ready -> never blocks
	am._interstitial_ready = false
	ok(not am.maybe_show_interstitial_after_completion(false, Callable()))
	# show failure path
	await frames(2)
	var fake: AdBackendFake = am._backend
	fake.show_mode = "fail"
	fake.load_interstitial()
	am._interstitial_ready = true
	am.maybe_show_interstitial_after_completion(false, func() -> void: done.append(2))
	await frames(3)
	ok(done.has(2))
	# entitlement removes interstitials
	SaveManager.set_entitlement(StoreConfig.NO_FORCED_ADS, true)
	ok(am.forced_ads_removed())
	ok(not am.maybe_show_interstitial_after_completion(false, Callable()))
	am.load_interstitial()
	am.on_forced_ads_removed()
	ok(not am.show_interstitial(Callable()))
	am.queue_free()


func test_privacy_and_retry() -> void:
	var am := _manager()
	ok(not am.is_privacy_options_required())
	am.show_privacy_options()
	am.show_privacy_options(func() -> void: pass)
	am._on_rewarded_load_failed("x")
	am._on_rewarded_load_failed("x")
	am._on_interstitial_load_failed("x")
	am._on_interstitial_show_failed("x")
	am._on_rewarded_show_failed("x")
	am._on_initialized(false)
	ok(not am.is_rewarded_ready())
	ok(not am.is_interstitial_ready())
	am.queue_free()
	var bare: Node = load("res://scripts/managers/ad_manager.gd").new()
	ok(not bare.is_supported())
	ok(not bare.is_privacy_options_required())
	bare.show_privacy_options()
	bare.initialize_ads()
	bare.on_forced_ads_removed()
	bare.free()


func _due_manager() -> Node:
	var am := _manager()
	am.time_source = func() -> int: return 100000
	am.initialize_ads()
	await frames(3)
	SaveManager.ad_completions_since_interstitial = 0
	SaveManager.ad_last_interstitial_unix = 0
	SaveManager.ad_last_counted_level = 0
	for i in range(1, 5):
		am.register_completion(i)
	return am


func test_fourth_completion_next_level_shows_and_resets() -> void:
	var am := await _due_manager()
	eq(SaveManager.ad_completions_since_interstitial, 4)
	eq(am.interstitial_skip_reason(false), "")
	var done := []
	ok(am.maybe_show_interstitial_after_completion(false, func() -> void: done.append(1)))
	await frames(3)
	eq(done, [1])
	eq(SaveManager.ad_completions_since_interstitial, 0)
	eq(SaveManager.ad_last_interstitial_unix, 100000)
	am.queue_free()


func test_third_completion_does_not_show() -> void:
	var am := _manager()
	am.initialize_ads()
	await frames(3)
	SaveManager.ad_completions_since_interstitial = 0
	SaveManager.ad_last_counted_level = 0
	for i in range(1, 4):
		am.register_completion(i)
	ok(am.interstitial_skip_reason(false).begins_with("completions 3/4"))
	am.queue_free()


func test_failed_display_keeps_counter() -> void:
	var am := await _due_manager()
	(am._backend as AdBackendFake).show_mode = "fail"
	var done := []
	am.maybe_show_interstitial_after_completion(false, func() -> void: done.append(1))
	await frames(3)
	eq(done, [1], "Next still proceeds")
	eq(SaveManager.ad_completions_since_interstitial, 4, "counter NOT reset")
	eq(SaveManager.ad_last_interstitial_unix, 0, "cooldown NOT started")
	am.queue_free()


func test_no_fill_then_ad_loads_and_shows_next_time() -> void:
	var am := _manager()
	(am._backend as AdBackendFake).load_ok = false
	am.initialize_ads()
	await frames(3)
	am.time_source = func() -> int: return 100000
	SaveManager.ad_completions_since_interstitial = 4
	SaveManager.ad_last_interstitial_unix = 0
	ok(not am.maybe_show_interstitial_after_completion(false, Callable()), "no fill never blocks")
	eq(SaveManager.ad_completions_since_interstitial, 4)
	await frames(2) # the failed request must answer before a new one is allowed
	(am._backend as AdBackendFake).load_ok = true
	am.load_interstitial()
	await frames(2)
	ok(am.maybe_show_interstitial_after_completion(false, Callable()))
	await frames(3)
	eq(SaveManager.ad_completions_since_interstitial, 0)
	am.queue_free()


func test_offline_start_reloads_on_reconnect() -> void:
	var am := _manager()
	InternetManager.is_online = false
	am.initialize_ads()
	await frames(3)
	ok(not am.is_interstitial_ready(), "offline: nothing loaded")
	InternetManager.is_online = true
	InternetManager.internet_restored.emit()
	await frames(3)
	ok(am.is_interstitial_ready(), "reconnect loads it")
	ok(am.is_rewarded_ready())
	am.queue_free()


func test_offline_at_show_time_skips_without_reset() -> void:
	var am := await _due_manager()
	am._interstitial_ready = false
	(am._backend as AdBackendFake).discard_interstitial()
	InternetManager.is_online = false
	ok(am.interstitial_skip_reason(false).contains("online=false"))
	ok(not am.maybe_show_interstitial_after_completion(false, Callable()))
	eq(SaveManager.ad_completions_since_interstitial, 4)
	am.queue_free()


func test_counter_persists_across_restart() -> void:
	var am := _manager()
	SaveManager.ad_completions_since_interstitial = 0
	SaveManager.ad_last_counted_level = 0
	am.register_completion(10)
	am.register_completion(11)
	var saved: Dictionary = SaveManager.to_dict().duplicate(true)
	SaveManager.ad_completions_since_interstitial = 0
	SaveManager._apply_data(saved)
	eq(SaveManager.ad_completions_since_interstitial, 2)
	eq(SaveManager.ad_last_counted_level, 11)
	am.queue_free()


func test_rewarded_and_entitlement_suppress_with_reasons() -> void:
	var am := await _due_manager()
	ok(am.interstitial_skip_reason(true).contains("rewarded"))
	SaveManager.set_entitlement(StoreConfig.NO_FORCED_ADS, true)
	ok(am.interstitial_skip_reason(false).contains("No Forced Ads"))
	eq(SaveManager.ad_completions_since_interstitial, 4)
	am.queue_free()


# --- Load watchdog / duplicate / stale / connectivity (final ad reliability pass) -------------

func test_hung_load_times_out_and_retries() -> void:
	var am := _manager()
	var fake: AdBackendFake = am._backend
	am.load_timeout = 0.1
	fake.hang_loads = true
	am.initialize_ads()
	await frames(3)
	ok(am._loading["rewarded"] and am._loading["interstitial"], "both loads in flight")
	eq(fake.load_requests, 2)
	am.load_rewarded()
	am.load_interstitial()
	am.load_rewarded()
	eq(fake.load_requests, 2, "no duplicate concurrent requests")
	await runner.get_tree().create_timer(0.3).timeout
	ok(not am._loading["rewarded"] and not am._loading["interstitial"], "watchdog cleared the hang")
	ok(fake.abandoned.has("rewarded") and fake.abandoned.has("interstitial"))
	ok(am._retry_pending["rewarded"] and am._retry_pending["interstitial"], "retry scheduled")
	# a hung load can be re-requested (the retry timer would do exactly this)
	fake.hang_loads = false
	am.load_rewarded()
	am.load_interstitial()
	await frames(3)
	ok(am.is_rewarded_ready() and am.is_interstitial_ready(), "recovered after timeout")
	am.queue_free()


func test_answered_load_cancels_watchdog() -> void:
	var am := _manager()
	am.load_timeout = 0.1
	am.initialize_ads()
	await frames(3)
	ok(am.is_rewarded_ready())
	await runner.get_tree().create_timer(0.3).timeout
	ok(am.is_rewarded_ready() and am.is_interstitial_ready(), "late watchdog is a no-op")
	ok((am._backend as AdBackendFake).abandoned.is_empty())
	am.queue_free()


func test_stale_watchdog_of_older_load_ignored() -> void:
	var am := _manager()
	var fake: AdBackendFake = am._backend
	fake.hang_loads = true
	am.initialize_ads()
	await frames(3)
	var old_token: int = am._load_token["rewarded"]
	am._abandon_load("rewarded", "test")
	fake.hang_loads = true
	am.load_rewarded()
	ok(am._loading["rewarded"])
	am._on_load_timeout("rewarded", old_token)
	ok(am._loading["rewarded"], "old token must not abandon the newer request")
	am.queue_free()


func test_no_fill_backs_off_then_recovers() -> void:
	var am := _manager()
	var fake: AdBackendFake = am._backend
	fake.load_ok = false
	am.initialize_ads()
	await frames(3)
	ok(not am._loading["rewarded"], "failure ends the load")
	eq(am._rewarded_retry, AdConfig.RETRY_SECONDS)
	ok(not am.is_rewarded_ready())
	var res := []
	eq(am.show_rewarded_hint(func(g: bool) -> void: res.append(g)), "not_ready")
	await frames(2)
	fake.load_ok = true
	am.load_rewarded()
	await frames(3)
	ok(am.is_rewarded_ready())
	eq(am.show_rewarded_hint(func(g: bool) -> void: res.append(g)), "started")
	await frames(3)
	eq(res, [true])
	am.queue_free()


func test_offline_online_transition_restarts_hung_load() -> void:
	var am := _manager()
	var fake: AdBackendFake = am._backend
	fake.hang_loads = true
	am.load_timeout = 0.1
	am.initialize_ads()
	await frames(3)
	eq(fake.load_requests, 2)
	InternetManager.is_online = false
	await runner.get_tree().create_timer(0.3).timeout
	ok(not am._loading["rewarded"], "hung load abandoned while offline")
	eq(fake.load_requests, 2, "offline: no new request")
	fake.hang_loads = false
	InternetManager.is_online = true
	InternetManager.internet_restored.emit()
	await frames(3)
	ok(am.is_rewarded_ready() and am.is_interstitial_ready(), "reconnect reloads")
	# reconnect while a load is hung: abandoned and restarted, not stacked
	fake.discard_interstitial()
	am._interstitial_ready = false
	fake.hang_loads = true
	am.load_interstitial()
	var before := fake.load_requests
	InternetManager.internet_restored.emit()
	eq(fake.load_requests, before + 1, "restart, exactly one new request")
	eq(fake.abandoned.back(), "interstitial")
	am.queue_free()


func test_no_forced_ads_during_inflight_load_discards() -> void:
	var am := _manager()
	var fake: AdBackendFake = am._backend
	am.initialize_ads()
	await frames(3)
	SaveManager.set_entitlement(StoreConfig.NO_FORCED_ADS, true)
	am._interstitial_ready = false
	am._on_interstitial_loaded()
	ok(not am._interstitial_ready)
	ok(not fake.has_interstitial())


func test_sdk_init_failure_clears_loads() -> void:
	var am := _manager()
	am._loading["rewarded"] = true
	am._on_initialized(false)
	ok(not am._loading["rewarded"])
	am.queue_free()


func test_rules_unchanged_after_timeouts() -> void:
	var am := await _due_manager()
	am.load_timeout = 0.05
	(am._backend as AdBackendFake).hang_loads = true
	am._abandon_load("interstitial", "test")
	eq(SaveManager.ad_completions_since_interstitial, 4, "counter untouched by a load hang")
	eq(AdConfig.INTERSTITIAL_EVERY_COMPLETIONS, 4)
	eq(AdConfig.INTERSTITIAL_MIN_SECONDS, 120)
	am.queue_free()


func test_ios_ad_config_is_complete_and_never_borrows_android_ids() -> void:
	var ios: Dictionary = AdConfig.TEST_IDS["ios"]
	var android: Dictionary = AdConfig.TEST_IDS["android"]
	for kind in ["app", "rewarded", "interstitial"]:
		ok(str(ios[kind]).begins_with("ca-app-pub-"), "ios %s id looks like an AdMob id" % kind)
		ne(ios[kind], android[kind], "ios %s differs from android" % kind)
	ok(str(ios["app"]).contains("~"), "app id uses ~")
	ok(str(ios["rewarded"]).contains("/") and str(ios["interstitial"]).contains("/"), "unit ids use /")
	eq(AdConfig.unit_id("rewarded", "ios") == ios["rewarded"], AdConfig.USE_TEST_IDS)
	# A production build with no/partial iOS ids must switch ads OFF, never request with sample or empty units.
	if AdConfig.USE_TEST_IDS:
		return
	var saved := AdConfig._production_ids_cache
	AdConfig._production_ids_cache = {}
	ok(not AdConfig.ads_active("ios"), "no ids -> ads off")
	AdConfig._production_ids_cache = {"android": {"app": "a~1", "rewarded": "a/1", "interstitial": "a/2"}}
	ok(not AdConfig.ads_active("ios"), "android-only ids must not enable ios ads")
	ok(AdConfig.config_problem("ios").contains("ios/"))
	AdConfig._production_ids_cache = {"ios": {"app": "ca-app-pub-1~2", "rewarded": "ca-app-pub-1/3", "interstitial": ""}}
	ok(not AdConfig.ads_active("ios"), "partial ids -> ads off")
	AdConfig._production_ids_cache = {"ios": {"app": "ca-app-pub-1~2", "rewarded": "ca-app-pub-1/3", "interstitial": "ca-app-pub-1/4"}}
	ok(AdConfig.ads_active("ios"))
	eq(AdConfig.unit_id("interstitial", "ios"), "ca-app-pub-1/4")
	AdConfig._production_ids_cache = saved


func test_ios_backend_rules_match_android_through_the_shared_manager() -> void:
	# Same AdManager/AdBackend contract on both platforms: only the id table and the native plugin differ.
	var am := _manager()
	var fake: AdBackendFake = am._backend
	am.initialize_ads()
	await frames(1)
	ok(am.is_rewarded_ready())
	# reward is granted ONLY from the SDK callback
	var got := []
	eq(am.show_rewarded_hint(func(g: bool) -> void: got.append(g)), "started")
	eq(got, [])
	fake.rewarded_closed.emit() # dismissed without reward
	eq(got, [false])
	# completion counter / cooldown / NEXT-only trigger are platform independent
	SaveManager.ad_completions_since_interstitial = 3
	SaveManager.ad_last_interstitial_unix = 0
	eq(am.interstitial_skip_reason(false) != "", true, "3 of 4 completions: no interstitial")
	am.queue_free()


func test_init_watchdog_flags_a_stalled_sdk_without_blocking_anything() -> void:
	var am := _manager()
	am.init_watchdog = 0.1
	(am._backend as AdBackendFake).hang_init = true
	am.initialize_ads()
	await runner.get_tree().create_timer(0.3).timeout
	ok(am.init_stalled, "no answer within the watchdog is recorded")
	ok(not am.is_rewarded_ready())
	eq(am.show_rewarded_hint(func(_g: bool) -> void: pass), "not_ready")
	# a late answer clears it and ads start normally (delayed callback)
	am._backend.initialized.emit(true)
	await frames(2)
	ok(not am.init_stalled)
	ok(am.is_rewarded_ready())
	am.queue_free()


func test_init_watchdog_stays_quiet_when_sdk_answers() -> void:
	var am := _manager()
	am.init_watchdog = 0.1
	am.initialize_ads()
	await runner.get_tree().create_timer(0.3).timeout
	ok(not am.init_stalled)
	am.queue_free()
