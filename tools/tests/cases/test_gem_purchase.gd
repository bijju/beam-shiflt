extends TestCase
## M2A secure gem-purchase architecture: catalog, state machine, coordinator, ledger, recovery, trust boundary.
## Nothing here credits SaveManager.gems; the fake sink counts in its own dictionary. See GEM_SHOP.md.

const D = preload("res://tools/tests/fakes/fake_gem_doubles.gd")
const S = GemPurchaseState.S
const V = GemVerificationResult.Status

const PRODUCT := "beamshift_gems_300"


func before_each() -> void:
	GemPurchaseCoordinator.reset_shared()


func after_each() -> void:
	GemPurchaseCoordinator.reset_shared()


# --- helpers -----------------------------------------------------------------------------------------------------

func _rig(authoritative := true, sink_enabled := true) -> Dictionary:
	var a := D.Adapter.new()
	var v := D.Verifier.new()
	v.authoritative = authoritative
	var k := D.Sink.new()
	k.enabled = sink_enabled
	var c := GemPurchaseCoordinator.new(a, v, k, GemTransactionLedger.new())
	return {"a": a, "v": v, "k": k, "c": c}


func _ev(txn := "GPA.1", product := PRODUCT, state := GemPurchaseEvidence.StoreState.PURCHASED) -> GemPurchaseEvidence:
	return GemPurchaseEvidence.make("android", product, txn, "token-" + txn, state)


## Drives a purchase request up to "store reports PURCHASED"; returns the evidence.
func _buy(r: Dictionary, txn := "GPA.1", product := PRODUCT) -> GemPurchaseEvidence:
	eq(r["c"].request_purchase(product), "")
	var e := _ev(txn, product)
	r["a"].purchase_succeeded.emit(e)
	return e


# --- 1-3 catalog -------------------------------------------------------------------------------------------------

func test_catalog_is_valid_and_maps_products_to_gems() -> void:
	eq(GemPackCatalog.validate(), PackedStringArray())
	eq(GemPackCatalog.gems_for("beamshift_gems_100"), 100)
	eq(GemPackCatalog.gems_for("beamshift_gems_300"), 300)
	eq(GemPackCatalog.gems_for("beamshift_gems_750"), 750)
	eq(GemPackCatalog.gems_for("beamshift_gems_1600"), 1600)
	eq(GemPackCatalog.gems_for("nope"), 0)
	ok(GemPackCatalog.PRICES_ARE_SAMPLES and not GemPackCatalog.STORE_REGISTERED)
	for p in GemPackCatalog.PACKS:
		ok(str(p["placeholder_price"]).begins_with("₹"), "reference prices stay sample text")


func test_catalog_rejects_duplicates_and_bad_entries() -> void:
	var dup: Array = [{"id": "beamshift_gems_100", "gems": 100}, {"id": "beamshift_gems_100", "gems": 200}]
	ok(GemPackCatalog.validate(dup).size() >= 1, "duplicate id")
	ok(GemPackCatalog.validate([{"id": "other_100", "gems": 100}]).size() >= 1, "bad prefix")
	ok(GemPackCatalog.validate([{"id": "beamshift_gems_5", "gems": 0}]).size() >= 1, "zero gems")
	ok(GemPackCatalog.validate([{"id": StoreConfig.NO_FORCED_ADS, "gems": 5}]).size() >= 1, "must not collide with the IAP")
	ok(not GemPackCatalog.is_known("beamshift_gems_999"))


# --- 5 state machine ---------------------------------------------------------------------------------------------

