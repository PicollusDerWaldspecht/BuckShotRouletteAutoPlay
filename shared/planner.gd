extends RefCounted
## Expectimax search over the current round (Notion page 10).
##
## Player nodes take the best action, chance nodes average over the outcomes
## of GameModel (medicine) and DealerModel (coin flips, medicine, phone). The
## search runs until the round ends; round ends are scored on the scale of the
## batch outcome (see "Round ends").
## Identical states are cached. Node budget (max_nodes): every root action gets
## a fair share of what is left, so late actions are not starved. A state past
## the budget is not scored as a round end but by the rest of the round played
## with shots only (still against the full dealer model): a line the player can
## always play, so the value is a lower bound of the true one (the result is
## then approximate). Cut values are cached like the others, so a later root
## action can still meet one.
## Inside the tree the moves are tried in a promising order (see _ordered()), so
## that under the budget the strong lines are searched fully first; without a
## cut the order does not change any value.
## Heavy tables: if the search is cut while only the slots make magnifier /
## phone relevant (no dealer adrenaline), it is repeated without them (much
## smaller tree): once as is and once after the needed discards (minus their
## time). The best of the three results is played - all are values of lines the
## bot can play, so this only replaces a weak bound by a better one.
##
## Magnifying glass and burner phone give the bot nothing it does not already
## know, so the search ignores them, except when using one can matter:
## - the next handout will not fit (slots): using one frees a slot. The search
##   weighs the slot (next handout in item_score()) against the time it costs, so
##   it does not discard when the batch is won this round anyway (the items are
##   gone then) and discards when the round ends with the slots still needed.
## - the dealer holds adrenaline: he steals the first fitting player item in
##   table order, so using one changes what he steals.
## Within one own turn (the player's actions between two dealer turns) it does
## not matter when such an item is used: same time, same state afterwards, and
## the dealer only acts after the turn. So in the search they are only offered
## at the start of an own turn (state flag "seq_start"): at the root, right
## after a dealer turn, after a chance outcome (expired medicine: the discard
## may depend on it) and right after a root action - the bot decides again at
## its next real decision, so the values of all root actions stay exact.
##
## Round ends: WIN is the batch won, a death is LOSS (Double or Nothing:
## death_don). A round end is scored on the same scale, as the batch outcome
## it leads to: D + (WIN - D) * P(batch won), minus the time to the end of the
## batch. So every line is worth an affine function of its chance to win the
## batch, and a death risk inside the round is weighed against the real chance
## of the safe line (v0.6.3 scored round ends with a linear heuristic, 0-300,
## although they win the batch 90-99.9 % of the time: risky lines to a won
## batch looked far better than they are). P(batch won):
## - certain win: the player opens every round and knows every shell, and every
##   round has at least one live. So a round that ends with the player alive and
##   the dealer on 1 HP (2 HP if the player holds a saw) is a won batch: blanks
##   at himself, the first live at the dealer, before the dealer ever acts.
##   P = 1, minus the time of the next round's opening.
## - any other round end: a logistic curve, fitted with tests/simulate.gd calib /
##   cvar (the rest of the batch played from many round ends and from paired
##   variants of them, see ROUND_END_FIT), minus the time the rest of the batch
##   takes (rest_seconds(): in batch 2 and the final showdown by the dealer's HP,
##   measured the same way, REST_B2 / REST_FS; else a fixed REST_SECONDS).
##   Batch 2: the player's HP, the dealer's HP as a table (a saw doubles a live,
##   so the steps are uneven) and the items of both sides by type with the next
##   handout (item_logit()). Final showdown: the player's HP, the dealer's HP as
##   a table (there he is beaten at 2 HP, his wire), item_score() (items on both
##   sides, next handout) and the player's beers. Batch 1 (no items) and Double
##   or Nothing: the player's and the dealer's HP, item_score() and the player's
##   beers.
##
## Dominated move: expired medicine on the last shell, own or stolen with
## adrenaline (if the slots are not short). Its effect only reaches the next
## round, which starts with the player's own turn - the same gamble is still
## there, with the new shells known. So the search leaves it out.
##
## Time: every action costs its game time (weights.time per second, player
## and dealer actions, durations measured in the recorded games). Among equally
## safe lines the faster one wins, e.g. the saw before a live shot that wins the
## batch anyway, and no-op items (cigarettes at full HP) are left alone.
##
## Items: in batch 2 every item type has a value of its own, on both sides
## (item_logit(), ROUND_END_FIT): what one item more or less does to the batch
## outcome, measured with paired variants of round ends. Elsewhere they count
## through item_score(): each further copy of the same item counts less
## (item_decay), the dealer's against us. In both the next handout counts: every
## item that will fit is worth what one more item drawn from the current pool
## adds (uniform over item types below their maximum, ItemManager.GrabItem). So
## free slots have value: to make room the search may use up its least valuable
## item (in the normal game rarely a beer, which counts for about an HP or more
## there), and in Double or Nothing holding a type at its maximum (taking it out
## of the pool) is rewarded.
##
## Trace (tools/explain): with `trace` set, the search reports every search,
## action, outcome and state node to that object (tools/explain/
## trace_recorder.gd), so the explainer can show why a move wins. The hooks only
## pass values the search computes anyway; with `trace` null (always in the
## game) each costs one null check. tests/run_tests.gd ("trace") checks that
## decisions, values and node counts are the same with and without it.

const GM = preload("game_model.gd")
const DM = preload("dealer_model.gd")

const WIN := 1000.0
const LOSS := -1000.0
const NO_EFFECT_ITEMS := [GM.ITEM_MAGNIFIER, GM.ITEM_PHONE]

