extends SceneTree
## Headless tests for shared/game_model.gd and shared/dealer_model.gd.
## Run with tools/run_tests.ps1 (uses the game exe in --headless --script mode,
## no Godot editor needed). Exit code 0 = all passed.
##
##  1. Unit tests: scenarios taken from the recorded manual game
##     (testdata/playtests/2026-11-21_normal_full-win.jsonl) and basic rules.
##  2. Replay tests: every player decision in testdata/playtests/*inputtest*actions*.jsonl
##     is replayed in the model (player action + dealer turns) and must reach
##     the state the real game showed at the next player decision.

var GM
var DM
var _passed := 0
var _failed := 0
var _root := ""


func _init() -> void:
	_root = get_script().resource_path.get_base_dir().get_base_dir()
	GM = load(_root.path_join("shared/game_model.gd"))
	DM = load(_root.path_join("shared/dealer_model.gd"))
	print("== unit tests")
	_unit_tests()
	print("== replay tests")
	_replay_tests()
	print("== %d passed, %d failed" % [_passed, _failed])
	quit(0 if _failed == 0 else 1)


# --- helpers ----------------------------------------------------------------

func _state(over: Dictionary) -> Dictionary:
	var s := {
		"shells": [], "hp_player": 4, "hp_dealer": 4, "max_hp": 4,
		"items_player": [], "items_dealer": [],
		"player_cuffed": false, "player_breaks_next": false,
		"dealer_cuffed": false, "dealer_breaks_next": false,
		"sawed": false, "final_showdown": false,
		"wire_player": false, "wire_dealer": false,
		"endless": false, "dealer_known": [], "turn": "player", "result": "",
	}
	for k in over:
		s[k] = over[k]
	if s["dealer_known"].is_empty():
		for i in range(s["shells"].size()):
			s["dealer_known"].append(false)
	return s


func _check(name: String, ok: bool, detail := "") -> void:
	if ok:
		_passed += 1
	else:
		_failed += 1
		print("  FAIL %s %s" % [name, detail])


func _total_p(outcomes: Array) -> float:
	var t := 0.0
	for o in outcomes:
		t += o["p"]
	return t


func _describe(outcomes: Array) -> String:
	var parts: Array = []
	for o in outcomes:
		parts.append("p=%.3f %s %s | %s" % [o["p"], JSON.stringify(GM.comparable(o["state"])), o["state"]["result"], " > ".join(PackedStringArray(o["log"]))])
	return "\n      " + "\n      ".join(PackedStringArray(parts))


# --- unit tests -------------------------------------------------------------

func _unit_tests() -> void:
	# Manual game, batch 3, t=828-850 s: the beer bug. Dealer: beer (wastes a
	# live) -> magnifier (blank) -> beer on the known blank -> knowledge is not
	# reset -> shoots himself with a live -> 3 -> 2 HP -> wire cut -> 1 HP.
	var s := _state({
		"shells": ["live", "blank", "live", "blank", "live", "blank"],
		"hp_player": 6, "hp_dealer": 3, "max_hp": 6, "final_showdown": true,
		"items_player": ["cigarettes", "cigarettes", "handcuffs", "handcuffs"],
		"items_dealer": ["beer", "handsaw", "magnifying glass", "magnifying glass", "handsaw", "handsaw", "beer", "magnifying glass"],
		"dealer_breaks_next": true, "turn": "dealer",
	})
	var out: Array = DM.resolve(s)
	_check("beer bug: one outcome", out.size() == 1, _describe(out))
	if out.size() == 1:
		var e: Dictionary = out[0]["state"]
		_check("beer bug: shells", e["shells"] == ["blank", "live", "blank"], str(e["shells"]))
		_check("beer bug: dealer 1 HP + wire", e["hp_dealer"] == 1 and e["wire_dealer"], "%d %s" % [e["hp_dealer"], e["wire_dealer"]])
		_check("beer bug: items", e["items_dealer"] == ["handsaw", "magnifying glass", "handsaw", "handsaw", "magnifying glass"], str(e["items_dealer"]))
		_check("beer bug: player's turn", e["turn"] == "player" and e["result"] == "")

	# Manual game, batch 2, t=461-497 s: handcuffs -> beer -> cigarettes, second
	# handcuffs unused, coin flip with a blank, last live at the player. Both
	# coin-flip branches end in the same state.
	s = _state({
		"shells": ["blank", "blank", "live"], "hp_player": 4, "hp_dealer": 2,
		"items_player": ["handcuffs", "magnifying glass", "handcuffs"],
		"items_dealer": ["handcuffs", "beer", "cigarettes", "handcuffs"], "turn": "dealer",
	})
	out = DM.resolve(s)
	_check("cuffs-beer-cigs: probabilities sum to 1", absf(_total_p(out) - 1.0) < 0.0001, str(_total_p(out)))
	_check("cuffs-beer-cigs: merged into one outcome", out.size() == 1, _describe(out))
	if out.size() >= 1:
		var e: Dictionary = out[0]["state"]
		_check("cuffs-beer-cigs: round over, HP 3 vs 3", e["result"] == "round_over" and e["hp_player"] == 3 and e["hp_dealer"] == 3, _describe(out))
		_check("cuffs-beer-cigs: dealer keeps 1 handcuffs", e["items_dealer"] == ["handcuffs"], str(e["items_dealer"]))

	# Rules: blank on yourself keeps the turn, live on the dealer passes it.
	s = _state({"shells": ["blank", "live", "blank"]})
	var r: Array = GM.apply_player_action(s, {"type": "shoot", "target": "self"})
	_check("blank on self keeps the turn", r[0]["state"]["turn"] == "player")
	s = _state({"shells": ["live", "live", "blank"]})
	r = GM.apply_player_action(s, {"type": "shoot", "target": "dealer"})
	_check("live on dealer: -1 and dealer's turn", r[0]["state"]["hp_dealer"] == 3 and r[0]["state"]["turn"] == "dealer")

	# Handcuffs: the dealer skips exactly one turn.
	s = _state({"shells": ["live", "blank", "blank"], "items_player": ["handcuffs"]})
	r = GM.apply_player_action(s, {"type": "item", "name": "handcuffs"})
	var st: Dictionary = GM.apply_player_action(r[0]["state"], {"type": "shoot", "target": "dealer"})[0]["state"]
	_check("cuffed dealer: first check skips him", st["turn"] == "player" and st["dealer_cuffed"])
	st = GM.apply_player_action(st, {"type": "shoot", "target": "dealer"})[0]["state"]
	_check("cuffed dealer: second check frees him", st["turn"] == "dealer" and not st["dealer_cuffed"])

	# Saw: damage 2 for one shot only.
	s = _state({"shells": ["live", "live", "blank"], "items_player": ["handsaw"]})
	r = GM.apply_player_action(s, {"type": "item", "name": "handsaw"})
	st = GM.apply_player_action(r[0]["state"], {"type": "shoot", "target": "dealer"})[0]["state"]
	_check("saw: 2 damage, then reset", st["hp_dealer"] == 2 and not st["sawed"])

	# Final showdown: <= 2 HP -> wire cut and HP 1, no more healing.
	s = _state({"shells": ["live", "blank"], "hp_dealer": 3, "max_hp": 6, "final_showdown": true})
	st = GM.apply_player_action(s, {"type": "shoot", "target": "dealer"})[0]["state"]
	_check("wire: 3 -> 2 -> cut, HP 1", st["hp_dealer"] == 1 and st["wire_dealer"])
	GM.heal(st, "dealer", 1)
	_check("wire: no healing", st["hp_dealer"] == 1)

	# Medicine: 50/50 branches, -1 at 1 HP kills the player.
	s = _state({"shells": ["live", "blank"], "hp_player": 1, "items_player": ["expired medicine"], "endless": true})
	r = GM.apply_player_action(s, {"type": "item", "name": "expired medicine"})
	_check("medicine: two branches 50/50", r.size() == 2 and absf(_total_p(r) - 1.0) < 0.0001)
	_check("medicine at 1 HP: one branch is death", r[1]["state"]["result"] == "player_dead")

	# Dealer with only the last shell: always knows it.
	s = _state({"shells": ["live"], "turn": "dealer"})
	out = DM.resolve(s)
	_check("last live: dealer shoots the player", out.size() == 1 and out[0]["state"]["hp_player"] == 3, _describe(out))


