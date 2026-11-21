extends RefCounted
## Expectimax search over the current round (Notion page 10).
##
## Player nodes take the best action, chance nodes average over the outcomes
## of GameModel (medicine) and DealerModel (coin flips, medicine, phone). The
## search runs until the round ends; round ends are scored by evaluate().
## Identical states are cached. If the node budget runs out, remaining states
## are scored by evaluate() as well (the result is then approximate).
##
## Magnifying glass and burner phone give the bot nothing it does not already
## know, so the search ignores them; they are only used as free discards to
## make room in the slots (see discard_for_slots()).

const GM = preload("game_model.gd")
const DM = preload("dealer_model.gd")

const WIN := 1000.0
const LOSS := -1000.0
const NO_EFFECT_ITEMS := [GM.ITEM_MAGNIFIER, GM.ITEM_PHONE]

## Score of a round end. Tuned by hand for now; tools/simulate.ps1 compares.
var weights := {
	"hp_player": 40.0,
	"hp_dealer": -30.0,
	"one_hp": -25.0,          # extra penalty for ending a round on 1 HP
	"dealer_items": -0.6,     # dealer items count against us, but he uses them badly
	"missing_slot": -4.0,     # per item of the next handout that will not fit
}
## Value of keeping an item for later rounds.
var item_values := {
	GM.ITEM_HANDSAW: 12.0,
	GM.ITEM_HANDCUFFS: 15.0,
	GM.ITEM_BEER: 8.0,
	GM.ITEM_CIGARETTES: 10.0,
	GM.ITEM_MEDICINE: 6.0,
	GM.ITEM_INVERTER: 10.0,
	GM.ITEM_ADRENALINE: 10.0,
	GM.ITEM_MAGNIFIER: 1.0,
	GM.ITEM_PHONE: 1.0,
}
var max_nodes := 20000
## Items handed out at the start of the next round (0 = unknown / none).
var next_round_items := 0

var nodes := 0
var _memo := {}


## Returns {"action", "value", "alternatives": [{"action", "value"}], "nodes", "approximate"}.
func best_action(state: Dictionary) -> Dictionary:
	_memo = {}
	nodes = 0
	var results: Array = []
	for a in search_actions(state):
		results.append({"action": a, "value": _action_value(state, a)})
	# Stable: on equal value the earlier action wins (shots come first).
	var best_i := 0
	for i in range(1, results.size()):
		if results[i]["value"] > results[best_i]["value"] + 0.0001:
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
		"approximate": nodes >= max_nodes,
	}


## Actions the search considers (all legal ones except no-effect items).
func search_actions(state: Dictionary) -> Array:
	var actions: Array = []
	for a in GM.player_actions(state):
		if a["type"] == "item" and a["name"] in NO_EFFECT_ITEMS:
			continue
		actions.append(a)
	return actions


func _action_value(state: Dictionary, action: Dictionary) -> float:
	var total := 0.0
	for o in GM.apply_player_action(state, action):
		for r in DM.resolve(o["state"]):
			total += o["p"] * r["p"] * _value(r["state"])
	return total


func _value(s: Dictionary) -> float:
	if s["result"] != "":
		return terminal(s)
	var key := state_key(s)
	if _memo.has(key):
		return _memo[key]
	nodes += 1
	var best: float
	if nodes > max_nodes:
		best = evaluate(s)
	else:
		best = -INF
		for a in search_actions(s):
			best = maxf(best, _action_value(s, a))
	_memo[key] = best
	return best


func terminal(s: Dictionary) -> float:
	match s["result"]:
		"dealer_dead":
			return WIN
		"player_dead":
			return LOSS
	return evaluate(s)


## Heuristic score of a state (used at round ends and when the budget is spent).
func evaluate(s: Dictionary) -> float:
	var v: float = weights["hp_player"] * s["hp_player"] + weights["hp_dealer"] * s["hp_dealer"]
	if s["hp_player"] == 1:
		v += weights["one_hp"]
	for name in s["items_player"]:
		v += _item_value(s, "player", name)
	for name in s["items_dealer"]:
		v += weights["dealer_items"] * _item_value(s, "dealer", name)
	if next_round_items > 0:
		var free: int = 8 - s["items_player"].size()
		v += weights["missing_slot"] * maxi(0, next_round_items - free)
	return v


func _item_value(s: Dictionary, side: String, name: String) -> float:
	if name in [GM.ITEM_CIGARETTES, GM.ITEM_MEDICINE] and s["wire_" + side]:
		return 0.0   # no healing after the wire is cut
	return item_values.get(name, 0.0)


static func state_key(s: Dictionary) -> String:
	var p: Array = s["items_player"].duplicate()
	p.sort()
	return JSON.stringify([s["shells"], s["hp_player"], s["hp_dealer"], p, s["items_dealer"],
		s["player_cuffed"], s["player_breaks_next"], s["dealer_cuffed"], s["dealer_breaks_next"],
		s["sawed"], s["wire_player"], s["wire_dealer"], s["dealer_known"]])


## Free discard before the round ends: if the next handout will not fit,
## use a no-effect item (magnifier / phone) while it is still our turn on the
## last shell. Returns an item action or {}.
func discard_for_slots(state: Dictionary) -> Dictionary:
	if next_round_items <= 0 or state["shells"].size() != 1:
		return {}
	var free: int = 8 - state["items_player"].size()
	if free >= next_round_items:
		return {}
	for name in NO_EFFECT_ITEMS:
		if name in state["items_player"]:
			return {"type": "item", "name": name}
	return {}