## Weights of item_score() and the time / death values. The item weights were
## tuned with tools/simulate.ps1 -Mode tune (21.11.2026, coordinate search,
## seed 3; fresh seed 21: SCORE 2.26 -> 2.09), together with HP weights that the
## fitted batch win curve replaced in v0.6.4 (ROUND_END_FIT; refit it after
## changing these).
var weights := {
	"dealer_items": -0.6,     # dealer items count against us, but he uses them badly
	"item_decay": 0.6,        # value factor for every further copy of an item
	"next_handout": 1.5,      # weight of the expected value of the next handout (tuned, was 1.0)
	# Cost per second of game time (player and dealer actions, see
	# ACTION_SECONDS). Replaces the old item_use tie-break (0.1 per item):
	# with a certain win every path is worth WIN, so the fastest one wins
	# instead of the one with the fewest items (which often skipped the saw).
	"time": 0.02,
	# Item prognosis for the dealer: his next handout (same count, his own pool
	# and free slots) counts against us like the items he already holds.
	# 0 = off (v0.3.0 behaviour). Checked on fresh seeds 31 and 41 (400 attempts):
	# SCORE 1.74 -> 1.65 and 2.13 -> 2.08 with 1.0; 2.0 was no better than off.
	"dealer_handout": 1.0,
	# Score of the player's death in Double or Nothing (normal game: LOSS).
	# Since round ends are on the batch scale (v0.6.4), every value is
	# D + (WIN - D) * P(batch won) - time, so D no longer sets the risk attitude
	# (that is P itself), only the exchange rate of time: 1 % batch win chance
	# = 40 points = 2000 s in DoN, 20 points = 1000 s in the normal game.
	# (v0.6.3 death analysis, with round ends on the heuristic scale: deaths
	# 2 -> 1 (seed 61) and 4 -> 2 (seed 71) with -3000 instead of -1000.)
	"death_don": -3000.0,
}
## Item maxima per side (amount_main / amount_active in DoN), Notion page 4.
const ITEM_MAX_NORMAL := {
	GM.ITEM_HANDSAW: 8, GM.ITEM_MAGNIFIER: 8, GM.ITEM_BEER: 8, GM.ITEM_CIGARETTES: 2, GM.ITEM_HANDCUFFS: 8,
}
const ITEM_MAX_DON := {
	GM.ITEM_HANDSAW: 3, GM.ITEM_MAGNIFIER: 3, GM.ITEM_BEER: 2, GM.ITEM_CIGARETTES: 1, GM.ITEM_HANDCUFFS: 1,
	GM.ITEM_MEDICINE: 1, GM.ITEM_PHONE: 1, GM.ITEM_ADRENALINE: 2, GM.ITEM_INVERTER: 8,
}
## Game seconds per action, measured in the recorded games
## (testdata/playtests, decision to next decision, divided out by time_scale).
const SHOT_SECONDS := 10.5          # any shot, player or dealer
## Game seconds from a round end to the dealer's death in the next round when
## that is certain: round change plus the opening shots, median of the 40 round
## changes in testdata/playtests (24-79 s). Keeps a win in this round ahead of
## a certain win in the next one.
const NEXT_ROUND_WIN_SECONDS := 50.0
## Game seconds from any other round end to the end of the batch (round change
## and at least one more round, v0.6.4) in Double or Nothing and batch 1 of the
## normal game; keeps a certain win ahead of a round end that is almost one.
## Batch 2 and the final showdown have measured times by the dealer's HP
## (REST_B2 / REST_FS).
const REST_SECONDS := 90.0
## P(batch won) at a round end that is not a certain win, a logistic curve.
## Double or Nothing ("don") and batch 1 ("normal"; 2 HP, no items): logit = a +
## b * item_score() + c * player HP + d * dealer HP + e * beers in the player's
## items, [a, b, c, d, e] (v0.6.5, 22.11.2026: calib only, 3902 DoN / 10784
## normal round ends, 261 / 2545 batches lost; seeds 1001-1016, 1101-1115,
## 1201-1208, 3201-3220 / 2001-2016, 2101-2116, 4101-4112, played by v0.6.4 and
## its development version). Double or Nothing: b, c, d, e from both data sets,
## a on the level of the v0.6.4 games (a joint fit with an extra intercept for
## them: +0.49); the games of v0.6.5 lie on the same level (paired difference
## +0.00, 95 % interval -0.15 to +0.16). There the beer term is worth about
## 0.5 HP (a first beer with its item value 0.75 HP); taking one beer away at
## 1-2 HP costs 1.1 % of the batches, as the curve says.
## Final showdown ("final_showdown", v0.6.6, 24.11.2026): logit = a + items *
## item_score() + hp * player HP + dealer_hp[dealer HP] + beer * beers;
## dealer_hp a table (index = his HP, the last entry counts for any higher HP;
## 3 HP and below are 0): a saw doubles a live, and in the final showdown he is
## beaten at 2 HP (his wire), so his HP counts in sawed lives - a dealer on 6 HP
## needs as many sawed lives as one on 5. The final showdown part of one fit
## over the normal game (per stage an intercept and the dealer's HP as a table,
## common slopes for item_score(), HP and beers) on 14873 calib round ends
## (games of v0.6.5, v0.6.4 and its development version; seeds 2001-2016,
## 2101-2116, 4101-4112) and 49470 cvar rows (games of v0.6.5, seeds
## 9601-9628). At 1 HP: 5 -> 6 dealer HP costs 0.04 of the batches (v0.6.5's
## linear curve 0.19, this one 0.05), 4 -> 5 0.22 (0.16 / 0.23), so the bot no
## longer risks the round to bring him below 6 HP.
## Batch 2 ("batch2", v0.6.7): logit = a + hp * player HP + dealer_hp[dealer
## HP] + item_logit() of both sides' items (the player's with the values
## "player", the dealer's with "dealer"); dealer_hp a table (3 and 4 HP against
## 2). Item values in logit units: beer per beer; cigarettes [one that can still
## heal HP that is missing, one that cannot]; handcuffs and saw for the first
## copy, each further one ITEM_COPY_DECAY times the one before; magnifying glass
## (the player's 0: the search never uses it but to free a slot, and its slot
## counts through the next handout).
## Fitted with tests/simulate.gd calibfit on two kinds of rows:
## - calib: every round end of the planner's games that is not a certain win,
##   played on 8 times, and (most seeds) the same end with less player HP;
## - cvar: the same end with the player on 1 HP and on 2 HP (batch 2) / 3 HP
##   (final showdown), each also with one player or dealer item less and one
##   more of every type that still fits, and with the dealer 1 HP lower /
##   higher, played on 12 times with the same random numbers.
## The slopes come only from the differences within a round end (every round
## end gets an intercept of its own, profiled out; its rows share the random
## numbers) - what the search compares. A joint fit over the rows mixes in how
## the games got to a state (a joint per-type fit made the player's magnifier,
## worthless in the paired variants, worth something negative). Then the
## intercept and HP slope on the round ends of the curve's own games (the fixed
## point: the play changes which states it reaches and how it uses its items),
## the other terms as fitted.
## Data (24.11.2026): calib round ends of v0.6.5, v0.6.4 and its development
## version (seeds 2001-2016, 2101-2116, 4101-4112, 5101-5108, 4301-4308) and of
## this curve's first version (4401-4408), cvar rows of v0.6.5 (seeds
## 9601-9628, 5201-5212), of v0.6.6 with the "more" variants (9801-9828) and of
## the first version (9831-9846); in batch 2 and the final showdown together
## 23059 calib and 157192 cvar rows, 121023 batches lost (calibfit fits both
## stages; the final showdown's per-type part is not used, see below).
## The first version (one decay 0.45, the handout linear in the draws) held on
## its own games in batch 2 (paired differences sum of z^2 100 over 42 kinds,
## v0.6.6's curve 598), but they showed that a second pair of handcuffs is worth
## almost nothing (adding one: 0.002 of the batches, it said 0.004; in the final
## showdown one of two pairs less: 0.002, it said 0.025), hence the steep decay
## and the handout as the exact expectation of the draws (each type's count
## binomial); its own games lie +0.10 above the older ones in batch 2.
## Against v0.6.6's curve, held out one seed at a time (both stages, levels over
## all rows): calib log-likelihood +701, cvar +14566, sum of z^2 of the paired
## differences over 90 kinds 6444 -> 263.
## Batch 2: the first pair of handcuffs counts 4.8 (3.5 HP: with the shells
## known, skipping a dealer turn is strong), a beer 1.8 (1.3 HP), a cigarette that
## can still heal 1.5 (1.1 HP), a saw 0.9 (0.7 HP); the dealer's saw -1.1, his
## cigarettes -0.6, handcuffs and magnifier -0.4, his beer +0.1 (he racks shells
## he does not know). One own item (not a magnifier) less at 1 HP costs 0.079 of
## the batches (v0.6.5's curve 0.040, this one 0.076); one dealer magnifier more
## 0.012 (0.001 / 0.014), his handcuffs 0.008 (0.029 / 0.008).
## Not used in the final showdown: the same per-type form there (fixed point on
## its own games: calib O/E 0.98, paired differences sum of z^2 39 over 42
## kinds, v0.6.6's curve 126; rollouts from 1-HP copies of real decisions -0.21
## +- 0.07 deaths per 1000 such decisions) undervalues round ends at 1 HP against
## a dealer on 5-6 HP with few useful items (in the test case about 0.7 logit
## too low: the logit-additive item values carry too much of the level) and
## takes the 50 % death of the 1-HP v 6 test case to keep a beer (800 paired
## rollouts: 0.415 against 0.521 for the safe line).
## Known misfit (batch 2): at 1 HP the first pair of handcuffs counts a little
## too much when taken away (paired: 0.095 of the batches, the curve 0.111).
const ROUND_END_FIT := {
	"don": [2.7779, 0.08713, 1.4953, -1.0852, 0.7749],
	"normal": [3.4242, 0.05730, 1.1884, -1.0929, 1.0457],
	"batch2": {"a": -0.5110, "hp": 1.3658, "dealer_hp": [0.0, 0.0, 0.0, -1.6875, -2.6765],
		"player": {"beer": 1.8283, "cigarettes": [1.4940, 1.1708], "handcuffs": 4.8020, "handsaw": 0.9280, "magnifying glass": 0.0000},
		"dealer": {"beer": 0.1075, "cigarettes": [-0.5974, -0.6189], "handcuffs": -0.4435, "handsaw": -1.1187, "magnifying glass": -0.3603}},
	"final_showdown": {"a": -0.2527, "items": 0.06038, "hp": 1.2720, "dealer_hp": [0.0, 0.0, 0.0, 0.0, -0.8251, -2.2394, -2.5524], "beer": 1.0653},
}
## Further copies of handcuffs and saws in ROUND_END_FIT "batch2" (item_logit()):
## each counts this times the one before.
const ITEM_COPY_DECAY := 0.1
## Game seconds from a round end of the final showdown that is not a certain
## win to the end of the batch, by the dealer's HP (index = his HP; 3 HP and
## below the 3-HP value; rest_seconds()). Measured with tests/simulate.gd calib
## / cvar (calibfit prints the table per batch): the actions of the rest of the
## batch plus a round change for every round started (29 s in the final
## showdown, ROUND_CHANGE_SECONDS there, measured in the playtests), at the
## player's natural HP - the round ends of v0.6.5's games as played and their
## cvar variants with the dealer 1 HP lower / higher (24.11.2026; calib seeds
## 5101-5108, cvar 5201-5212; 15676 runs in the final showdown). The time goes in
## sawed lives like the batch win chance: 3 -> 4 dealer HP costs about 30 s,
## 4 -> 5 70 s, 5 -> 6 35 s (paired variants at full HP: 29 / 71 / 38 s). The
## player's HP hardly matters (3-6 HP within 10 s; at 1 HP 5-30 s less: lost
## batches end early), so it is left out. With a fixed 90 s the sawed-lives
## curve, whose 5 -> 6 step is cheap, let the bot leave the dealer on 6 at full
## HP (paired rollouts: final showdown 4.4 s longer); with these times it is
## 3.0 s shorter than v0.6.5 at the same deaths.
const REST_FS := [76.4, 76.4, 76.4, 76.4, 104.5, 174.2, 210.0]
## The same for batch 2 (v0.6.7; index = the dealer's HP, 2 HP and below the
## 2-HP value), measured on the games of the batch 2 curve's first version
## (calib seeds 4401-4408, cvar 9831-9846; v0.6.5's games: 68 / 120 / 159 s).
## With v0.6.5's curve these times made the bot trade safety for speed at a loss
## (+0.06 +- 0.02 deaths per 1000 batch-2 batches for 0.7 s; at weights.time one
## death in 1000 batches is worth 100 s): that curve undervalued the items the
## bot kept. With item values by type the trade pays: keeping its handcuffs for
## later cost the first version 1.8 s per batch with the fixed REST_SECONDS
## (the dealer left on more HP), with these times it is 1.2 s faster than v0.6.6
## at the same deaths gain (paired rollouts, 1600 batches).
const REST_B2 := [68.7, 68.7, 68.7, 119.5, 158.9]
const DEALER_ITEM_SECONDS := 6.0    # one dealer item
const ITEM_SECONDS := {
	GM.ITEM_BEER: 7.5, GM.ITEM_CIGARETTES: 6.8, GM.ITEM_HANDCUFFS: 6.0, GM.ITEM_HANDSAW: 6.3,
	GM.ITEM_INVERTER: 5.2, GM.ITEM_MAGNIFIER: 6.6, GM.ITEM_PHONE: 8.0, GM.ITEM_MEDICINE: 7.0,
	GM.ITEM_ADRENALINE: 7.5,
}
## Value of keeping an item for later rounds.
var item_values := {
	GM.ITEM_HANDSAW: 12.0,
	GM.ITEM_HANDCUFFS: 22.5,   # tuned (was 15)
	GM.ITEM_BEER: 4.0,         # tuned (was 8)
	GM.ITEM_CIGARETTES: 10.0,
	GM.ITEM_MEDICINE: 6.0,
	GM.ITEM_INVERTER: 10.0,
	GM.ITEM_ADRENALINE: 10.0,
	GM.ITEM_MAGNIFIER: 1.0,
	GM.ITEM_PHONE: 1.0,
}
var max_nodes := 20000
## "value": normal play (score). "survival": analysis only - maximises the
## chance to be alive at the end of the round (dead = 0, anything else = 1).
var objective := "value"
## Items handed out at the start of the next round (0 = unknown / none).
var next_round_items := 0
## Search trace for tools/explain (see the header); null = off.
var trace = null

