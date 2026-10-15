class_name AdBackendDesktopSim
extends AdBackendFake
## Desktop / editor stand-in for the rewarded and interstitial ads, so the Windows build shows the same
## Hint / Reset popups as Android and iOS. Selected by AdManager ONLY when AdConfig.platform() == "" (never
## on Android/iOS, where the AdMob backend is the only one), contacts no SDK or network, and logs every
## step with the "[Ads] SIMULATED" prefix. Scenario (what WATCH AD does): "reward" (default), "cancel"
## (closed without a reward), "fail" (show fails), "unavailable" (loads fail, so WATCH AD is disabled).
## Set it with the BEAMSHIFT_SIM_AD environment variable or AdManager.set_simulated_scenario().

const SCENARIOS := ["reward", "cancel", "fail", "unavailable"]
const ENV_VAR := "BEAMSHIFT_SIM_AD"

var scenario := "reward"


func _init() -> void:
	var env := OS.get_environment(ENV_VAR).strip_edges().to_lower()
	set_scenario(env if env in SCENARIOS else "reward")


func set_scenario(value: String) -> void:
	if not value in SCENARIOS:
		return
	scenario = value
	load_ok = value != "unavailable"
	show_mode = {"reward": "reward", "cancel": "close_no_reward", "fail": "fail", "unavailable": "reward"}[value]
	print("[Ads] SIMULATED desktop ads, scenario=", value)


func show_rewarded() -> bool:
	var started := super.show_rewarded()
	print("[Ads] SIMULATED rewarded ad shown (%s) - no real ad, no AdMob" % scenario)
	return started


func show_interstitial() -> bool:
	var started := super.show_interstitial()
	print("[Ads] SIMULATED interstitial shown - no real ad, no AdMob")
	return started