func test_state_table_allows_the_happy_path_and_refuses_shortcuts() -> void:
	for pair in [[S.IDLE, S.LOADING_PRODUCTS], [S.LOADING_PRODUCTS, S.READY], [S.READY, S.PURCHASING], [S.PURCHASING, S.VERIFYING],
			[S.VERIFYING, S.DELIVERING], [S.DELIVERING, S.COMPLETED], [S.VERIFYING, S.RECOVERY_REQUIRED], [S.PURCHASING, S.PENDING],
			[S.PENDING, S.VERIFYING], [S.RECOVERY_REQUIRED, S.VERIFYING], [S.COMPLETED, S.PURCHASING]]:
		ok(GemPurchaseState.can_transition(pair[0], pair[1]), "%s -> %s" % [GemPurchaseState.label(pair[0]), GemPurchaseState.label(pair[1])])
	for pair in [[S.PURCHASING, S.READY], [S.PENDING, S.DELIVERING], [S.PENDING, S.COMPLETED], [S.VERIFYING, S.COMPLETED],
			[S.VERIFYING, S.CANCELLED], [S.DELIVERING, S.PURCHASING], [S.LOADING_PRODUCTS, S.PURCHASING], [S.RECOVERY_REQUIRED, S.PURCHASING],
			[S.CANCELLED, S.COMPLETED], [S.COMPLETED, S.CANCELLED]]:
		ok(not GemPurchaseState.can_transition(pair[0], pair[1]), "refused %s -> %s" % [GemPurchaseState.label(pair[0]), GemPurchaseState.label(pair[1])])
	var r := _rig()
	r["c"].state = S.VERIFYING
	ok(not r["c"]._set_state(S.COMPLETED), "coordinator refuses an illegal jump")
	eq(r["c"].state, S.VERIFYING)
	eq(r["c"].refused_transitions, 1)


func test_full_verified_flow_with_test_doubles_delivers_once_and_completes() -> void:
	var r := _rig()
	var c: GemPurchaseCoordinator = r["c"]
	var seen: Array = []
	c.state_changed.connect(func(_o, n) -> void: seen.append(n))
	var e := _buy(r)
	eq(c.state, S.VERIFYING)
	eq(r["v"].submitted, [e.key()] as Array[String])
	r["v"].answer(V.VERIFIED, e)
	eq(c.state, S.COMPLETED)
	eq(seen, [S.PURCHASING, S.VERIFYING, S.DELIVERING, S.COMPLETED])
	eq(r["k"].credited[e.key()], 1)
	eq(r["k"].gems_total, 300, "quantity comes from the catalog")
	ok(c.ledger.is_fulfilled(e.key()) and c.ledger.is_store_completed(e.key()))
	eq(r["a"].finishes, [e.key()] as Array[String], "store completion only after delivery")


# --- 6-8 duplicate requests, cancellation, pending ---------------------------------------------------------------

func test_duplicate_requests_and_unknown_products_are_refused() -> void:
	var r := _rig()
	var c: GemPurchaseCoordinator = r["c"]
	var rejected: Array = []
	c.purchase_rejected.connect(func(id, why) -> void: rejected.append([id, why]))
	eq(c.request_purchase("beamshift_gems_999"), "unknown_product")
	eq(c.state, S.IDLE, "unknown product starts nothing")
	eq(c.request_purchase(PRODUCT), "")
	eq(c.request_purchase(PRODUCT), "busy")
	eq(c.request_purchase("beamshift_gems_100"), "busy")
	eq(r["a"].purchases, [PRODUCT] as Array[String], "the store was asked once")
	eq(rejected.size(), 3)
	eq(r["k"].gems_total, 0)


func test_cancel_and_store_failure_grant_nothing_and_allow_retry() -> void:
	var r := _rig()
	var c: GemPurchaseCoordinator = r["c"]
	c.request_purchase(PRODUCT)
	r["a"].purchase_cancelled.emit(PRODUCT)
	eq(c.state, S.CANCELLED)
	eq(c.request_purchase(PRODUCT), "", "can buy again after cancel")
	r["a"].purchase_failed.emit(PRODUCT, "network")
	eq(c.state, S.FAILED)
	eq(c.last_reason, "network")
	eq(r["k"].gems_total, 0)
	eq(c.ledger.size(), 0, "nothing recorded for cancel/failure")
	r["a"].purchase_cancelled.emit(PRODUCT) # stale callback while FAILED
	eq(c.state, S.FAILED)
	eq(c.ignored_callbacks, 1)


