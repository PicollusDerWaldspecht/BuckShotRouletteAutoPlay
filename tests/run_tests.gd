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
##  3. Planner tests: scenarios with a known right answer, plus a worst-case
##     speed check (8 shells, full slots on both sides).

var GM
var DM
var Planner
var _passed := 0
var _failed := 0
var _root := ""


func _init() -> void:
	_root = get_script().resource_path.get_base_dir().get_base_dir()
	GM = load(_root.path_join("shared/game_model.gd"))
	DM = load(_root.path_join("shared/dealer_model.gd"))
	Planner = load(_root.path_join("shared/planner.gd"))
	print("== compile check")
	_compile_check()
	print("== unit tests")
	_unit_tests()
	print("== replay tests")
	_replay_tests()
	print("== planner tests")
	_planner_tests()
	_planner_tie_tests()
	print("== edge cases")
	_edge_case_tests()
	print("== prognosis")
	_prognosis_tests()
	print("== trace")
	_trace_tests()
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


# --- compile check ----------------------------------------------------------

## Every script in shared/ and mods/*/ must compile. Skipped: mod_main.gd
## (extends "shared/..." which only exists inside the mod zip) and scripts
## that use the ModLoader API (ModLoaderLog / ModLoaderMod cannot be resolved
## in --script mode); those are checked by loading the mods in the game.
const COMPILE_SKIP := ["mod_main.gd", "bot_driver.gd"]

func _compile_check() -> void:
	var paths: Array = []
	for f in DirAccess.get_files_at(_root.path_join("shared")):
		if f.ends_with(".gd") and not f in COMPILE_SKIP:
			paths.append(_root.path_join("shared").path_join(f))
	for d in DirAccess.get_directories_at(_root.path_join("mods")):
		var dir: String = _root.path_join("mods").path_join(d)
		for f in DirAccess.get_files_at(dir):
			if f.ends_with(".gd") and not f in COMPILE_SKIP:
				paths.append(dir.path_join(f))
	var explain_dir := _root.path_join("tools/explain")
	if DirAccess.dir_exists_absolute(explain_dir):
		for f in DirAccess.get_files_at(explain_dir):
			if f.ends_with(".gd"):
				paths.append(explain_dir.path_join(f))
	for path in paths:
		var script = load(path)
		_check("compiles: " + path.trim_prefix(_root + "/"), script != null and script.can_instantiate())


# --- unit tests -------------------------------------------------------------

func _unit_tests() -> void:
	# Double or Nothing stop rule (shared/don_rule.gd).
	var DonRule = load(_root.path_join("shared/don_rule.gd"))
	_check("don rule: fixed cycles, 1 of 2 -> double", DonRule.should_double(47282, 1, 2, 0))
	_check("don rule: fixed cycles, 2 of 2 -> take", not DonRule.should_double(94564, 2, 2, 0))
	_check("don rule: below target -> double", DonRule.should_double(752000, 5, 1, 1000000))
	_check("don rule: target reached -> take", not DonRule.should_double(1504000, 6, 1, 1000000))
	_check("don rule: target wins over cycles", DonRule.should_double(94564, 2, 2, 1000000))
	_check("don rule: 47000 -> 1 Mio needs 6 cycles", DonRule.cycles_for_target(47000, 1000000) == 6, str(DonRule.cycles_for_target(47000, 1000000)))
	_check("don rule: survival of 5 cycles at 99 %", absf(DonRule.survival(0.99, 5) - 0.951) < 0.001)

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
		if f.contains("actions") and f.ends_with(".jsonl"):
			found = true
			_replay_file(dir.path_join(f))
	_check("replay data present", found, "no *actions*.jsonl in testdata/playtests")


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
		if text.contains(", then steal "):
			action = {"type": "steal", "name": text.get_slice(", then steal ", 1)}
		elif text.begins_with("use "):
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
			# Next decision is in a new round: the shotgun ran empty, the batch was
			# won, or the player died (same batch starts over at round 0, full HP).
			var wanted: Array = ["round_over"]
			if nxt["batch"] != d["state"]["batch"]:
				wanted = ["dealer_dead"]
			elif nxt["round"] == 0 and nxt["hp"]["player"] == nxt["hp"]["max"]:
				wanted = ["round_over", "player_dead"]
			for o in outcomes:
				if o["state"]["result"] in wanted:
					ok = true
			_check(name + " -> " + "/".join(PackedStringArray(wanted)), ok, _describe(outcomes))
		checked += 1
	print("  %s: %d decisions replayed, %d failed" % [path.get_file(), checked, _failed - fails_before])


# --- planner tests ----------------------------------------------------------

func _plan(over: Dictionary) -> Dictionary:
	var planner = Planner.new()
	return planner.best_action(_state(over))


func _pick_item(rng: RandomNumberGenerator, maxima: Dictionary, have: Array) -> String:
	var opts: Array = []
	for k in maxima:
		if have.count(k) < maxima[k]:
			opts.append(k)
	return opts[rng.randi_range(0, opts.size() - 1)] if not opts.is_empty() else ""


## Plays the player's own turns with the planner while every action has one
## outcome (no dealer turn, no medicine); returns the action texts.
func _own_turns(planner, s: Dictionary) -> Array:
	var out: Array = []
	var st: Dictionary = GM.copy(s)
	for i in range(20):
		if st["result"] != "" or st["turn"] != "player" or st["shells"].is_empty():
			break
		var a: Dictionary = planner.best_action(st)["action"]
		out.append(_act_text(a))
		var res: Array = GM.apply_player_action(st, a)
		if res.size() != 1:
			break
		st = res[0]["state"]
	return out


func _act_text(a: Dictionary) -> String:
	return "%s %s" % [a["type"], a.get("target", a.get("name", ""))]


func _alts(r: Dictionary) -> String:
	var parts: Array = []
	for alt in r["alternatives"]:
		parts.append("%s=%.2f" % [_act_text(alt["action"]), alt["value"]])
	return ", ".join(PackedStringArray(parts))


