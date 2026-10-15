class_name GemPurchaseCoordinator
extends RefCounted
## Purchase state machine, separate from the shop UI (GEM_SHOP.md "Purchase coordinator"). It owns the purchase
## lifecycle: store adapter -> ledger -> AUTHORITATIVE verifier -> delivery sink -> store completion.
##
## Rules that must never be weakened:
##  * A store/UI "success" is a CLAIM. Nothing is delivered until an authoritative verifier confirmed the same product
##    and transaction. A non-authoritative verifier (all of M2A) parks the purchase in RECOVERY_REQUIRED.
##  * Delivered gems = GemPackCatalog.gems_for(product), never a price, a client message or the evidence.
##  * Delivery only happens through a GemDeliverySink; M2A's default sink is disabled, so nothing is ever credited.
##  * Mock (simulated) success ends in COMPLETED without ledger, verification or delivery.
##  * Order: verify -> record verified -> deliver (sink + FULFILLED) -> store completion (consume / finish).
##  * Illegal state transitions are refused (GemPurchaseState), duplicates / stale callbacks are ignored.
## No UI, no SaveManager, no store SDK, no network in here: it survives the shop closing mid-purchase.

const S = GemPurchaseState.S
const VERIFY_TIMEOUT_SEC := 30.0

signal state_changed(old_state: GemPurchaseState.S, new_state: GemPurchaseState.S)
signal purchase_rejected(product_id: String, reason: String)  # request refused, nothing started
signal purchase_failed(product_id: String, reason: String)
signal purchase_cancelled(product_id: String)
signal purchase_completed(product_id: String, simulated: bool)
signal recovery_required(evidence_key: String, reason: String)

static var _shared: GemPurchaseCoordinator = null
static var _shared_ledger: GemTransactionLedger = null

var state: GemPurchaseState.S = S.IDLE
var last_reason := ""
var adapter: GemStoreAdapter
var verifier: GemPurchaseVerifier
var sink: GemDeliverySink
var ledger: GemTransactionLedger
var verify_timeout_sec := VERIFY_TIMEOUT_SEC
var ignored_callbacks := 0
var refused_transitions := 0

var _current: GemPurchaseEvidence = null
var _current_product := ""
var _queue: Array[GemPurchaseEvidence] = []
var _generation := 0


func _init(p_adapter: GemStoreAdapter, p_verifier: GemPurchaseVerifier = null, p_sink: GemDeliverySink = null, p_ledger: GemTransactionLedger = null) -> void:
	adapter = p_adapter
	verifier = p_verifier if p_verifier != null else GemPurchaseVerifierUnconfigured.new()
	sink = p_sink if p_sink != null else GemDeliverySinkDisabled.new()
	ledger = p_ledger if p_ledger != null else GemTransactionLedger.new()
	adapter.products_loaded.connect(_on_products_loaded)
	adapter.products_failed.connect(_on_products_failed)
	adapter.purchase_pending.connect(_on_pending)
	adapter.purchase_succeeded.connect(_on_succeeded)
	adapter.purchase_cancelled.connect(_on_cancelled)
	adapter.purchase_failed.connect(_on_failed)
	adapter.unfinished_found.connect(_on_unfinished)
	adapter.finish_done.connect(_on_finish_done)
	verifier.verification_finished.connect(_on_verification)


## Coordinator for the Gem Shop. Reuses the in-flight shared one so a purchase survives the shop closing; otherwise
## builds a fresh one (default verifier/sink: unconfigured / disabled) around the shop's backend.
static func acquire(backend: GemPurchaseBackend, os_name: String = OS.get_name()) -> GemPurchaseCoordinator:
	if _shared != null and not GemPurchaseState.is_resting(_shared.state):
		return _shared
	if _shared_ledger == null:
		_shared_ledger = GemTransactionLedger.new()
	_shared = GemPurchaseCoordinator.new(GemStoreAdapter.create_for(backend, os_name), null, null, _shared_ledger)
	return _shared


static func reset_shared() -> void:
	_shared = null
	_shared_ledger = null


func is_busy() -> bool:
	return not GemPurchaseState.is_resting(state)


func localized_price(product_id: String) -> String:
	return adapter.localized_price(product_id)


func load_products() -> void:
	if state != S.IDLE and state != S.READY and not GemPurchaseState.is_resting(state):
		return
	if _set_state(S.LOADING_PRODUCTS):
		adapter.load_products(GemPackCatalog.product_ids())