func test_pending_purchase_never_verifies_or_delivers_until_purchased() -> void:
	var r := _rig()
	var c: GemPurchaseCoordinator = r["c"]
	c.request_purchase(PRODUCT)
	r["a"].purchase_pending.emit(PRODUCT)
	eq(c.state, S.PENDING)
	eq(c.request_purchase(PRODUCT), "busy")
	eq(r["v"].submitted.size(), 0)
	eq(r["k"].gems_total, 0)
	var e := _ev("GPA.P")
	r["a"].purchase_succeeded.emit(e) # store moved PENDING -> PURCHASED
	eq(c.state, S.VERIFYING)
	r["v"].answer(V.VERIFIED, e)
	eq(c.state, S.COMPLETED)
	eq(r["k"].credited[e.key()], 1)


func test_pending_evidence_from_recovery_stays_pending_without_credit() -> void:
	var r := _rig()
	var c: GemPurchaseCoordinator = r["c"]
	r["a"].unfinished_found.emit(_ev("GPA.PEND", PRODUCT, GemPurchaseEvidence.StoreState.PENDING))
	eq(c.state, S.PENDING)
	eq(r["v"].submitted.size(), 0)
	eq(r["k"].gems_total, 0)
	r["a"].purchase_cancelled.emit(PRODUCT) # store dropped the pending purchase
	eq(c.state, S.CANCELLED)


# --- 9-10, 14 verification outcomes ------------------------------------------------------------------------------

func test_verification_timeout_parks_the_purchase_without_credit() -> void:
	var r := _rig()
	var c: GemPurchaseCoordinator = r["c"]
	c.verify_timeout_sec = 0.05
	var e := _buy(r)
	eq(c.state, S.VERIFYING)
	await runner.get_tree().create_timer(0.3).timeout
	eq(c.state, S.RECOVERY_REQUIRED)
	eq(c.last_reason, "verification_timeout")
	eq(r["k"].gems_total, 0)
	r["v"].answer(V.VERIFIED, e) # late answer after the timeout is ignored while parked
	eq(c.state, S.RECOVERY_REQUIRED)
	eq(r["k"].gems_total, 0)
	eq(c.request_purchase("beamshift_gems_100"), "recovery_pending", "no new purchase while one is unresolved")


func test_stale_timer_does_not_disturb_a_finished_purchase() -> void:
	var r := _rig()
	var c: GemPurchaseCoordinator = r["c"]
	c.verify_timeout_sec = 0.05
	var e := _buy(r)
	r["v"].answer(V.VERIFIED, e)
	eq(c.state, S.COMPLETED)
	await runner.get_tree().create_timer(0.2).timeout
	eq(c.state, S.COMPLETED)


func test_verification_rejection_fails_and_never_credits() -> void:
	var r := _rig()
	var c: GemPurchaseCoordinator = r["c"]
	var e := _buy(r)
	r["v"].answer(V.REJECTED, e)
	eq(c.state, S.FAILED)
	eq(r["k"].gems_total, 0)
	ok(not c.ledger.can_fulfill(e.key()))
	eq(c.ledger.unresolved_keys().size(), 0, "a rejected transaction is final")
	ok(r["a"].finishes.is_empty())


func test_mismatched_product_or_transaction_in_verification_is_rejected() -> void:
	var r := _rig()
	var c: GemPurchaseCoordinator = r["c"]
	var e := _buy(r)
	r["v"].answer(V.VERIFIED, e, "beamshift_gems_1600") # verifier says a bigger pack was sold
	eq(c.state, S.FAILED)
	eq(c.last_reason, "verification_mismatch")
	eq(r["k"].gems_total, 0)
	var r2 := _rig()
	var e2 := _buy(r2, "GPA.2")
	r2["v"].answer(V.VERIFIED, e2, "", "OTHER-TXN")
	eq(r2["c"].state, S.FAILED)
	eq(r2["k"].gems_total, 0)


func test_verification_for_a_different_transaction_is_ignored() -> void:
	var r := _rig()
	var c: GemPurchaseCoordinator = r["c"]
	_buy(r, "GPA.1")
	r["v"].answer(V.VERIFIED, _ev("GPA.OTHER"))
	eq(c.state, S.VERIFYING, "still waiting for its own answer")
	eq(c.ignored_callbacks, 1)
	eq(r["k"].gems_total, 0)