func _planner_tests() -> void:
	# The beer example from the strategy notes: 1 HP, live-live, beer in hand.
	# Shooting the dealer now hands him the last (known) live -> death.
	var r := _plan({"shells": ["live", "live"], "hp_player": 1, "hp_dealer": 2, "max_hp": 2, "items_player": ["beer"]})
	_check("planner: 1 HP, live-live -> beer first", _act_text(r["action"]) == "item beer", _alts(r))

	# Blank then live, no items: blank on yourself keeps the turn for the live.
	r = _plan({"shells": ["blank", "live"]})
	_check("planner: blank-live -> shoot self", _act_text(r["action"]) == "shoot self", _alts(r))

	# Blank-live-live, no items: wasting the blank on the dealer is better. On
	# yourself you must fire the first live and he knows the last one; on him he
	# gets the turn without knowing and coin-flips himself a live half the time.
	r = _plan({"shells": ["blank", "live", "live"]})
	_check("planner: blank-live-live -> blank at the dealer", _act_text(r["action"]) == "shoot dealer", _alts(r))

	# Live in the chamber: never shoot yourself.
	r = _plan({"shells": ["live", "blank", "live"]})
	_check("planner: live -> shoot dealer", _act_text(r["action"]) == "shoot dealer", _alts(r))

	# Saw + handcuffs before two lives: an item first, and it beats shooting at once.
	r = _plan({"shells": ["live", "live", "blank"], "hp_dealer": 4, "items_player": ["handsaw", "handcuffs"]})
	var shoot_now := 0.0
	for alt in r["alternatives"]:
		if _act_text(alt["action"]) == "shoot dealer":
			shoot_now = alt["value"]
	_check("planner: live-live with saw + cuffs -> item first", r["action"]["type"] == "item" and r["value"] > shoot_now, _alts(r))

	# Dealer on 2 HP, live chamber, saw: saw + shot wins the batch now.
	r = _plan({"shells": ["live", "blank", "blank"], "hp_dealer": 2, "items_player": ["handsaw"]})
	_check("planner: lethal saw shot", _act_text(r["action"]) == "item handsaw" and r["value"] >= Planner.WIN - 1.0, _alts(r))

	# Expired medicine at 1 HP is never worth the 50 % death.
	r = _plan({"shells": ["blank", "live", "blank"], "hp_player": 1, "items_player": ["expired medicine"], "endless": true})
	_check("planner: no medicine at 1 HP", _act_text(r["action"]) != "item expired medicine", _alts(r))

	# No-effect items (magnifier / phone) are searched only when the next
	# handout will not fit (or the dealer can steal). The search weighs the
	# freed slot against the time a discard costs. (At 1 HP against a dealer on
	# 4, where the slot counts: with three beers and two pairs of handcuffs the
	# batch is as good as won, and the slot is worth less than the 6.6 s.)
	var planner = Planner.new()
	planner.next_round_items = 2
	var s := _state({"shells": ["blank"], "hp_player": 1, "items_player": ["magnifying glass", "magnifying glass", "magnifying glass", "magnifying glass",
		"magnifying glass", "beer", "cigarettes"]})
	_check("planner: discard magnifier for slots", "item magnifying glass" in _own_turns(planner, s), str(_own_turns(planner, s)))
	var s_won := _state({"shells": ["blank"], "hp_player": 2, "items_player": ["magnifying glass", "beer", "beer", "beer", "handcuffs", "handcuffs", "handsaw"]})
	_check("planner: no discard when the batch is as good as won", not "item magnifying glass" in _own_turns(planner, s_won), str(_own_turns(planner, s_won)))
	planner.next_round_items = 1
	_check("planner: no discard when slots suffice", not "item magnifying glass" in _own_turns(planner, s), str(_own_turns(planner, s)))

	# AutoPlay run, batch 3 round 2: 6 items (4 beer, 2 magnifier), 4 coming,
	# three blanks left: at least two slots are freed before the round ends, so
	# the whole handout fits. (On the batch scale the beers are the way: each
	# one ejects a blank in 7.5 s instead of a 10.5 s shot and frees its slot;
	# at this batch win chance the beers kept would be worth less than the time.)
	planner = Planner.new()
	planner.next_round_items = 4
	s = _state({"shells": ["blank", "blank", "blank"], "max_hp": 6, "hp_player": 5,
		"items_player": ["beer", "beer", "beer", "magnifying glass", "beer", "magnifying glass"]})
	var turns := _own_turns(planner, s)
	var used := 0
	for t in turns:
		if t.begins_with("item "):
			used += 1
	_check("planner: two slots freed within the round", used >= 2, str(turns))

	# AutoPlay v0.6.2 DoN run, cycle 1 batch 3: slots short, but the live
	# kills the dealer and wins the batch - the items are gone afterwards, so a
	# discard only costs time.
	planner = Planner.new()
	planner.next_round_items = 4
	s = _state({"shells": ["live", "blank"], "hp_dealer": 1, "endless": true,
		"items_player": ["expired medicine", "burner phone", "magnifying glass", "magnifying glass", "beer", "handcuffs", "handsaw"]})
	turns = _own_turns(planner, s)
	_check("planner: no discard when the batch is won this round", turns == ["shoot dealer"], str(turns))
	planner.next_round_items = 0
	s = _state({"shells": ["blank", "live", "blank"], "items_player": ["handsaw", "handcuffs", "beer", "cigarettes", "handsaw", "handcuffs", "beer", "magnifying glass"]})
	var acts: Array = []
	for a in planner.search_actions(s):
		acts.append(_act_text(a))
	_check("planner: magnifier not searched without slot need or steal", not "item magnifying glass" in acts, str(acts))

	# Turn-start rule (review): magnifier / phone are offered only at the start
	# of an own turn. Here the live leaves the dealer on 2 HP and his coin flip
	# decides whether the round ends with him on 1 HP (a won batch, the slots do
	# not matter), so the two discards wait until after his turn - which needs
	# the turn-start flag to stay on after the first magnifier.
	# Guards the flag after a no-effect use (the flags after a dealer turn and
	# after medicine below the root are guarded by the property test below).
	planner = Planner.new()
	planner.next_round_items = 4
	s = _state({"shells": ["live", "live", "blank"], "hp_dealer": 3,
		"items_player": ["magnifying glass", "magnifying glass", "magnifying glass", "magnifying glass", "magnifying glass", "magnifying glass"]})
	r = planner.best_action(s)
	_check("planner: turn start - shoot first, discard after the dealer's turn", _act_text(r["action"]) == "shoot dealer", _alts(r))

	# Root alternatives are exact (review): an action that keeps the turn is
	# valued as if the bot decides again afterwards (discards allowed then).
	planner = Planner.new()
	planner.next_round_items = 4
	s = _state({"shells": ["live"], "items_player": ["magnifying glass", "beer", "beer", "handsaw", "handcuffs", "handcuffs", "cigarettes"]})
	r = planner.best_action(s)
	var exact := true
	var detail := PackedStringArray()
	for alt in r["alternatives"]:
		var outs: Array = GM.apply_player_action(s, alt["action"])
		if outs.size() != 1 or outs[0]["state"]["turn"] != "player" or outs[0]["state"]["result"] != "" or outs[0]["state"]["shells"].is_empty():
			continue
		var p2 = Planner.new()
		p2.next_round_items = 4
		var again: float = p2.best_action(outs[0]["state"])["value"] - p2.weights["time"] * p2.action_seconds(alt["action"])
		detail.append("%s %.2f vs %.2f" % [_act_text(alt["action"]), alt["value"], again])
		if absf(alt["value"] - again) > 0.01:
			exact = false
	_check("planner: root alternatives equal a fresh decision afterwards", exact and detail.size() > 0, ", ".join(detail))

	# Turn-start rule = no loss (property test): the planner offers magnifier /
	# phone only at the start of an own turn (root, after a dealer turn, after a
	# medicine outcome, after the root move). A reference that offers them at
	# every node where they can matter must give the same value for every root
	# move. Fixed states first (each one exposes a broken flag: after a dealer
	# turn / after medicine, found by mutation; HP set so that they still do with
	# round ends on the batch scale), then random reachable states (item maxima
	# respected, DoN HP 2-4, next handout 2-5). The reference leaves out the
	# dominated moves too.
	var ref_src := 'extends "%s"\n\nvar extra_offers := 0\n\nfunc search_actions(state: Dictionary) -> Array:\n\tvar actions: Array = []\n\tvar ok: bool = no_effect_relevant(state)\n\tif ok and not state.get("seq_start", true):\n\t\textra_offers += 1\n\tfor a in GM.player_actions(state):\n\t\tif a["type"] == "item" and a["name"] in NO_EFFECT_ITEMS and not ok:\n\t\t\tcontinue\n\t\tif dominated(state, a):\n\t\t\tcontinue\n\t\tactions.append(a)\n\treturn actions\n' % _root.path_join("shared/planner.gd")
	var RefPlanner := GDScript.new()
	RefPlanner.source_code = ref_src
	_check("planner: reference planner compiles", RefPlanner.reload() == OK)
	var cases: Array = [
		# after a dealer turn (normal game)
		[{"shells": ["live", "blank", "live", "live"], "hp_player": 2, "hp_dealer": 4, "max_hp": 4,
			"items_player": ["magnifying glass", "handcuffs", "cigarettes", "magnifying glass", "magnifying glass", "beer"], "items_dealer": []}, 4],
		# after a dealer turn (DoN)
		[{"shells": ["live", "live", "blank", "live", "blank", "live"], "hp_player": 2, "hp_dealer": 3, "max_hp": 3, "endless": true,
			"items_player": ["magnifying glass", "expired medicine", "cigarettes", "magnifying glass", "magnifying glass", "beer", "burner phone"],
			"items_dealer": ["expired medicine", "handcuffs"]}, 5],
		# after a medicine outcome below the root
		[{"shells": ["blank", "blank", "blank", "blank", "live"], "hp_player": 3, "hp_dealer": 3, "max_hp": 3, "endless": true,
			"items_player": ["burner phone", "expired medicine", "cigarettes", "beer", "adrenaline", "magnifying glass", "adrenaline"],
			"items_dealer": ["inverter", "expired medicine", "beer"]}, 4],
		[{"shells": ["blank", "live", "blank"], "hp_player": 1, "hp_dealer": 3, "max_hp": 3, "endless": true,
			"items_player": ["magnifying glass", "expired medicine", "cigarettes", "inverter", "magnifying glass", "beer", "inverter", "beer"],
			"items_dealer": ["handcuffs", "inverter"]}, 5],
		# medicine at the root (review case)
		[{"shells": ["live", "blank", "live", "live"], "hp_player": 2, "hp_dealer": 4, "max_hp": 4, "endless": true,
			"items_player": ["burner phone", "handcuffs", "cigarettes", "expired medicine", "adrenaline"],
			"items_dealer": ["cigarettes", "magnifying glass", "handcuffs", "adrenaline", "burner phone"]}, 4],
	]
	var max_n := {"handsaw": 8, "handcuffs": 8, "beer": 8, "cigarettes": 2, "magnifying glass": 8}
	var max_d := {"handsaw": 3, "magnifying glass": 3, "beer": 2, "cigarettes": 1, "handcuffs": 1, "expired medicine": 1, "burner phone": 1, "adrenaline": 2, "inverter": 8}
	var rng := RandomNumberGenerator.new()
	rng.seed = 20261121
	for i in range(400):
		var don: bool = i % 3 != 0
		var maxima: Dictionary = max_d if don else max_n
		var shells: Array = []
		for k in range(rng.randi_range(2, 5)):
			shells.append("live" if rng.randf() < 0.5 else "blank")
		var max_hp: int = rng.randi_range(2, 4)
		var ip: Array = [["magnifying glass", "burner phone"][rng.randi_range(0, 1)] if don else "magnifying glass"]
		if don and i % 3 == 2:
			ip.append("expired medicine")
		for k in range(rng.randi_range(2, 6)):
			var it := _pick_item(rng, maxima, ip)
			if it != "":
				ip.append(it)
		ip.resize(mini(ip.size(), 8))
		var idl: Array = []
		for k in range(rng.randi_range(0, 4)):
			var it := _pick_item(rng, maxima, idl)
			if it != "":
				idl.append(it)
		if don and i % 6 == 5 and idl.count("adrenaline") < 2:
			idl.append("adrenaline")
		cases.append([{"shells": shells, "hp_player": rng.randi_range(1, max_hp), "hp_dealer": rng.randi_range(1, max_hp), "max_hp": max_hp,
			"endless": don, "items_player": ip, "items_dealer": idl}, rng.randi_range(2, 5) if don else rng.randi_range(2, 4)])
	var tried := 0
	var cut := 0
	var extra := 0
	var mismatch := ""
	for c in cases:
		var st := _state(c[0])
		var pa = Planner.new()
		var pb = RefPlanner.new()
		for pl in [pa, pb]:
			pl.next_round_items = c[1]
			pl.max_nodes = 400000
		if not pa.no_effect_relevant(st):
			continue
		var ra: Dictionary = pa.best_action(st)
		var rb: Dictionary = pb.best_action(st)
		tried += 1
		extra += pb.extra_offers
		if ra["approximate"] or rb["approximate"]:
			cut += 1
		var ref_values := {}
		for alt in rb["alternatives"]:
			ref_values[_act_text(alt["action"])] = alt["value"]
		for alt in ra["alternatives"]:
			var t := _act_text(alt["action"])
			if mismatch == "" and absf(alt["value"] - float(ref_values.get(t, INF))) > 0.01:
				mismatch = "%s P:%s D:%s next %d: %s rule %.3f vs unrestricted %.3f" % [str(st["shells"]), str(st["items_player"]), str(st["items_dealer"]), c[1], t, alt["value"], float(ref_values.get(t, INF))]
	_check("planner: turn-start rule loses nothing (%d states, all moves)" % tried, mismatch == "" and tried > 200, mismatch)
	_check("planner: property test is exact and the reference really offers more (%d extra offers)" % extra, cut == 0 and extra > 0, "cuts %d" % cut)

	# Certain win at a round end (death analysis v0.6.3): the player opens the
	# next round and knows the shells, so a round end with the dealer on 1 HP
	# (2 HP with a saw in hand) is a won batch.
	var t1 := _state({"shells": [], "hp_player": 1, "hp_dealer": 1, "result": "round_over"})
	_check("planner: round end with the dealer on 1 HP counts as a win", absf(Planner.new().terminal(t1) - (Planner.WIN - 0.02 * Planner.NEXT_ROUND_WIN_SECONDS)) < 0.001, str(Planner.new().terminal(t1)))
	var t2 := _state({"shells": [], "hp_player": 2, "hp_dealer": 2, "items_player": ["handsaw"], "result": "round_over"})
	var t3 := _state({"shells": [], "hp_player": 2, "hp_dealer": 2, "items_player": ["handcuffs"], "result": "round_over"})
	_check("planner: dealer on 2 HP and a saw in hand counts as a win, without saw not",
		Planner.certain_next_round_win(t2) and not Planner.certain_next_round_win(t3) and Planner.new().terminal(t2) > Planner.new().terminal(t3),
		"%.1f / %.1f" % [Planner.new().terminal(t2), Planner.new().terminal(t3)])
	# Any other round end is scored as its batch outcome: between death and a
	# certain win, higher with more HP, and the curve is not flat (a 50/50 HP
	# gamble from 2 of 4 HP to 4 or 1 HP loses batch win chance).
	var pl_b = Planner.new()
	var e_hp: Array = []
	for hp in range(1, 5):
		e_hp.append(pl_b.batch_win_chance(_state({"shells": [], "hp_player": hp, "hp_dealer": 3, "endless": true, "result": "round_over"})))
	var v3: float = pl_b.terminal(t3)
	_check("planner: round end value lies between death and a certain win, rises with HP",
		v3 > Planner.LOSS and v3 < Planner.new().terminal(t2) and e_hp[0] < e_hp[1] and e_hp[1] < e_hp[2] and e_hp[2] < e_hp[3] and e_hp[3] < 1.0, str(e_hp))
	_check("planner: batch scale - a 50/50 gamble 2 HP -> 4 or 1 HP loses win chance", 0.5 * e_hp[3] + 0.5 * e_hp[0] < e_hp[1], str(e_hp))
	# The dealer's HP counts for the batch almost as much as the player's own
	# (calib v0.6.5: normal game, player on 1 HP and 30 item points, 98 % of the
	# batches won against a dealer on 2 HP, 44 % against 6).
	var p_d2: float = pl_b.batch_win_chance(_state({"shells": [], "hp_player": 1, "hp_dealer": 2, "max_hp": 6, "result": "round_over"}))
	var p_d6: float = pl_b.batch_win_chance(_state({"shells": [], "hp_player": 1, "hp_dealer": 6, "max_hp": 6, "result": "round_over"}))
	_check("planner: batch scale - at 1 HP the dealer's HP matters (2 vs 6 HP)", p_d2 - p_d6 > 0.15, "%.3f vs %.3f" % [p_d2, p_d6])
	# Double or Nothing: a beer in the player's items is a term of its own, on top
	# of its item value (calib v0.6.5: about 0.5 HP); the dealer's beers only count
	# against us through his item value.
	var logit := func(p: float) -> float: return log(p / (1.0 - p))
	var don_beer := func(items: Array, items_d: Array) -> float:
		return logit.call(pl_b.batch_win_chance(_state({"shells": [], "hp_player": 1, "hp_dealer": 4, "max_hp": 4, "endless": true, "result": "round_over",
			"items_player": items, "items_dealer": items_d})))
	var don_beer_gain: float = don_beer.call([GM.ITEM_BEER], []) - don_beer.call([], [])
	var don_beer_d: float = don_beer.call([], [GM.ITEM_BEER]) - don_beer.call([], [])
	_check("planner: Double or Nothing - a beer counts about half an HP, the dealer's against us",
		don_beer_gain > 0.6 and don_beer_gain < 1.4 and don_beer_d < 0.0, "beer %.3f, dealer beer %.3f" % [don_beer_gain, don_beer_d])
	# Batch 2: item values by type (paired cvar variants of round ends, one item
	# more or less). The handcuffs count most (skipping a dealer turn when the
	# bot knows the shells), then a beer, a cigarette that can still heal (about
	# an HP), then the saw; the player's magnifier has no value of its own (the
	# search never uses it but to free a slot). The dealer's items count against
	# us, his saw most, his handcuffs least; his beers for us (he racks shells he
	# does not know).
	var b2z := func(items: Array, items_d: Array, hp := 1) -> float:
		return logit.call(pl_b.batch_win_chance(_state({"shells": [], "hp_player": hp, "hp_dealer": 3, "max_hp": 4, "result": "round_over",
			"items_player": items, "items_dealer": items_d})))
	var b2_none: float = b2z.call([], [])
	var b2_v := {}
	var b2_d := {}
	for name in [GM.ITEM_HANDCUFFS, GM.ITEM_BEER, GM.ITEM_CIGARETTES, GM.ITEM_HANDSAW, GM.ITEM_MAGNIFIER]:
		b2_v[name] = b2z.call([name], []) - b2_none
		b2_d[name] = b2z.call([], [name]) - b2_none
	_check("planner: batch 2 - item values by type (cuffs > beer > healing cigarettes > saw > magnifier = 0)",
		b2_v[GM.ITEM_HANDCUFFS] > b2_v[GM.ITEM_BEER] and b2_v[GM.ITEM_BEER] > b2_v[GM.ITEM_CIGARETTES] and b2_v[GM.ITEM_CIGARETTES] > b2_v[GM.ITEM_HANDSAW]
		and b2_v[GM.ITEM_HANDSAW] > 0.3 and absf(b2_v[GM.ITEM_MAGNIFIER]) < 0.0001, str(b2_v))
	_check("planner: batch 2 - the dealer's items count against us by type, his beers for us",
		b2_d[GM.ITEM_HANDSAW] < b2_d[GM.ITEM_MAGNIFIER] and b2_d[GM.ITEM_HANDSAW] < b2_d[GM.ITEM_HANDCUFFS] and b2_d[GM.ITEM_MAGNIFIER] < 0.0
		and b2_d[GM.ITEM_HANDCUFFS] < 0.0 and b2_d[GM.ITEM_CIGARETTES] < 0.0 and b2_d[GM.ITEM_BEER] > 0.0, str(b2_d))
	# A cigarette counts as healing only while HP is missing; further handcuffs
	# count ITEM_COPY_DECAY times the one before.
	var cig_low: float = b2z.call([GM.ITEM_CIGARETTES], [], 1) - b2z.call([], [], 1)
	var cig_full: float = b2z.call([GM.ITEM_CIGARETTES], [], 4) - b2z.call([], [], 4)
	var cuff2: float = b2z.call([GM.ITEM_HANDCUFFS, GM.ITEM_HANDCUFFS], []) - b2z.call([GM.ITEM_HANDCUFFS], [])
	_check("planner: batch 2 - cigarettes count more while they can heal, a second pair of cuffs less",
		cig_low > cig_full and cig_full > 0.0 and absf(cuff2 - Planner.ITEM_COPY_DECAY * b2_v[GM.ITEM_HANDCUFFS]) < 0.0001,
		"cigarette at 1 HP %.3f, at full HP %.3f, second cuffs %.3f" % [cig_low, cig_full, cuff2])
	# The next handout in the same units: every item that will fit is worth what
	# one more item of a type from the pool adds (uniform over the types below
	# their maximum), so a magnifier that takes the last free slot costs an
	# average draw.
	var pl_h = Planner.new()
	pl_h.next_round_items = 2
	var seven: Array = [GM.ITEM_BEER, GM.ITEM_BEER, GM.ITEM_HANDSAW, GM.ITEM_HANDSAW, GM.ITEM_CIGARETTES, GM.ITEM_CIGARETTES, GM.ITEM_HANDCUFFS]
	var s7 := _state({"shells": [], "hp_player": 2, "hp_dealer": 3, "result": "round_over", "items_player": seven})
	var s8 := _state({"shells": [], "hp_player": 2, "hp_dealer": 3, "result": "round_over", "items_player": seven + [GM.ITEM_MAGNIFIER]})
	var g2: Dictionary = Planner.ROUND_END_FIT["batch2"]["player"]
	# one more of each type at these counts (cigarettes at their maximum are out of the pool)
	var draw: float = (g2["beer"] + g2["handsaw"] * pow(Planner.ITEM_COPY_DECAY, 2) + g2["handcuffs"] * Planner.ITEM_COPY_DECAY + g2["magnifying glass"]) / 4.0
	var slot: float = pl_h.item_logit(s7, "player", g2) - pl_h.item_logit(s8, "player", g2)
	_check("planner: batch 2 - the last free slot is worth an average draw from the pool", absf(slot - draw) < 0.0001, "%.4f vs %.4f" % [slot, draw])
	# Two draws into empty slots: each of the 5 types comes k times with
	# binomial chance (p = 1/5), so a type with further copies at
	# ITEM_COPY_DECAY is worth less than two linear draws (2 p = 0.4 of it).
	var s0 := _state({"shells": [], "hp_player": 1, "hp_dealer": 3, "result": "round_over"})
	var two: float = 2 * 0.2 * 0.8 + 0.2 * 0.2 * (1.0 + Planner.ITEM_COPY_DECAY)
	var exact_h: float = 0.4 * g2["beer"] + 0.4 * g2["cigarettes"][0] + two * (g2["handcuffs"] + g2["handsaw"]) + 0.4 * g2["magnifying glass"]
	var got_h: float = pl_h.item_logit(s0, "player", g2)
	_check("planner: batch 2 - the next handout is the exact expectation of its draws", absf(got_h - exact_h) < 0.0001 and two < 0.4,
		"%.4f vs %.4f" % [got_h, exact_h])
	# A round end that is almost a certain win still scores below a certain win:
	# it needs the round change and at least one more round (rest_seconds()).
	var t_hi := _state({"shells": [], "hp_player": 4, "hp_dealer": 2, "endless": true, "result": "round_over",
		"items_player": ["handcuffs", "cigarettes", "beer", "beer", "inverter", "inverter", "adrenaline", "adrenaline"]})
	_check("planner: an almost certain round end scores below a certain win", pl_b.batch_win_chance(t_hi) > 0.999 and pl_b.terminal(t_hi) < pl_b.terminal(t1),
		"P %.5f: %.2f vs %.2f" % [pl_b.batch_win_chance(t_hi), pl_b.terminal(t_hi), pl_b.terminal(t1)])
	var t_hi_n := _state({"shells": [], "hp_player": 4, "hp_dealer": 2, "result": "round_over",
		"items_player": ["handcuffs", "handcuffs", "cigarettes", "beer", "beer", "beer", "beer", "magnifying glass"]})
	_check("planner: an almost certain round end scores below a certain win (normal game)", pl_b.batch_win_chance(t_hi_n) > 0.999 and pl_b.terminal(t_hi_n) < pl_b.terminal(t1),
		"P %.5f: %.2f vs %.2f" % [pl_b.batch_win_chance(t_hi_n), pl_b.terminal(t_hi_n), pl_b.terminal(t1)])
	# In batch 2 and the final showdown the rest of the batch takes longer the
	# more HP the dealer has (measured with calib / cvar), in the final showdown in
	# sawed lives like the batch win chance: from 4 to 5 HP the largest step.
	# Batch 1 and Double or Nothing keep the fixed REST_SECONDS. It is never
	# shorter than the opening of the next round after a certain win.
	var rest := func(hd: int, mx: int, endless := false) -> float:
		return Planner.rest_seconds(_state({"shells": [], "hp_player": mx, "hp_dealer": hd, "max_hp": mx, "final_showdown": mx == 6 and not endless,
			"endless": endless, "result": "round_over"}))
	var r_fs: Array = [rest.call(3, 6), rest.call(4, 6), rest.call(5, 6), rest.call(6, 6)]
	_check("planner: rest of the batch - final showdown longer with more dealer HP, in sawed lives",
		r_fs[0] < r_fs[1] and r_fs[1] < r_fs[2] and r_fs[2] < r_fs[3]
		and r_fs[2] - r_fs[1] > r_fs[1] - r_fs[0] and r_fs[2] - r_fs[1] > r_fs[3] - r_fs[2], str(r_fs))
	var r_b2: Array = [rest.call(2, 4), rest.call(3, 4), rest.call(4, 4)]
	_check("planner: rest of the batch - batch 2 longer with more dealer HP", r_b2[0] < r_b2[1] and r_b2[1] < r_b2[2], str(r_b2))
	var r_fixed := true
	for hd in range(1, 5):
		r_fixed = r_fixed and absf(rest.call(hd, 4, true) - Planner.REST_SECONDS) < 0.0001 and absf(rest.call(mini(hd, 2), 2) - Planner.REST_SECONDS) < 0.0001
	var r_min := INF
	for mx in [2, 4, 6]:
		for hd in range(1, mx + 1):
			for hp in range(1, mx + 1):
				r_min = minf(r_min, Planner.rest_seconds(_state({"shells": [], "hp_player": hp, "hp_dealer": hd, "max_hp": mx,
					"final_showdown": mx == 6, "result": "round_over"})))
	_check("planner: rest of the batch - batch 1 and DoN fixed, never shorter than the opening after a certain win",
		r_fixed and r_min > Planner.NEXT_ROUND_WIN_SECONDS, "min %.1f s, batch 1 / DoN %.1f / %.1f s" % [r_min, rest.call(2, 2), rest.call(3, 4, true)])
	# The dealer's HP counts in sawed lives (paired variants of round ends): a saw
	# doubles a live, and in the final showdown the dealer is beaten at 2 HP (his
	# wire), so one on 6 HP needs as many sawed lives as one on 5. At 1 HP the
	# step from 5 to 6 HP costs 0.04 of the batches, from 4 to 5 0.22, from 3 to 4
	# 0.06 (v0.6.5's linear curve: 0.19 / 0.16 / 0.08).
	var fs1 := func(hd: int) -> float:
		return logit.call(pl_b.batch_win_chance(_state({"shells": [], "hp_player": 1, "hp_dealer": hd, "max_hp": 6,
			"final_showdown": true, "wire_player": true, "result": "round_over"})))
	var step_34: float = fs1.call(3) - fs1.call(4)
	var step_45: float = fs1.call(4) - fs1.call(5)
	var step_56: float = fs1.call(5) - fs1.call(6)
	_check("planner: final showdown - the dealer's HP counts in sawed lives (4 -> 5 HP more than 3 -> 4, far more than 5 -> 6)",
		step_45 > 1.5 * step_34 and step_45 > 3.0 * step_56 and step_56 > 0.0 and step_34 > 0.0, "%.2f / %.2f / %.2f" % [step_34, step_45, step_56])
	# The final showdown's own curve (v0.6.6) counts the player's HP, his items
	# and his beers too (a beer about 0.85 HP on top of its item value; the
	# dealer's beers only count against us through his item value).
	var fsz := func(hp: int, items: Array, items_d: Array) -> float:
		return logit.call(pl_b.batch_win_chance(_state({"shells": [], "hp_player": hp, "hp_dealer": 4, "max_hp": 6, "final_showdown": true,
			"items_player": items, "items_dealer": items_d, "result": "round_over"})))
	var fs_hp: float = fsz.call(4, [], []) - fsz.call(3, [], [])
	var fs_item: float = fsz.call(3, [GM.ITEM_HANDCUFFS], []) - fsz.call(3, [], [])
	var fs_beer: float = fsz.call(3, [GM.ITEM_BEER], []) - fsz.call(3, [], [])
	var fs_beer_d: float = fsz.call(3, [], [GM.ITEM_BEER]) - fsz.call(3, [], [])
	_check("planner: final showdown - HP, items and beers count, the dealer's beers not as ours",
		fs_hp > 1.0 and fs_item > 0.8 and fs_beer > 0.9 and fs_beer < 1.6 and fs_beer_d < 0.0,
		"HP %.3f, cuffs %.3f, beer %.3f, dealer beer %.3f" % [fs_hp, fs_item, fs_beer, fs_beer_d])
	# Batch 2: the dealer's HP as a table (at 1 HP 2 -> 3 costs 0.08 of the
	# batches, 3 -> 4 0.06: a saw doubles a live, so 3 HP need as many sawed lives
	# as 4). Batch 1 (2 HP, no items) keeps v0.6.5's curve, linear in his HP.
	var b2_1 := func(hd: int, mx := 4) -> float:
		return logit.call(pl_b.batch_win_chance(_state({"shells": [], "hp_player": 1, "hp_dealer": hd, "max_hp": mx, "result": "round_over"})))
	var b2_23: float = b2_1.call(2) - b2_1.call(3)
	var b2_34: float = b2_1.call(3) - b2_1.call(4)
	_check("planner: batch 2 - the dealer's HP as a table (2 -> 3 HP costs more than 3 -> 4)", b2_23 > b2_34 and b2_34 > 0.3, "%.4f / %.4f" % [b2_23, b2_34])
	var f_n: Array = Planner.ROUND_END_FIT["normal"]
	var b1_state := _state({"shells": [], "hp_player": 1, "hp_dealer": 2, "max_hp": 2, "result": "round_over"})
	var b1_z: float = f_n[0] + f_n[1] * pl_b.item_score(b1_state) + f_n[2] * 1 + f_n[3] * 2
	var b1_beer := _state({"shells": [], "hp_player": 1, "hp_dealer": 2, "max_hp": 2, "result": "round_over", "items_player": [GM.ITEM_BEER]})
	var b1_zb: float = f_n[0] + f_n[1] * pl_b.item_score(b1_beer) + f_n[2] * 1 + f_n[3] * 2 + f_n[4] * 1
	_check("planner: batch 1 - v0.6.5's curve (beer term included)", absf(logit.call(pl_b.batch_win_chance(b1_state)) - b1_z) < 0.0001
		and absf(logit.call(pl_b.batch_win_chance(b1_beer)) - b1_zb) < 0.0001 and f_n[4] > 0.5,
		"%.4f vs %.4f, with a beer %.4f vs %.4f" % [logit.call(pl_b.batch_win_chance(b1_state)), b1_z, logit.call(pl_b.batch_win_chance(b1_beer)), b1_zb])
	# Double or Nothing keeps the v0.6.5 curve: the dealer's HP linear, one slope
	# for item_score() (the dealer's items count -0.6 times their value).
	var don_z := func(hd: int, items: Array, items_d: Array) -> float:
		return logit.call(pl_b.batch_win_chance(_state({"shells": [], "hp_player": 2, "hp_dealer": hd, "endless": true,
			"items_player": items, "items_dealer": items_d, "result": "round_over"})))
	var don_hd := [don_z.call(2, [], []), don_z.call(3, [], []), don_z.call(4, [], [])]
	var don_saw: float = don_z.call(3, [GM.ITEM_HANDSAW], []) - don_hd[1]
	var don_saw_d: float = don_hd[1] - don_z.call(3, [], [GM.ITEM_HANDSAW])
	_check("planner: Double or Nothing - dealer HP linear, one item slope",
		absf((don_hd[0] - don_hd[1]) - (don_hd[1] - don_hd[2])) < 0.0001 and don_hd[0] - don_hd[1] > 0.5 and absf(don_saw_d - 0.6 * don_saw) < 0.0001 and don_saw > 0.0,
		"%s, saw %.3f / dealer saw %.3f" % [str(don_hd), don_saw, don_saw_d])

	# Final showdown at 1 HP against a dealer on 6 HP (a 1-HP copy of a real
	# v0.6.5 decision): the live at the dealer brings him to 5 HP but hands him
	# the turn on the next live (50 % death). A dealer on 5 HP needs as many sawed
	# lives as one on 6, so v0.6.5's shot (the curve linear in his HP) only lost
	# batches: 0.625 -> 0.725 lost in 40 paired rollouts. Now the safe line.
	var gs := _state({"shells": ["live", "live", "blank"], "hp_player": 1, "hp_dealer": 6, "max_hp": 6, "final_showdown": true, "wire_player": true,
		"items_player": ["magnifying glass", "magnifying glass", "magnifying glass", "beer", "cigarettes", "magnifying glass", "magnifying glass"],
		"items_dealer": ["cigarettes", "handsaw"]})
	var g_pl = Planner.new()
	g_pl.next_round_items = 4
	var g_r: Dictionary = g_pl.best_action(gs)
	var g_sv = Planner.new()
	g_sv.objective = "survival"
	g_sv.next_round_items = 4
	var g_surv := -1.0
	for alt in g_sv.best_action(gs)["alternatives"]:
		if alt["action"] == g_r["action"]:
			g_surv = alt["value"]
	_check("planner: final showdown 1 HP v 6 - no 50 % death to bring the dealer to 5 HP", g_surv > 0.999,
		"%s: survival %.3f | %s" % [_act_text(g_r["action"]), g_surv, _alts(g_r)])

	# The deaths it would have prevented (simulator, v0.6.3). In each case a line
	# without any death risk ends the round with the dealer on 1 HP; the bot took
	# a risk instead (10 %, 10 %, 50/50). Now it plays a line that survives for sure.
	var sv = Planner.new()
	sv.objective = "survival"
	var death_cases: Array = [
		["seed 173 cycle 312", {"shells": ["live", "blank", "blank", "blank", "blank", "live", "live"], "hp_player": 2, "hp_dealer": 2, "max_hp": 2, "endless": true,
			"items_player": ["cigarettes", "beer", "inverter", "inverter", "expired medicine"],
			"items_dealer": ["handcuffs", "magnifying glass", "burner phone", "magnifying glass", "expired medicine"]}, 2],
		["seed 173 cycle 319", {"shells": ["blank", "blank", "live", "live", "blank", "live", "blank"], "hp_player": 2, "hp_dealer": 2, "max_hp": 2, "endless": true,
			"items_player": ["magnifying glass", "beer", "inverter"], "items_dealer": ["handcuffs", "burner phone", "magnifying glass", "adrenaline"]}, 2],
		["seed 71 cycle 47", {"shells": ["blank", "live", "blank"], "hp_player": 2, "hp_dealer": 2, "max_hp": 2, "endless": true,
			"items_player": ["magnifying glass"], "items_dealer": ["inverter"]}, 4],
	]
	for dc in death_cases:
		planner = Planner.new()
		planner.next_round_items = dc[2]
		var st := _state(dc[1])
		var rd: Dictionary = planner.best_action(st)
		var surv := -1.0
		for alt in sv.best_action(st)["alternatives"]:
			if alt["action"] == rd["action"]:
				surv = alt["value"]
		_check("planner: %s - no death risk when a safe line wins the batch" % dc[0], surv > 0.999 and rd["value"] > 990.0, "%s: survival %.3f, value %.2f | %s" % [_act_text(rd["action"]), surv, rd["value"], _alts(rd)])

	# Expired medicine on the last shell is dominated (death analysis v0.6.3,
	# seed 17 cycle 343, the state after the blank and the cigarettes): the next
	# round starts with the player's turn, so the gamble can wait. (The death
	# itself is avoided earlier, by the certain win at the round end before.)
	planner = Planner.new()
	planner.next_round_items = 2
	s = _state({"shells": ["live"], "hp_player": 2, "hp_dealer": 4, "max_hp": 4, "endless": true,
		"items_player": ["magnifying glass", "beer", "expired medicine"], "items_dealer": ["inverter"]})
	r = planner.best_action(s)
	_check("planner: no expired medicine on the last shell", _act_text(r["action"]) != "item expired medicine", _alts(r))
	planner.next_round_items = 7
	var names_m: Array = []
	for a in planner.search_actions(s):
		names_m.append(_act_text(a))
	_check("planner: medicine on the last shell stays a move when it frees a needed slot", "item expired medicine" in names_m, str(names_m))

	# The same gamble through adrenaline (review v0.6.4): stealing the dealer's
	# medicine on the last shell is dominated as well.
	planner = Planner.new()
	planner.next_round_items = 2
	s = _state({"shells": ["live"], "hp_player": 2, "hp_dealer": 4, "max_hp": 4, "endless": true,
		"items_player": ["magnifying glass", "beer", "adrenaline"], "items_dealer": ["inverter", "expired medicine"]})
	r = planner.best_action(s)
	var names_s: Array = []
	for a in planner.search_actions(s):
		names_s.append(_act_text(a))
	_check("planner: no stolen medicine on the last shell", r["action"]["type"] != "steal" and not "steal expired medicine" in names_s, "%s | %s" % [_alts(r), str(names_s)])

	# Seed 17 cycle 343 at the real decision (review v0.6.4): with round ends on
	# the heuristic scale the gamble only moved one shell earlier (cigarettes,
	# then medicine at 2 of 4 HP with 2 shells left). On the batch scale it is
	# no longer worth it: 50 % 4 HP / 50 % 1 HP wins the batch less often than 2 HP.
	planner = Planner.new()
	planner.next_round_items = 2
	s = _state({"shells": ["blank", "live"], "hp_player": 1, "hp_dealer": 4, "max_hp": 4, "endless": true, "dealer_known": [true, false],
		"items_player": ["magnifying glass", "beer", "expired medicine", "cigarettes"], "items_dealer": ["inverter"]})
	_check("planner: no medicine gamble in the last own turn of the round", not "item expired medicine" in _own_turns(planner, s), str(_own_turns(planner, s)))

	# Round ends on the batch scale (review v0.6.4): a round end with the dealer
	# on 1 HP must not buy a death risk when a safe round end wins the batch
	# almost as often. States from simulated play (normal game batch 2 with the
	# dealer holding two saws, and DoN) where the certain-win rule alone took
	# 12.5-25 % death risk; the safe line wins the batch 93-99 % of the time.
	var risk_cases: Array = [
		["normal, sim seed 711 batch 2 #83", {"shells": ["live", "live", "blank", "blank", "live"], "hp_player": 4, "hp_dealer": 3, "max_hp": 4,
			"items_player": ["beer", "beer", "beer", "beer", "cigarettes"], "items_dealer": ["handsaw", "handsaw", "magnifying glass", "handcuffs"]}, 2],
		["normal, sim seed 711 batch 2 #178", {"shells": ["live", "blank", "blank", "live", "live"], "hp_player": 4, "hp_dealer": 2, "max_hp": 4,
			"items_player": ["cigarettes", "cigarettes", "beer", "magnifying glass", "magnifying glass"], "items_dealer": ["handcuffs", "handsaw", "handsaw", "cigarettes", "beer"]}, 2],
		["normal, sim seed 712 batch 2 #171", {"shells": ["live", "blank", "blank", "live", "live"], "hp_player": 4, "hp_dealer": 3, "max_hp": 4,
			"items_player": ["magnifying glass", "magnifying glass", "cigarettes", "beer", "cigarettes"], "items_dealer": ["handcuffs", "handsaw", "handsaw", "handcuffs", "magnifying glass"]}, 2],
		["normal, sim seed 21 batch 2", {"shells": ["blank", "blank", "live", "live", "live"], "hp_player": 4, "hp_dealer": 4, "max_hp": 4,
			"items_player": ["magnifying glass", "magnifying glass", "cigarettes", "handcuffs", "cigarettes"], "items_dealer": ["handsaw", "handcuffs", "magnifying glass", "handsaw"]}, 2],
		["DoN, dealer with phone and saw", {"shells": ["live", "blank", "blank", "live", "live"], "hp_player": 2, "hp_dealer": 3, "max_hp": 4, "endless": true,
			"items_player": ["beer"], "items_dealer": ["burner phone", "handsaw"]}, 2],
	]
	for rc in risk_cases:
		planner = Planner.new()
		planner.next_round_items = rc[2]
		var st_r := _state(rc[1])
		var rr: Dictionary = planner.best_action(st_r)
		var surv_r := -1.0
		for alt in sv.best_action(st_r)["alternatives"]:
			if alt["action"] == rr["action"]:
				surv_r = alt["value"]
		_check("planner: %s - no death risk for a certain-win round end over a safe one" % rc[0], surv_r > 0.999,
			"%s: survival %.3f | %s" % [_act_text(rr["action"]), surv_r, _alts(rr)])

	# HP traded for a chance at a certain-win round end (sim seed 157 cycle 127,
	# DoN; with the certain-win rule alone the bot died in the next round): beer
	# gives 50 % dealer on 1 HP but 25 % a round end at 1 v 3 HP (batch won
	# ~94 %); the blank at himself ends the round 3 v 2 (batch won ~99.9 %).
	planner = Planner.new()
	planner.next_round_items = 4
	s = _state({"shells": ["blank", "live", "blank", "live"], "hp_player": 3, "hp_dealer": 3, "max_hp": 3, "endless": true,
		"items_player": ["beer", "burner phone", "expired medicine"], "items_dealer": ["handcuffs", "handsaw", "adrenaline"]})
	r = planner.best_action(s)
	_check("planner: no HP traded for a chance at a certain-win round end", _act_text(r["action"]) == "shoot self", _alts(r))

	# Heavy DoN table (review): 8 items, two adrenaline, slots short, and a
	# certain batch win in this own turn (cuffs, saw, steal inverter, shoot,
	# steal saw, shoot). Under the node budget the search used to hide the win
	# and discard first (slower than the old fixed rule). Now: no discard.
	for items in [["magnifying glass", "handcuffs", "handsaw", "adrenaline", "adrenaline"],
			["magnifying glass", "handcuffs", "magnifying glass", "burner phone", "handsaw", "magnifying glass", "adrenaline", "adrenaline"]]:
		planner = Planner.new()
		planner.next_round_items = 5
		s = _state({"shells": ["blank", "live", "blank", "blank", "live", "blank", "live"], "endless": true, "items_player": items,
			"items_dealer": ["expired medicine", "inverter", "beer", "inverter", "cigarettes", "burner phone", "handsaw", "beer"]})
		var line := _own_turns(planner, s)
		var discards := line.count("item magnifying glass") + line.count("item burner phone")
		_check("planner: heavy won DoN round (%d items) - no discard, fast win" % items.size(), discards == 0 and line.size() <= 6 and line.back() == "shoot dealer", str(line))

	# Same heavy table (3 magnifiers + phone, slots short), other shell orders
	# and HP. Reference: the table without magnifier / phone, searched with a
	# big budget (the fastest win needs no discard). BLBLLBB needs the fallback
	# search (without it: phone first, 0.33 lower), LBBBBLL the move order inside
	# the tree (without it: 0.87 lower and two searches of 20000 nodes).
	var heavy_full: Array = ["magnifying glass", "handcuffs", "magnifying glass", "burner phone", "handsaw", "magnifying glass", "adrenaline", "adrenaline"]
	var heavy_core: Array = ["handcuffs", "handsaw", "adrenaline", "adrenaline"]
	var heavy_dealer: Array = ["expired medicine", "inverter", "beer", "inverter", "cigarettes", "burner phone", "handsaw", "beer"]
	for hc in [["BLBLLBB", 4, 4], ["BLBLLBB", 3, 4], ["LBBBBLL", 4, 4], ["LBBBLBL", 3, 4]]:
		var hshells: Array = []
		for ch in hc[0]:
			hshells.append("live" if ch == "L" else "blank")
		var href = Planner.new()
		href.next_round_items = 5
		href.max_nodes = 80000
		var rref: Dictionary = href.best_action(_state({"shells": hshells, "hp_player": hc[1], "hp_dealer": hc[2], "endless": true,
			"items_player": heavy_core, "items_dealer": heavy_dealer}))
		planner = Planner.new()
		planner.next_round_items = 5
		var rh: Dictionary = planner.best_action(_state({"shells": hshells, "hp_player": hc[1], "hp_dealer": hc[2], "endless": true,
			"items_player": heavy_full, "items_dealer": heavy_dealer}))
		var no_disc: bool = not (rh["action"]["type"] == "item" and rh["action"]["name"] in planner.NO_EFFECT_ITEMS)
		_check("planner: heavy table %s HP %d/%d - fastest win, no discard" % hc, no_disc and rh["value"] >= rref["value"] - 0.05,
			"%s %.2f vs reference %.2f" % [_act_text(rh["action"]), rh["value"], rref["value"]])

	# DoN death (simulator, seed 17 cycle 319): the dealer holds adrenaline and
	# steals the first fitting player item. The free discard of the leading
	# magnifier changed what he steals and cut survival from 0.50 to 0.17.
	# With adrenaline on his side, magnifier / phone are part of the search.
	s = _state({"shells": ["live", "blank", "blank", "live", "blank"], "hp_player": 2, "hp_dealer": 2, "max_hp": 2, "endless": true,
		"items_player": ["magnifying glass", "burner phone", "cigarettes", "magnifying glass", "magnifying glass"],
		"items_dealer": ["cigarettes", "inverter", "inverter", "handcuffs", "adrenaline"]})
	planner = Planner.new()
	planner.next_round_items = 0
	var names: Array = []
	for a in planner.search_actions(s):
		names.append(a.get("name", ""))
	_check("planner: magnifier searched while the dealer can steal", "magnifying glass" in names, str(names))
	var sp = Planner.new()
	sp.objective = "survival"
	var keep: float = sp.best_action(s)["value"]
	_check("planner: steal case keeps survival 0.5", absf(keep - 0.5) < 0.01, "%.3f" % keep)
	r = planner.best_action(s)
	var s_after := -1.0
	for alt in sp.best_action(s)["alternatives"]:
		if alt["action"] == r["action"]:
			s_after = alt["value"]
	# DoN death (simulator, seed 17 cycle 363): the inverter gave 75 % batch win
	# and 25 % death; shooting the blank at himself is a safe round. In DoN a
	# death loses the run, so the safe way must win.
	var s363 := _state({"shells": ["blank", "live", "blank", "live", "blank"], "hp_player": 3, "hp_dealer": 3, "max_hp": 4, "endless": true,
		"items_player": ["inverter", "beer", "expired medicine", "handsaw", "handsaw"],
		"items_dealer": ["inverter", "handcuffs", "inverter", "expired medicine", "handsaw"]})
	var r363: Dictionary = Planner.new().best_action(s363)
	var s363_val := -1.0
	for alt in sp.best_action(s363)["alternatives"]:
		if alt["action"] == r363["action"]:
			s363_val = alt["value"]
	_check("planner: DoN prefers the safe round over a risky win", s363_val > 0.99, "%s: survival %.3f | %s" % [_act_text(r363["action"]), s363_val, _alts(r363)])
	_check("planner: chosen action keeps the survival chance", s_after > keep - 0.01, "%s: %.3f vs %.3f" % [_act_text(r["action"]), s_after, keep])

	# Free slots have value: on the last (blank) shell with 8 items and a handout
	# of 4, the search makes room with its least valuable items (the third
	# handcuffs and the third saw) and then ends the round with a shot, keeping
	# both beers: in the normal game a held beer counts for about an HP (beer
	# term in ROUND_END_FIT), more than a free slot (v0.6.4 drank one as the third
	# item; a beer on the last shell ends the round, so only the whole line shows
	# it). Without a handout nothing is used up.
	s = _state({"shells": ["blank"], "hp_player": 1, "items_player": ["beer", "beer", "handcuffs", "handsaw", "handcuffs", "handsaw", "handcuffs", "handsaw"]})
	planner.next_round_items = 4
	var room := _own_turns(planner, s)
	_check("planner: room for the handout from the least valuable items, not a beer",
		room.size() >= 2 and room[0] in ["item handsaw", "item handcuffs"] and not "item beer" in room, str(room))
	planner.next_round_items = 0
	r = planner.best_action(s)
	_check("planner: no handout, nothing used up for room", r["action"]["type"] == "shoot", _alts(r))
	planner.next_round_items = 4

	# Diminishing returns: the 5th beer is worth much less than the 1st.
	var one: float = planner.inventory_value(_state({"items_player": ["beer"]}), "player")
	var five: float = planner.inventory_value(_state({"items_player": ["beer", "beer", "beer", "beer", "beer"]}), "player")
	_check("planner: further copies count less", five < one * 3.0 and five > one, "%.1f vs %.1f" % [one, five])

	# DoN: a type held at its maximum is out of the pool -> better draws.
	var don := _state({"endless": true, "items_player": ["magnifying glass", "magnifying glass", "magnifying glass", "burner phone"]})
	var don_less := _state({"endless": true, "items_player": ["magnifying glass", "magnifying glass"]})
	_check("planner: DoN pool without magnifier/phone draws better", planner.expected_draw_value(don) > planner.expected_draw_value(don_less),
		"%.2f vs %.2f" % [planner.expected_draw_value(don), planner.expected_draw_value(don_less)])
	_check("planner: normal game, 4 magnifiers do not change the pool",
		absf(planner.expected_draw_value(_state({"items_player": ["magnifying glass", "magnifying glass", "magnifying glass", "magnifying glass"]}))
			- planner.expected_draw_value(_state({}))) < 1.0)

	# Worst case speed: 8 shells, 8 items on each side.
	var big := _state({
		"shells": ["live", "blank", "live", "blank", "live", "live", "blank", "blank"],
		"hp_player": 6, "hp_dealer": 6, "max_hp": 6,
		"items_player": ["handsaw", "handcuffs", "beer", "beer", "cigarettes", "cigarettes", "handsaw", "handcuffs"],
		"items_dealer": ["handsaw", "magnifying glass", "beer", "cigarettes", "handcuffs", "beer", "magnifying glass", "handsaw"],
	})
	planner = Planner.new()
	var t0 := Time.get_ticks_msec()
	var big_r: Dictionary = planner.best_action(big)
	var ms := Time.get_ticks_msec() - t0
	print("  worst case: %d ms, %d nodes, approximate=%s, best=%s (%.1f)" % [ms, big_r["nodes"], big_r["approximate"], _act_text(big_r["action"]), big_r["value"]])
	_check("planner: worst case under 3 s", ms < 3000, "%d ms" % ms)

	# Node budget (1-million run, v0.6.1): two decisions where the budget ran
	# out. The old global budget starved the late root actions (scored as a
	# round end, ~250 instead of ~999) and picked shoot self / burner phone; the
	# exact search (100k / 50k nodes, 11 s / 5.5 s) picks the handcuffs. With a
	# fair share per root action and a shots-only lower bound past the budget,
	# 20000 nodes are enough for the exact choice.
	var log_path := _root.path_join("testdata/playtests/2026-11-21_autoplay-v0.6.1_don-target1M_x4_actions.jsonl")
	var budget_cases := {515060: 999.36, 521150: 999.46}
	var lf := FileAccess.open(log_path, FileAccess.READ)
	while lf != null and not lf.eof_reached():
		var line := lf.get_line().strip_edges()
		if line == "":
			continue
		var e: Dictionary = JSON.parse_string(line)
		if not budget_cases.has(int(e["t_ms"])):
			continue
		planner = Planner.new()
		planner.next_round_items = int(e["state"]["next_round_items"])
		var t_b := Time.get_ticks_msec()
		var rb: Dictionary = planner.best_action(GM.from_snapshot(e["state"]))
		var ms_b := Time.get_ticks_msec() - t_b
		_check("planner: budget case t=%d picks the exact best (handcuffs)" % int(e["t_ms"]),
			_act_text(rb["action"]) == "item handcuffs" and absf(rb["value"] - budget_cases[int(e["t_ms"])]) < 0.05,
			"%d ms | %s" % [ms_b, _alts(rb)])
		_check("planner: budget case t=%d under 4 s" % int(e["t_ms"]), ms_b < 4000, "%d ms" % ms_b)

	# Worst case with dealer adrenaline: magnifier / phone are searched as well.
	var big_steal := _state({
		"shells": ["live", "blank", "live", "blank", "live", "live", "blank", "blank"],
		"hp_player": 4, "hp_dealer": 4, "max_hp": 4, "endless": true,
		"items_player": ["magnifying glass", "burner phone", "beer", "magnifying glass", "cigarettes", "handsaw", "magnifying glass", "inverter"],
		"items_dealer": ["adrenaline", "magnifying glass", "beer", "handcuffs", "burner phone", "inverter", "adrenaline", "handsaw"],
	})
	planner = Planner.new()
	t0 = Time.get_ticks_msec()
	big_r = planner.best_action(big_steal)
	ms = Time.get_ticks_msec() - t0
	print("  worst case with adrenaline: %d ms, %d nodes, approximate=%s, best=%s (%.1f)" % [ms, big_r["nodes"], big_r["approximate"], _act_text(big_r["action"]), big_r["value"]])
	_check("planner: worst case with adrenaline under 5 s", ms < 5000, "%d ms" % ms)