## Starts a purchase. Returns "" when started, else the refusal reason (also emitted as purchase_rejected/failed).
func request_purchase(product_id: String) -> String:
	if not GemPackCatalog.is_known(product_id):
		return _reject(product_id, "unknown_product")
	if state == S.RECOVERY_REQUIRED or not _queue.is_empty():
		return _reject(product_id, "recovery_pending")
	if is_busy():
		return _reject(product_id, "busy")
	if not adapter.is_enabled():
		_set_state(S.FAILED)
		last_reason = "billing_disabled"
		purchase_failed.emit(product_id, "billing_disabled")
		return "billing_disabled"
	if not adapter.is_simulation() and not ledger.unresolved_keys().is_empty():
		return _reject(product_id, "recovery_pending")
	_current = null
	_current_product = product_id
	_set_state(S.PURCHASING)
	adapter.purchase(product_id)
	return ""


## Retries unresolved work: re-submits the held evidence from RECOVERY_REQUIRED and asks the store for unfinished
## purchases. Safe to call repeatedly. Never starts a new purchase.
func recover() -> String:
	if state == S.LOADING_PRODUCTS or state == S.PURCHASING or state == S.VERIFYING or state == S.DELIVERING:
		return "busy"
	if state == S.RECOVERY_REQUIRED and _current != null:
		_begin(_current)
	if adapter.is_enabled():
		adapter.query_unfinished()
	return ""


## App returned to the foreground. A purchase still waiting on the store sheet is left alone.
func notify_app_resumed() -> void:
	if state != S.PURCHASING:
		recover()


# --- adapter callbacks -------------------------------------------------------------------------------------------

func _on_products_loaded(_prices: Dictionary) -> void:
	if state == S.LOADING_PRODUCTS:
		_set_state(S.READY)


func _on_products_failed(reason: String) -> void:
	if state == S.LOADING_PRODUCTS:
		last_reason = reason
		_set_state(S.FAILED)


func _on_pending(product_id: String) -> void:
	if state == S.PURCHASING and _set_state(S.PENDING):
		_current_product = product_id
	else:
		ignored_callbacks += 1


func _on_cancelled(product_id: String) -> void:
	if state == S.PURCHASING or state == S.PENDING:
		_set_state(S.CANCELLED)
		purchase_cancelled.emit(product_id)
	else:
		ignored_callbacks += 1


func _on_failed(product_id: String, reason: String) -> void:
	if state == S.PURCHASING or state == S.PENDING:
		last_reason = reason
		_set_state(S.FAILED)
		purchase_failed.emit(product_id, reason)
	else:
		ignored_callbacks += 1


func _on_succeeded(evidence: GemPurchaseEvidence) -> void:
	if evidence.simulated:
		# The mock may only speak through a simulation adapter, and never reaches ledger/verifier/sink.
		if state == S.PURCHASING and adapter.is_simulation():
			_set_state(S.COMPLETED)
			purchase_completed.emit(evidence.product_id, true)
		else:
			ignored_callbacks += 1
		return
	_ingest(evidence)


func _on_unfinished(evidence: GemPurchaseEvidence) -> void:
	if evidence.simulated:
		ignored_callbacks += 1
		return
	_ingest(evidence)


func _on_finish_done(evidence_key: String, success: bool) -> void:
	if state != S.DELIVERING or _current == null or _current.key() != evidence_key:
		ignored_callbacks += 1
		return
	if success:
		ledger.mark_store_completed(evidence_key)
		var product := _current.product_id
		_current = null
		_set_state(S.COMPLETED)
		purchase_completed.emit(product, false)
		_next()
	else:
		_park(evidence_key, "finish_failed")


# --- pipeline ----------------------------------------------------------------------------------------------------

func _ingest(e: GemPurchaseEvidence) -> void:
	if not e.is_well_formed() or not GemPackCatalog.is_known(e.product_id):
		ignored_callbacks += 1
		if state == S.PURCHASING:
			last_reason = "unknown_product" if e.is_well_formed() else "malformed_evidence"
			_set_state(S.FAILED)
			purchase_failed.emit(e.product_id, last_reason)
		return
	var duplicate_of_current := _current != null and _current.key() == e.key()
	if duplicate_of_current and (state == S.VERIFYING or state == S.DELIVERING):
		ignored_callbacks += 1 # repeated store callback for the transaction already being processed
		return
	if ledger.has_entry(e.key()) and ledger.is_fulfilled(e.key()) and ledger.is_store_completed(e.key()):
		ignored_callbacks += 1 # fully done: never process (or credit) it again
		return
	if _current != null and not duplicate_of_current and not (state == S.PURCHASING or GemPurchaseState.is_resting(state)):
		if not _queue_has(e.key()):
			_queue.append(e)
		return
	var rec := ledger.record(e)
	if not rec["ok"]:
		ignored_callbacks += 1
		return
	_begin(e)


