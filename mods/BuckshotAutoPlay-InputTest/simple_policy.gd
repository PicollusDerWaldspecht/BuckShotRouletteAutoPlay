extends RefCounted
## Simple rule set for the InputTest mod. Not the real AutoPlay strategy (that
## will be an Expectimax search, see Notion page 10) - it only has to be good
## enough to drive every common action once. It already knows the chamber, so
## it never shoots itself with a live shell.
##
## Order of rules on the player's turn:
##   1. cigarettes if HP is below max and the wire is not cut
##   2. chamber live:  handsaw (if barrel intact), then handcuffs (if the dealer
##      is free and more shells follow), then shoot the dealer
##   3. chamber blank: shoot yourself (extra turn)
## Other items (beer, magnifier, DoN items) are ignored for now.


## state: StateReader.snapshot(); items: StateReader.player_item_nodes().
## Returns {} (nothing to do), {"kind": "item", "item": {...}, "reason": ...}
## or {"kind": "shoot", "target": "dealer"|"self", "reason": ...}.
static func decide(state: Dictionary, items: Array) -> Dictionary:
	var shells: Array = state.get("shells", [])
	if shells.is_empty():
		return {}
	var hp: Dictionary = state["hp"]
	var chamber: String = shells[0]

	if hp["player"] < hp["max"] and not state["wire_cut"]["player"]:
		var cigarettes = _usable(items, "cigarettes")
		if cigarettes != null:
			return _item(cigarettes, "HP %d below max %d" % [hp["player"], hp["max"]])

	if chamber == "live":
		if not state["sawed"]:
			var saw = _usable(items, "handsaw")
			if saw != null:
				return _item(saw, "chamber live: double damage")
		if not state["cuffs"]["dealer"] and shells.size() > 1:
			var cuffs = _usable(items, "handcuffs")
			if cuffs != null:
				return _item(cuffs, "chamber live, %d shells left: dealer skips a turn" % (shells.size() - 1))
		return {"kind": "shoot", "target": "dealer", "reason": "chamber live"}

	return {"kind": "shoot", "target": "self", "reason": "chamber blank: extra turn"}


## Target once the shotgun is in hand (re-checked from the current state).
static func shoot_target(state: Dictionary) -> String:
	var shells: Array = state.get("shells", [])
	if shells.is_empty():
		return ""
	return "dealer" if shells[0] == "live" else "self"


static func _usable(items: Array, item_name: String):
	for it in items:
		if it["name"] == item_name and it["usable"]:
			return it
	return null


static func _item(it: Dictionary, reason: String) -> Dictionary:
	return {"kind": "item", "item": it, "reason": reason}