func _planner_tie_tests() -> void:
	# AutoPlay v0.2 run, t=178 s: certain win with saw; cigarettes at full HP
	# were used first because every winning path was worth exactly WIN.
	var r := _plan({"shells": ["live", "live", "blank", "blank", "blank", "blank", "live", "live"],
		"hp_player": 6, "hp_dealer": 4, "max_hp": 6, "final_showdown": true, "dealer_cuffed": true,
		"items_player": ["cigarettes", "cigarettes", "handsaw", "beer"],
		"items_dealer": ["handcuffs", "handcuffs", "handcuffs", "handcuffs", "handcuffs", "magnifying glass", "beer", "handcuffs"]})
	_check("planner: no cigarettes at full HP on a certain win", _act_text(r["action"]) != "item cigarettes", _alts(r))

	# AutoPlay v0.2 run, t=119 s: dealer 2 HP, [live, blank], saw + cuffs.
	# Saw + shot wins; the handcuffs are not needed.
	r = _plan({"shells": ["live", "blank"], "hp_player": 2, "hp_dealer": 2,
		"items_player": ["handcuffs", "handsaw", "beer", "cigarettes"]})
	_check("planner: shortest winning path (saw, no cuffs)", _act_text(r["action"]) == "item handsaw", _alts(r))

	# AutoPlay v0.5.1 DoN run, t=248 s: HP 3 v 3, live chamber, two saws. Every
	# line wins the batch, the old item tie-break shot without the saw (slower).
	# With the time cost the saw comes first.
	r = _plan({"shells": ["live", "live", "blank", "blank", "live", "blank", "live", "blank"],
		"hp_player": 3, "hp_dealer": 3, "max_hp": 3, "endless": true,
		"items_player": ["handsaw", "handsaw"], "items_dealer": ["handsaw", "adrenaline"]})
	_check("planner: certain win -> fastest line (saw first)", _act_text(r["action"]) == "item handsaw", _alts(r))

	# AutoPlay v0.5.0 DoN run, t=123 s: HP 4 v 4, live chamber, one saw.
	r = _plan({"shells": ["live", "live", "blank", "live", "live", "blank", "blank", "blank"],
		"hp_player": 4, "hp_dealer": 4, "max_hp": 4, "endless": true,
		"items_player": ["expired medicine", "handsaw"], "items_dealer": ["handsaw", "adrenaline"]})
	_check("planner: certain win -> saw on the live shell", _act_text(r["action"]) == "item handsaw", _alts(r))

	# Dealer on 1 HP, live in the chamber: just shoot, no saw.
	r = _plan({"shells": ["live", "blank"], "hp_dealer": 1, "items_player": ["handsaw", "cigarettes"]})
	_check("planner: lethal shot without wasting the saw", _act_text(r["action"]) == "shoot dealer", _alts(r))


