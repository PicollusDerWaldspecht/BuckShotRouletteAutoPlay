extends RefCounted
## Pure model of one Buckshot Roulette round: state as a Dictionary plus rule
## functions that return every possible outcome with its probability.
## Rebuilt from the decompiled game (RoundManager, ShotgunShooting,
## DealerIntelligence, ItemInteraction, HealthCounter, MedicineManager);
## see Notion pages 1-4. No game objects are touched, so this runs headless.
##
## State keys:
##   shells            Array[String] "live"/"blank", index 0 = chamber
##   hp_player, hp_dealer, max_hp
##   items_player      Array[String] item names
##   items_dealer      Array[String] item names in table order (= DealerChoice order)
##   player_cuffed, player_breaks_next, dealer_cuffed, dealer_breaks_next
##   sawed             handsaw active for the next shot (damage 2)
##   final_showdown    batch 3 of the normal game: wire cut at <= 2 HP
##   wire_player, wire_dealer
##   endless           Double or Nothing
##   dealer_known      Array[bool], burner-phone knowledge of the dealer (DoN)
##   turn              "player" or "dealer"
##   result            "" | "round_over" | "dealer_dead" | "player_dead"
##
## Outcomes are Arrays of {"p": float, "state": Dictionary, "log": Array[String]}.

const LIVE := "live"
const BLANK := "blank"
const ITEM_HANDSAW := "handsaw"
const ITEM_MAGNIFIER := "magnifying glass"
const ITEM_BEER := "beer"
const ITEM_CIGARETTES := "cigarettes"
const ITEM_HANDCUFFS := "handcuffs"
const ITEM_MEDICINE := "expired medicine"
const ITEM_PHONE := "burner phone"
const ITEM_ADRENALINE := "adrenaline"
const ITEM_INVERTER := "inverter"


## Builds a model state from StateReader.snapshot() at the start of a player turn.
static func from_snapshot(snap: Dictionary) -> Dictionary:
	var items: Dictionary = snap.get("items", {})
	var player_items: Array = []
	for it in items.get("player", []):
		player_items.append(it["name"])
	var dealer_items: Array = []
	for it in items.get("dealer", []):
		dealer_items.append(it["name"])
	var cuffs: Dictionary = snap.get("cuffs", {})
	var wire: Dictionary = snap.get("wire_cut", {})
	var hp: Dictionary = snap.get("hp", {})
	var endless: bool = snap.get("endless", false)
	return {
		"shells": Array(snap.get("shells", [])).duplicate(),
		"hp_player": int(hp.get("player", 0)),
		"hp_dealer": int(hp.get("dealer", 0)),
		"max_hp": int(hp.get("max", 0)),
		"items_player": player_items,
		"items_dealer": dealer_items,
		"player_cuffed": cuffs.get("player", false),
		"player_breaks_next": cuffs.get("player_breaks_free_next", false),
		"dealer_cuffed": cuffs.get("dealer", false),
		"dealer_breaks_next": cuffs.get("dealer_breaks_free_next", false),
		"sawed": snap.get("sawed", false),
		"final_showdown": int(snap.get("batch", 0)) == 2 and not endless,
		"wire_player": wire.get("player", false),
		"wire_dealer": wire.get("dealer", false),
		"endless": endless,
		"dealer_known": Array(snap.get("dealer_known_shells", [])).duplicate(),
		"turn": "player",
		"result": "",
	}


static func copy(state: Dictionary) -> Dictionary:
	return state.duplicate(true)


static func outcome(p: float, state: Dictionary, log: Array) -> Dictionary:
	return {"p": p, "state": state, "log": log}


static func damage(state: Dictionary) -> int:
	return 2 if state["sawed"] else 1


static func is_over(state: Dictionary) -> bool:
	return state["result"] != ""


# --- player actions ---------------------------------------------------------

## All actions the player may take now. Items follow the game's own blocking
## rules (PermissionManager.SetStackInvalidIndicators).
static func player_actions(state: Dictionary) -> Array:
	var actions: Array = [
		{"type": "shoot", "target": "self"},
		{"type": "shoot", "target": "dealer"},
	]
	var seen := {}
	for name in state["items_player"]:
		if seen.has(name):
			continue
		seen[name] = true
		if name == ITEM_ADRENALINE:
			var stolen := {}
			for d in state["items_dealer"]:
				if d != ITEM_ADRENALINE and not stolen.has(d) and _item_allowed(state, d):
					stolen[d] = true
					actions.append({"type": "steal", "name": d})
		elif _item_allowed(state, name):
			actions.append({"type": "item", "name": name})
	return actions


static func _item_allowed(state: Dictionary, name: String) -> bool:
	if name == ITEM_HANDSAW and state["sawed"]:
		return false
	if name == ITEM_HANDCUFFS and state["dealer_cuffed"]:
		return false
	return true


## Applies one player action. The returned states may have turn == "dealer";
## resolve those with DealerModel.resolve().
static func apply_player_action(state: Dictionary, action: Dictionary) -> Array:
	var s := copy(state)
	match action["type"]:
		"shoot":
			return [outcome(1.0, shoot(s, "player", action["target"]), ["player shoots %s" % action["target"]])]
		"item":
			s["items_player"].erase(action["name"])
			return _player_item_effect(s, action["name"], "player uses %s" % action["name"])
		"steal":
			s["items_player"].erase(ITEM_ADRENALINE)
			s["items_dealer"].erase(action["name"])
			return _player_item_effect(s, action["name"], "player steals and uses %s" % action["name"])
	push_error("unknown action %s" % str(action))
	return []


