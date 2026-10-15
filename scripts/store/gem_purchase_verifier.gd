class_name GemPurchaseVerifier
extends RefCounted
## Trust boundary. A real implementation (M3/M4) sends the evidence to OUR trusted backend, which verifies it with
## Google Play / Apple, checks product + transaction state, and records the transaction server-side so it can be
## fulfilled once. The Godot client holds no server credentials and no store signing secrets.
##
## `is_authoritative()` is false here and for the unconfigured verifier; the coordinator refuses to treat any answer
## from a non-authoritative verifier as proof. Only a verifier that talks to the trusted backend may override it.

signal verification_finished(result: GemVerificationResult)


func is_authoritative() -> bool:
	return false


## Must (eventually) emit verification_finished exactly once for `evidence.key()`.
func verify(evidence: GemPurchaseEvidence) -> void:
	verification_finished.emit(GemVerificationResult.make(GemVerificationResult.Status.RETRYABLE, evidence.key(), "", "", "verifier_not_configured"))
