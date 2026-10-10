extends Node
## App Store half of the store: godot-store-kit 1.5 (StoreKit 2, SwiftGodot, needs iOS 17),
## driven by class name through ClassDB so this compiles on every platform; the extension
## exists only in the iOS build (the ios-appstore CI job downloads the pinned v1.5.0 release into addons/godot_store_kit).
## Same signals/methods as play_billing_backend.gd. Every plugin signal is connected
## CONNECT_DEFERRED: SwiftGodot emits from Swift Tasks off the main thread, where
## add_child() is refused and UI rebuilt from the callback comes up empty.

const PLUGIN_CLASS := "GodotStoreKit"
const STATUS_OK := 0
const STATUS_PENDING := 2
const STATUS_CANCELLED := 3
## Plugin source (v1.5.0 updateProductStatus): purchased_transactions is emitted only when
## Transaction.currentEntitlements yielded at least one verified, non-revoked item. "Owns
## nothing", "still loading" and "refunded" are therefore indistinguishable, and silence is
## NEVER evidence of non-ownership: it is reported as an unconfirmed (non-authoritative) answer
## and the previously verified entitlement is kept. Only an explicit revoked_transactions item can revoke.
const RESTORE_SETTLE_SECONDS := 8.0
## AppStore.sync() can wait on an Apple ID prompt or the network; past this the restore is
## reported as failed (entitlement untouched) so the UI never stays busy forever.
const RESTORE_TIMEOUT_SECONDS := 45.0

signal state_changed
signal ownership_known(owned_ids: PackedStringArray, authoritative: bool)
signal purchase_failed(reason: String)
signal purchase_pending

var _kit: Object = null
var _prices := {}
var _owned := PackedStringArray()
var _purchasing := ""
## Instance copies so tests can shorten the clocks.
var restore_settle_seconds := RESTORE_SETTLE_SECONDS
var restore_timeout_seconds := RESTORE_TIMEOUT_SECONDS
var _restore_active := false
var _restore_token := 0


func is_available() -> bool:
	return ClassDB.class_exists(PLUGIN_CLASS) and ClassDB.can_instantiate(PLUGIN_CLASS)


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	_start()


func can_purchase(product_id: String) -> bool:
	return _kit != null and _prices.has(product_id)


func price(product_id: String) -> String:
	return str(_prices.get(product_id, ""))


func purchase(product_id: String) -> void:
	if not can_purchase(product_id):
		purchase_failed.emit("unavailable")
		return
	_purchasing = product_id
	_kit.call("purchase", product_id, [])


## Sync with the App Store, then read entitlements back through a fresh plugin object
## (the plugin only lists entitlements when it initialises).
func restore() -> void:
	if _kit == null:
		purchase_failed.emit("unavailable")
		_start()
		return
	if _restore_active:
		return
	_restore_active = true
	_restore_token += 1
	_restore_watchdog(_restore_token)
	_kit.call("restorePurchases")


func _restore_watchdog(token: int) -> void:
	await get_tree().create_timer(restore_timeout_seconds, true, false, true).timeout
	if token == _restore_token and _restore_active:
		_restore_active = false
		purchase_failed.emit("restore_failed")


## Signal wiring in one place so a replaced plugin instance can be detached: its late callbacks
## must not reach the new session (the Swift listener task outlives the GDScript reference).
func _handlers() -> Dictionary:
	return {
		"purchased_transactions": _on_purchased_transactions,
		"revoked_transactions": _on_revoked_transactions,
		"purchase_complete": _on_purchase_complete,
		"get_products_complete": _on_products,
		"restore_purchases_complete": _on_restore_complete,
	}


func _drop_kit() -> void:
	if _kit == null:
		return
	var handlers := _handlers()
	for sig in handlers:
		if _kit.has_signal(sig) and _kit.is_connected(sig, handlers[sig]):
			_kit.disconnect(sig, handlers[sig])
	_kit = null


func _start() -> void:
	if not is_available():
		return
	_kit = ClassDB.instantiate(PLUGIN_CLASS)
	if _kit == null:
		return
	var handlers := _handlers()
	for sig in handlers:
		_kit.connect(sig, handlers[sig], CONNECT_DEFERRED)
	var ids: Array[String] = [] # the plugin wants a typed String array
	for id in StoreConfig.product_ids():
		ids.append(id)
	_kit.call("initialize", ids)
	_kit.call("getProducts", ids)


func _on_products(status: int, products: Array) -> void:
	if status != STATUS_OK:
		push_warning("StoreManager/iOS: product query failed (status %d) - offline, wrong ID, or the Paid Apps Agreement is not Active." % status)
		return
	for product in products:
		if typeof(product) == TYPE_DICTIONARY and StoreConfig.sells(str(product.get("id", ""))):
			_prices[str(product["id"])] = str(product.get("displayPrice", ""))
	if _prices.is_empty():
		push_warning("StoreManager/iOS: no products returned - check App Store Connect IDs and the Paid Apps Agreement.")
	state_changed.emit()


## The account's whole current entitlement set (start-up, after a purchase, on push).
func _on_purchased_transactions(transactions: Array) -> void:
	var found := _ours_in(transactions)
	_restore_active = false
	if found.is_empty():
		return # nothing learned; never reported as "owns nothing"
	_owned = found
	if _owned.has(_purchasing):
		_purchasing = ""
	ownership_known.emit(_owned, true)


func _on_revoked_transactions(transactions: Array) -> void:
	var revoked := _ours_in(transactions)
	if revoked.is_empty():
		return
	var still := PackedStringArray()
	for id in _owned:
		if not revoked.has(id):
			still.append(id)
	_owned = still
	ownership_known.emit(_owned, true)


func _on_purchase_complete(status: int) -> void:
	var product := _purchasing
	_purchasing = ""
	match status:
		STATUS_OK:
			if product != "" and not _owned.has(product):
				_owned.append(product)
				ownership_known.emit(_owned, false)
		STATUS_CANCELLED:
			purchase_failed.emit("")
		STATUS_PENDING:
			purchase_pending.emit() # Ask to Buy: the transaction listener delivers it later
		_:
			purchase_failed.emit("failed")


func _on_restore_complete(status: int) -> void:
	if not _restore_active:
		return # late or duplicate callback
	if status != STATUS_OK:
		_restore_active = false
		purchase_failed.emit("restore_failed")
		return
	var token := _restore_token
	_drop_kit()
	_prices.clear()
	_start()
	await get_tree().create_timer(restore_settle_seconds, true, false, true).timeout
	if token != _restore_token or not _restore_active:
		return # an entitlement answer already concluded this restore, or a newer one began
	_restore_active = false
	ownership_known.emit(PackedStringArray(), false) # unconfirmed: keeps whatever was verified before


func _ours_in(transactions: Array) -> PackedStringArray:
	var out := PackedStringArray()
	for tx in transactions:
		if typeof(tx) != TYPE_DICTIONARY:
			continue
		var id := str(tx.get("productId", ""))
		if StoreConfig.sells(id) and not out.has(id):
			out.append(id)
	return out