# --- replay tests -----------------------------------------------------------

func _replay_tests() -> void:
	var dir := _root.path_join("testdata/playtests")
	var files := DirAccess.get_files_at(dir)
	var found := false
	for f in files:
		if f.contains("inputtest") and f.contains("actions") and f.ends_with(".jsonl"):
			found = true
			_replay_file(dir.path_join(f))
	_check("replay data present", found, "no *inputtest*actions*.jsonl in testdata/playtests")


func _replay_file(path: String) -> void:
	var entries: Array = []
	var file := FileAccess.open(path, FileAccess.READ)
	while not file.eof_reached():
		var line := file.get_line().strip_edges()
		if line != "":
			entries.append(JSON.parse_string(line))
	# Player decisions with their action and, for shots, the chosen target.
	var decisions: Array = []
	for i in range(entries.size()):
		var e: Dictionary = entries[i]
		if e.get("phase") != "player_turn" or not e.has("state"):
			continue
		var action := {}
		var text: String = e["action"]
		if text.begins_with("use "):
			action = {"type": "item", "name": text.substr(4)}
		elif text.begins_with("grab shotgun"):
			for j in range(i + 1, entries.size()):
				if entries[j].get("phase") == "shoot_choice":
					action = {"type": "shoot", "target": "dealer" if entries[j]["action"] == "shoot dealer" else "self"}
					break
		if not action.is_empty():
			decisions.append({"state": e["state"], "action": action, "t": e["t_ms"]})

	var checked := 0
	var fails_before := _failed
	for i in range(decisions.size() - 1):
		var d: Dictionary = decisions[i]
		var nxt: Dictionary = decisions[i + 1]["state"]
		var s0: Dictionary = GM.from_snapshot(d["state"])
		var outcomes: Array = []
		for o in GM.apply_player_action(s0, d["action"]):
			for r in DM.resolve(o["state"]):
				outcomes.append(GM.outcome(o["p"] * r["p"], r["state"], o["log"] + r["log"]))
		var name := "%s t=%.1fs %s" % [path.get_file(), d["t"] / 1000.0, JSON.stringify(d["action"])]
		_check(name + " probabilities", absf(_total_p(outcomes) - 1.0) < 0.0001, str(_total_p(outcomes)))

		var same_round: bool = nxt["batch"] == d["state"]["batch"] and nxt["round"] == d["state"]["round"]
		var ok := false
		if same_round:
			var want: Dictionary = GM.comparable(GM.from_snapshot(nxt))
			for o in outcomes:
				if o["state"]["result"] == "" and o["state"]["turn"] == "player" and GM.comparable(o["state"]) == want:
					ok = true
			_check(name, ok, "\n    want %s%s" % [JSON.stringify(want), _describe(outcomes)])
		else:
			var want_result := "dealer_dead" if nxt["batch"] != d["state"]["batch"] else "round_over"
			for o in outcomes:
				if o["state"]["result"] == want_result:
					ok = true
			_check(name + " -> " + want_result, ok, _describe(outcomes))
		checked += 1
	print("  %s: %d decisions replayed, %d failed" % [path.get_file(), checked, _failed - fails_before])