func test_unknown_product_evidence_never_grants_gems() -> void:
	var r := _rig()
	var c: GemPurchaseCoordinator = r["c"]
	c.request_purchase(PRODUCT)
	r["a"].purchase_succeeded.emit(_ev("GPA.X", "beamshift_gems_999999"))
	eq(c.state, S.FAILED)
	eq(c.last_reason, "unknown_product")
	eq(c.ledger.size(), 0)
	eq(r["v"].submitted.size(), 0)
	r["a"].unfinished_found.emit(_ev("GPA.Y", "evil_product"))
	eq(r["k"].gems_total, 0)


# --- 11 duplicate callbacks --------------------------------------------------------------------------------------

func test_duplicate_store_callbacks_deliver_exactly_once() -> void:
	var r := _rig()
	var c: GemPurchaseCoordinator = r["c"]
	var e := _buy(r)
	r["a"].purchase_succeeded.emit(e) # repeated while verifying
	r["a"].unfinished_found.emit(e)
	eq(r["v"].submitted.size(), 1)
	r["v"].answer(V.VERIFIED, e)
	r["v"].answer(V.VERIFIED, e) # repeated verifier answer
	r["a"].purchase_succeeded.emit(e) # repeated after completion
	r["a"].unfinished_found.emit(e)
	eq(c.state, S.COMPLETED)
	eq(r["k"].credited[e.key()], 1)
	eq(r["k"].gems_total, 300)
	ok(c.ignored_callbacks >= 4)


# --- 12 recovery -------------------------------------------------------------------------------------------------

func test_network_loss_then_recovery_delivers_once() -> void:
	var r := _rig()
	var c: GemPurchaseCoordinator = r["c"]
	var e := _buy(r)
	r["v"].answer(V.RETRYABLE, e, "", "", "network")
	eq(c.state, S.RECOVERY_REQUIRED)
	eq(c.last_reason, "network")
	eq(r["k"].gems_total, 0)
	eq(c.recover(), "")
	eq(c.state, S.VERIFYING, "held evidence re-submitted")
	eq(r["v"].submitted.size(), 2)
	r["v"].answer(V.VERIFIED, e)
	eq(c.state, S.COMPLETED)
	eq(r["k"].credited[e.key()], 1)
	eq(c.recover(), "")
	eq(c.state, S.COMPLETED, "nothing left to recover")


func test_app_closed_after_payment_recovers_from_the_store_listing() -> void:
	var r := _rig()
	var e := _buy(r)
	r["v"].answer(V.RETRYABLE, e)
	var saved := (r["c"] as GemPurchaseCoordinator).ledger.to_dict()
	# "restart": brand-new coordinator + ledger rebuilt from the saved schema; the store re-reports the purchase.
	var back := GemTransactionLedger.from_dict(saved)
	ok(back["ok"])
	var r2 := _rig()
	var c2: GemPurchaseCoordinator = r2["c"]
	c2.ledger = back["ledger"]
	eq(c2.state, S.IDLE)
	c2.notify_app_resumed()
	eq(r2["a"].queries, 1, "resume asks the store for unfinished purchases")
	r2["a"].unfinished_found.emit(_ev("GPA.1"))
	eq(c2.state, S.VERIFYING)
	r2["v"].answer(V.VERIFIED, _ev("GPA.1"))
	eq(c2.state, S.COMPLETED)
	eq(r2["k"].credited["android|GPA.1"], 1)