func _begin(e: GemPurchaseEvidence) -> void:
	_current = e
	_current_product = e.product_id
	if e.store_state == GemPurchaseEvidence.StoreState.PENDING:
		_set_state(S.PENDING) # pending never verifies, never delivers
	elif ledger.is_fulfilled(e.key()):
		_finish_stage(e)
	elif ledger.is_verified(e.key()):
		_deliver_stage(e)
	else:
		_verify_stage(e)


func _verify_stage(e: GemPurchaseEvidence) -> void:
	if not _set_state(S.VERIFYING):
		return
	if not verifier.is_authoritative():
		_park(e.key(), "verifier_not_authoritative")
		return
	_generation += 1
	var tree := Engine.get_main_loop() as SceneTree
	if tree != null:
		tree.create_timer(verify_timeout_sec).timeout.connect(_on_verify_timeout.bind(_generation))
	verifier.verify(e)


func _on_verification(result: GemVerificationResult) -> void:
	if state != S.VERIFYING or _current == null or result.evidence_key != _current.key():
		ignored_callbacks += 1
		return
	_generation += 1 # cancels the timeout
	var key := _current.key()
	match result.status:
		GemVerificationResult.Status.RETRYABLE:
			_park(key, result.reason if result.reason != "" else "verification_retryable")
		GemVerificationResult.Status.REJECTED:
			_fail_current("verification_rejected", true)
		GemVerificationResult.Status.VERIFIED:
			if ledger.mark_verified(key, result.product_id, result.transaction_ref):
				_deliver_stage(_current)
			else:
				_fail_current("verification_mismatch", false)


func _on_verify_timeout(generation: int) -> void:
	if generation != _generation or state != S.VERIFYING or _current == null:
		return
	_generation += 1
	_park(_current.key(), "verification_timeout")


func _deliver_stage(e: GemPurchaseEvidence) -> void:
	if not _set_state(S.DELIVERING):
		return
	var key := e.key()
	if ledger.is_fulfilled(key):
		_finish_stage(e)
		return
	if not ledger.can_fulfill(key):
		_fail_current("not_fulfillable", false)
		return
	var product := str(ledger.entry(key)["product_id"])
	var gems := GemPackCatalog.gems_for(product)
	if not sink.is_enabled() or gems <= 0:
		_park(key, "delivery_disabled")
		return
	match sink.deliver(key, product, gems):
		GemDeliverySink.Result.DELIVERED, GemDeliverySink.Result.ALREADY_DELIVERED:
			ledger.mark_fulfilled(key)
			_finish_stage(e)
		GemDeliverySink.Result.DISABLED:
			_park(key, "delivery_disabled")
		_:
			_park(key, "delivery_failed")


func _finish_stage(e: GemPurchaseEvidence) -> void:
	_set_state(S.DELIVERING)
	adapter.finish_transaction(e)


## Unresolved but not lost: keeps the evidence for retry, flags the ledger, never delivers.
func _park(key: String, reason: String) -> void:
	last_reason = reason
	ledger.set_recovery(key, true)
	if _set_state(S.RECOVERY_REQUIRED):
		recovery_required.emit(key, reason)


func _fail_current(reason: String, reject_in_ledger: bool) -> void:
	var product := _current.product_id if _current != null else _current_product
	if reject_in_ledger and _current != null:
		ledger.mark_rejected(_current.key())
	last_reason = reason
	_current = null
	_set_state(S.FAILED)
	purchase_failed.emit(product, reason)
	_next()


func _next() -> void:
	if _queue.is_empty() or not GemPurchaseState.is_resting(state):
		return
	_ingest(_queue.pop_front())


func _queue_has(key: String) -> bool:
	for q in _queue:
		if q.key() == key:
			return true
	return false


func _reject(product_id: String, reason: String) -> String:
	last_reason = reason
	purchase_rejected.emit(product_id, reason)
	return reason


func _set_state(new_state: GemPurchaseState.S) -> bool:
	if new_state == state:
		return true
	if not GemPurchaseState.can_transition(state, new_state):
		refused_transitions += 1
		push_warning("[Gems] refused purchase transition %s -> %s" % [GemPurchaseState.label(state), GemPurchaseState.label(new_state)])
		return false
	var old := state
	state = new_state
	state_changed.emit(old, new_state)
	return true
