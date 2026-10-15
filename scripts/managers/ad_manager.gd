extends Node
## AdManager - the single game-facing advertising service (5th autoload; earns rule 6
## because ad state - preloaded ads, cooldown, the completion counter, consent - must
## outlive every scene). Full design: ADS_MONETIZATION.md.
##
## Game/HintManager -> AdManager -> AdBackend (AdMob on Android/iOS, fake in tests).
## Gameplay code never calls an SDK. Ads are OPTIONAL services: every failure path
## degrades to "no ad" and never blocks a hint request, a level completion, Next
## Level, saves, generation or audio.
##
## Rewarded hint: the hint is granted ONLY from the reward callback (`reward_earned`).
## Opening, loading, dismissing or failing an ad never grants. No free fallback on
## failure (QA decision): the request simply stays unavailable and a reload is started.
##
## Interstitial: every AdConfig.INTERSTITIAL_EVERY_COMPLETIONS legitimate procedural
## completions AND >= AdConfig.INTERSTITIAL_MIN_SECONDS since the last one, shown only at
## the natural transition (Level Complete -> Next Level). The counter resets ONLY when an
## interstitial is actually shown; not-ready never blocks progression.

signal rewarded_loaded
signal rewarded_failed(message: String)
signal rewarded_opened
signal rewarded_closed
signal reward_earned
signal interstitial_loaded
signal interstitial_failed(message: String)
signal interstitial_opened
signal interstitial_closed

enum State { IDLE, SHOWING_REWARDED, SHOWING_INTERSTITIAL }

var state: State = State.IDLE
## Injectable clock (unix seconds) - tests replace it; production never does.
var time_source: Callable = Callable()

var _backend: AdBackend
var _sdk_ready := false
var _rewarded_ready := false
var _interstitial_ready := false
var _rewarded_retry := 0.0
var _interstitial_retry := 0.0
var _retry_pending := {"rewarded": false, "interstitial": false}
## One in-flight load per kind. The token invalidates a watchdog/late event of an older load.
var _loading := {"rewarded": false, "interstitial": false}
var _load_token := {"rewarded": 0, "interstitial": 0}
## Injectable (tests shorten it).
var load_timeout := AdConfig.LOAD_TIMEOUT_SECONDS
var _hint_callback: Callable = Callable()
var _reward_granted := false
var _interstitial_done: Callable = Callable()
var _muted_before := false
## Diagnostics: the SDK never answered initialize() within AdConfig.INIT_WATCHDOG_SECONDS.
var init_stalled := false
var _init_answered := false
## Injectable (tests shorten it).
var init_watchdog := AdConfig.INIT_WATCHDOG_SECONDS


func _ready() -> void:
	var problem := AdConfig.config_problem()
	if problem != "":
		push_warning("AdManager: " + problem)
	if AdConfig.desktop_simulation_active():
		use_backend(AdBackendDesktopSim.new()) # dev parity with mobile; no SDK, no network, no real ids
		initialize_ads()
		return
	if not AdConfig.ads_active():
		return
	if AdConfig.platform() == "":
		return # ads switched off on desktop: hints stay free
	_log("starting on %s: test ids=%s, rewarded unit set=%s, interstitial unit set=%s" % [
		AdConfig.platform(), str(AdConfig.USE_TEST_IDS),
		str(AdConfig.unit_id("rewarded") != ""), str(AdConfig.unit_id("interstitial") != "")])
	use_backend(AdBackendAdMob.new())
	initialize_ads()


func _exit_tree() -> void:
	if _backend != null:
		_backend.release()


## Selects the platform bridge (tests inject a fake).
func use_backend(backend: AdBackend) -> void:
	_backend = backend
	if not InternetManager.internet_restored.is_connected(_on_internet_restored):
		InternetManager.internet_restored.connect(_on_internet_restored)
	_backend.initialized.connect(_on_initialized)
	_backend.rewarded_loaded.connect(_on_rewarded_loaded)
	_backend.rewarded_load_failed.connect(_on_rewarded_load_failed)
	_backend.rewarded_opened.connect(_on_rewarded_opened)
	_backend.reward_earned.connect(_on_reward_earned)
	_backend.rewarded_closed.connect(_on_rewarded_closed)
	_backend.rewarded_show_failed.connect(_on_rewarded_show_failed)
	_backend.interstitial_loaded.connect(_on_interstitial_loaded)
	_backend.interstitial_load_failed.connect(_on_interstitial_load_failed)
	_backend.interstitial_opened.connect(_on_interstitial_opened)
	_backend.interstitial_closed.connect(_on_interstitial_closed)
	_backend.interstitial_show_failed.connect(_on_interstitial_show_failed)


