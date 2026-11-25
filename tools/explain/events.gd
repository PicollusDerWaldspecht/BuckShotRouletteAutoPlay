extends RefCounted
## Turns the planner's outcome logs (the "log" lines of GameModel and
## DealerModel outcomes) into events for the explainer page, by playing them on
## a copy of the state with the game model's rules, and lists every way the
## dealer's turns can go (DealerModel.resolve() merges the ways that end in the
## same state and keeps only the first one's log).
##
## Event fields:
##   who   "bot" | "dealer" ("" for a round end)
##   kind  "shot" | "item" | "steal" | "coin" | "phone" | "skip" | "wire" | "round_end"
##   shot:  target "self" | "other", shell "live" | "blank", dmg (0 on a blank),
##          victim "bot" | "dealer", hp [before, after] of the victim, again
##          (the shooter keeps the turn)
##   item / steal (steal: taken from the other side with adrenaline): item,
##          and by effect hp [before, after] (cigarettes, medicine), delta
##          (medicine: 2 or -1), shell (beer: the ejected shell), flip [from, to]
##          (inverter)
##   coin:  what "target" | "saw", result "self" | "player" | "saw" | "no saw"
##   phone: index (1-based shell the dealer's phone reveals), steal
##   skip:  who skips a turn in handcuffs; wire: whose wire was cut

var GM
var DM


func _init(gm, dm) -> void:
	GM = gm
	DM = dm


## Plays `log` (a bot action's outcome log followed by the dealer's, or the
## dealer's alone) from `state`; returns {"events": [event], "state": after}.
func replay(state: Dictionary, log: Array) -> Dictionary:
	var s: Dictionary = GM.copy(state)
	var events: Array = []
	var phone_index := 0
	var i := 0
	while i < log.size():
		var line: String = log[i]
		if line.begins_with("player shoots "):
			s = _shot(s, "bot", line.trim_prefix("player shoots "), events)
		elif line.begins_with("player uses ") or line.begins_with("player steals and uses "):
			s = _bot_item(s, line, events)
		elif line.begins_with("dealer phone reveals shell "):
			phone_index = int(line.trim_prefix("dealer phone reveals shell "))
		elif line.begins_with("dealer coin flip: shoots "):
			var target := line.trim_prefix("dealer coin flip: shoots ")
			events.append({"who": "dealer", "kind": "coin", "what": "target", "result": target})
			s = _shot(s, "dealer", target, events)
		elif line.begins_with("dealer coin flip: "):
			events.append({"who": "dealer", "kind": "coin", "what": "saw", "result": line.trim_prefix("dealer coin flip: ")})
		elif line.begins_with("dealer shoots "):
			s = _shot(s, "dealer", line.trim_prefix("dealer shoots "), events)
		elif line.begins_with("dealer uses ") or line.begins_with("dealer steals and uses "):
			var steal := line.begins_with("dealer steals")
			var item := line.trim_prefix("dealer steals and uses ") if steal else line.trim_prefix("dealer uses ")
			var delta := 0
			if item == GM.ITEM_MEDICINE and i + 1 < log.size() and String(log[i + 1]).begins_with("dealer medicine "):
				delta = 2 if String(log[i + 1]).ends_with("+2") else -1
				i += 1
			_dealer_item(s, item, steal, delta, phone_index, events)
			phone_index = 0
		i += 1
	return {"events": events, "state": s}


## Every way the dealer's turns from `state` can go, unmerged: [{"p", "log",
## "state"}] (DealerModel.resolve() without _merge()).
func dealer_paths(state: Dictionary) -> Array:
	var done: Array = []
	var queue: Array = [GM.outcome(1.0, GM.copy(state), [])]
	while not queue.is_empty():
		var o: Dictionary = queue.pop_back()
		var s: Dictionary = o["state"]
		if GM.is_over(s) or s["turn"] != "dealer":
			done.append({"p": o["p"], "log": o["log"], "state": s})
			continue
		for branch in DM.dealer_turn(s):
			queue.append(GM.outcome(o["p"] * branch["p"], branch["state"], o["log"] + branch["log"]))
	return done


func _side(who: String) -> String:
	return "player" if who == "bot" else "dealer"