var nodes := 0
var _memo := {}
var _limit := 0           # node limit of the root action being searched
var _shot_memo := {}
var _shot_nodes := 0
var _cut := false         # some state was past its budget
var _core := false        # fallback search without magnifier / phone moves


## Returns {"action", "value", "alternatives": [{"action", "value"}], "nodes", "approximate"}.
func best_action(state: Dictionary) -> Dictionary:
	var r := _search(state, false)
	if not r["approximate"] or not slots_short(state) or dealer_can_steal(state) or not no_effect_relevant(state):
		return r
	# Cut on a heavy table: compare with the smaller searches without
	# magnifier / phone (keep them all round / use the needed ones now).
	var best := r
	var source := "search"
	var total: int = r["nodes"]
	var keep := _search(state, true)
	total += keep["nodes"]
	if keep["value"] > best["value"] + 0.0001:
		best = keep
		source = "keep"
	var names := _discard_names(state)
	if not names.is_empty():
		var s_d: Dictionary = GM.copy(state)
		var t := 0.0
		for name in names:
			s_d["items_player"].erase(name)
			t += ITEM_SECONDS[name]
		var disc := _search(s_d, true)
		total += disc["nodes"]
		var v: float = disc["value"] - (weights["time"] * t if objective == "value" else 0.0)
		if v > best["value"] + 0.0001:
			var first := {"type": "item", "name": names[0]}
			best = {"action": first, "value": v, "alternatives": [{"action": first, "value": v}] + keep["alternatives"],
				"approximate": disc["approximate"]}
			source = "discard"
	best["nodes"] = total
	best["fallback"] = source
	return best


