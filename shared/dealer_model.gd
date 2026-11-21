extends RefCounted
## Model of the dealer's turn: a faithful rebuild of
## DealerIntelligence.DealerChoice() (DealerIntelligence.gd:85-280), including
## its quirks (item choice in table order, stale knowledge after beer in the
## normal game, saw coin flip). Random points (CoinFlip, medicine, burner
## phone index) become branches with probabilities. See Notion page 3.
##
## resolve(state) plays dealer turns until it is the player's turn again or
## the round / batch is over, and returns every outcome with its probability.

const GM = preload("game_model.gd")


## Runs all dealer turns that follow (also extra turns after a blank on
## himself or while the player is cuffed). Player-turn states pass through.
static func resolve(state: Dictionary) -> Array:
	var done: Array = []
	var queue: Array = [GM.outcome(1.0, GM.copy(state), [])]
	while not queue.is_empty():
		var o: Dictionary = queue.pop_back()
		var s: Dictionary = o["state"]
		if GM.is_over(s) or s["turn"] != "dealer":
			done.append(o)
			continue
		for branch in dealer_turn(s):
			queue.append(GM.outcome(o["p"] * branch["p"], branch["state"], o["log"] + branch["log"]))
	return _merge(done)


## One dealer turn (BeginDealerTurn -> DealerChoice ... -> Shoot).
static func dealer_turn(state: Dictionary) -> Array:
	var ctx := {
		"known": false,          # dealerKnowsShell
		"known_shell": "",       # knownShell
		"target": "",            # dealerTarget
		"using_medicine": false,
		"using_handsaw": false,
	}
	return _choice(GM.copy(state), ctx, 1.0, [])


static func _choice(s: Dictionary, ctx: Dictionary, p: float, log: Array) -> Array:
	if s["shells"].is_empty():
		GM.end_round(s)
		return [GM.outcome(p, s, log)]

	# DoN: deduction from the remaining shells and burner-phone knowledge.
	if s["endless"] and not ctx["known"] and figure_out_shell(s):
		_know_chamber(s, ctx)
	# The last shell is always known.
	if s["shells"].size() == 1:
		_know_chamber(s, ctx)

	var has_cigs: bool = GM.ITEM_CIGARETTES in s["items_dealer"]
	# With adrenaline on his side, the player's items become candidates too
	# (appended after his own, so his own items are checked first).
	var candidates: Array = []
	for name in s["items_dealer"]:
		candidates.append({"name": name, "player_side": false})
	if GM.ITEM_ADRENALINE in s["items_dealer"]:
		for name in s["items_player"]:
			candidates.append({"name": name, "player_side": true})

	var size: int = s["shells"].size()
	var wanted := ""
	var phone_branches := false
	for c in candidates:
		var name: String = c["name"]
		if name == GM.ITEM_MAGNIFIER and not ctx["known"] and size != 1:
			wanted = name
			_know_chamber(s, ctx)
			break
		if name == GM.ITEM_CIGARETTES and s["hp_dealer"] < s["max_hp"]:
			wanted = name
			break
		if name == GM.ITEM_MEDICINE and s["hp_dealer"] < s["max_hp"] and not has_cigs \
				and not ctx["using_medicine"] and s["hp_dealer"] != 1:
			wanted = name
			ctx["using_medicine"] = true
			break
		if name == GM.ITEM_BEER and ctx["known_shell"] != GM.LIVE and size != 1:
			wanted = name
			if s["endless"]:
				ctx["known"] = false
				ctx["known_shell"] = ""
			# Normal game: knowledge and target are NOT reset (stale after beer).
			break
		if name == GM.ITEM_HANDCUFFS and not s["player_cuffed"] and size != 1:
			wanted = name
			s["player_cuffed"] = true
			break
		if name == GM.ITEM_HANDSAW and not s["sawed"] and ctx["known_shell"] == GM.LIVE:
			wanted = name
			ctx["using_handsaw"] = true
			s["sawed"] = true
			break
		if name == GM.ITEM_PHONE and size > 2:
			wanted = name
			phone_branches = true
			break
		if name == GM.ITEM_INVERTER and ctx["known"] and ctx["known_shell"] == GM.BLANK:
			wanted = name
			ctx["known_shell"] = GM.LIVE
			s["shells"][0] = GM.LIVE
			ctx["target"] = "player"
			break

	if wanted == "":
		# Saw coin flip (DealerIntelligence.gd:204-215).
		var has_handsaw := false
		for c in candidates:
			if c["name"] == GM.ITEM_HANDSAW:
				has_handsaw = true
		if not ctx["using_handsaw"] and has_handsaw and not s["sawed"] and ctx["known_shell"] != GM.BLANK:
			var results: Array = []
			for flip in coin_flip(s):
				var s2 := GM.copy(s)
				var c2: Dictionary = ctx.duplicate()
				if flip["value"] == 0:
					c2["target"] = "self"
					results.append_array(_shoot(s2, c2, p * flip["p"], log + ["dealer coin flip: no saw"]))
				else:
					c2["target"] = "player"
					c2["using_handsaw"] = true
					s2["sawed"] = true
					results.append_array(_use_item(s2, c2, GM.ITEM_HANDSAW, candidates, p * flip["p"], log + ["dealer coin flip: saw"]))
			return results
		return _shoot(s, ctx, p, log)

	if phone_branches:
		# randi_range(1, len - 1); index 8 is turned into 7 (never happens).
		var results: Array = []
		var choices: int = size - 1
		for idx in range(1, size):
			var s2 := GM.copy(s)
			if idx < s2["dealer_known"].size():
				s2["dealer_known"][idx] = true
			results.append_array(_use_item(s2, ctx.duplicate(), wanted, candidates, p / choices,
				log + ["dealer phone reveals shell %d" % (idx + 1)]))
		return results
	return _use_item(s, ctx, wanted, candidates, p, log)


