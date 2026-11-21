extends RefCounted
## Decision object for the shared bot driver: turns the game snapshot into a
## model state, asks the Expectimax planner and maps its choice back to the
## item nodes on the table. Every decision is logged with its expected value
## and the values of the alternatives.

var GM
var planner
var _pending_target := ""


func _init(mod_dir: String) -> void:
	GM = load(mod_dir.path_join("shared/game_model.gd"))
	planner = load(mod_dir.path_join("shared/planner.gd")).new()


func decide(state: Dictionary, item_nodes: Array) -> Dictionary:
	if state.get("shells", []).is_empty():
		return {}
	var model: Dictionary = GM.from_snapshot(state)
	planner.next_round_items = int(state.get("next_round_items", 0))

	var t0 := Time.get_ticks_msec()
	var r: Dictionary = planner.best_action(model)
	var action: Dictionary = r["action"]
	var alts: Array = []
	for alt in r["alternatives"]:
		alts.append({"action": _text(alt["action"]), "value": snappedf(alt["value"], 0.1)})
	var details := {"value": snappedf(r["value"], 0.1), "nodes": r["nodes"], "approximate": r["approximate"],
		"ms": Time.get_ticks_msec() - t0, "alternatives": alts}
	var parts := PackedStringArray()
	for i in range(mini(alts.size(), 4)):
		parts.append("%s=%.1f" % [alts[i]["action"], alts[i]["value"]])
	var reason := "EV %.1f (%s)" % [r["value"], ", ".join(parts)]
	if action["type"] == "item" and action["name"] in planner.NO_EFFECT_ITEMS and planner.slots_short(model):
		reason = "free a slot for the next handout (%d items, %d free) - %s" % [planner.next_round_items, 8 - model["items_player"].size(), reason]

	match action["type"]:
		"shoot":
			_pending_target = action["target"]
			return {"kind": "shoot", "target": action["target"], "reason": reason, "details": details}
		"item":
			var node := _find(item_nodes, action["name"])
			if node.is_empty():
				return {}
			return {"kind": "item", "item": node, "reason": reason, "details": details}
		"steal":
			var adrenaline := _find(item_nodes, GM.ITEM_ADRENALINE)
			if adrenaline.is_empty():
				return {}
			return {"kind": "steal", "name": action["name"], "item": adrenaline, "reason": reason, "details": details}
	return {}


## Target once the shotgun is in hand: the one planned in decide(). Without a
## plan (shotgun grabbed by hand) the planner compares the two shots.
func shoot_target(state: Dictionary) -> String:
	if _pending_target != "":
		var t := _pending_target
		_pending_target = ""
		return t
	if state.get("shells", []).is_empty():
		return ""
	var model: Dictionary = GM.from_snapshot(state)
	var r: Dictionary = planner.best_action(model)
	for alt in r["alternatives"]:
		if alt["action"]["type"] == "shoot":
			return alt["action"]["target"]
	return "dealer"


func _find(item_nodes: Array, name: String) -> Dictionary:
	for it in item_nodes:
		if it["name"] == name and it["usable"]:
			return it
	return {}


static func _text(a: Dictionary) -> String:
	match a["type"]:
		"shoot":
			return "shoot " + a["target"]
		"item":
			return "use " + a["name"]
		"steal":
			return "steal " + a["name"]
	return str(a)