## The magnifiers / phones that make the next handout fit (as many as needed
## and available), each picked by item_score() (in DoN a type held at its
## maximum stays out of the draw pool).
func _discard_names(state: Dictionary) -> Array:
	var names: Array = []
	var s2: Dictionary = GM.copy(state)
	var needed: int = next_round_items - (8 - s2["items_player"].size())
	while needed > 0:
		var pick := ""
		var pick_value := -INF
		for name in NO_EFFECT_ITEMS:
			if name in s2["items_player"]:
				var s3: Dictionary = GM.copy(s2)
				s3["items_player"].erase(name)
				var v: float = item_score(s3)
				if v > pick_value:
					pick_value = v
					pick = name
		if pick == "":
			break
		s2["items_player"].erase(pick)
		names.append(pick)
		needed -= 1
	return names


func _search(state: Dictionary, core: bool) -> Dictionary:
	_core = core
	_memo = {}
	_shot_memo = {}
	nodes = 0
	_shot_nodes = 0
	_cut = false
	# The root is a real decision: discards are allowed here.
	state = GM.copy(state)
	state["seq_start"] = true
	if trace != null:
		trace.search_begin(state, core)
	var results: Array = []
	var actions := search_actions(state)
	for i in range(actions.size()):
		# Fair share of the remaining budget for this root action.
		_limit = nodes + maxi(1, (max_nodes - nodes) / (actions.size() - i))
		results.append({"action": actions[i], "value": _action_value(state, actions[i], false, true)})
	# On equal value: the saw on a live chamber first (the damage is dealt now
	# instead of later - same expected time, but the dealer may die sooner when
	# luck helps), then the earlier action (shots come first).
	var best_i := 0
	for i in range(1, results.size()):
		var d: float = results[i]["value"] - results[best_i]["value"]
		if d > 0.0001 or (d > -0.0001 and _tie_rank(state, results[i]["action"]) < _tie_rank(state, results[best_i]["action"])):
			best_i = i
	var ordered: Array = [results[best_i]]
	for i in range(results.size()):
		if i != best_i:
			ordered.append(results[i])
	var res := {
		"action": results[best_i]["action"],
		"value": results[best_i]["value"],
		"alternatives": ordered,
		"nodes": nodes,
		"approximate": _cut,
	}
	if trace != null:
		trace.search_end(res)
	return res


