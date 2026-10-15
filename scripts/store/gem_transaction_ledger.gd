class_name GemTransactionLedger
extends RefCounted
## Durable-transaction ledger SCHEMA + idempotency rules (M2A: in-memory, serialisable, NOT connected to SaveManager).
## Entry (key = "platform|transaction_ref"): platform, product_id, transaction_ref, proof_ref (hash only), gems,
## verification, fulfillment, store_completed, recovery, first_seen/updated (unix s), attempts.
## A local ledger cannot give exactly-once across reinstall, a second device or a tampered save: that needs the trusted
## server-side ledger (GEM_SHOP.md "Backend decision"). Here it only makes retries and crashes idempotent.

enum Verification { UNVERIFIED, VERIFIED, REJECTED }
enum Fulfillment { NOT_FULFILLED, FULFILLED }
enum Recovery { NONE, REQUIRED }

const SCHEMA_VERSION := 1

var _entries: Dictionary = {} # key -> Dictionary


func has_entry(key: String) -> bool:
	return _entries.has(key)


func entry(key: String) -> Dictionary:
	return (_entries[key] as Dictionary).duplicate() if _entries.has(key) else {}


func size() -> int:
	return _entries.size()


## Records a NEW transaction. Returns {"ok", "duplicate", "reason"}. Unknown products and malformed evidence are
## refused (nothing is stored); a repeated key never overwrites or resets the stored entry.
func record(e: GemPurchaseEvidence, now: int = int(Time.get_unix_time_from_system())) -> Dictionary:
	if not e.is_well_formed():
		return {"ok": false, "duplicate": false, "reason": "malformed_evidence"}
	if not GemPackCatalog.is_known(e.product_id):
		return {"ok": false, "duplicate": false, "reason": "unknown_product"}
	if _entries.has(e.key()):
		return {"ok": true, "duplicate": true, "reason": ""}
	_entries[e.key()] = {
		"platform": e.platform, "product_id": e.product_id, "transaction_ref": e.transaction_ref,
		"proof_ref": e.proof_ref(), "gems": GemPackCatalog.gems_for(e.product_id),
		"verification": Verification.UNVERIFIED, "fulfillment": Fulfillment.NOT_FULFILLED,
		"store_completed": false, "recovery": Recovery.NONE, "first_seen": now, "updated": now, "attempts": 0,
	}
	return {"ok": true, "duplicate": false, "reason": ""}


## VERIFIED only when the verifier confirmed the SAME product and transaction the evidence claimed; otherwise REJECTED.
func mark_verified(key: String, verified_product: String, verified_txn: String) -> bool:
	var en := _mut(key)
	if en.is_empty() or en["verification"] == Verification.REJECTED:
		return false
	if verified_product != en["product_id"] or verified_txn != en["transaction_ref"]:
		en["verification"] = Verification.REJECTED
		_touch(en)
		return false
	en["verification"] = Verification.VERIFIED
	_touch(en)
	return true


func mark_rejected(key: String) -> void:
	var en := _mut(key)
	if not en.is_empty() and en["fulfillment"] != Fulfillment.FULFILLED:
		en["verification"] = Verification.REJECTED
		en["recovery"] = Recovery.NONE
		_touch(en)


## Gate for delivery: only a VERIFIED, not-yet-fulfilled entry may be delivered.
func can_fulfill(key: String) -> bool:
	var en := _mut(key)
	return not en.is_empty() and en["verification"] == Verification.VERIFIED and en["fulfillment"] == Fulfillment.NOT_FULFILLED


func is_fulfilled(key: String) -> bool:
	return _mut(key).get("fulfillment", -1) == Fulfillment.FULFILLED


func is_store_completed(key: String) -> bool:
	return bool(_mut(key).get("store_completed", false))


func is_verified(key: String) -> bool:
	return _mut(key).get("verification", -1) == Verification.VERIFIED


## Idempotent: a second call changes nothing and returns false (the caller must not credit again).
func mark_fulfilled(key: String) -> bool:
	if not can_fulfill(key):
		return false
	var en := _mut(key)
	en["fulfillment"] = Fulfillment.FULFILLED
	_touch(en)
	return true


func mark_store_completed(key: String) -> void:
	var en := _mut(key)
	if not en.is_empty() and en["fulfillment"] == Fulfillment.FULFILLED:
		en["store_completed"] = true
		en["recovery"] = Recovery.NONE
		_touch(en)


func set_recovery(key: String, required: bool) -> void:
	var en := _mut(key)
	if not en.is_empty():
		en["recovery"] = Recovery.REQUIRED if required else Recovery.NONE
		en["attempts"] = int(en["attempts"]) + (1 if required else 0)
		_touch(en)


## Keys that still need work after a crash: not rejected and either unfulfilled or fulfilled-but-not-store-completed.
func unresolved_keys() -> PackedStringArray:
	var out := PackedStringArray()
	for k in _entries:
		var en: Dictionary = _entries[k]
		if en["verification"] != Verification.REJECTED and not (en["fulfillment"] == Fulfillment.FULFILLED and en["store_completed"]):
			out.append(k)
	return out


func to_dict() -> Dictionary:
	return {"schema": SCHEMA_VERSION, "entries": _entries.duplicate(true)}


## Unknown schema or malformed rows yield an EMPTY ledger plus ok=false; never partial trust.
static func from_dict(d: Dictionary) -> Dictionary:
	var l := GemTransactionLedger.new()
	if int(d.get("schema", 0)) != SCHEMA_VERSION or not (d.get("entries", null) is Dictionary):
		return {"ok": false, "ledger": l}
	for k in d["entries"]:
		var en: Variant = d["entries"][k]
		if not (en is Dictionary) or not GemPackCatalog.is_known(str(en.get("product_id", ""))) or int(en.get("gems", 0)) != GemPackCatalog.gems_for(str(en["product_id"])):
			return {"ok": false, "ledger": GemTransactionLedger.new()}
		l._entries[str(k)] = (en as Dictionary).duplicate(true)
	return {"ok": true, "ledger": l}


func _mut(key: String) -> Dictionary:
	return _entries.get(key, {})


func _touch(en: Dictionary) -> void:
	en["updated"] = int(Time.get_unix_time_from_system())
