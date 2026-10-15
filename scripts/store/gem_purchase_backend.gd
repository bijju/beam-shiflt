class_name GemPurchaseBackend
extends RefCounted
## Billing seam for the Gem Shop (M1: interface only). The UI talks to this and never to a store SDK. It deliberately
## has NO "purchase completed" signal and no wallet access: crediting purchased gems (verification, acknowledgment,
## exactly-once delivery, unfinished-transaction recovery, cross-device recovery) is M3/M4 work and will add it here.

signal purchase_pending(product_id: String)
signal purchase_cancelled(product_id: String)
signal purchase_failed(product_id: String, reason: String)

## Real purchases possible (M1: never).
func is_available() -> bool:
	return false


## True only for the Windows development mock; the shop shows a DEV ONLY indicator for it.
func is_simulation() -> bool:
	return false


## Store-localized price string, or "" when unknown (the UI then shows the catalog placeholder, clearly marked).
func localized_price(_product_id: String) -> String:
	return ""


## Starts a purchase. Subclasses report the outcome through the signals above.
func purchase(product_id: String) -> void:
	purchase_failed.emit(product_id, "unavailable")


## Windows desktop gets the mock; every other platform (Android, iOS, other desktops) gets the safe unavailable state.
## `os_name` is injectable so tests can prove mobile never reaches the simulation.
static func create(os_name: String = OS.get_name()) -> GemPurchaseBackend:
	if os_name == "Windows":
		return GemPurchaseBackendSim.new()
	return GemPurchaseBackendUnavailable.new()