func test_crash_after_delivery_before_store_completion_never_credits_twice() -> void:
	var r := _rig()
	r["a"].auto_finish = false
	var c: GemPurchaseCoordinator = r["c"]
	var e := _buy(r)
	r["v"].answer(V.VERIFIED, e)
	eq(c.state, S.DELIVERING, "waiting for the store to finish the transaction")
	eq(r["k"].credited[e.key()], 1)
	r["a"].finish_done.emit(e.key(), false) # consume / finish failed
	eq(c.state, S.RECOVERY_REQUIRED)
	eq(c.last_reason, "finish_failed")
	ok(c.ledger.is_fulfilled(e.key()) and not c.ledger.is_store_completed(e.key()))
	r["a"].auto_finish = true
	c.recover()
	eq(c.state, S.COMPLETED)
	eq(r["k"].credited[e.key()], 1, "recovery only finished the store transaction")
	eq(r["v"].submitted.size(), 1, "no re-verification of a fulfilled purchase")
	# the same crash across a restart
	var r2 := _rig()
	r2["a"].auto_finish = false
	var e2 := _buy(r2, "GPA.2")
	r2["v"].answer(V.VERIFIED, e2)
	var ledger_after_crash: GemTransactionLedger = (GemTransactionLedger.from_dict(r2["c"].ledger.to_dict()))["ledger"]
	var r3 := _rig()
	var c3: GemPurchaseCoordinator = r3["c"]
	c3.ledger = ledger_after_crash
	r3["a"].unfinished_found.emit(_ev("GPA.2"))
	eq(c3.state, S.COMPLETED)
	eq(r3["k"].gems_total, 0, "a new process must not deliver the already-fulfilled purchase again")


func test_busy_second_transaction_is_queued_and_processed_after_the_first() -> void:
	var r := _rig()
	var c: GemPurchaseCoordinator = r["c"]
	var e1 := _buy(r, "GPA.1")
	var e2 := _ev("GPA.2", "beamshift_gems_100")
	r["a"].unfinished_found.emit(e2)
	r["a"].unfinished_found.emit(e2)
	eq(c._queue.size(), 1, "deduplicated")
	r["v"].answer(V.VERIFIED, e1)
	eq(c.state, S.VERIFYING, "second transaction now verifying")
	r["v"].answer(V.VERIFIED, e2)
	eq(c.state, S.COMPLETED)
	eq(r["k"].gems_total, 400)


# --- 13 ledger ---------------------------------------------------------------------------------------------------

func test_ledger_is_idempotent_and_never_stores_raw_proof() -> void:
	var l := GemTransactionLedger.new()
	var e := _ev("GPA.L")
	ok(l.record(e)["ok"])
	ok(l.record(e)["duplicate"], "second record is a duplicate")
	eq(l.size(), 1)
	ok(l.entry(e.key())["proof_ref"] != "" and l.entry(e.key())["proof_ref"] != e.proof)
	ok(not JSON.stringify(l.to_dict()).contains(e.proof), "raw token never persisted")
	ok(not l.can_fulfill(e.key()), "unverified cannot be fulfilled")
	ok(not l.mark_fulfilled(e.key()))
	ok(l.mark_verified(e.key(), PRODUCT, "GPA.L"))
	ok(l.mark_fulfilled(e.key()))
	ok(not l.mark_fulfilled(e.key()), "second fulfilment refused")
	l.record(e)
	ok(l.is_fulfilled(e.key()), "a repeated record never resets the entry")
	eq(l.unresolved_keys().size(), 1, "fulfilled but not store-completed")
	l.mark_store_completed(e.key())
	eq(l.unresolved_keys().size(), 0)
	eq(l.entry(e.key())["gems"], 300)


func test_ledger_refuses_bad_evidence_and_bad_saved_data() -> void:
	var l := GemTransactionLedger.new()
	ok(not l.record(_ev("T", "unknown"))["ok"])
	ok(not l.record(GemPurchaseEvidence.make("android", PRODUCT, ""))["ok"])
	eq(l.size(), 0)
	ok(not GemTransactionLedger.from_dict({"schema": 99, "entries": {}})["ok"])
	ok(not GemTransactionLedger.from_dict({"schema": 1, "entries": {"k": {"product_id": PRODUCT, "gems": 999999}}})["ok"], "tampered quantity")
	ok(not GemTransactionLedger.from_dict({"schema": 1, "entries": {"k": {"product_id": "evil", "gems": 5}}})["ok"])
	var good := GemTransactionLedger.new()
	good.record(_ev("A"))
	var round := GemTransactionLedger.from_dict(good.to_dict())
	ok(round["ok"] and round["ledger"].has_entry("android|A"))


# --- 15 production defaults credit nothing -----------------------------------------------------------------------