static func _know_chamber(s: Dictionary, ctx: Dictionary) -> void:
	ctx["known"] = true
	ctx["known_shell"] = s["shells"][0]
	ctx["target"] = "player" if ctx["known_shell"] == GM.LIVE else "self"


## Takes the item (stealing it with adrenaline if it is on the player's side),
## applies the effects that happen in the hand animation, then DealerChoice again.
static func _use_item(s: Dictionary, ctx: Dictionary, wanted: String, candidates: Array, p: float, log: Array) -> Array:
	var own: bool = wanted in s["items_dealer"]
	if own:
		s["items_dealer"].erase(wanted)
		log = log + ["dealer uses %s" % wanted]
	else:
		s["items_dealer"].erase(GM.ITEM_ADRENALINE)
		s["items_player"].erase(wanted)
		log = log + ["dealer steals and uses %s" % wanted]

	match wanted:
		GM.ITEM_BEER:
			GM.eject(s)
		GM.ITEM_CIGARETTES:
			GM.heal(s, "dealer", 1)
		GM.ITEM_MEDICINE:
			var good := GM.copy(s)
			GM.heal(good, "dealer", 2)
			var bad := GM.copy(s)
			if not bad["wire_dealer"]:
				bad["hp_dealer"] = maxi(0, bad["hp_dealer"] - 1)
			var results: Array = []
			results.append_array(_choice(good, ctx.duplicate(), p * 0.5, log + ["dealer medicine +2"]))
			results.append_array(_choice(bad, ctx.duplicate(), p * 0.5, log + ["dealer medicine -1"]))
			return results
	return _choice(s, ctx, p, log)


static func _shoot(s: Dictionary, ctx: Dictionary, p: float, log: Array) -> Array:
	if ctx["target"] != "":
		var s2 := GM.shoot(s, "dealer", ctx["target"])
		return [GM.outcome(p, s2, log + ["dealer shoots %s" % ctx["target"]])]
	var results: Array = []
	for flip in coin_flip(s):
		var target: String = "self" if flip["value"] == 0 else "player"
		var s2 := GM.shoot(GM.copy(s), "dealer", target)
		results.append(GM.outcome(p * flip["p"], s2, log + ["dealer coin flip: shoots %s" % target]))
	return results


## DealerIntelligence.CoinFlip: 50/50 in the normal game; in DoN the majority
## of the remaining shells decides (live -> 1 = player, blank -> 0 = self).
static func coin_flip(s: Dictionary) -> Array:
	if s["endless"]:
		var live: int = s["shells"].count(GM.LIVE)
		var blank: int = s["shells"].count(GM.BLANK)
		if live > blank:
			return [{"value": 1, "p": 1.0}]
		if live < blank:
			return [{"value": 0, "p": 1.0}]
	return [{"value": 0, "p": 0.5}, {"value": 1, "p": 0.5}]


## DealerIntelligence.FigureOutShell (DoN only).
static func figure_out_shell(s: Dictionary) -> bool:
	var known: Array = s["dealer_known"]
	if not known.is_empty() and known[0]:
		return true
	var live: int = s["shells"].count(GM.LIVE)
	var blank: int = s["shells"].count(GM.BLANK)
	if live == 0 or blank == 0:
		return true
	for i in range(mini(known.size(), s["shells"].size())):
		if known[i]:
			if s["shells"][i] == GM.LIVE:
				live -= 1
			else:
				blank -= 1
	return live == 0 or blank == 0


## Merges outcomes that end in the same comparable state (sums probabilities).
static func _merge(outcomes: Array) -> Array:
	var by_key := {}
	var order: Array = []
	for o in outcomes:
		var s: Dictionary = o["state"]
		# Player items in table order: with adrenaline the dealer steals by order.
		var key: Array = [GM.comparable(s), s["items_player"].duplicate(), s["turn"], s["result"], s["player_breaks_next"], s["dealer_breaks_next"], s["dealer_known"].duplicate()]
		if by_key.has(key):
			by_key[key]["p"] += o["p"]
		else:
			by_key[key] = o.duplicate()
			order.append(key)
	var merged: Array = []
	for key in order:
		merged.append(by_key[key])
	return merged