## One shot by `who` ("bot" / "dealer") at `target` ("self", or the other side
## as "dealer" / "player" in the log), with the turn change that follows.
func _shot(s: Dictionary, who: String, target: String, events: Array) -> Dictionary:
	var at_self := target == "self"
	var victim: String = who if at_self else ("dealer" if who == "bot" else "bot")
	var vkey: String = "hp_" + _side(victim)
	var shell: String = s["shells"][0]
	var before: int = s[vkey]
	var dmg: int = GM.damage(s) if shell == GM.LIVE else 0
	var wires := [s["wire_player"], s["wire_dealer"]]
	var after: Dictionary = GM.shoot(s, _side(who), target if at_self else ("dealer" if who == "bot" else "player"))
	var again: bool = at_self and shell == GM.BLANK and after["result"] == ""
	events.append({"who": who, "kind": "shot", "target": "self" if at_self else "other", "shell": shell, "dmg": dmg,
		"victim": victim, "hp": [before, after[vkey]], "again": again})
	if after["wire_player"] and not wires[0]:
		events.append({"who": "bot", "kind": "wire"})
	if after["wire_dealer"] and not wires[1]:
		events.append({"who": "dealer", "kind": "wire"})
	if after["result"] == "":
		# The turn went to the side that did not shoot (or stayed after a blank
		# on oneself): a side that keeps it after a turn change skipped in cuffs.
		var passed: bool = not (at_self and shell == GM.BLANK)
		if passed and after["turn"] == _side(who):
			events.append({"who": "dealer" if who == "bot" else "bot", "kind": "skip"})
	elif after["result"] == "round_over":
		events.append({"who": "", "kind": "round_end"})
	return after


func _bot_item(s: Dictionary, line: String, events: Array) -> Dictionary:
	var steal := line.begins_with("player steals and uses ")
	var item := line.trim_prefix("player steals and uses ") if steal else line.trim_prefix("player uses ")
	var delta := 0
	if item.ends_with(" (+2)") or item.ends_with(" (-1)"):
		delta = 2 if item.ends_with(" (+2)") else -1
		item = item.substr(0, item.length() - 5)
	var hp_before: int = s["hp_player"]
	var first_shell: String = s["shells"][0] if not s["shells"].is_empty() else ""
	var outs: Array = GM.apply_player_action(s, {"type": "steal" if steal else "item", "name": item})
	var after: Dictionary = outs[0]["state"]
	for o in outs:
		if o["log"][0] == line:
			after = o["state"]
	var e := {"who": "bot", "kind": "steal" if steal else "item", "item": item}
	_effect_fields(e, item, delta, hp_before, after["hp_player"], first_shell, after)
	events.append(e)
	if after["result"] == "round_over":
		events.append({"who": "", "kind": "round_end"})
	return after


## A dealer item, the way DealerModel applies it (_choice() and _use_item()).
func _dealer_item(s: Dictionary, item: String, steal: bool, delta: int, phone_index: int, events: Array) -> void:
	if steal:
		s["items_dealer"].erase(GM.ITEM_ADRENALINE)
		s["items_player"].erase(item)
	else:
		s["items_dealer"].erase(item)
	var hp_before: int = s["hp_dealer"]
	var first_shell: String = s["shells"][0] if not s["shells"].is_empty() else ""
	match item:
		GM.ITEM_CIGARETTES:
			GM.heal(s, "dealer", 1)
		GM.ITEM_MEDICINE:
			if delta > 0:
				GM.heal(s, "dealer", 2)
			elif not s["wire_dealer"]:
				s["hp_dealer"] = maxi(0, s["hp_dealer"] - 1)
		GM.ITEM_BEER:
			GM.eject(s)
		GM.ITEM_HANDCUFFS:
			s["player_cuffed"] = true
		GM.ITEM_HANDSAW:
			s["sawed"] = true
		GM.ITEM_INVERTER:
			s["shells"][0] = GM.LIVE
		GM.ITEM_PHONE:
			if phone_index - 1 < s["dealer_known"].size() and phone_index > 0:
				s["dealer_known"][phone_index - 1] = true
	if item == GM.ITEM_PHONE:
		events.append({"who": "dealer", "kind": "phone", "index": phone_index, "steal": steal})
	else:
		var e := {"who": "dealer", "kind": "steal" if steal else "item", "item": item}
		_effect_fields(e, item, delta, hp_before, s["hp_dealer"], first_shell, s)
		events.append(e)
	if s["shells"].is_empty() and s["result"] == "":
		GM.end_round(s)
		events.append({"who": "", "kind": "round_end"})


func _effect_fields(e: Dictionary, item: String, delta: int, hp_before: int, hp_after: int, first_shell: String, after: Dictionary) -> void:
	match item:
		GM.ITEM_CIGARETTES:
			e["hp"] = [hp_before, hp_after]
		GM.ITEM_MEDICINE:
			e["delta"] = delta
			e["hp"] = [hp_before, hp_after]
		GM.ITEM_BEER:
			e["shell"] = first_shell
		GM.ITEM_INVERTER:
			e["flip"] = [first_shell, after["shells"][0] if not after["shells"].is_empty() else ""]