# --- edge cases ---------------------------------------------------------------

func _edge_case_tests() -> void:
	# Dealer cuffs the player: the player skips exactly one turn.
	var s := _state({"shells": ["blank", "blank", "live", "blank"], "items_dealer": ["handcuffs"], "turn": "dealer"})
	var out: Array = DM.resolve(s)
	var all_ok := true
	for o in out:
		var e: Dictionary = o["state"]
		if e["result"] == "" and not (e["turn"] == "player" and not e["player_cuffed"]):
			all_ok = false
	_check("edge: cuffed player skips one turn, then plays free", all_ok and _total_p(out) > 0.999, _describe(out))

	# Cuffs never carry over into the next round.
	s = _state({"shells": ["live"], "player_cuffed": true, "player_breaks_next": true, "dealer_cuffed": true})
	var st: Dictionary = GM.apply_player_action(s, {"type": "shoot", "target": "dealer"})[0]["state"]
	_check("edge: round end clears all cuffs", st["result"] == "round_over" and not st["player_cuffed"] and not st["dealer_cuffed"])

	# Beer on the last shell ends the round at once.
	s = _state({"shells": ["live"], "items_player": ["beer"]})
	st = GM.apply_player_action(s, {"type": "item", "name": "beer"})[0]["state"]
	_check("edge: beer on the last shell ends the round", st["result"] == "round_over" and st["shells"].is_empty())

	# Dealer kills himself with a live on his own coin flip.
	s = _state({"shells": ["live", "blank"], "hp_dealer": 1, "turn": "dealer"})
	out = DM.resolve(s)
	var dealer_dead := 0.0
	for o in out:
		if o["state"]["result"] == "dealer_dead":
			dealer_dead += o["p"]
	_check("edge: dealer coin-flips himself dead half the time", absf(dealer_dead - 0.5) < 0.0001, _describe(out))

	# Final showdown: the player's wire is cut too, and then he cannot heal.
	s = _state({"shells": ["live", "blank", "blank"], "hp_player": 3, "max_hp": 6, "final_showdown": true, "turn": "dealer"})
	out = DM.resolve(s)
	var wire_seen := false
	for o in out:
		if o["state"]["wire_player"]:
			wire_seen = o["state"]["hp_player"] == 1
	_check("edge: player wire cut at <= 2 HP, HP set to 1", wire_seen, _describe(out))

	# Dealer with a saw and the last (known) live: saw first, 2 damage.
	s = _state({"shells": ["live"], "hp_player": 3, "items_dealer": ["handsaw"], "turn": "dealer"})
	out = DM.resolve(s)
	_check("edge: dealer saws before a known live", out.size() == 1 and out[0]["state"]["hp_player"] == 1 and out[0]["state"]["items_dealer"].is_empty(), _describe(out))

	# Inverter turns a blank into a live: dealer on 1 HP, only blanks left.
	# (With [blank, live] the blank on yourself + live at the dealer is better.)
	s = _state({"shells": ["blank", "blank"], "hp_dealer": 1, "items_player": ["inverter"], "endless": true})
	var r := _plan(s)
	_check("edge: inverter gives a certain win with only blanks left", r["value"] >= Planner.WIN - 1.0 and _act_text(r["action"]) != "shoot dealer", _alts(r))

	# Adrenaline: steal the dealer's saw on a live chamber with the dealer on 2 HP.
	s = _state({"shells": ["live", "blank"], "hp_dealer": 2, "items_player": ["adrenaline"], "items_dealer": ["handsaw"], "endless": true})
	r = _plan(s)
	_check("edge: steal the dealer's saw for a lethal shot", _act_text(r["action"]) == "steal handsaw" and r["value"] >= Planner.WIN - 1.0, _alts(r))

	# Dealer adrenaline: he steals the player's saw when he knows a live.
	s = _state({"shells": ["live"], "hp_player": 3, "items_dealer": ["adrenaline"], "items_player": ["handsaw"], "turn": "dealer", "endless": true})
	out = DM.resolve(s)
	_check("edge: dealer steals the player's saw", out.size() == 1 and out[0]["state"]["hp_player"] == 1 and out[0]["state"]["items_player"].is_empty(), _describe(out))

	# Planner on 1 HP in the final showdown: never shoots itself with a live.
	s = _state({"shells": ["live", "blank"], "hp_player": 1, "hp_dealer": 3, "max_hp": 6, "final_showdown": true, "wire_player": true})
	r = _plan(s)
	_check("edge: 1 HP, wire cut, live chamber -> shoot the dealer", _act_text(r["action"]) == "shoot dealer", _alts(r))