## Consent (UMP) then SDK init, asynchronously; loads both ad types once ready.
func initialize_ads() -> void:
	if _backend != null:
		_init_answered = false
		_backend.initialize()
		if is_inside_tree():
			get_tree().create_timer(init_watchdog).timeout.connect(_on_init_watchdog)


func _on_init_watchdog() -> void:
	if _init_answered:
		return
	init_stalled = true
	push_warning("[Ads] SDK initialisation has not completed after %ds (native plugin stalled? consent unanswered?). Ads stay off until it does." % int(init_watchdog))


## Desktop dev only: picks what the simulated WATCH AD does ("reward"/"cancel"/"fail"/"unavailable").
func set_simulated_scenario(scenario: String) -> void:
	if _backend is AdBackendDesktopSim:
		_backend.set_scenario(scenario)


func is_supported() -> bool:
	return AdConfig.ADS_ENABLED and _backend != null


## The player owns No Forced Ads: interstitials never load or show. The rewarded hint ad
## is untouched - it is optional and player-initiated (StoreConfig.NO_FORCED_ADS).
func forced_ads_removed() -> bool:
	return SaveManager.has_entitlement(StoreConfig.NO_FORCED_ADS)


## StoreManager calls this the moment the entitlement lands, so a preloaded interstitial
## can never show after the purchase.
func on_forced_ads_removed() -> void:
	_interstitial_ready = false
	_end_load("interstitial")
	if _backend != null:
		_backend.discard_interstitial()


## True when a hint request must go through a rewarded ad.
func hint_requires_ad() -> bool:
	return is_supported() and not AdConfig.QA_BYPASS_REWARDED


## True when a repeated Reset must go through a rewarded ad. Owners of No Forced Ads never
## see an ad wall on Reset (a core control); the rewarded Hint is unaffected by that.
func reset_requires_ad() -> bool:
	return hint_requires_ad() and not forced_ads_removed()


func is_rewarded_ready() -> bool:
	return _sdk_ready and _rewarded_ready


func is_interstitial_ready() -> bool:
	return _sdk_ready and _interstitial_ready


func is_showing() -> bool:
	return state != State.IDLE


func load_rewarded() -> void:
	if not InternetManager.is_online:
		return
	if _backend != null and _sdk_ready and not _rewarded_ready and not _loading["rewarded"]:
		_begin_load("rewarded")
		_backend.load_rewarded()


func load_interstitial() -> void:
	if forced_ads_removed():
		return
	if not InternetManager.is_online:
		_log("interstitial load deferred: offline (reloads on reconnect)")
		return
	if _backend != null and _sdk_ready and not _interstitial_ready and not _loading["interstitial"]:
		_begin_load("interstitial")
		_backend.load_interstitial()


## Loads skipped while offline (or lost to a failed-load retry that fired offline) are
## retried here; without it an app that started offline never had ads until a restart.
func _on_internet_restored() -> void:
	if _sdk_ready:
		# A request started while the connection was dying may never answer: start clean.
		_abandon_load("rewarded", "internet restored")
		_abandon_load("interstitial", "internet restored")
		load_rewarded()
		load_interstitial()


func _log(message: String) -> void:
	print("[Ads] ", message)


# --- Rewarded hint ----------------------------------------------------------------------

## Starts the rewarded flow. `on_result(granted: bool)`: true ONLY from the reward
## callback (at most once); false when the ad closed without a reward or failed to show.
## Returns "started", "busy" (another full-screen ad is up / double tap) or "not_ready"
## (a reload was started; the caller keeps the hint unavailable this attempt).
func show_rewarded_hint(on_result: Callable) -> String:
	return show_rewarded_action(on_result)


## Generic player-initiated rewarded action (Hint, repeated Reset). Same contract as above;
## it never touches the interstitial counters.
func show_rewarded_action(on_result: Callable) -> String:
	if state != State.IDLE:
		return "busy"
	if not _sdk_ready or not _rewarded_ready or not _backend.has_rewarded():
		load_rewarded()
		return "not_ready"
	state = State.SHOWING_REWARDED
	_hint_callback = on_result
	_reward_granted = false
	_rewarded_ready = false
	_duck_audio(true)
	if not _backend.show_rewarded():
		_finish_rewarded(false)
		return "not_ready"
	return "started"


func _on_initialized(ok: bool) -> void:
	_init_answered = true
	init_stalled = false
	_log("SDK initialised ok=%s online=%s" % [str(ok), str(InternetManager.is_online)])
	_sdk_ready = ok
	if not ok:
		_end_load("rewarded")
		_end_load("interstitial")
	if ok:
		load_rewarded()
		load_interstitial()


func _on_rewarded_loaded() -> void:
	_end_load("rewarded")
	_rewarded_ready = true
	_rewarded_retry = 0.0
	rewarded_loaded.emit()