static func _tie_rank(state: Dictionary, action: Dictionary) -> int:
	if action["type"] == "item" and action["name"] == GM.ITEM_HANDSAW and not state["shells"].is_empty() and state["shells"][0] == GM.LIVE:
		return 0
	return 1 if action["type"] == "shoot" else 2


## Actions the search considers: all legal ones except no-effect items, unless
## the slots are short or the dealer can steal (see the header).
func search_actions(state: Dictionary) -> Array:
	var actions: Array = []
	var no_effect_ok: bool = no_effect_relevant(state) and state.get("seq_start", true)
	for a in GM.player_actions(state):
		if a["type"] == "item" and a["name"] in NO_EFFECT_ITEMS and not no_effect_ok:
			continue
		if dominated(state, a):
			continue
		actions.append(a)
	return actions


## Moves that are never better than another one (see the header): expired
## medicine (own or stolen) on the last shell while the slots are not short.
func dominated(state: Dictionary, a: Dictionary) -> bool:
	return a["type"] in ["item", "steal"] and a["name"] == GM.ITEM_MEDICINE and state["shells"].size() == 1 and not slots_short(state)


func _action_value(state: Dictionary, action: Dictionary, shots_only := false, root := false) -> float:
	var timed := objective == "value"
	var total: float = -weights["time"] * action_seconds(action) if timed else 0.0
	if trace != null:
		trace.action_begin(state, action, shots_only, root)
	# Start of an own turn after this action (see the header)? Yes after a
	# dealer turn, after a chance outcome and after a root action; after a
	# no-effect item unchanged; after any other action of the player no.
	var keep_start: bool = root or (state.get("seq_start", true) and action["type"] == "item" and action["name"] in NO_EFFECT_ITEMS)
	var outs: Array = GM.apply_player_action(state, action)
	var chance: bool = outs.size() > 1
	for o in outs:
		var dealer_moves: bool = o["state"]["turn"] == "dealer"
		for r in DM.resolve(o["state"]):
			r["state"]["seq_start"] = dealer_moves or keep_start or chance
			var v: float = _shot_value(r["state"]) if shots_only else _value(r["state"])
			if timed:
				v -= weights["time"] * dealer_seconds(r["log"])
			total += o["p"] * r["p"] * v
			if trace != null:
				trace.outcome(o, r, v)
	if trace != null:
		trace.action_end(total)
	return total


## Game seconds of one player action (a steal = adrenaline + the stolen item).
static func action_seconds(action: Dictionary) -> float:
	match action["type"]:
		"shoot":
			return SHOT_SECONDS
		"steal":
			return ITEM_SECONDS[GM.ITEM_ADRENALINE] + ITEM_SECONDS.get(action["name"], DEALER_ITEM_SECONDS)
	return ITEM_SECONDS.get(action["name"], DEALER_ITEM_SECONDS)


## Game seconds of a dealer turn, from the DealerModel log of one outcome.
static func dealer_seconds(log: Array) -> float:
	var t := 0.0
	for line in log:
		var l: String = line
		if l.contains("shoots"):
			t += SHOT_SECONDS
		elif l.begins_with("dealer uses") or l.begins_with("dealer steals"):
			t += DEALER_ITEM_SECONDS
	return t


func _value(s: Dictionary) -> float:
	if s["result"] != "":
		return terminal(s)
	var key := state_key(s)
	if _memo.has(key):
		return _memo[key]
	nodes += 1
	if trace != null:
		trace.node_begin(s, key, false)
	var cut := nodes > _limit
	var best: float
	if cut:
		_cut = true
		best = _shot_value(s)
	else:
		best = -INF
		for a in _ordered(s, search_actions(s)):
			best = maxf(best, _action_value(s, a))
	_memo[key] = best
	if trace != null:
		trace.node_end(best, cut)
	return best