func _prognosis_tests() -> void:
	var planner = Planner.new()
	planner.next_round_items = 4
	var free_dealer := _state({"items_dealer": ["beer"]})
	var full_dealer := _state({"items_dealer": ["beer", "beer", "beer", "beer", "magnifying glass", "magnifying glass", "magnifying glass", "magnifying glass"]})
	var on_free: float = planner.item_score(free_dealer)
	var on_full: float = planner.item_score(full_dealer)
	planner.weights["dealer_handout"] = 0.0
	var off_free: float = planner.item_score(free_dealer)
	var off_full: float = planner.item_score(full_dealer)
	# Free dealer slots: his upcoming items lower our score.
	_check("prognosis: dealer handout counts against us", on_free < off_free - 1.0, "on %.2f off %.2f" % [on_free, off_free])
	# Full dealer slots: his next draws are lost, the term is 0.
	_check("prognosis: full dealer slots -> no dealer handout term", absf(on_full - off_full) < 0.001, "on %.2f off %.2f" % [on_full, off_full])
	# Dealer draw value uses the dealer's own pool (cigarettes at max -> out).
	planner.weights["dealer_handout"] = 1.0
	var with_cigs := _state({"items_dealer": ["cigarettes", "cigarettes"]})
	_check("prognosis: dealer pool follows his own maxima", absf(planner.expected_draw_value(with_cigs, "dealer") - planner.expected_draw_value(_state({}), "dealer")) > 0.01)


# --- trace (tools/explain) ----------------------------------------------------

## Recorder runs of _trace_recorder_tests(), reused by the later trace tests:
## [{"name", "state", "next", "planner", "rec", "result"}].
var _trace_runs: Array = []


func _trace_tests() -> void:
	_trace_curve_tests()
	_trace_recorder_tests()
	_trace_event_tests()
	_trace_export_tests()
	_trace_explainer_tests()
	_trace_live_tests()


func _write_text(path: String, text: String) -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(text)
	f.close()


func _rm_tree(path: String) -> void:
	if not DirAccess.dir_exists_absolute(path):
		return
	for d in DirAccess.get_directories_at(path):
		_rm_tree(path.path_join(d))
	for f in DirAccess.get_files_at(path):
		DirAccess.remove_absolute(path.path_join(f))
	DirAccess.remove_absolute(path)


## Live mode (explain.ps1 -Live): the explainer follows the newest bot log as
## it grows, writes the live page, index.js and one d_<i>.js per decision, and
## rewrites the previous decision once the next one shows what happened.
func _trace_live_tests() -> void:
	var ex = load(_root.path_join("tools/explain/explainer.gd")).new(_root)
	if not ex.has_method("live_poll"):
		_check("trace: live mode exists", false, "explainer.gd has no live_poll()")
		return
	var base := _root.path_join("build/test_live")
	_rm_tree(base)
	var logs := base.path_join("logs")
	var out := base.path_join("out")
	DirAccess.make_dir_recursive_absolute(logs)
	var lines: Array = []
	var f := FileAccess.open(_root.path_join("testdata/playtests/2026-11-24_autoplay-v0.6.7_normal_x4_actions.jsonl"), FileAccess.READ)
	while not f.eof_reached() and lines.size() < 2:
		var line := f.get_line().strip_edges()
		if line.contains("\"phase\":\"player_turn\"") and line.contains("\"details\""):
			lines.append(line)
	# The second decision still being written: only the first one counts. A game
	# folder left by an earlier run goes at the start.
	var log_a := logs.path_join("autoplay_actions_2026-11-25T10-00-00.jsonl")
	_write_text(log_a, lines[0] + "\n" + lines[1].substr(0, 40))
	DirAccess.make_dir_recursive_absolute(out.path_join("live/autoplay_actions_old"))
	_write_text(out.path_join("live/autoplay_actions_old/d_0.js"), "EXPLAIN.add({});")
	# A folder that is not a game folder of the explainer stays.
	DirAccess.make_dir_recursive_absolute(out.path_join("live/notes"))
	_write_text(out.path_join("live/notes/keep.txt"), "mine")
	ex.live_start(out, logs)
	_check("trace: live mode clears game folders of earlier runs", not DirAccess.dir_exists_absolute(out.path_join("live/autoplay_actions_old"))
		and FileAccess.file_exists(out.path_join("live/notes/keep.txt")))
	var n1: int = ex.live_poll(1000)
	var st1: Dictionary = ex.live_state()
	_write_text(log_a, lines[0] + "\n" + lines[1] + "\n")
	var n2: int = ex.live_poll(2000)
	var st2: Dictionary = ex.live_state()
	var game_dir := out.path_join("live").path_join(str(st2.get("game", "")))
	var page := FileAccess.get_file_as_string(out.path_join("live/index.html"))
	var idx := FileAccess.get_file_as_string(out.path_join("live/index.js"))
	var d0 := FileAccess.get_file_as_string(game_dir.path_join("d_0.js"))
	_check("trace: live mode follows a growing log", n1 == 1 and st1.get("n", -1) == 1 and n2 == 1 and st2.get("n", -1) == 2 and st2.get("rev", []) == [2, 1]
		and st2.get("status", "") == "running" and page.contains("window.EXPLAIN_LIVE = true;") and not page.contains("EXPLAIN.load(")
		and idx.begins_with("EXPLAIN.index(") and idx.contains("\"n\":2") and d0.begins_with("EXPLAIN.add(") and d0.contains("\"realized\":{"),
		"%d %s | %d %s | %s" % [n1, str(st1), n2, str(st2), idx.substr(0, 200)])
	# An empty newer log is ignored; a newer one with lines takes over.
	_write_text(logs.path_join("autoplay_actions_2026-11-25T11-00-00.jsonl"), "")
	ex.live_poll(3000)
	var same: bool = ex.live_state().get("game", "") == st2.get("game", "?")
	_write_text(logs.path_join("autoplay_actions_2026-11-25T12-00-00.jsonl"), lines[0] + "\n")
	ex.live_poll(4000)
	var st3: Dictionary = ex.live_state()
	_check("trace: live mode switches to a newer game", same and st3.get("game", "") != st2.get("game", "") and st3.get("n", -1) == 1
		and not DirAccess.dir_exists_absolute(game_dir), "%s | %s" % [str(st2), str(st3)])
	ex.live_poll(4000 + 31000)
	_check("trace: live status rests 30 s after the log stopped", st3.get("status", "") == "running" and ex.live_state().get("status", "") == "resting", str(ex.live_state()))
	# Logs that are already stale at the start belong to old games, all of them
	# (here: stale after -1 s, so every log there): the live page waits for a
	# new one.
	var ex2 = load(_root.path_join("tools/explain/explainer.gd")).new(_root)
	ex2.live_start(out, logs, -1)
	var waited: int = ex2.live_poll(5000)
	var st4: Dictionary = ex2.live_state()
	_write_text(logs.path_join("autoplay_actions_2026-11-25T13-00-00.jsonl"), lines[0] + "\n")
	ex2.live_poll(6000)
	var st5: Dictionary = ex2.live_state()
	_check("trace: live mode skips every stale log at the start", waited == 0 and st4.get("n", -1) == 0 and st4.get("status", "") == "waiting"
		and st5.get("game", "") == "autoplay_actions_2026-11-25T13-00-00" and st5.get("n", -1) == 1, "%s | %s" % [str(st4), str(st5)])
	# A stale log that grows again (a game paused with F9 for a while) counts.
	var ex3 = load(_root.path_join("tools/explain/explainer.gd")).new(_root)
	ex3.live_start(out, logs, -1)
	ex3.live_poll(7000)
	var st6: Dictionary = ex3.live_state()
	_write_text(logs.path_join("autoplay_actions_2026-11-25T13-00-00.jsonl"), lines[0] + "\n" + lines[1] + "\n")
	ex3.live_poll(8000)
	var st7: Dictionary = ex3.live_state()
	_check("trace: live mode takes a stale log back when it grows", st6.get("n", -1) == 0 and st7.get("game", "") == "autoplay_actions_2026-11-25T13-00-00"
		and st7.get("n", -1) == 2, "%s | %s" % [str(st6), str(st7)])
	_rm_tree(base)


