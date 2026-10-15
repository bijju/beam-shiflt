class_name FakeGemDoubles
extends RefCounted
## Test doubles for the M2A purchase pipeline. They live under tools/ (export-excluded) so production code can never
## load an "authoritative" verifier or an enabled delivery sink by accident.


class Adapter extends GemStoreAdapter:
	var enabled := true
	var simulation := false
	var plat := "android"
	var purchases: Array[String] = []
	var finishes: Array[String] = []
	var queries := 0
	var auto_finish := true      # finish_transaction reports success immediately
	var loads := 0

	func platform() -> String:
		return plat

	func is_enabled() -> bool:
		return enabled

	func is_simulation() -> bool:
		return simulation

	func load_products(_ids: PackedStringArray) -> void:
		loads += 1
		products_loaded.emit({})

	func purchase(product_id: String) -> void:
		purchases.append(product_id)

	func finish_transaction(evidence: GemPurchaseEvidence) -> void:
		finishes.append(evidence.key())
		if auto_finish:
			finish_done.emit(evidence.key(), true)

	func query_unfinished() -> void:
		queries += 1


class Verifier extends GemPurchaseVerifier:
	var authoritative := true
	var submitted: Array[String] = []

	func is_authoritative() -> bool:
		return authoritative

	func verify(evidence: GemPurchaseEvidence) -> void:
		submitted.append(evidence.key())  # the test answers with answer()

	func answer(status: GemVerificationResult.Status, evidence: GemPurchaseEvidence, product := "", txn := "", reason := "") -> void:
		verification_finished.emit(GemVerificationResult.make(status, evidence.key(), evidence.product_id if product == "" else product, evidence.transaction_ref if txn == "" else txn, reason))


class Sink extends GemDeliverySink:
	var enabled := true
	var next_result := GemDeliverySink.Result.DELIVERED
	var credited: Dictionary = {}   # key -> times credited (its own counter; never SaveManager)
	var gems_total := 0

	func is_enabled() -> bool:
		return enabled

	func deliver(evidence_key: String, _product_id: String, gems: int) -> GemDeliverySink.Result:
		if next_result == GemDeliverySink.Result.DELIVERED:
			credited[evidence_key] = int(credited.get(evidence_key, 0)) + 1
			gems_total += gems
		return next_result