func test_production_defaults_cannot_credit_gems() -> void:
	SaveManager.gems = 41
	var a := D.Adapter.new()
	var c := GemPurchaseCoordinator.new(a) # unconfigured verifier + disabled sink
	var e := _buy({"c": c, "a": a})
	eq(c.state, S.RECOVERY_REQUIRED)
	eq(c.last_reason, "verifier_not_authoritative")
	ok(not c.verifier.is_authoritative() and not c.sink.is_enabled())
	eq(SaveManager.gems, 41)
	ok(not c.ledger.is_fulfilled(e.key()))
	# even a verified answer cannot deliver through the default sink
	var v := D.Verifier.new()
	var c2 := GemPurchaseCoordinator.new(D.Adapter.new(), v)
	var a2: D.Adapter = c2.adapter
	c2.request_purchase(PRODUCT)
	var e2 := _ev("GPA.D")
	a2.purchase_succeeded.emit(e2)
	v.answer(V.VERIFIED, e2)
	eq(c2.state, S.RECOVERY_REQUIRED)
	eq(c2.last_reason, "delivery_disabled")
	ok(not c2.ledger.is_fulfilled(e2.key()))
	eq(SaveManager.gems, 41)
	eq(GemDeliverySinkDisabled.new().deliver("k", PRODUCT, 300), GemDeliverySink.Result.DISABLED)
	var unconf := GemPurchaseVerifierUnconfigured.new()
	var got: Array = []
	unconf.verification_finished.connect(func(res) -> void: got.append(res))
	unconf.verify(e)
	eq(got[0].status, V.RETRYABLE, "the default verifier can never say VERIFIED")


func test_disabled_adapters_fail_safely_and_mock_success_is_not_a_purchase() -> void:
	for a in [GemStoreAdapter.new(), GemStoreAdapterAndroid.new(), GemStoreAdapterIOS.new()]:
		var c := GemPurchaseCoordinator.new(a)
		ok(not a.is_enabled() and not a.is_simulation())
		c.load_products()
		eq(c.state, S.FAILED)
		eq(c.request_purchase(PRODUCT), "billing_disabled")
		eq(c.state, S.FAILED)
		eq(c.ledger.size(), 0)
	ok(GemStoreAdapter.create_for(GemPurchaseBackendUnavailable.new(), "Android") is GemStoreAdapterAndroid)
	ok(GemStoreAdapter.create_for(GemPurchaseBackendUnavailable.new(), "iOS") is GemStoreAdapterIOS)
	ok(not (GemStoreAdapter.create_for(GemPurchaseBackendUnavailable.new(), "Windows") is GemStoreAdapterMock))
	var sim := GemPurchaseBackendSim.new()
	var m := GemStoreAdapter.create_for(sim, "Windows")
	ok(m is GemStoreAdapterMock)
	# mock success: COMPLETED but no ledger, no verification, no delivery even with an enabled sink + authoritative verifier
	var v := D.Verifier.new()
	var k := D.Sink.new()
	var c := GemPurchaseCoordinator.new(m, v, k)
	c.load_products()
	eq(c.state, S.READY)
	eq(c.request_purchase(PRODUCT), "")
	eq(c.request_purchase(PRODUCT), "busy")
	sim.finish(true)
	eq(c.state, S.COMPLETED)
	eq(c.ledger.size(), 0)
	eq(v.submitted.size(), 0)
	eq(k.gems_total, 0)
	# a simulated claim from a non-simulation adapter is ignored
	var real := D.Adapter.new()
	var c2 := GemPurchaseCoordinator.new(real, v, k)
	c2.request_purchase(PRODUCT)
	var fake := _ev("sim")
	fake.simulated = true
	real.purchase_succeeded.emit(fake)
	eq(c2.state, S.PURCHASING)
	eq(k.gems_total, 0)


# --- shop integration --------------------------------------------------------------------------------------------

