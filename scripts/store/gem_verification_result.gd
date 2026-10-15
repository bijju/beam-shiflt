class_name GemVerificationResult
extends RefCounted
## Answer of a purchase verifier. RETRYABLE (network loss, timeout, 5xx, verifier not configured) is NOT a rejection:
## the purchase stays unresolved and is retried. Only REJECTED is final.

enum Status { VERIFIED, REJECTED, RETRYABLE }

var status := Status.RETRYABLE
var evidence_key := ""
var product_id := ""          # what the verifier confirmed the store actually sold
var transaction_ref := ""
var reason := ""


static func make(p_status: Status, p_key: String, p_product := "", p_txn := "", p_reason := "") -> GemVerificationResult:
	var r := GemVerificationResult.new()
	r.status = p_status
	r.evidence_key = p_key
	r.product_id = p_product
	r.transaction_ref = p_txn
	r.reason = p_reason
	return r
