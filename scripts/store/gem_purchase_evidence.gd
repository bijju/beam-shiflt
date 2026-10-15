class_name GemPurchaseEvidence
extends RefCounted
## What a store told us about ONE transaction. It is a CLAIM, never proof of payment: the coordinator only acts on it
## after an authoritative verifier confirmed it. `proof` (Android purchase token / iOS signed transaction) lives in
## memory only, is submitted to the verifier and is NEVER written to the ledger (only `proof_ref`, a hash, is).

enum StoreState { PURCHASED, PENDING }

var platform := ""            # "android" | "ios" | "windows_mock"
var product_id := ""
var transaction_ref := ""     # Android order id / iOS transaction id; required for a ledger key
var proof := ""               # raw token / JWS - memory only
var store_state := StoreState.PURCHASED
var simulated := false        # mock checkout: terminal, never verified, never delivered


func key() -> String:
	return "%s|%s" % [platform, transaction_ref]


func proof_ref() -> String:
	return proof.sha256_text().substr(0, 16) if proof != "" else ""


## Structurally usable: a platform, a transaction id and a product id. Says nothing about whether it is real.
func is_well_formed() -> bool:
	return platform != "" and transaction_ref != "" and product_id != ""


static func make(p_platform: String, p_product: String, p_txn: String, p_proof := "", p_state := StoreState.PURCHASED) -> GemPurchaseEvidence:
	var e := GemPurchaseEvidence.new()
	e.platform = p_platform
	e.product_id = p_product
	e.transaction_ref = p_txn
	e.proof = p_proof
	e.store_state = p_state
	return e
