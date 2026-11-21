class_name GemEconomy
extends RefCounted
## The ONE place every gem number lives (D119). Gems are earned by play only (no purchase in this
## pass) and spent on Undo. SaveManager stores the balance; game.gd decides WHEN a reward is due
## (first clears only), this file decides HOW MUCH.

const STARTING_GEMS := 10
const UNDO_COST := 1

## First clear of a level (procedural or campaign); replays and post-NEW-GAME re-clears earn nothing.
const LEVEL_FIRST_CLEAR := 1
## Extra on that first clear when it earned 3 stars.
const THREE_STAR_BONUS := 1
## First completion of a daily puzzle date.
const DAILY_FIRST_CLEAR := 3
## Streak milestone: every STREAK_MILESTONE_DAYS consecutive days pays STREAK_MILESTONE_GEMS more.
const STREAK_MILESTONE_DAYS := 7
const STREAK_MILESTONE_GEMS := 10


static func level_reward(stars: int) -> int:
	return LEVEL_FIRST_CLEAR + (THREE_STAR_BONUS if stars >= 3 else 0)


static func daily_reward(streak: int) -> int:
	var bonus := STREAK_MILESTONE_GEMS if streak > 0 and streak % STREAK_MILESTONE_DAYS == 0 else 0
	return DAILY_FIRST_CLEAR + bonus