static func _player_item_effect(s: Dictionary, name: String, text: String) -> Array:
	match name:
		ITEM_HANDSAW:
			s["sawed"] = true
		ITEM_BEER:
			eject(s)
			if s["shells"].is_empty():
				end_round(s)
		ITEM_CIGARETTES:
			heal(s, "player", 1)
		ITEM_HANDCUFFS:
			s["dealer_cuffed"] = true
			s["dealer_breaks_next"] = false
		ITEM_INVERTER:
			s["shells"][0] = BLANK if s["shells"][0] == LIVE else LIVE
		ITEM_MEDICINE:
			var good := copy(s)
			heal(good, "player", 2)
			var bad := copy(s)
			# MedicineManager: the player loses 1 HP even with the wire cut.
			bad["hp_player"] = maxi(0, bad["hp_player"] - 1)
			if bad["hp_player"] == 0:
				bad["result"] = "player_dead"
			return [
				outcome(0.5, good, [text + " (+2)"]),
				outcome(0.5, bad, [text + " (-1)"]),
			]
		_:
			pass  # magnifying glass, burner phone: no state change
	return [outcome(1.0, s, [text])]


# --- shared rules -----------------------------------------------------------

## Shotgun empty: the next StartRound removes all handcuffs
## (HandcuffManager.RemoveAllCuffsRoutine); the saw is already reset.
static func end_round(s: Dictionary) -> void:
	s["result"] = "round_over"
	s["player_cuffed"] = false
	s["player_breaks_next"] = false
	s["dealer_cuffed"] = false
	s["dealer_breaks_next"] = false


static func heal(s: Dictionary, side: String, amount: int) -> void:
	if s["wire_" + side]:
		return
	var key: String = "hp_" + side
	s[key] = mini(s[key] + amount, s["max_hp"])


static func eject(s: Dictionary) -> String:
	var shell: String = s["shells"].pop_front()
	if not s["dealer_known"].is_empty():
		s["dealer_known"].pop_front()
	return shell


## Final showdown: HealthCounter cuts the wire at <= 2 HP and sets HP to 1.
static func _wire_check(s: Dictionary) -> void:
	if not s["final_showdown"]:
		return
	for side in ["player", "dealer"]:
		var key: String = "hp_" + side
		if s[key] > 0 and s[key] <= 2 and not s["wire_" + side]:
			s["wire_" + side] = true
			s[key] = 1


## One shot including the turn change that follows (RoundManager.EndTurn,
## DealerIntelligence.EndDealerTurn and the handcuff checks).
static func shoot(s: Dictionary, shooter: String, target: String) -> Dictionary:
	var shell := eject(s)
	var victim: String = shooter if target == "self" else ("dealer" if shooter == "player" else "player")
	if shell == LIVE:
		var key: String = "hp_" + victim
		s[key] = maxi(0, s[key] - damage(s))
		_wire_check(s)
	s["sawed"] = false  # SegmentManager.GrowBarrel after every shot
	if s["hp_dealer"] == 0:
		s["result"] = "dealer_dead"
		return s
	if s["hp_player"] == 0:
		s["result"] = "player_dead"
		return s

	var again: bool = target == "self" and shell == BLANK
	if shooter == "player":
		if again:
			_to_player(s, false)
		else:
			_to_dealer(s)
	else:
		if again:
			if s["shells"].is_empty():
				end_round(s)
			else:
				s["turn"] = "dealer"   # EndDealerTurn(true) -> new dealer turn
		else:
			_to_player(s, true)
	return s


## RoundManager.EndTurn(false): dealer's turn, unless he is cuffed.
static func _to_dealer(s: Dictionary) -> void:
	if s["shells"].is_empty():
		end_round(s)
		return
	if not s["dealer_cuffed"]:
		s["turn"] = "dealer"
	elif not s["dealer_breaks_next"]:
		s["dealer_breaks_next"] = true   # first check: dealer skips this turn
		s["turn"] = "player"
	else:
		s["dealer_cuffed"] = false        # second check: breaks free
		s["dealer_breaks_next"] = true    # game quirk: flag stays true
		s["turn"] = "dealer"


## RoundManager.EndTurn(true) -> BeginPlayerTurn: player's turn, unless cuffed.
static func _to_player(s: Dictionary, check_cuffs: bool) -> void:
	if s["shells"].is_empty():
		end_round(s)
		return
	if not check_cuffs or not s["player_cuffed"]:
		s["turn"] = "player"
	elif not s["player_breaks_next"]:
		s["player_breaks_next"] = true
		s["turn"] = "dealer"
	else:
		s["player_cuffed"] = false
		s["player_breaks_next"] = false
		s["turn"] = "player"


## Fields compared against real game states in the replay tests.
static func comparable(s: Dictionary) -> Dictionary:
	var p: Array = s["items_player"].duplicate()
	p.sort()
	return {
		"shells": s["shells"],
		"hp_player": s["hp_player"],
		"hp_dealer": s["hp_dealer"],
		"items_player": p,
		"items_dealer": s["items_dealer"],
		"player_cuffed": s["player_cuffed"],
		"dealer_cuffed": s["dealer_cuffed"],
		"sawed": s["sawed"],
		"wire_player": s["wire_player"],
		"wire_dealer": s["wire_dealer"],
	}
