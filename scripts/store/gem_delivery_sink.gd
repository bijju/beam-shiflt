class_name GemDeliverySink
extends RefCounted
## The only door through which purchased gems could ever reach a wallet. M2A ships NO enabled implementation.
## A future one MUST write the wallet credit and the ledger's FULFILLED mark in ONE atomic save, so a crash can
## never leave "credited but not marked" (double credit on retry) or "marked but not credited" (lost gems).

enum Result { DELIVERED, ALREADY_DELIVERED, DISABLED, FAILED }


func is_enabled() -> bool:
	return false


## `gems` is computed by the coordinator from GemPackCatalog after verification, never from evidence.
func deliver(_evidence_key: String, _product_id: String, _gems: int) -> Result:
	return Result.DISABLED