## The explainer (tools/explain/explainer.gd): it reads a decision log,
## explains every planner decision, checks it against the log and marks what
## really happened next; plus the helpers of the live mode.
func _trace_explainer_tests() -> void:
	var Explainer = load(_root.path_join("tools/explain/explainer.gd"))
	if Explainer == null:
		_check("trace: explainer script exists", false, "tools/explain/explainer.gd missing")
		return
	_check("trace: explainer parses logged moves",
		Explainer.action_from_text("shoot self") == {"type": "shoot", "target": "self"} and Explainer.action_from_text("shoot dealer") == {"type": "shoot", "target": "dealer"}
		and Explainer.action_from_text("use handsaw") == {"type": "item", "name": "handsaw"} and Explainer.action_from_text("steal expired medicine") == {"type": "steal", "name": "expired medicine"}
		and Explainer.action_from_text("bogus").is_empty()
		and Explainer.version_from_name("2026-11-21_autoplay-v0.6.3_normal_x4_actions.jsonl") == "v0.6.3" and Explainer.version_from_name("2026-11-21_autoplay_full-win_actions.jsonl") == "")
	var ex = Explainer.new(_root)
	var dir := _root.path_join("testdata/playtests")
	# The v0.6.7 recording: today's planner, so every decision is exact, and
	# every decision but the last knows which of its outcomes happened.
	var r67: Dictionary = ex.explain_log(dir.path_join("2026-11-24_autoplay-v0.6.7_normal_x4_actions.jsonl"))
	var dec67: Array = r67["game"]["decisions"]
	var bad := ""
	for i in range(dec67.size()):
		var dd: Dictionary = dec67[i]
		if bad == "" and "mismatch" in dd["badges"]:
			bad = "decision %d: mismatch" % i
		if bad == "" and i < dec67.size() - 1:
			var rz = dd["realized"]
			if rz == null:
				bad = "decision %d: nothing realized" % i
			elif rz["kind"] == "same_round" and not (rz["o"] >= 0 and rz["o"] < dd["n"][dd["alts"][dd["played"]]["line"]]["out"].size()):
				bad = "decision %d: realized outcome %s out of range" % [i, str(rz["o"])]
	_check("trace: explainer matches the v0.6.7 recording", r67["report"]["n"] == 18 and r67["report"]["exact"] == 18 and bad == ""
		and r67["game"]["meta"]["explained_by"] == "v0.6.7", "%s | %s" % [str(r67["report"]), bad])
	# An old recording: other moves, compared with today's choice.
	var r02: Dictionary = ex.explain_log(dir.path_join("2026-11-21_autoplay-v0.2_x3_full-win_actions.jsonl"))
	var bad02 := ""
	for dd in r02["game"]["decisions"]:
		if dd["match"] == "diff" and bad02 == "" and not (dd["played"] != dd["best"] and dd["cmp"] == dd["best"] and "mismatch" in dd["badges"]):
			bad02 = "t=%d: played %d best %d cmp %d %s" % [dd["t"], dd["played"], dd["best"], dd["cmp"], str(dd["badges"])]
	_check("trace: explainer explains an old recording", r02["report"]["n"] == 23 and r02["report"]["diff"] >= 1 and bad02 == ""
		and r02["game"]["meta"]["played_by"] == "v0.2", "%s | %s" % [str(r02["report"]), bad02])
	# A move the search skips (a magnifier without slot need or steal) is
	# valued on its own: only its time is lost.
	var snap := {"batch": 1, "round": 0, "endless": false, "hp": {"player": 4, "dealer": 4, "max": 4}, "shells": ["blank", "live"],
		"items": {"player": [{"name": "magnifying glass"}, {"name": "handsaw"}], "dealer": []}, "wire_cut": {"player": false, "dealer": false},
		"sawed": false, "dealer_known_shells": [false, false], "next_round_items": 0}
	var entry := {"t_ms": 1, "phase": "player_turn", "action": "use magnifying glass", "state": snap,
		"details": {"alternatives": [{"action": "use magnifying glass", "value": 0.0}], "value": 0.0, "nodes": 1, "approximate": false}}
	var dm: Dictionary = ex.explain_entry(entry, {}, {"i": 0, "cycle": 0})
	var pa: Dictionary = dm["alts"][dm["played"]] if dm["played"] >= 0 else {}
	_check("trace: explainer values a move the search skips", dm["match"] == "diff" and not pa.is_empty() and not pa["searched"] and pa["line"] >= 0
		and pa["v"] < dm["alts"][dm["best"]]["v"] and dm["realized"] == null, JSON.stringify(dm).substr(0, 1500))
	# What happened next, read off the next decision (the player begins every
	# round, so nothing comes in between): two round ends (the dealer's medicine,
	# +2 or -1, before his last shot) show apart by the HP the next round starts
	# with; a scene change without the ending means the bot died, also when the
	# game restarts the same round or a new DoN run begins in batch 1; the ending
	# means the dealer died.
	var med := {"batch": 1, "round": 0, "endless": true, "hp": {"player": 3, "dealer": 2, "max": 4}, "shells": ["blank", "live"],
		"items": {"player": [], "dealer": [{"name": "expired medicine"}]}, "wire_cut": {"player": false, "dealer": false},
		"sawed": false, "dealer_known_shells": [false, false], "next_round_items": 2}
	var bad_end := ""
	for dealer_hp in [4, 1]:
		var nm: Dictionary = med.duplicate(true)
		nm["round"] = 1
		nm["shells"] = ["live", "blank", "blank"]
		nm["dealer_known_shells"] = [false, false, false]
		nm["hp"] = {"player": 2, "dealer": dealer_hp, "max": 4}
		nm["items"] = {"player": [{"name": "beer"}], "dealer": [{"name": "handsaw"}]}
		var mark: Array = _realized_mark(ex.explain_entry(_logged_turn(med, "shoot dealer"), _logged_turn(nm, "shoot self"), {"i": 0, "cycle": 1, "next": {"cycle": 1}}))
		# (the dealer on 1 HP: a certain win next round)
		if bad_end == "" and mark.slice(0, 3) != ["round_over", "certain" if dealer_hp == 1 else "round_end", [2, dealer_hp]]:
			bad_end = "dealer at %d HP: %s" % [dealer_hp, str(mark)]
	_check("trace: explainer marks the round end the next round shows", bad_end == "", bad_end)
	# The dealer's phone (DoN): two outcomes alike but for what it showed him
	# (shell 2: live, shell 3: blank); the dealer's knowledge in the next
	# decision tells which one it was.
	var ph := {"batch": 1, "round": 0, "endless": true, "hp": {"player": 3, "dealer": 3, "max": 4}, "shells": ["blank", "blank", "live", "blank"],
		"items": {"player": [], "dealer": [{"name": "burner phone"}]}, "wire_cut": {"player": false, "dealer": false},
		"sawed": false, "dealer_known_shells": [false, false, false, false], "next_round_items": 2}
	var bad_ph := ""
	for shown in [[[true], 3], [[false], 2]]:
		var np: Dictionary = ph.duplicate(true)
		np["shells"] = ["blank"]
		np["hp"] = {"player": 2, "dealer": 3, "max": 4}
		np["items"] = {"player": [], "dealer": []}
		np["dealer_known_shells"] = shown[0]
		var dp: Dictionary = ex.explain_entry(_logged_turn(ph, "shoot dealer"), _logged_turn(np, "shoot self"), {"i": 0, "cycle": 1, "next": {"cycle": 1}})
		var rzp = dp["realized"]
		var idx := -1
		if rzp != null and int(rzp["o"]) >= 0:
			for ev in dp["n"][dp["alts"][dp["played"]]["line"]]["out"][int(rzp["o"])]["ev"]:
				if ev["kind"] == "phone":
					idx = int(ev["index"])
		if bad_ph == "" and idx != shown[1]:
			bad_ph = "dealer knows %s: %s, phone shows shell %d" % [str(shown[0]), str(rzp), idx]
	_check("trace: explainer tells the dealer's phone outcomes apart", bad_ph == "", bad_ph)
	var saw := {"batch": 1, "round": 0, "endless": false, "hp": {"player": 2, "dealer": 4, "max": 4}, "shells": ["blank", "blank", "live"],
		"items": {"player": [], "dealer": [{"name": "handsaw"}]}, "wire_cut": {"player": false, "dealer": false},
		"sawed": false, "dealer_known_shells": [false, false, false], "next_round_items": 2}
	var restart: Dictionary = saw.duplicate(true)
	restart["hp"] = {"player": 4, "dealer": 4, "max": 4}
	restart["shells"] = ["live", "live", "blank", "blank"]
	restart["dealer_known_shells"] = [false, false, false, false]
	restart["items"] = {"player": [{"name": "beer"}, {"name": "cigarettes"}], "dealer": [{"name": "beer"}, {"name": "magnifying glass"}]}
	var don_saw: Dictionary = saw.duplicate(true)
	don_saw["endless"] = true
	var new_run := {"batch": 0, "round": 0, "endless": true, "hp": {"player": 2, "dealer": 2, "max": 2}, "shells": ["live", "blank"],
		"items": {"player": [], "dealer": []}, "wire_cut": {"player": false, "dealer": false}, "sawed": false,
		"dealer_known_shells": [false, false], "next_round_items": 0}
	var died_same: Array = _realized_mark(ex.explain_entry(_logged_turn(saw, "shoot dealer"), _logged_turn(restart, "shoot self"),
		{"i": 0, "cycle": 1, "next": {"cycle": 1, "left": true}}))
	var died_don: Array = _realized_mark(ex.explain_entry(_logged_turn(don_saw, "shoot dealer"), _logged_turn(new_run, "shoot self"),
		{"i": 0, "cycle": 1, "next": {"cycle": 1, "left": true}}))
	var fs := {"batch": 2, "round": 0, "endless": false, "hp": {"player": 3, "dealer": 1, "max": 6}, "shells": ["live"],
		"items": {"player": [], "dealer": []}, "wire_cut": {"player": false, "dealer": true}, "sawed": false,
		"dealer_known_shells": [false], "next_round_items": 0}
	var new_game: Dictionary = new_run.duplicate(true)
	new_game["endless"] = false
	var won: Array = _realized_mark(ex.explain_entry(_logged_turn(fs, "shoot dealer"), _logged_turn(new_game, "shoot self"),
		{"i": 0, "cycle": 1, "next": {"cycle": 1, "left": true, "ending": true}}))
	_check("trace: explainer marks the bot's death before a restart", died_same == ["player_dead", "dead", [0, 4], "bad"] and died_don == ["player_dead", "dead", [0, 4], "bad"]
		and won.slice(0, 2) == ["dealer_dead", "dealer_dead"], "%s | %s | %s" % [str(died_same), str(died_don), str(won)])
	# InputTest logs carry no planner details.
	var rin: Dictionary = ex.explain_log(dir.path_join("2026-11-21_inputtest_full-win_actions.jsonl"))
	_check("trace: explainer skips logs without planner details", rin["report"]["skipped"] == 27 and rin["report"]["n"] == 0, str(rin["report"]))
	# Live mode helpers: whole lines only; the newest non-empty bot log.
	var newest: String = Explainer.newest_log([{"name": "autoplay_actions_2026-11-24T18-45-07.jsonl", "size": 9},
		{"name": "autoplay_actions_2026-11-25T10-00-00.jsonl", "size": 0}, {"name": "state_log_2026-11-26T00-00-00.jsonl", "size": 5}])
	_check("trace: live helpers", Explainer.complete_lines("a\nb\nc") == [["a", "b"], "c"] and Explainer.complete_lines("a\n") == [["a"], ""]
		and Explainer.complete_lines("a\r\nb") == [["a"], "b"] and newest == "autoplay_actions_2026-11-24T18-45-07.jsonl" and Explainer.newest_log([]) == "",
		"%s | %s" % [str(Explainer.complete_lines("a\nb\nc")), newest])


## A planner with the trace recorder, its decision on `s` and the recorder
## (budget: the planner's max_nodes, 0 = its default).
func _traced(s: Dictionary, next: int, budget: int = 0) -> Dictionary:
	var Recorder = load(_root.path_join("tools/explain/trace_recorder.gd"))
	var pl = Planner.new()
	pl.next_round_items = next
	if budget > 0:
		pl.max_nodes = budget
	var rec = Recorder.new(pl)
	pl.trace = rec
	var r: Dictionary = pl.best_action(s)
	pl.trace = null
	return {"planner": pl, "rec": rec, "result": r}


## A logged player_turn line on table `snap` (snapshot format) that played `move`.
func _logged_turn(snap: Dictionary, move: String) -> Dictionary:
	return {"t_ms": 1, "phase": "player_turn", "state": snap,
		"details": {"alternatives": [{"action": move, "value": 0.0}], "value": 0.0, "nodes": 1, "approximate": false}}


## What the explainer marks as having happened: [kind, the marked outcome's node
## (its end kind for an end node, "" for none), its HP (end nodes), luck];
## [] when it marks nothing.
func _realized_mark(dd: Dictionary) -> Array:
	var rz = dd["realized"]
	if rz == null:
		return []
	var node := ""
	var hp = null
	if int(rz["o"]) >= 0:
		var o: Dictionary = dd["n"][dd["alts"][dd["played"]]["line"]]["out"][int(rz["o"])]
		if not o.get("rare", false):
			var nd: Dictionary = dd["n"][o["c"]]
			node = nd["kind"] if nd["k"] == "end" else nd["k"]
			if nd.has("st"):
				hp = nd["st"]["hp"]
	return [rz["kind"], node, hp, dd["luck"]]


func _exp_alt(exp: Dictionary, text: String) -> int:
	for i in range(exp["alts"].size()):
		if _act_text(exp["alts"][i]["a"]) == text:
			return i
	return -1