## Move order inside the tree (not at the root, where the order is the
## tie-break): the right shot and the tempo items first, magnifier / phone last.
func _ordered(s: Dictionary, actions: Array) -> Array:
	var live: bool = not s["shells"].is_empty() and s["shells"][0] == GM.LIVE
	var ranked: Array = []
	for i in range(actions.size()):
		ranked.append([_move_rank(s, actions[i], live), i, actions[i]])
	ranked.sort()
	var out: Array = []
	for r in ranked:
		out.append(r[2])
	return out


static func _move_rank(s: Dictionary, a: Dictionary, live: bool) -> int:
	if a["type"] == "shoot":
		if live:
			return 0 if a["target"] == "dealer" else 5
		return 0 if a["target"] == "self" else 4
	var name: String = a["name"]
	if name in NO_EFFECT_ITEMS:
		return 6
	match name:
		GM.ITEM_HANDSAW:
			return 1 if live and not s["sawed"] else 3
		GM.ITEM_HANDCUFFS:
			return 1
		GM.ITEM_INVERTER:
			return 1 if not live else 3
		GM.ITEM_CIGARETTES, GM.ITEM_MEDICINE:
			return 2 if s["hp_player"] < s["max_hp"] else 3
	return 2


## Value of the rest of the round when the player only shoots (lower bound,
## used past the node budget). Has its own cache and cap; past the cap the
## state is scored like a round end.
func _shot_value(s: Dictionary) -> float:
	if s["result"] != "":
		return terminal(s)
	var key := state_key(s)
	if _shot_memo.has(key):
		return _shot_memo[key]
	_shot_nodes += 1
	if trace != null:
		trace.node_begin(s, key, true)
	var capped := _shot_nodes > max_nodes * 4
	var best: float
	if capped:
		best = round_end_value(s)
	else:
		best = maxf(_action_value(s, {"type": "shoot", "target": "self"}, true),
			_action_value(s, {"type": "shoot", "target": "dealer"}, true))
	_shot_memo[key] = best
	if trace != null:
		trace.node_end(best, capped)
	return best


func terminal(s: Dictionary) -> float:
	if objective == "survival":
		return 0.0 if s["result"] == "player_dead" else 1.0
	match s["result"]:
		"dealer_dead":
			return WIN
		"player_dead":
			return weights["death_don"] if s["endless"] else LOSS
		"round_over":
			if certain_next_round_win(s):
				return WIN - weights["time"] * NEXT_ROUND_WIN_SECONDS
	return round_end_value(s)


## Score of a round end that is not a certain win (see the header): the batch
## outcome D + (WIN - D) * P(batch won), P from batch_win_chance(), minus the
## time to the end of the batch (rest_seconds()).
func round_end_value(s: Dictionary) -> float:
	if objective == "survival":
		return 1.0
	var d: float = weights["death_don"] if s["endless"] else LOSS
	return d + (WIN - d) * batch_win_chance(s) - weights["time"] * rest_seconds(s)


## Game seconds from a round end that is not a certain win to the end of the
## batch: by the dealer's HP in batch 2 (REST_B2) and in the final showdown
## (REST_FS), else (batch 1, Double or Nothing) REST_SECONDS.
static func rest_seconds(s: Dictionary) -> float:
	if s["final_showdown"]:
		return REST_FS[clampi(s["hp_dealer"], 0, REST_FS.size() - 1)]
	if not s["endless"] and s["max_hp"] > 2:
		return REST_B2[clampi(s["hp_dealer"], 0, REST_B2.size() - 1)]
	return REST_SECONDS


## Estimated chance to win the batch from a round end that is not a certain win
## (ROUND_END_FIT): Double or Nothing and batch 1 with item_score(), the final
## showdown with item_score() and the dealer's HP as a table, batch 2 with item
## values by type (item_logit()).
func batch_win_chance(s: Dictionary) -> float:
	var z: float
	if s["final_showdown"]:
		var h: Dictionary = ROUND_END_FIT["final_showdown"]
		var t6: Array = h["dealer_hp"]
		z = h["a"] + h["items"] * item_score(s) + h["hp"] * s["hp_player"] + t6[mini(s["hp_dealer"], t6.size() - 1)]
		z += h["beer"] * s["items_player"].count(GM.ITEM_BEER)
	elif s["endless"] or s["max_hp"] <= 2:
		var f: Array = ROUND_END_FIT["don" if s["endless"] else "normal"]
		z = f[0] + f[1] * item_score(s) + f[2] * s["hp_player"] + f[3] * s["hp_dealer"]
		z += f[4] * s["items_player"].count(GM.ITEM_BEER)
	else:
		var g: Dictionary = ROUND_END_FIT["batch2"]
		var table: Array = g["dealer_hp"]
		z = g["a"] + g["hp"] * s["hp_player"] + table[mini(s["hp_dealer"], table.size() - 1)]
		z += item_logit(s, "player", g["player"]) + item_logit(s, "dealer", g["dealer"])
	return 1.0 / (1.0 + exp(-z))


