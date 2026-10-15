class_name GemEconomy
extends RefCounted
## The ONE place the gem economy's numbers live. The wallet and the reward ledger are in SaveManager
## (gems / gem_rewarded_levels); gameplay code reads these constants and never hard-codes an amount.

## Gems for the FIRST completion of a normal procedural level or a campaign level. Tutorials, QA sandbox
## sessions (V3/Fusion/Selector/V5 TEST) and editor playtests award nothing.
const LEVEL_REWARD := 10
## Price of a paid Reset Moves paid with gems (the alternative is the rewarded ad).
const RESET_COST := 30
## Sanity ceiling for a loaded/earned balance (a hand-edited save cannot overflow UI or arithmetic).
const MAX_BALANCE := 999999999
## Price of a Hint paid with gems (the alternative is the rewarded ad). Charged only when a Hint can be granted.
const HINT_COST := 20
