class_name GemPurchaseBackendSim
extends GemPurchaseBackend
## Windows development mock. UI-only: it never touches SaveManager, StoreManager or any payment API, and it has no
## success signal a wallet could listen to. The shop shows the outcome as text only.

## Emitted by the mock checkout; consumers may display it but must never credit gems from it.
signal simulated_result(product_id: String, success: bool)

var _pending := ""


func is_simulation() -> bool:
	return true


func purchase(product_id: String) -> void:
	if _pending != "":
		return
	_pending = product_id
	purchase_pending.emit(product_id)


func finish(success: bool) -> void:
	if _pending == "":
		return
	var id := _pending
	_pending = ""
	if success:
		simulated_result.emit(id, true)
	else:
		purchase_cancelled.emit(id)
