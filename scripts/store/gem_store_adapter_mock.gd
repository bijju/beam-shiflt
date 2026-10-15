class_name GemStoreAdapterMock
extends GemStoreAdapter
## Windows mock checkout bridge. Wraps the existing GemPurchaseBackendSim. A "successful" mock purchase is reported
## as SIMULATED evidence, which the coordinator ends without verification, ledger or delivery.

var _backend: GemPurchaseBackendSim


func _init(backend: GemPurchaseBackendSim = null) -> void:
	_backend = backend
	if _backend != null:
		_backend.purchase_cancelled.connect(_on_cancel)
		_backend.simulated_result.connect(_on_sim)


func platform() -> String:
	return "windows_mock"


func is_enabled() -> bool:
	return _backend != null


func is_simulation() -> bool:
	return true


func localized_price(product_id: String) -> String:
	return _backend.localized_price(product_id) if _backend != null else ""


func load_products(_ids: PackedStringArray) -> void:
	products_loaded.emit({})


func purchase(product_id: String) -> void:
	if _backend == null:
		purchase_failed.emit(product_id, "billing_disabled")
		return
	_backend.purchase(product_id)


func _on_cancel(product_id: String) -> void:
	purchase_cancelled.emit(product_id)


func _on_sim(product_id: String, success: bool) -> void:
	if success:
		var e := GemPurchaseEvidence.make(platform(), product_id, "mock-%d" % Time.get_ticks_usec())
		e.simulated = true
		purchase_succeeded.emit(e)
