class_name GemPackCatalog
extends RefCounted
## M1 Gem Shop catalog. PROPOSED ids, quantities and reference prices (not approved, not configured in any store).
## Deliberately NOT in StoreConfig: StoreManager queries every StoreConfig product, and these must not reach a store yet.
## Reference prices are placeholders for layout only; M3/M4 replace them with localized strings from Play Billing /
## StoreKit through GemPurchaseBackend.localized_price().

const STARTER := "beamshift_gems_100"
const EXPLORER := "beamshift_gems_300"
const POWER := "beamshift_gems_750"
const MEGA := "beamshift_gems_1600"

## `badge` is a shop-design label, not a sales claim. `placeholder_price` is display-only sample text.
const PACKS: Array[Dictionary] = [
	{"id": STARTER, "name": "Starter Pack", "gems": 100, "badge": "", "placeholder_price": "₹29"},
	{"id": EXPLORER, "name": "Explorer Pack", "gems": 300, "badge": "", "placeholder_price": "₹79"},
	{"id": POWER, "name": "Power Pack", "gems": 750, "badge": "POPULAR", "placeholder_price": "₹179"},
	{"id": MEGA, "name": "Mega Pack", "gems": 1600, "badge": "BEST VALUE", "placeholder_price": "₹349"},
]


## M2A: the products are PROPOSED and not registered in Google Play Console / App Store Connect. Flip only when they are.
const STORE_REGISTERED := false
## Every `placeholder_price` is display-only sample text. No logic may read it (a test scans the purchase scripts);
## the amount charged is always the store's, and the gems granted always come from `gems` below via gems_for().
const PRICES_ARE_SAMPLES := true
const ID_PREFIX := "beamshift_gems_"


static func product_ids() -> PackedStringArray:
	var ids := PackedStringArray()
	for p in PACKS:
		ids.append(p["id"])
	return ids


static func pack(product_id: String) -> Dictionary:
	for p in PACKS:
		if p["id"] == product_id:
			return p
	return {}


static func is_known(product_id: String) -> bool:
	return not pack(product_id).is_empty()


## Gems a verified purchase of `product_id` is worth; 0 for an unknown id. The ONLY source of a delivery quantity -
## never taken from store evidence, a client message or a displayed price.
static func gems_for(product_id: String) -> int:
	return int(pack(product_id).get("gems", 0))


## Problems with `packs` (default: the live catalog); empty when valid. Rejects duplicate ids, bad ids/quantities.
static func validate(packs: Array = PACKS) -> PackedStringArray:
	var problems := PackedStringArray()
	var seen := {}
	for p in packs:
		var id := str(p.get("id", ""))
		if id == "" or not id.begins_with(ID_PREFIX):
			problems.append("bad product id '%s'" % id)
		if seen.has(id):
			problems.append("duplicate product id '%s'" % id)
		seen[id] = true
		if int(p.get("gems", 0)) <= 0:
			problems.append("%s: gems must be > 0" % id)
		if StoreConfig.sells(id):
			problems.append("%s must not be in StoreConfig before M2B" % id)
	return problems
