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
## - any other round end: a logistic curve over the player's HP, the dealer's HP
##   (final showdown: as a table - a saw doubles a live and he is beaten at 2 HP,
##   so the steps are uneven), item_score() (items on both sides, next handout)
##   and the player's beers, fitted with tests/simulate.gd calib / cvar (the rest
##   of the batch played from many round ends and from paired variants of them,
##   see ROUND_END_FIT), minus the time the rest of the batch takes
##   (rest_seconds(): in the final showdown by the dealer's HP, measured the same
##   way, REST_FS; else a fixed REST_SECONDS).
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
## Items (item_score()): each further copy of the same item counts less
## (item_decay). The next handout is part of the score: every item that will
## fit is worth what an average draw from the current pool is worth (uniform
## over item types below their maximum, ItemManager.GrabItem). So free slots
## have value: to make room the search may use up its least valuable item (in
## the normal game rarely a beer, which counts for about an HP there, see
## ROUND_END_FIT), and in Double or Nothing holding a type at its maximum
## (taking it out of the pool) is rewarded.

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
## and at least one more round, v0.6.4) in Double or Nothing and batch 1-2 of
## the normal game; keeps a certain win ahead of a round end that is almost one.
## The final showdown has measured times by the dealer's HP (REST_FS).
const REST_SECONDS := 90.0
## P(batch won) at a round end that is not a certain win, a logistic curve.
## Double or Nothing ("don") and batch 1-2 of the normal game ("normal"):
## logit = a + b * item_score() + c * player HP + d * dealer HP + e * beers in
## the player's items, [a, b, c, d, e]. Final showdown (v0.6.6): logit = a +
## items * item_score() + hp * player HP + dealer_hp[dealer HP] + beer * beers,
## dealer_hp a table (index = his HP, the last entry counts for any higher HP;
## 3 HP and below are 0): a saw doubles a live, and in the final showdown he is
## beaten at 2 HP (his wire), so his HP counts in sawed lives - a dealer on 6 HP
## needs as many sawed lives as one on 5.
## Fitted with tests/simulate.gd calib / cvar / calibfit (logistic regression
## over the outcome of the rest of the batch) on two kinds of rows:
## - calib: every round end of the planner's games that is not a certain win,
##   played on 8 times and (all seeds but 1001-1016 / 2001-2016) the same end
##   with less player HP (the low HP ends that risky decisions compare are rare
##   in play);
## - cvar (normal game): the same end with the player on 1 HP and on 2 HP
##   (batch 2) / 3 HP (final showdown), each also with one player or dealer item
##   less and with the dealer 1 HP lower / higher, played on 12 times with the
##   same random numbers. Their differences are the effect of the change itself
##   - what the search compares - while the calib rows mix it with how the
##   games got there.
## "don" and "normal" (v0.6.5, 22.11.2026): calib only, 3902 DoN / 10784 normal
## round ends, 261 / 2545 batches lost; seeds 1001-1016, 1101-1115, 1201-1208,
## 3201-3220 / 2001-2016, 2101-2116, 4101-4112 (3201-3220 / 4101-4112 played by
## v0.6.4, the others by its development version). Double or Nothing: b, c, d,
## e from both data sets, a on the level of the v0.6.4 games (a joint fit with
## an extra intercept for them: +0.49); the games of v0.6.5 lie on the same
## level (paired difference +0.00, 95 % interval -0.15 to +0.16).
## "final_showdown" (24.11.2026): the final showdown part of one fit over the
## normal game (per stage an intercept and the dealer's HP as a table - batch 2:
## 3 and 4 HP against 2 -, common slopes for item_score(), HP and beers) on
## 14873 calib round ends (games of v0.6.5, v0.6.4 and its development version;
## seeds 2001-2016, 2101-2116, 4101-4112) and 49470 cvar rows (games of v0.6.5,
## seeds 9601-9628); 49365 batches lost. Against the linear curve, held out one
## seed at a time: calib log-likelihood +44, and the paired differences fit far
## better (sum of z^2 over 40 kinds of variant 4583 -> 801). At 1 HP: 5 -> 6
## dealer HP costs 0.04 of the batches (the linear curve 0.19, this one 0.05),
## 4 -> 5 0.22 (0.16 / 0.23), 3 -> 4 0.06 (0.08 / 0.07), so the bot no longer
## risks the round to bring him below 6 HP (rollouts from 1-HP copies of real
## decisions: -0.47 +- 0.12 deaths per 1000 such decisions). The same form
## fitted on fresh games of v0.6.5 alone (calib seeds 5101-5108, cvar 5201-5212
## with the dealer HP variants of the round ends as played; 15697 rows) gives
## nearly the same table (-0.82 / -2.18 / -2.35), and on their calib rows this
## curve expects the final showdown losses 1.03x (the linear curve 1.09x; at
## 1 HP against 5 / 6 HP 1.06x / 1.08x, the linear one 1.29x / 0.77x).
## In batch 1-2 the table (batch 2: steps 1.05 / 0.70 instead of 1.09 / 1.09)
## changed nothing in play that mattered (paired rollouts: +0.01 +- 0.02 deaths
## per 1000 batch-2 batches, 0.4 s longer), so "normal" stays v0.6.5's curve.
## The beer term keeps the curve right when the play changes how many beers it
## keeps (v0.6.4 kept fewer beers than its development version and lost the
## final showdown at 1 HP 1.4x as often as its curve without beers said). It is
## worth about 0.9 HP in batch 1-2, 0.85 HP in the final showdown and 0.5 HP in
## Double or Nothing (a first beer with its item value: 1.1 / 1.0 / 0.75 HP;
## fitted on round ends with up to 3 beers, above that an extrapolation).
## Taking one beer away at 1-2 HP in Double or Nothing costs 1.1 % of the
## batches, as the curve says.
## Player on 1 HP, 30 item points, no beer: final showdown 94 / 88 / 64 / 57 % of
## the batches won against a dealer on 3 / 4 / 5 / 6 HP (with a beer 98 / 96 /
## 84 / 79 %); batch 2 98 % against a dealer on 2 HP; Double or Nothing (dealer
## on 2-4 HP) 99.1 % against 2 HP, 92.7 % against 4. 10 item points are worth
## about 0.5 HP in the normal game and 0.6 HP in Double or Nothing.
## Known misfits (cvar, 23.11.2026):
## - In batch 2 the player's items count about twice as much as the curve says
##   (one item, not a magnifier, less at 1 HP: 0.079 of the batches, the curve
##   0.040). Item slopes per stage fit that, but then the bot keeps its saws in
##   batch 2 (35 % of its 1-2 HP round ends hold one, v0.6.5 0.6 %), and there the
##   curve's item value does not hold (those round ends lose 2.3x as often as it
##   says): +0.17 +- 0.12 deaths per 1000 batches, 4 s longer. What an item is
##   worth depends on its type and on how the play uses it.
## - In batch 2 the dealer's HP steps are uneven too (at 1 HP 2 -> 3 costs 0.08
##   of the batches, the curve 0.04; 3 -> 4 0.06 / 0.08).
## - The dealer's items count about 0.4x as much as the player's: his magnifier
##   and saw more than their item value, his handcuffs hardly at all.
const ROUND_END_FIT := {
	"don": [2.7779, 0.08713, 1.4953, -1.0852, 0.7749],
	"normal": [3.4242, 0.05730, 1.1884, -1.0929, 1.0457],
	"final_showdown": {"a": -0.2527, "items": 0.06038, "hp": 1.2720, "dealer_hp": [0.0, 0.0, 0.0, 0.0, -0.8251, -2.2394, -2.5524], "beer": 1.0653},
}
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
## Batch 2 measures 68 / 120 / 159 s against a dealer on 2 / 3 / 4 HP, but there
## the times made the bot trade safety for speed at a loss (paired rollouts:
## +0.06 +- 0.02 deaths per 1000 batch-2 batches for 0.7 s, while at
## weights.time one death in 1000 batches is worth 100 s): the batch 2 curve is
## not exact enough for such fine trades (its misfits above), so batch 1-2 keep
## REST_SECONDS.
const REST_FS := [76.4, 76.4, 76.4, 76.4, 104.5, 174.2, 210.0]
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
	return {
		"action": results[best_i]["action"],
		"value": results[best_i]["value"],
		"alternatives": ordered,
		"nodes": nodes,
		"approximate": _cut,
	}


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
	var best: float
	if nodes > _limit:
		_cut = true
		best = _shot_value(s)
	else:
		best = -INF
		for a in _ordered(s, search_actions(s)):
			best = maxf(best, _action_value(s, a))
	_memo[key] = best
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
	var best: float
	if _shot_nodes > max_nodes * 4:
		best = round_end_value(s)
	else:
		best = maxf(_action_value(s, {"type": "shoot", "target": "self"}, true),
			_action_value(s, {"type": "shoot", "target": "dealer"}, true))
	_shot_memo[key] = best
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
## batch: in the final showdown REST_FS by the dealer's HP, else REST_SECONDS.
static func rest_seconds(s: Dictionary) -> float:
	if not s["final_showdown"]:
		return REST_SECONDS
	return REST_FS[clampi(s["hp_dealer"], 0, REST_FS.size() - 1)]


## Estimated chance to win the batch from a round end that is not a certain win
## (ROUND_END_FIT).
func batch_win_chance(s: Dictionary) -> float:
	var z: float
	if s["final_showdown"]:
		var g: Dictionary = ROUND_END_FIT["final_showdown"]
		var table: Array = g["dealer_hp"]
		z = g["a"] + g["items"] * item_score(s) + g["hp"] * s["hp_player"] + table[mini(s["hp_dealer"], table.size() - 1)]
		z += g["beer"] * s["items_player"].count(GM.ITEM_BEER)
	else:
		var f: Array = ROUND_END_FIT["don" if s["endless"] else "normal"]
		z = f[0] + f[1] * item_score(s) + f[2] * s["hp_player"] + f[3] * s["hp_dealer"]
		z += f[4] * s["items_player"].count(GM.ITEM_BEER)
	return 1.0 / (1.0 + exp(-z))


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