func test_coordinator_survives_the_shop_closing_mid_purchase() -> void:
	var online := InternetManager.is_online
	var gate := InternetManager.gate_passed
	InternetManager.is_online = true
	InternetManager.gate_passed = true
	var backend := GemPurchaseBackendUnavailable.new()
	var c1 := GemPurchaseCoordinator.acquire(backend, "Android")
	var a := D.Adapter.new()
	var shop_like := GemPurchaseCoordinator.new(a, D.Verifier.new(), D.Sink.new())
	GemPurchaseCoordinator._shared = shop_like
	shop_like.request_purchase(PRODUCT)
	ok(GemPurchaseCoordinator.acquire(backend, "Android") == shop_like, "in-flight coordinator is reused by a reopened shop")
	a.purchase_cancelled.emit(PRODUCT)
	ok(GemPurchaseCoordinator.acquire(backend, "Android") != shop_like, "a finished one is replaced")
	ok(c1 != null)
	InternetManager.is_online = online
	InternetManager.gate_passed = gate


func test_shop_taps_are_serialised_by_the_coordinator() -> void:
	var online := InternetManager.is_online
	var gate := InternetManager.gate_passed
	InternetManager.is_online = true
	InternetManager.gate_passed = true
	var holder := Control.new()
	runner.add_child(holder)
	var shop := GemShop.open(holder, GemPurchaseBackend.create("Android"))
	await frames(2)
	eq(shop.coordinator.state, S.FAILED, "disabled store: load_products failed safely")
	shop._on_pack_pressed(PRODUCT)
	await frames(1)
	ok(shop.has_checkout())
	ok(shop.coordinator.ledger.size() == 0)
	shop.free()
	GemShop._instance = null
	holder.queue_free()
	InternetManager.is_online = online
	InternetManager.gate_passed = gate


# --- 17-18, 20 regressions and static guards ---------------------------------------------------------------------

func test_existing_monetization_constants_are_unchanged() -> void:
	eq(StoreConfig.product_ids(), PackedStringArray([StoreConfig.NO_FORCED_ADS]), "only the No Forced Ads IAP is registered")
	eq(StoreConfig.NO_FORCED_ADS, "beamshift_no_forced_ads")
	eq(GemEconomy.HINT_COST, 20)
	eq(GemEconomy.RESET_COST, 30)
	eq(GemEconomy.LEVEL_REWARD, 10)
	for id in GemPackCatalog.product_ids():
		ok(not StoreConfig.sells(id))


func test_purchase_pipeline_has_no_billing_calls_secrets_wallet_or_prices() -> void:
	var files := ["gem_purchase_coordinator", "gem_purchase_state", "gem_purchase_evidence", "gem_verification_result", "gem_purchase_verifier",
			"gem_purchase_verifier_unconfigured", "gem_delivery_sink", "gem_delivery_sink_disabled", "gem_transaction_ledger", "gem_store_adapter",
			"gem_store_adapter_android", "gem_store_adapter_ios", "gem_store_adapter_mock"]
	var banned := ["SaveManager", "StoreManager", "AdManager", "ClassDB", "Engine.get_singleton", "HTTPRequest", "HTTPClient", "OS.shell_open",
			"api_key", "API_KEY", "secret", "password", "private_key", "BEGIN PRIVATE", "service_account", "placeholder_price", "gems +=", "award_level_gems", "spend_gems"]
	for f in files:
		var code := ""
		for line in FileAccess.get_file_as_string("res://scripts/store/%s.gd" % f).split("\n"):
			var t := line.strip_edges()
			if not t.begins_with("#"):
				code += line + "\n"
		for b in banned:
			ok(not code.contains(b), "%s must not contain %s" % [f, b])
	# the existing IAP path must not know about gem purchases
	for f in ["store_manager", "play_billing_backend", "store_kit_backend", "store_config"]:
		var path := "res://scripts/%s/%s.gd" % ["managers" if f == "store_manager" else "store", f]
		var code := FileAccess.get_file_as_string(path)
		ok(not code.contains("GemPurchase") and not code.contains("GemStoreAdapter") and not code.contains("GemPackCatalog"), path)
	# only the coordinator may touch the delivery sink or ledger fulfilment
	for path in ["res://scripts/ui/gem_shop.gd", "res://scripts/gameplay/game.gd", "res://scripts/ui/main_menu.gd", "res://scripts/ui/hint_ad_dialog.gd"]:
		var code := FileAccess.get_file_as_string(path)
		ok(not code.contains(".deliver(") and not code.contains("mark_fulfilled") and not code.contains("GemDeliverySink"), path)