func _on_rewarded_load_failed(message: String) -> void:
	_log("rewarded load FAILED: " + message)
	_end_load("rewarded")
	_rewarded_ready = false
	rewarded_failed.emit(message)
	_schedule_retry("rewarded")


func _on_rewarded_opened() -> void:
	rewarded_opened.emit()


func _on_reward_earned() -> void:
	if state != State.SHOWING_REWARDED or _reward_granted:
		return # duplicate/stray callback: never a second grant
	_reward_granted = true
	reward_earned.emit()
	var cb := _hint_callback
	_hint_callback = Callable()
	if cb.is_valid():
		cb.call(true)


func _on_rewarded_closed() -> void:
	rewarded_closed.emit()
	_finish_rewarded(_reward_granted)


func _on_rewarded_show_failed(message: String) -> void:
	rewarded_failed.emit(message)
	_finish_rewarded(false)


func _finish_rewarded(granted: bool) -> void:
	if state != State.SHOWING_REWARDED:
		return
	state = State.IDLE
	_duck_audio(false)
	var cb := _hint_callback
	_hint_callback = Callable()
	if cb.is_valid() and not granted:
		cb.call(false)
	load_rewarded() # preload the next one right away


# --- Interstitial: legitimate-completion counter + cooldown ---------------------------------

## Called once per LEGITIMATE completion (normal procedural progression only). Returns
## the new counter. The same level number is never counted twice in a row (a
## Continue-restore of an already-solved board or a Retry of it is not a new completion).
func register_completion(level_number: int) -> int:
	if not AdConfig.ADS_ENABLED:
		return SaveManager.ad_completions_since_interstitial
	if level_number == SaveManager.ad_last_counted_level:
		return SaveManager.ad_completions_since_interstitial
	SaveManager.ad_last_counted_level = level_number
	SaveManager.ad_completions_since_interstitial += 1
	SaveManager.save_game()
	return SaveManager.ad_completions_since_interstitial


func _now() -> int:
	if time_source.is_valid():
		return int(time_source.call())
	return int(Time.get_unix_time_from_system())


## Threshold + cooldown only (readiness/suppression are checked at show time).
func is_interstitial_due() -> bool:
	if SaveManager.ad_completions_since_interstitial < AdConfig.INTERSTITIAL_EVERY_COMPLETIONS:
		return false
	return _now() - SaveManager.ad_last_interstitial_unix >= AdConfig.INTERSTITIAL_MIN_SECONDS


## The natural-transition hook (Level Complete -> Next Level). Returns true when the
## caller must WAIT for `on_done` (an interstitial is showing / one is already up);
## false when nothing was shown and the caller proceeds immediately. `on_done` is called
## exactly once when the ad closes or fails to show. `suppressed` = a rewarded ad was
## watched on this level (no back-to-back full-screen ads; the counter is NOT reset and the
## opportunity moves to the next completion).
func maybe_show_interstitial_after_completion(suppressed: bool, on_done: Callable) -> bool:
	if state == State.SHOWING_INTERSTITIAL:
		_log("interstitial skipped: already showing (Next tap swallowed)")
		return true # second tap on Next while the ad is up: swallow it
	var reason := interstitial_skip_reason(suppressed)
	if reason != "":
		_log("interstitial skipped: " + reason)
		return false
	if not _backend.has_interstitial():
		_interstitial_ready = false
		_log("interstitial skipped: backend has no loaded ad (reloading)")
		load_interstitial()
		return false
	state = State.SHOWING_INTERSTITIAL
	_interstitial_done = on_done
	_interstitial_ready = false
	_duck_audio(true)
	_log("interstitial SHOWING (completions=%d)" % SaveManager.ad_completions_since_interstitial)
	if not _backend.show_interstitial():
		_finish_interstitial(false)
		return false
	return true


## Why an interstitial would NOT be shown right now ("" = it may show). Diagnostics only
## carry counters and reasons, never ad-unit ids.
func interstitial_skip_reason(suppressed: bool) -> String:
	if forced_ads_removed():
		return "No Forced Ads owned"
	if not is_supported():
		return "ads unsupported on this build/platform"
	if not _sdk_ready:
		return "SDK not initialised"
	if state != State.IDLE:
		return "another full-screen ad is showing"
	if suppressed:
		return "rewarded ad watched on this level"
	var n := SaveManager.ad_completions_since_interstitial
	if n < AdConfig.INTERSTITIAL_EVERY_COMPLETIONS:
		return "completions %d/%d" % [n, AdConfig.INTERSTITIAL_EVERY_COMPLETIONS]
	var since := _now() - SaveManager.ad_last_interstitial_unix
	if since < AdConfig.INTERSTITIAL_MIN_SECONDS:
		return "cooldown %ds/%ds" % [since, AdConfig.INTERSTITIAL_MIN_SECONDS]
	if not _interstitial_ready:
		load_interstitial()
		return "no ad loaded yet (completions=%d, online=%s)" % [n, str(InternetManager.is_online)]
	return ""