## The export of a decision (tools/explain/tree_export.gd): every node carries
## its batch win chance and time on the planner's scale, the move lines follow
## the search, and the examples of the design come out as discussed.
func _trace_export_tests() -> void:
	var Export = load(_root.path_join("tools/explain/tree_export.gd"))
	var Events = load(_root.path_join("tools/explain/events.gd"))
	if Export == null or Events == null:
		_check("trace: export script exists", false, "tools/explain/tree_export.gd missing")
		return
	var ex = Export.new(Planner, GM, DM, Events.new(GM, DM))
	# Values: the planner's, and V = D + (WIN - D) (1 - q) - w t at every node.
	var bad := ""
	var biggest := 0
	var n_nodes := 0
	for run in _trace_runs:
		var r: Dictionary = run["result"]
		var e: Dictionary = ex.export_decision(run["rec"], r, r["action"], {"raw": true})
		biggest = maxi(biggest, e["n"].size())
		n_nodes += e["n"].size()
		var g: Dictionary = e["goal"]
		if bad == "" and e["alts"][e["best"]]["a"] != r["action"]:
			bad = "%s: best %s, planner %s" % [run["name"], str(e["alts"][e["best"]]["a"]), str(r["action"])]
		for alt in r["alternatives"]:
			var i := -1
			for j in range(e["alts"].size()):
				if e["alts"][j]["a"] == alt["action"]:
					i = j
			if bad == "" and (i < 0 or absf(e["alts"][i]["v"] - alt["value"]) > 1e-6):
				bad = "%s: %s planner %.6f, export %s" % [run["name"], str(alt["action"]), alt["value"], str(e["alts"][i]["v"]) if i >= 0 else "missing"]
		for alt in e["alts"]:
			if bad == "" and absf(alt["v"] - (g["d"] + (g["win"] - g["d"]) * (1.0 - alt["q"]) - g["w"] * alt["t"])) > 1e-6:
				bad = "%s: alternative %s v %.6f q %.9f t %.3f" % [run["name"], str(alt["a"]), alt["v"], alt["q"], alt["t"]]
		# Two lines that both end the batch differ in nothing that matters.
		for key in e["diff"]:
			for dd in e["diff"][key]:
				if bad == "" and dd["c"] == "end" and dd["ka"] == dd["kb"] and dd["ka"] in ["dealer_dead", "dead"]:
					bad = "%s: end difference between two %s lines" % [run["name"], dd["ka"]]
		for id in e["n"]:
			var nd: Dictionary = e["n"][id]
			if bad == "" and absf(nd["v"] - (g["d"] + (g["win"] - g["d"]) * (1.0 - nd["q"]) - g["w"] * nd["t"])) > 1e-6:
				bad = "%s: node %s %s v %.6f q %.9f t %.3f" % [run["name"], str(id), nd["k"], nd["v"], nd["q"], nd["t"]]
			if nd["k"] == "act":
				var ps := 0.0
				for o in nd["out"]:
					ps += o["p"]
				if bad == "" and absf(ps - 1.0) > 1e-9:
					bad = "%s: node %s outcomes sum to %.12f" % [run["name"], str(id), ps]
	_check("trace: exported values are the planner's (%d decisions, %d nodes)" % [_trace_runs.size(), n_nodes], bad == "" and _trace_runs.size() > 100, bad)
	_check("trace: exports stay under 300 nodes (largest %d)" % biggest, biggest <= 300)

	# DoN, 24.11., t = 165962: the blank at the dealer. Shooting it at himself
	# lets the dealer heal after the live (2 : 4); at the dealer he acts while
	# his HP is full (3 : 3). His phone splits the line 50/50, both the same way.
	var t1 := _traced(_state({"shells": ["blank", "live", "live", "live"], "hp_player": 4, "hp_dealer": 4, "max_hp": 4, "endless": true,
		"items_player": ["magnifying glass", "cigarettes", "expired medicine", "magnifying glass"],
		"items_dealer": ["magnifying glass", "burner phone", "adrenaline", "cigarettes", "magnifying glass", "handcuffs", "adrenaline", "magnifying glass"]}), 5)
	var e1: Dictionary = ex.export_decision(t1["rec"], t1["result"], t1["result"]["action"])
	var a1: Dictionary = e1["alts"][e1["played"]]
	var c1: Dictionary = e1["alts"][e1["cmp"]] if e1["cmp"] >= 0 else {}
	var heal := false
	var end_p := -1.0
	for d in e1["diff"].get(str(e1["cmp"]), []):
		if d["c"] == "dealer_heals" and d["line"] == "b":
			heal = true
		if d["c"] == "end":
			end_p = d["pa"]
	var out1: Array = e1["n"][a1["line"]]["out"]
	_check("trace: export example DoN blank at dealer",
		e1["played"] == e1["best"] and _act_text(a1["a"]) == "shoot dealer" and absf(a1["q"] - 3.53e-4) < 0.006e-4 and absf(a1["t"] - 150.8) < 0.06
		and not c1.is_empty() and _act_text(c1["a"]) == "shoot self" and absf(c1["q"] - 1.65e-3) < 0.006e-3
		and e1["n"][a1["end"]]["st"]["hp"] == [3, 3] and e1["n"][c1["end"]]["st"]["hp"] == [2, 4] and heal
		and out1.size() == 2 and absf(out1[0]["p"] - 0.5) < 1e-6 and out1[1]["same"] == 0
		and absf(end_p - 1.0) < 1e-6,
		JSON.stringify(e1).substr(0, 3000))

	# DoN, 24.11., t = 566808: every line wins for sure; the live at himself is
	# 6 s faster (the dealer does not smoke his cigarette first).
	var t2 := _traced(_state({"shells": ["live", "live", "blank", "blank"], "hp_player": 3, "hp_dealer": 3, "max_hp": 3, "endless": true,
		"items_player": ["expired medicine", "burner phone", "magnifying glass", "magnifying glass", "handcuffs", "inverter"],
		"items_dealer": ["inverter", "cigarettes", "inverter", "expired medicine", "handsaw", "burner phone"]}), 2)
	var e2: Dictionary = ex.export_decision(t2["rec"], t2["result"], t2["result"]["action"])
	var zero_q := 0
	for alt in e2["alts"]:
		if alt["q"] == 0.0:
			zero_q += 1
	_check("trace: export example certain win faster", _act_text(e2["alts"][e2["played"]]["a"]) == "shoot self" and zero_q >= 3 and "safe_faster" in e2["badges"]
		and "near_equal" in e2["badges"], "%s %s" % [str(e2["badges"]), JSON.stringify(e2["alts"])])

	# v0.6.7, final showdown, t = 88699: the handcuffs keep the dealer from
	# smoking (6 : 4 instead of 6 : 5). The runner-up (a cigarette at full HP,
	# then the same) is only 0.2 points worse, but the move to compare is the
	# shot (1.6 points): no "fast gleich gut" badge.
	var t5 := _traced(_state({"shells": ["live", "blank"], "hp_player": 6, "hp_dealer": 6, "max_hp": 6, "final_showdown": true, "sawed": true,
		"items_player": ["handcuffs", "cigarettes", "handcuffs"], "items_dealer": ["cigarettes", "magnifying glass", "beer", "magnifying glass"]}), 4)
	var e5: Dictionary = ex.export_decision(t5["rec"], t5["result"], t5["result"]["action"])
	_check("trace: export badge near_equal compares with the comparison move", _act_text(e5["alts"][e5["played"]]["a"]) == "item handcuffs"
		and e5["cmp"] >= 0 and _act_text(e5["alts"][e5["cmp"]]["a"]) == "shoot dealer" and not "near_equal" in e5["badges"], "%s cmp %d" % [str(e5["badges"]), e5["cmp"]])
	# "Sieg sicher, nur schneller" says both ways practically never lose: the
	# same risk alone (a no-op first, then the same plan) is not enough.
	var b_risky: Array = ex._badges([{"v": 500.0, "q": 0.25, "t": 30.0, "est": false}, {"v": 499.8, "q": 0.25, "t": 40.0, "est": false}], 0, 1, -1000.0)
	var b_safe: Array = ex._badges([{"v": 999.4, "q": 0.0, "t": 30.0, "est": false}, {"v": 999.2, "q": 0.0, "t": 40.0, "est": false}], 0, 1, -1000.0)
	_check("trace: export badge safe_faster needs a practically certain win", not "safe_faster" in b_risky and "safe_faster" in b_safe, "%s | %s" % [str(b_risky), str(b_safe)])
	# The bot taking the dealer's magnifier with adrenaline is not the bot using
	# up its own one.
	var c_steal: Dictionary = ex._code({"who": "bot", "kind": "steal", "item": "magnifying glass"})
	var c_own: Dictionary = ex._code({"who": "bot", "kind": "item", "item": "burner phone"})
	_check("trace: export codes a stolen magnifier apart from an own one", c_steal.get("c", "") == "bot_steals" and c_own.get("c", "") == "discard",
		"%s | %s" % [str(c_steal), str(c_own)])

	# The first decision of the v0.6.7 recording: the blank at himself; at the
	# dealer instead, the dealer's coin flip splits the line 50/50.
	var log67 := FileAccess.open(_root.path_join("testdata/playtests/2026-11-24_autoplay-v0.6.7_normal_x4_actions.jsonl"), FileAccess.READ)
	var first: Dictionary = {}
	while log67 != null and not log67.eof_reached() and first.is_empty():
		var line := log67.get_line().strip_edges()
		if line != "":
			var en = JSON.parse_string(line)
			if typeof(en) == TYPE_DICTIONARY and en.get("phase") == "player_turn" and en.has("details"):
				first = en
	var t3 := _traced(GM.from_snapshot(first["state"]), int(first["state"].get("next_round_items", 0)))
	var e3: Dictionary = ex.export_decision(t3["rec"], t3["result"], t3["result"]["action"])
	var i3 := _exp_alt(e3, "shoot dealer")
	var fork := ""
	if i3 >= 0:
		var kinds: Array = []
		for o in e3["n"][e3["alts"][i3]["line"]]["out"]:
			var leaf: int = _first_leaf(e3, o["c"])
			kinds.append([snappedf(o["p"], 0.001), e3["n"][leaf]["kind"] if leaf >= 0 else "?"])
		kinds.sort()
		fork = str(kinds)
	var certain_diff := {}
	for dd in e3["diff"].get(str(i3), []):
		if dd["c"] == "certain":
			certain_diff = dd
	_check("trace: export example coin flip fork", fork == str([[0.5, "certain"], [0.5, "round_end"]])
		and e3["n"][e3["alts"][i3]["curve_end"]]["kind"] == "round_end", fork)
	_check("trace: export names the certain win the coin flip risks", not certain_diff.is_empty() and absf(certain_diff["a"] - 1.0) < 1e-6
		and absf(certain_diff["b"] - 0.5) < 1e-6, JSON.stringify(e3["diff"]))

	# A heavy logged table (v0.6.4, t = 90061, 13 moves, a budget cut): under
	# the node cap the played move keeps its detail; the other moves are made
	# coarser first, so no outcome pile on its most likely path holds half.
	var log64 := FileAccess.open(_root.path_join("testdata/playtests/2026-11-22_autoplay-v0.6.4_don-target60000_x4_actions.jsonl"), FileAccess.READ)
	var heavy64: Dictionary = {}
	while log64 != null and not log64.eof_reached() and heavy64.is_empty():
		var line := log64.get_line().strip_edges()
		if line != "":
			var en = JSON.parse_string(line)
			if typeof(en) == TYPE_DICTIONARY and int(en.get("t_ms", 0)) == 90061 and en.has("state"):
				heavy64 = en
	var t6 := _traced(GM.from_snapshot(heavy64["state"]), int(heavy64["state"].get("next_round_items", 0)))
	var e6: Dictionary = ex.export_decision(t6["rec"], t6["result"], t6["result"]["action"])
	var pile := 0.0
	for id in e6["alts"][e6["played"]]["main"]:
		var nd: Dictionary = e6["n"][id]
		if nd["k"] == "act":
			for o in nd["out"]:
				if o.get("rare", false):
					pile = maxf(pile, o["p"])
	_check("trace: export keeps the played line detailed on a heavy table", e6["n"].size() <= 300 and pile < 0.5,
		"%d nodes, largest pile %.3f on the played path" % [e6["n"].size(), pile])

	# Heavy table with a fallback search: the alternatives come from it, and
	# the export stays small.
	var heavy_full: Array = ["magnifying glass", "handcuffs", "magnifying glass", "burner phone", "handsaw", "magnifying glass", "adrenaline", "adrenaline"]
	var t4 := _traced(_state({"shells": ["blank", "live", "blank", "live", "live", "blank", "blank"], "hp_player": 4, "hp_dealer": 4, "endless": true,
		"items_player": heavy_full, "items_dealer": ["expired medicine", "inverter", "beer", "inverter", "cigarettes", "burner phone", "handsaw", "beer"]}), 5)
	var r4: Dictionary = t4["result"]
	var e4: Dictionary = ex.export_decision(t4["rec"], r4, r4["action"])
	var same_alts: bool = e4["alts"].size() >= r4["alternatives"].size()
	for k in range(r4["alternatives"].size()):
		same_alts = same_alts and e4["alts"][k]["a"] == r4["alternatives"][k]["action"]
	_check("trace: export heavy table (fallback %s)" % r4.get("fallback", ""), r4.get("fallback", "") != "" and e4["fallback"] == r4.get("fallback", "")
		and same_alts and e4["alts"][0]["line"] >= 0 and e4["n"].size() <= 300, "%d nodes | %s" % [e4["n"].size(), JSON.stringify(e4["alts"])])

	# The discard fallback (a cut search on a full table, slots short, here with
	# a small budget): the bot uses a magnifier first to make room. Its move is
	# "use it, then the best plan without it": the line runs through the discard
	# search's root, and the values are the planner's.
	var t7 := _traced(_state({"shells": ["blank", "blank"], "hp_player": 4, "hp_dealer": 4, "endless": true,
		"items_player": ["magnifying glass", "handcuffs", "magnifying glass", "burner phone", "handsaw", "magnifying glass", "cigarettes", "beer"],
		"items_dealer": ["beer", "cigarettes", "handsaw", "handcuffs"]}), 4, 60)
	var r7: Dictionary = t7["result"]
	var e7: Dictionary = ex.export_decision(t7["rec"], r7, r7["action"], {"raw": true})
	var a7: Dictionary = e7["alts"][e7["played"]] if e7["played"] >= 0 else {}
	var g7: Dictionary = e7["goal"]
	var bad7 := ""
	var through_dec := false
	if a7.is_empty() or a7["line"] < 0:
		bad7 = "no line"
	else:
		for id in a7["main"]:
			var nd: Dictionary = e7["n"][id]
			through_dec = through_dec or nd["k"] == "dec"
			if bad7 == "" and absf(nd["v"] - (g7["d"] + (g7["win"] - g7["d"]) * (1.0 - nd["q"]) - g7["w"] * nd["t"])) > 1e-6:
				bad7 = "node %s %s v %.6f q %.9f t %.3f" % [str(id), nd["k"], nd["v"], nd["q"], nd["t"]]
	_check("trace: export discard fallback (magnifier first)", r7.get("fallback", "") == "discard" and e7["fallback"] == "discard"
		and e7["played"] == e7["best"] and a7.get("a", {}) == r7["action"] and absf(a7.get("v", 0.0) - r7["value"]) < 1e-6 and through_dec and bad7 == "",
		"%s | fallback %s | %s" % [bad7, str(r7.get("fallback", "")), JSON.stringify(e7["alts"]).substr(0, 600)])


## The first leaf ("end" node) below exported node `id`, along the best moves.
func _first_leaf(e: Dictionary, id: int) -> int:
	for i in range(40):
		if id < 0 or not e["n"].has(id):
			return -1
		var nd: Dictionary = e["n"][id]
		match nd["k"]:
			"end":
				return id
			"dec":
				id = nd["best"]
			"act":
				id = nd["out"][0].get("c", -1)
	return -1


const EVENT_KINDS := ["shot", "item", "steal", "coin", "phone", "skip", "wire", "round_end"]