## batch_win_chance() split into its terms, for tools/explain (the search does
## not use it): {"stage", "terms": [[key, value in logit units], ...], "z", "p",
## "rest"}. The terms add up to z, the logit of p == batch_win_chance(s); rest is
## rest_seconds(s). Keys: "base", "hp", "dealer_hp", then in batch 2 every item
## type held ("own:<item>" / "dealer:<item>") and each side's next handout
## ("own:handout" / "dealer:handout"), elsewhere item_score() in its four parts
## ("own:items", "dealer:items", "own:handout", "dealer:handout") and "beer".
## tests/run_tests.gd checks the sum against batch_win_chance() in every stage.
func round_end_terms(s: Dictionary) -> Dictionary:
	var terms: Array = []
	var stage: String
	if s["final_showdown"]:
		stage = "final_showdown"
		var h: Dictionary = ROUND_END_FIT["final_showdown"]
		var t6: Array = h["dealer_hp"]
		terms = [["base", h["a"]], ["hp", h["hp"] * s["hp_player"]], ["dealer_hp", t6[mini(s["hp_dealer"], t6.size() - 1)]]]
		terms.append_array(_item_score_terms(s, h["items"]))
		terms.append(["beer", h["beer"] * s["items_player"].count(GM.ITEM_BEER)])
	elif s["endless"] or s["max_hp"] <= 2:
		stage = "don" if s["endless"] else "normal"
		var f: Array = ROUND_END_FIT[stage]
		terms = [["base", f[0]], ["hp", f[2] * s["hp_player"]], ["dealer_hp", f[3] * s["hp_dealer"]]]
		terms.append_array(_item_score_terms(s, f[1]))
		terms.append(["beer", f[4] * s["items_player"].count(GM.ITEM_BEER)])
	else:
		stage = "batch2"
		var g: Dictionary = ROUND_END_FIT["batch2"]
		var table: Array = g["dealer_hp"]
		terms = [["base", g["a"]], ["hp", g["hp"] * s["hp_player"]], ["dealer_hp", table[mini(s["hp_dealer"], table.size() - 1)]]]
		terms.append_array(_item_logit_terms(s, "player", g["player"]))
		terms.append_array(_item_logit_terms(s, "dealer", g["dealer"]))
	var z := 0.0
	for t in terms:
		z += t[1]
	return {"stage": stage, "terms": terms, "z": z, "p": batch_win_chance(s), "rest": rest_seconds(s)}


## item_score() in its four parts (round_end_terms()), each times the slope k.
func _item_score_terms(s: Dictionary, k: float) -> Array:
	var own_h := 0.0
	var dealer_h := 0.0
	if next_round_items > 0:
		var fits: int = mini(next_round_items, 8 - s["items_player"].size())
		own_h = weights["next_handout"] * fits * expected_draw_value(s)
		var fits_d: int = mini(next_round_items, 8 - s["items_dealer"].size())
		dealer_h = weights["dealer_items"] * weights["dealer_handout"] * fits_d * expected_draw_value(s, "dealer")
	return [["own:items", k * inventory_value(s, "player")], ["dealer:items", k * weights["dealer_items"] * inventory_value(s, "dealer")],
		["own:handout", k * own_h], ["dealer:handout", k * dealer_h]]


## item_logit() of one side in its terms (round_end_terms()): every item type
## held, then the next handout.
func _item_logit_terms(s: Dictionary, side: String, v: Dictionary) -> Array:
	var prefix := "own:" if side == "player" else "dealer:"
	var items: Array = s["items_" + side]
	var n := [0, 0, 0, 0, 0]
	for name in items:
		var i: int = TYPE_ORDER.find(name)
		if i >= 0:
			n[i] += 1
	var room: int = -1 if s["wire_" + side] else maxi(0, s["max_hp"] - s["hp_" + side])
	var terms: Array = []
	for i in range(5):
		if n[i] > 0:
			terms.append([prefix + TYPE_ORDER[i], _type_gain(v, i, 0, n[i], room)])
	var handout := 0.0
	if next_round_items > 0:
		var fits: int = mini(next_round_items, 8 - items.size())
		if fits > 0:
			var types := 0
			for i in range(5):
				if n[i] < ITEM_MAX_NORMAL[TYPE_ORDER[i]]:
					types += 1
			var p := 1.0 / types
			for i in range(5):
				var space: int = ITEM_MAX_NORMAL[TYPE_ORDER[i]] - n[i]
				for k in range(1, fits + 1 if space > 0 else 1):
					handout += _binomial(fits, k, p) * _type_gain(v, i, n[i], mini(k, space), room)
	terms.append([prefix + "handout", handout])
	return terms


## Item part of the curve for one side in batch 2, in logit units (values v from
## ROUND_END_FIT "batch2", see there): the items held and the next handout. The
## handout is worth what it adds on average: every item that will fit is drawn
## uniformly from the types below their maximum (ItemManager.GrabItem), so each
## type comes k times with binomial chance, and k more copies add what they add
## to the items held (a further copy of handcuffs or a saw counts
## ITEM_COPY_DECAY times the one before, cigarettes count as healing while they
## can still heal HP that is missing). A handout item that will not fit is
## lost and adds nothing.
func item_logit(s: Dictionary, side: String, v: Dictionary) -> float:
	var items: Array = s["items_" + side]
	var n := [0, 0, 0, 0, 0]   # beer, cigarettes, handcuffs, saw, magnifier (TYPE_ORDER)
	for name in items:
		var i: int = TYPE_ORDER.find(name)
		if i >= 0:
			n[i] += 1
	# HP the cigarettes can still heal (-1: the wire is cut, they heal nothing)
	var room: int = -1 if s["wire_" + side] else maxi(0, s["max_hp"] - s["hp_" + side])
	var z := 0.0
	for i in range(5):
		z += _type_gain(v, i, 0, n[i], room)
	if next_round_items > 0:
		var fits: int = mini(next_round_items, 8 - items.size())
		if fits > 0:
			var types := 0
			for i in range(5):
				if n[i] < ITEM_MAX_NORMAL[TYPE_ORDER[i]]:
					types += 1
			var p := 1.0 / types
			for i in range(5):
				var space: int = ITEM_MAX_NORMAL[TYPE_ORDER[i]] - n[i]
				for k in range(1, fits + 1 if space > 0 else 1):
					z += _binomial(fits, k, p) * _type_gain(v, i, n[i], mini(k, space), room)
	return z