func show_interstitial(on_done: Callable) -> bool:
	return maybe_show_interstitial_after_completion(false, on_done)


func _on_interstitial_loaded() -> void:
	_log("interstitial loaded")
	_end_load("interstitial")
	if forced_ads_removed(): # bought No Forced Ads while this request was in flight
		_backend.discard_interstitial()
		return
	_interstitial_ready = true
	_interstitial_retry = 0.0
	interstitial_loaded.emit()


func _on_interstitial_load_failed(message: String) -> void:
	_log("interstitial load FAILED: " + message)
	_end_load("interstitial")
	_interstitial_ready = false
	interstitial_failed.emit(message)
	_schedule_retry("interstitial")


func _on_interstitial_opened() -> void:
	interstitial_opened.emit()


func _on_interstitial_closed() -> void:
	interstitial_closed.emit()
	_finish_interstitial(true)


func _on_interstitial_show_failed(message: String) -> void:
	_log("interstitial show FAILED: " + message + " (counter kept)")
	interstitial_failed.emit(message)
	_finish_interstitial(false)


func _finish_interstitial(shown: bool) -> void:
	if state != State.SHOWING_INTERSTITIAL:
		return
	state = State.IDLE
	_duck_audio(false)
	_log("interstitial finished shown=%s" % str(shown))
	if shown:
		SaveManager.ad_completions_since_interstitial = 0
		SaveManager.ad_last_interstitial_unix = _now()
		SaveManager.save_game()
	var cb := _interstitial_done
	_interstitial_done = Callable()
	load_interstitial()
	if cb.is_valid():
		cb.call()


# --- Consent / privacy (UMP) ----------------------------------------------------------------

func is_privacy_options_required() -> bool:
	return _backend != null and _backend.privacy_options_required()


## For a future Settings "Privacy Options" entry (no UI added in this pass).
func show_privacy_options(on_done: Callable = Callable()) -> void:
	if _backend != null:
		_backend.show_privacy_options(on_done if on_done.is_valid() else func() -> void: pass)


# --- helpers ------------------------------------------------------------------------------------

## Full-screen ads take over focus: silence the master bus while one is up, restore after.
func _duck_audio(duck: bool) -> void:
	var bus := AudioServer.get_bus_index("Master")
	if bus < 0:
		return
	if duck:
		_muted_before = AudioServer.is_bus_mute(bus)
		AudioServer.set_bus_mute(bus, true)
	else:
		AudioServer.set_bus_mute(bus, _muted_before)


## Marks a load in flight and arms its watchdog: neither success nor failure within
## `load_timeout` means the SDK request is hung (observed on device).
func _begin_load(kind: String) -> void:
	_loading[kind] = true
	_load_token[kind] += 1
	_log("%s load started" % kind)
	if is_inside_tree():
		get_tree().create_timer(load_timeout).timeout.connect(_on_load_timeout.bind(kind, _load_token[kind]))


## Any answer (success, failure) or cancellation ends the load and voids its watchdog.
func _end_load(kind: String) -> void:
	_loading[kind] = false
	_load_token[kind] += 1


func _on_load_timeout(kind: String, token: int) -> void:
	if not _loading[kind] or token != _load_token[kind]:
		return # already answered, or superseded by a newer request
	_abandon_load(kind, "timeout after %ds" % int(load_timeout))
	_schedule_retry(kind)


func _abandon_load(kind: String, reason: String) -> void:
	if not _loading[kind]:
		return
	_log("%s load abandoned: %s" % [kind, reason])
	_end_load(kind)
	if _backend != null:
		_backend.abandon_load(kind)


func _schedule_retry(kind: String) -> void:
	if _retry_pending[kind] or not is_inside_tree():
		return
	var delay: float
	if kind == "rewarded":
		_rewarded_retry = minf(maxf(_rewarded_retry * 2.0, AdConfig.RETRY_SECONDS), AdConfig.RETRY_MAX_SECONDS)
		delay = _rewarded_retry
	else:
		_interstitial_retry = minf(maxf(_interstitial_retry * 2.0, AdConfig.RETRY_SECONDS), AdConfig.RETRY_MAX_SECONDS)
		delay = _interstitial_retry
	_retry_pending[kind] = true
	get_tree().create_timer(delay).timeout.connect(func() -> void:
		_retry_pending[kind] = false
		if kind == "rewarded":
			load_rewarded()
		else:
			load_interstitial())