## The explainer turns the outcome logs into events by playing them on the
## state: that must reach exactly the state the search reached. And the
## unmerged ways of the dealer's turns add up to DealerModel.resolve().
func _trace_event_tests() -> void:
	var Events = load(_root.path_join("tools/explain/events.gd"))
	if Events == null:
		_check("trace: events script exists", false, "tools/explain/events.gd missing")
		return
	var ev = Events.new(GM, DM)
	var n := 0
	var bad := ""
	for i in range(0, _trace_runs.size(), 2):
		var run: Dictionary = _trace_runs[i]
		for sr in run["rec"].searches:
			for act in sr["actions"]:
				for out in act["outcomes"]:
					var rp = ev.replay(act["state"], out["o_log"] + out["r_log"])
					n += 1
					if bad != "":
						continue
					var ok: bool = typeof(rp) == TYPE_DICTIONARY and GM.comparable(rp["state"]) == GM.comparable(out["state"]) and rp["state"]["result"] == out["state"]["result"]
					if ok:
						for e in rp["events"]:
							ok = ok and e.get("kind", "") in EVENT_KINDS and e.has("who")
					if not ok:
						bad = "%s: %s %s\n    want %s %s\n    got  %s" % [run["name"], str(act["action"]), str(out["o_log"] + out["r_log"]),
							JSON.stringify(GM.comparable(out["state"])), out["state"]["result"], str(rp)]
	_check("trace: event replay reaches the searched states (%d outcomes)" % n, bad == "" and n > 1000, bad)

	# Dealer turns of the unit tests: the beer bug, cuffs-beer-cigs (two coin
	# flip ways into one state), coin flips at 1 HP, the final showdown wire,
	# the dealer cuffing the player.
	var dstates: Array = [
		_state({"shells": ["live", "blank", "live", "blank", "live", "blank"], "hp_player": 6, "hp_dealer": 3, "max_hp": 6, "final_showdown": true,
			"items_player": ["cigarettes", "cigarettes", "handcuffs", "handcuffs"],
			"items_dealer": ["beer", "handsaw", "magnifying glass", "magnifying glass", "handsaw", "handsaw", "beer", "magnifying glass"],
			"dealer_breaks_next": true, "turn": "dealer"}),
		_state({"shells": ["blank", "blank", "live"], "hp_player": 4, "hp_dealer": 2, "items_player": ["handcuffs", "magnifying glass", "handcuffs"],
			"items_dealer": ["handcuffs", "beer", "cigarettes", "handcuffs"], "turn": "dealer"}),
		_state({"shells": ["live", "blank"], "hp_dealer": 1, "turn": "dealer"}),
		_state({"shells": ["live", "blank", "blank"], "hp_player": 3, "max_hp": 6, "final_showdown": true, "turn": "dealer"}),
		_state({"shells": ["blank", "blank", "live", "blank"], "items_dealer": ["handcuffs"], "turn": "dealer"}),
	]
	var bad_p := ""
	var shared := 0
	for di in range(dstates.size()):
		var s: Dictionary = dstates[di]
		var paths: Array = ev.dealer_paths(s)
		var total := 0.0
		var per_key := {}
		for p in paths:
			total += p["p"]
			var k := JSON.stringify(GM.comparable(p["state"])) + str(p["state"]["result"])
			per_key[k] = per_key.get(k, 0) + 1
			var rp = ev.replay(s, p["log"])
			if bad_p == "" and GM.comparable(rp["state"]) != GM.comparable(p["state"]):
				bad_p = "state %d: replay of %s" % [di, str(p["log"])]
		if bad_p == "" and absf(total - 1.0) > 1e-9:
			bad_p = "state %d: paths sum to %.12f" % [di, total]
		for o in DM.resolve(s):
			var k := JSON.stringify(GM.comparable(o["state"])) + str(o["state"]["result"])
			if bad_p == "" and not per_key.has(k):
				bad_p = "state %d: no way into %s" % [di, k]
			if di == 1 and per_key.get(k, 0) >= 2:
				shared += 1
	_check("trace: dealer_paths sum to resolve", bad_p == "" and shared >= 1, bad_p + (" (no two ways into one state for cuffs-beer-cigs)" if shared == 0 else ""))


## States for the trace tests: every logged decision of the recordings with up
## to 1500 nodes, the first two logged decisions with a budget cut, two of the
## heavy tables of _planner_tests (budget cuts and fallback searches; each table
## costs about 10 s with and without trace) and random states made like the
## property test's.
func _trace_cases() -> Array:
	var cases: Array = []
	var cut_cases := 0
	var dir := _root.path_join("testdata/playtests")
	for f in DirAccess.get_files_at(dir):
		if not (f.contains("autoplay") and f.contains("actions") and f.ends_with(".jsonl")):
			continue
		var file := FileAccess.open(dir.path_join(f), FileAccess.READ)
		while not file.eof_reached():
			var line := file.get_line().strip_edges()
			if line == "":
				continue
			var e = JSON.parse_string(line)
			if typeof(e) != TYPE_DICTIONARY or e.get("phase") != "player_turn" or not e.has("details") or not e.has("state"):
				continue
			var d: Dictionary = e["details"]
			var cut: bool = bool(d.get("approximate", false))
			if cut and cut_cases < 2:
				cut_cases += 1
			elif cut or int(d.get("nodes", 0)) > 1500:
				continue
			cases.append({"name": "%s t=%d" % [f, int(e["t_ms"])], "state": GM.from_snapshot(e["state"]), "next": int(e["state"].get("next_round_items", 0))})
	# The heavy DoN tables of _planner_tests (fallback searches keep / discard).
	var heavy_full: Array = ["magnifying glass", "handcuffs", "magnifying glass", "burner phone", "handsaw", "magnifying glass", "adrenaline", "adrenaline"]
	var heavy_dealer: Array = ["expired medicine", "inverter", "beer", "inverter", "cigarettes", "burner phone", "handsaw", "beer"]
	for hc in [["BLBLLBB", 4, 4]]:
		var hshells: Array = []
		for ch in hc[0]:
			hshells.append("live" if ch == "L" else "blank")
		cases.append({"name": "heavy %s %d/%d" % hc, "next": 5, "state": _state({"shells": hshells, "hp_player": hc[1], "hp_dealer": hc[2], "endless": true,
			"items_player": heavy_full.duplicate(), "items_dealer": heavy_dealer.duplicate()})})
	for items in [heavy_full]:
		cases.append({"name": "heavy won DoN round %d items" % items.size(), "next": 5, "state": _state({"shells": ["blank", "live", "blank", "blank", "live", "blank", "live"],
			"endless": true, "items_player": items.duplicate(), "items_dealer": heavy_dealer.duplicate()})})
	var max_n := {"handsaw": 8, "handcuffs": 8, "beer": 8, "cigarettes": 2, "magnifying glass": 8}
	var max_d := {"handsaw": 3, "magnifying glass": 3, "beer": 2, "cigarettes": 1, "handcuffs": 1, "expired medicine": 1, "burner phone": 1, "adrenaline": 2, "inverter": 8}
	var rng := RandomNumberGenerator.new()
	rng.seed = 20261125
	for i in range(100):
		var don: bool = i % 3 != 0
		var maxima: Dictionary = max_d if don else max_n
		var shells: Array = []
		for k in range(rng.randi_range(2, 6)):
			shells.append("live" if rng.randf() < 0.5 else "blank")
		var max_hp: int = rng.randi_range(2, 4)
		var ip: Array = []
		for k in range(rng.randi_range(0, 7)):
			var it := _pick_item(rng, maxima, ip)
			if it != "":
				ip.append(it)
		var idl: Array = []
		for k in range(rng.randi_range(0, 6)):
			var it := _pick_item(rng, maxima, idl)
			if it != "":
				idl.append(it)
		cases.append({"name": "random %d" % i, "next": rng.randi_range(0, 5), "state": _state({"shells": shells, "hp_player": rng.randi_range(1, max_hp),
			"hp_dealer": rng.randi_range(1, max_hp), "max_hp": max_hp, "endless": don, "items_player": ip, "items_dealer": idl})})
	return cases


## The planner decides exactly the same with the trace recorder attached
## (it only observes), and the recorder sees the whole search.
func _trace_recorder_tests() -> void:
	var Recorder = load(_root.path_join("tools/explain/trace_recorder.gd"))
	if Recorder == null or not "trace" in Planner.new():
		_check("trace: recorder script and planner hook exist", false, "tools/explain/trace_recorder.gd or Planner.trace missing")
		return
	var cases := _trace_cases()
	var t0 := Time.get_ticks_msec()
	var n := 0
	var cuts := 0
	var fallbacks := 0
	var mism := ""
	var bad_rec := ""
	var slow: Array = []
	for c in cases:
		var tc := Time.get_ticks_msec()
		var pa = Planner.new()
		pa.next_round_items = c["next"]
		var ra: Dictionary = pa.best_action(c["state"])
		var pb = Planner.new()
		pb.next_round_items = c["next"]
		var rec = Recorder.new(pb)
		pb.trace = rec
		var rb: Dictionary = pb.best_action(c["state"])
		pb.trace = null
		n += 1
		if rb["approximate"]:
			cuts += 1
		if rb.get("fallback", "") != "":
			fallbacks += 1
		if mism == "" and not (ra["action"] == rb["action"] and ra["value"] == rb["value"] and ra["alternatives"] == rb["alternatives"]
				and ra["nodes"] == rb["nodes"] and ra["approximate"] == rb["approximate"] and ra.get("fallback", "") == rb.get("fallback", "")):
			mism = "%s:\n    without %s\n    with    %s" % [c["name"], str(ra), str(rb)]
		var why := _trace_rec_problem(rec, rb)
		if bad_rec == "" and why != "":
			bad_rec = "%s: %s" % [c["name"], why]
		if rb["nodes"] <= 3000 and _trace_runs.size() < 400:
			_trace_runs.append({"name": c["name"], "state": c["state"], "next": c["next"], "planner": pb, "rec": rec, "result": rb})
		slow.append([Time.get_ticks_msec() - tc, c["name"]])
	slow.sort()
	slow.reverse()
	print("  trace: %d states (%d with a budget cut, %d fallback searches) with and without trace in %d ms, slowest %s" % [
		n, cuts, fallbacks, Time.get_ticks_msec() - t0, str(slow.slice(0, 6))])
	_check("trace: same decisions with and without trace (%d states)" % n, mism == "" and n > 500 and cuts > 0 and fallbacks > 0, mism)
	_check("trace: recorder sees the search", bad_rec == "", bad_rec)


## What is wrong with a recorder after best_action() ("" = nothing): one search
## without a fallback, two or three with one (three when magnifier / phone were
## used up first); without a fallback the root actions' totals are the values
## of the alternatives; every outcome's child is a finished node of its search.
func _trace_rec_problem(rec, result: Dictionary) -> String:
	var fb: String = result.get("fallback", "")
	var count: int = rec.searches.size()
	if (fb == "" and count != 1) or (fb != "" and not count in [2, 3]) or (fb == "discard" and count != 3):
		return "%d searches with fallback '%s'" % [count, fb]
	if fb == "":
		var sr: Dictionary = rec.searches[0]
		if sr["roots"].size() != result["alternatives"].size():
			return "%d root actions, %d alternatives" % [sr["roots"].size(), result["alternatives"].size()]
		for id in sr["roots"]:
			var act: Dictionary = sr["actions"][id]
			var found := false
			for alt in result["alternatives"]:
				if alt["action"] == act["action"] and alt["value"] == act["total"]:
					found = true
			if not found:
				return "root %s total %.4f is no alternative" % [str(act["action"]), act["total"]]
	for sr in rec.searches:
		for act in sr["actions"]:
			for o in act["outcomes"]:
				if o["state"]["result"] != "":
					if o["child"] != -1:
						return "an end state has a child"
					continue
				if o["child"] < 0 or o["child"] >= sr["nodes"].size() or sr["nodes"][o["child"]]["value"] == null:
					return "outcome of %s has no finished child" % str(act["action"])
		for node in sr["nodes"]:
			if node["value"] == null:
				return "unfinished node"
			if node["cut"] and not node["shot"] and node["shot_ref"] < 0:
				return "cut node without its shots-only node"
	return ""


## round_end_terms() splits the round end curve into its terms (the explainer
## shows them as bars): in every stage they add up to the logit of
## batch_win_chance(), whatever the HP, items, handout and wires.
func _trace_curve_tests() -> void:
	# The game exe's release build returns null for a missing method and
	# crashes on null in a typed variable, so check first.
	if not Planner.new().has_method("round_end_terms"):
		_check("trace: planner has round_end_terms()", false, "missing in shared/planner.gd")
		return
	var item_sets: Array = [[], [GM.ITEM_HANDCUFFS, GM.ITEM_BEER], [GM.ITEM_HANDSAW, GM.ITEM_HANDSAW, GM.ITEM_CIGARETTES, GM.ITEM_MAGNIFIER]]
	var stages: Array = [
		["normal", {"max_hp": 2}], ["batch2", {"max_hp": 4}],
		["final_showdown", {"max_hp": 6, "final_showdown": true}], ["don", {"max_hp": 4, "endless": true}]]
	var n := 0
	var bad := ""
	for st_def in stages:
		var mx: int = st_def[1]["max_hp"]
		for nxt in [0, 2, 4]:
			var pl = Planner.new()
			pl.next_round_items = nxt
			for hp in range(1, mx + 1):
				for hd in range(1, mx + 1):
					for ip in item_sets:
						for idl in item_sets:
							for wire in ([false, true] if st_def[0] == "final_showdown" else [false]):
								var over: Dictionary = st_def[1].duplicate()
								over.merge({"shells": [], "hp_player": hp, "hp_dealer": hd, "items_player": ip.duplicate(), "items_dealer": idl.duplicate(),
									"wire_player": wire, "wire_dealer": wire, "result": "round_over"})
								var st := _state(over)
								var r: Dictionary = pl.round_end_terms(st)
								var z := 0.0
								for t in r["terms"]:
									z += t[1]
								n += 1
								var p_ref: float = pl.batch_win_chance(st)
								if bad == "" and not (r["stage"] == st_def[0] and absf(z - r["z"]) < 1e-9 and absf(1.0 / (1.0 + exp(-z)) - p_ref) < 1e-9
										and absf(r["p"] - p_ref) < 1e-12 and absf(r["rest"] - Planner.rest_seconds(st)) < 1e-9):
									bad = "%s hp %d v %d next %d P:%s D:%s wire %s: %s (P %.9f)" % [st_def[0], hp, hd, nxt, str(ip), str(idl), str(wire), str(r), p_ref]
	_check("trace: round_end_terms reproduce batch_win_chance (%d states)" % n, bad == "" and n > 2000, bad)
	# The example from the design (DoN, 3 : 3, next handout 5): own handout
	# +5.706, the dealer's items -1.462, the player's HP +4.486, z 7.948.
	var pl_d = Planner.new()
	pl_d.next_round_items = 5
	var ex := _state({"shells": [], "hp_player": 3, "hp_dealer": 3, "max_hp": 4, "endless": true, "result": "round_over",
		"items_player": [GM.ITEM_MAGNIFIER, GM.ITEM_MEDICINE, GM.ITEM_MAGNIFIER],
		"items_dealer": [GM.ITEM_MAGNIFIER, GM.ITEM_ADRENALINE, GM.ITEM_CIGARETTES, GM.ITEM_MAGNIFIER, GM.ITEM_ADRENALINE, GM.ITEM_MAGNIFIER]})
	var rex: Dictionary = pl_d.round_end_terms(ex)
	var tv := {}
	for t in rex["terms"]:
		tv[t[0]] = t[1]
	_check("trace: round_end_terms DoN example (3 : 3, next 5)",
		absf(float(tv.get("own:handout", INF)) - 5.706) < 0.001 and absf(float(tv.get("dealer:items", INF)) + 1.462) < 0.001
		and absf(float(tv.get("hp", INF)) - 4.486) < 0.001 and absf(rex["z"] - 7.948) < 0.001, str(rex))