## Item types of item_logit() in the order of its counts.
const TYPE_ORDER := [GM.ITEM_BEER, GM.ITEM_CIGARETTES, GM.ITEM_HANDCUFFS, GM.ITEM_HANDSAW, GM.ITEM_MAGNIFIER]


## What kk more copies of item type i (TYPE_ORDER) add in item_logit() when
## `have` are held (room: HP the cigarettes can still heal, -1 with the wire cut).
static func _type_gain(v: Dictionary, i: int, have: int, kk: int, room: int) -> float:
	match i:
		0:
			return v["beer"] * kk
		1:
			if room < 0:
				return 0.0
			var cig_v: Array = v["cigarettes"]
			var heal_now: int = mini(room, have)
			var heal_then: int = mini(room, have + kk)
			return cig_v[0] * (heal_then - heal_now) + cig_v[1] * ((have + kk - heal_then) - (have - heal_now))
		2:
			return v["handcuffs"] * (_copies(have + kk) - _copies(have))
		3:
			return v["handsaw"] * (_copies(have + kk) - _copies(have))
	return v["magnifying glass"] * kk


## P(k of n draws are one given type) when every draw is that type with chance p.
static func _binomial(n: int, k: int, p: float) -> float:
	var c := 1.0
	for j in range(k):
		c = c * (n - j) / (j + 1)
	return c * pow(p, k) * pow(1.0 - p, n - k)


## Value of n copies of an item in item_logit(), in copies of the first one.
static func _copies(n: int) -> float:
	return (1.0 - pow(ITEM_COPY_DECAY, n)) / (1.0 - ITEM_COPY_DECAY)


## True if the batch is won for sure after this round end (see the header):
## the player is alive and his opening turn of the next round kills the dealer.
static func certain_next_round_win(s: Dictionary) -> bool:
	if s["hp_player"] <= 0:
		return false
	var damage := 2 if GM.ITEM_HANDSAW in s["items_player"] else 1
	return s["hp_dealer"] <= damage


## Item part of the round end score (see the header): the items on both sides
## (the dealer's count against us) and the next handout of both sides. Enters
## P(batch won) in batch_win_chance(); compared directly only to pick a discard.
func item_score(s: Dictionary) -> float:
	var v: float = inventory_value(s, "player")
	v += weights["dealer_items"] * inventory_value(s, "dealer")
	if next_round_items > 0:
		var fits: int = mini(next_round_items, 8 - s["items_player"].size())
		v += weights["next_handout"] * fits * expected_draw_value(s)
		var fits_d: int = mini(next_round_items, 8 - s["items_dealer"].size())
		v += weights["dealer_items"] * weights["dealer_handout"] * fits_d * expected_draw_value(s, "dealer")
	return v


## Sum of item values with diminishing returns for further copies.
func inventory_value(s: Dictionary, side: String) -> float:
	var counts := {}
	var total := 0.0
	for name in s["items_" + side]:
		var k: int = counts.get(name, 0)
		total += _item_value(s, side, name) * pow(weights["item_decay"], k)
		counts[name] = k + 1
	return total


## Expected value of one more item for a side: uniform over the item types
## that side can still draw (below their maximum), each at its marginal value.
func expected_draw_value(s: Dictionary, side := "player") -> float:
	var maxima: Dictionary = ITEM_MAX_DON if s["endless"] else ITEM_MAX_NORMAL
	var total := 0.0
	var types := 0
	for name in maxima:
		var have: int = s["items_" + side].count(name)
		if have >= maxima[name]:
			continue
		types += 1
		total += _item_value(s, side, name) * pow(weights["item_decay"], have)
	return total / types if types > 0 else 0.0


func _item_value(s: Dictionary, side: String, name: String) -> float:
	if name in [GM.ITEM_CIGARETTES, GM.ITEM_MEDICINE] and s["wire_" + side]:
		return 0.0   # no healing after the wire is cut
	return item_values.get(name, 0.0)


## True if the next handout will not fit into the free slots.
func slots_short(s: Dictionary) -> bool:
	return next_round_items > 0 and 8 - s["items_player"].size() < next_round_items


## True if using a magnifier / phone can change anything (slots or a steal).
func no_effect_relevant(s: Dictionary) -> bool:
	if _core:
		return false
	if not (dealer_can_steal(s) or slots_short(s)):
		return false
	for name in NO_EFFECT_ITEMS:
		if name in s["items_player"]:
			return true
	return false


static func dealer_can_steal(s: Dictionary) -> bool:
	return GM.ITEM_ADRENALINE in s["items_dealer"]


## Memo key: an Array compared by value (much cheaper than a JSON string).
## The inner arrays are copies, so later changes to the state cannot alter it.
## The seq_start flag is part of the key only where it changes the actions.
func state_key(s: Dictionary) -> Array:
	var p: Array = s["items_player"].duplicate()
	# The order matters only for what the dealer steals with adrenaline.
	if not dealer_can_steal(s):
		p.sort()
	var start: bool = s.get("seq_start", true) or not no_effect_relevant(s)
	return [s["shells"].duplicate(), s["hp_player"], s["hp_dealer"], p, s["items_dealer"].duplicate(),
		s["player_cuffed"], s["player_breaks_next"], s["dealer_cuffed"], s["dealer_breaks_next"],
		s["sawed"], s["wire_player"], s["wire_dealer"], s["dealer_known"].duplicate(), start]
