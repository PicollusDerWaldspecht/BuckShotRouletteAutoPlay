extends RefCounted
## Expectimax search over the current round (Notion page 10).
##
## Player nodes take the best action, chance nodes average over the outcomes
## of GameModel (medicine) and DealerModel (coin flips, medicine, phone). The
## search runs until the round ends; round ends are scored by evaluate().
## Identical states are cached. Node budget (max_nodes): every root action gets
## a fair share of what is left, so late actions are not starved. A state past
## the budget is not scored as a round end but by the rest of the round played
## with shots only (still against the full dealer model) - a lower bound of its
## true value, since shooting is always possible (the result is then approximate).
##
## Magnifying glass and burner phone give the bot nothing it does not already
## know, so the search ignores them; they are only used as free discards to
## make room in the slots (see discard_for_slots()). Exception: if the dealer
## holds adrenaline he can steal them (and the order of the player's items
## decides what he steals), so then the search includes them and decides itself
## whether and when to use them.
##
## Time: every action costs its game time (weights.time per second, player
## and dealer actions, durations measured in the recorded games). Among equally
## safe lines the faster one wins, e.g. the saw before a live shot that wins the
## batch anyway, and no-op items (cigarettes at full HP) are left alone.
##
## Items: each further copy of the same item counts less (item_decay). The
## next handout is part of the score: every item that will fit is worth what an
## average draw from the current pool is worth (uniform over item types below
## their maximum, ItemManager.GrabItem). So free slots have value, a surplus
## beer may be used up to make room, and in Double or Nothing holding a type at
## its maximum (taking it out of the pool) is rewarded.

const GM = preload("game_model.gd")
const DM = preload("dealer_model.gd")

const WIN := 1000.0
const LOSS := -1000.0
const NO_EFFECT_ITEMS := [GM.ITEM_MAGNIFIER, GM.ITEM_PHONE]

## Score of a round end. Tuned with tools/simulate.ps1 -Mode tune (21.11.2026,
## coordinate search, seed 3) and checked on fresh seeds (seed 21): SCORE 2.26 -> 2.09.
var weights := {
	"hp_player": 60.0,        # tuned (was 40)
	"hp_dealer": -15.0,       # tuned (was -30)
	"one_hp": -25.0,          # extra penalty for ending a round on 1 HP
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
	# A death there loses the whole run, a batch win is only one step, so a
	# risky win (e.g. 75 % WIN / 25 % death) must not beat a safe round end.
	# Death analysis (tests/simulate.gd deaths), 400 DoN cycles per seed:
	# deaths 2 -> 1 (seed 61) and 4 -> 2 (seed 71) with -3000; -2000 no better
	# than -1000, -6000 same as -3000.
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


## Returns {"action", "value", "alternatives": [{"action", "value"}], "nodes", "approximate"}.
func best_action(state: Dictionary) -> Dictionary:
	_memo = {}
	_shot_memo = {}
	nodes = 0
	_shot_nodes = 0
	_cut = false
	var results: Array = []
	var actions := search_actions(state)
	for i in range(actions.size()):
		# Fair share of the remaining budget for this root action.
		_limit = nodes + maxi(1, (max_nodes - nodes) / (actions.size() - i))
		results.append({"action": actions[i], "value": _action_value(state, actions[i])})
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


## Actions the search considers (all legal ones except no-effect items, unless
## the dealer can steal those with adrenaline).
func search_actions(state: Dictionary) -> Array:
	var actions: Array = []
	var steal := dealer_can_steal(state)
	for a in GM.player_actions(state):
		if a["type"] == "item" and a["name"] in NO_EFFECT_ITEMS and not steal:
			continue
		actions.append(a)
	return actions


func _action_value(state: Dictionary, action: Dictionary, shots_only := false) -> float:
	var timed := objective == "value"
	var total: float = -weights["time"] * action_seconds(action) if timed else 0.0
	for o in GM.apply_player_action(state, action):
		for r in DM.resolve(o["state"]):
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
		for a in search_actions(s):
			best = maxf(best, _action_value(s, a))
	_memo[key] = best
	return best


## Value of the rest of the round when the player only shoots (lower bound,
## used past the node budget). Has its own cache and cap; past the cap the
## round end heuristic is used.
func _shot_value(s: Dictionary) -> float:
	if s["result"] != "":
		return terminal(s)
	var key := state_key(s)
	if _shot_memo.has(key):
		return _shot_memo[key]
	_shot_nodes += 1
	var best: float
	if _shot_nodes > max_nodes * 4:
		best = evaluate(s)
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
	return evaluate(s)


## Heuristic score of a state (used at round ends and when the budget is spent).
func evaluate(s: Dictionary) -> float:
	if objective == "survival":
		return 1.0
	var v: float = weights["hp_player"] * s["hp_player"] + weights["hp_dealer"] * s["hp_dealer"]
	if s["hp_player"] == 1:
		v += weights["one_hp"]
	v += inventory_value(s, "player")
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


static func dealer_can_steal(s: Dictionary) -> bool:
	return GM.ITEM_ADRENALINE in s["items_dealer"]


## Memo key: an Array compared by value (much cheaper than a JSON string).
## The inner arrays are copies, so later changes to the state cannot alter it.
static func state_key(s: Dictionary) -> Array:
	var p: Array = s["items_player"].duplicate()
	# The order matters only for what the dealer steals with adrenaline.
	if not dealer_can_steal(s):
		p.sort()
	return [s["shells"].duplicate(), s["hp_player"], s["hp_dealer"], p, s["items_dealer"].duplicate(),
		s["player_cuffed"], s["player_breaks_next"], s["dealer_cuffed"], s["dealer_breaks_next"],
		s["sawed"], s["wire_player"], s["wire_dealer"], s["dealer_known"].duplicate()]


## Free discard: if the next handout will not fit, use a no-effect item
## (magnifier / phone) at the first own turn of the round - the dealer may
## fire the last shells, so waiting for the last shell can miss the chance.
## The candidate that raises evaluate() most is used (in DoN this keeps a type
## at its maximum, out of the pool, unless dropping it is still better).
## Not while the dealer holds adrenaline: then the search handles these items.
## Returns an item action or {}.
func discard_for_slots(state: Dictionary) -> Dictionary:
	if next_round_items <= 0 or 8 - state["items_player"].size() >= next_round_items:
		return {}
	if dealer_can_steal(state):
		return {}
	var base := evaluate(state)
	var best := {}
	var best_gain := 0.0001
	for name in NO_EFFECT_ITEMS:
		if not name in state["items_player"]:
			continue
		var s2: Dictionary = GM.copy(state)
		s2["items_player"].erase(name)
		var gain: float = evaluate(s2) - base
		if gain > best_gain:
			best_gain = gain
			best = {"type": "item", "name": name}
	return best
