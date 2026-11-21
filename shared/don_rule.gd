extends RefCounted
## When to stop doubling in Double or Nothing (Notion page 10).
##
## The score is set once after the first cycle (70000 minus 40000 per 10
## minutes of game time, at least 10, RoundManager.BeginScoreLerp) and doubles
## with every further cycle; a death loses everything. With about 99 % of the
## cycles won (simulator, AutoPlay v0.6.0) every doubling is worth x1.98 in
## expectation, so the stop is a matter of risk, not of expected value:
##
##   cycles   score (47000 after cycle 1)   survived
##   2        94 000                         98 %
##   5        752 000                        95 %
##   6        1 504 000                      94 %
##   10       24 064 000                     90 %
##
## Rule: with a target score (`--autoplay-don-target=N`) the bot doubles while
## the current score is below the target, otherwise it plays a fixed number of
## cycles (`--autoplay-don-cycles=N`, default 1).


## True if the bot should double after a won cycle.
## score: the score shown now (RoundManager.endscore), cycles_done: won cycles
## so far (including this one), target: 0 = no target.
static func should_double(score: int, cycles_done: int, cycles: int, target: int) -> bool:
	if target > 0:
		return score < target
	return cycles_done < cycles


## Number of cycles needed to reach the target from the score after cycle 1.
static func cycles_for_target(first_score: int, target: int) -> int:
	var n := 1
	var s := maxi(1, first_score)
	while s < target:
		s *= 2
		n += 1
	return n


## Chance to survive n cycles with a per-cycle win rate p.
static func survival(p: float, n: int) -> float:
	return pow(p, n)
