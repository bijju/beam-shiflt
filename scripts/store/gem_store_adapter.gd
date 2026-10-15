class_name GemStoreAdapter
extends RefCounted
## Platform billing seam used by GemPurchaseCoordinator. The base class IS the disabled adapter: every call fails
## safely with "billing_disabled" and nothing reaches a store. Android / iOS subclasses (M3 / M4) will override the
## calls; until then they stay disabled. Adapters only REPORT store facts as GemPurchaseEvidence - they never touch
## the wallet, the ledger or the verifier.

signal products_loaded(prices: Dictionary)          # product_id -> store-localised price string
signal products_failed(reason: String)
signal purchase_pending(product_id: String)          # deferred by the store (Play PENDING / Ask-to-Buy)
signal purchase_succeeded(evidence: GemPurchaseEvidence)
signal purchase_cancelled(product_id: String)
signal purchase_failed(product_id: String, reason: String)
signal unfinished_found(evidence: GemPurchaseEvidence) # recovery: store still lists an unconsumed / unfinished purchase
signal finish_done(evidence_key: String, success: bool)


func platform() -> String:
	return ""


func is_enabled() -> bool:
	return false


func is_simulation() -> bool:
	return false


func localized_price(_product_id: String) -> String:
	return ""


func load_products(_ids: PackedStringArray) -> void:
	products_failed.emit("billing_disabled")


func purchase(product_id: String) -> void:
	purchase_failed.emit(product_id, "billing_disabled")


## Android: consume (acknowledges and makes the product re-buyable). iOS: finish the transaction. Called ONLY after
## the gems were durably delivered.
func finish_transaction(evidence: GemPurchaseEvidence) -> void:
	finish_done.emit(evidence.key(), false)


## Re-emits unfinished_found for every unconsumed / unfinished purchase the store still reports.
func query_unfinished() -> void:
	pass


## The Windows mock backend gets the mock adapter, everything else a disabled stub.
static func create_for(backend: GemPurchaseBackend, os_name: String = OS.get_name()) -> GemStoreAdapter:
	if backend is GemPurchaseBackendSim:
		return GemStoreAdapterMock.new(backend as GemPurchaseBackendSim)
	match os_name:
		"Android":
			return GemStoreAdapterAndroid.new()
		"iOS":
			return GemStoreAdapterIOS.new()
	return GemStoreAdapter.new()
