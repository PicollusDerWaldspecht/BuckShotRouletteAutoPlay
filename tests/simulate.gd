extends SceneTree
## Offline evaluation of bot policies over whole batches of the normal game,
## played against the dealer model (no game needed). Run tools/simulate.ps1.
##
## Each batch attempt: HP from the batch table, rounds 0..4 (then round 4
## repeats), items handed out per round with the game's draw rule (uniform
## over item types below their maximum, 8 slots per side), shells shuffled.
## Every random point (shell order, item draws, coin flips, medicine) is
## sampled with a seeded RandomNumberGenerator; all policies / weight sets see
## the same seeds (common random numbers), so differences are not luck of the draw.
##
## Usage (after --):
##   compare <attempts> <seed>        simple rules vs planner, all 3 batches
##   tune <attempts> <seed> [rounds]  coordinate search over the planner weights
##                                    on batches 2 and 3; prints the best set
##   don <attempts> <seed> [json]     Double or Nothing: whole cycles of 3 random
##                                    batches (RoundManager.GenerateRandomBatches),
##                                    simple rules vs planner (with overrides)
##   deaths <attempts> <seed> [json]  DoN cycles with the planner; every death is
##                                    printed with its fatal round and, per decision,
##                                    the best possible and the chosen survival chance,
##                                    the survival chance of small changes of the fatal
##                                    round's start state (1 HP more, an item of the
##                                    round before kept, ...) and one line
##                                    "DEATHJSON {...}" with all rounds of the batch
##   lookahead <file> <death> <round> <decision> <samples> [seed]
##                                    counterfactual: in a death recorded by "deaths"
##                                    (file with its DEATHJSON lines, death index,
##                                    round index in that batch (negative = from the
##                                    end), player decision index), plays every root
##                                    move and then the planner to the end of the batch,
##                                    <samples> times with the same random numbers per
##                                    move; prints how often the batch is survived
##   check <attempts> <seed> <json>   planner defaults vs the given overrides
##                                    (e.g. {"weights.hp_player":60}) on batches 2+3
##
## Metrics per batch attempt: win, damage taken (sum of HP lost), rounds that
## end on 1 HP, items lost to full slots. Score (lower is better):
##   SCORE = 50 * deaths + damage + 5 * one_hp_rounds + 2 * items_lost
## averaged per attempt. Deaths are rare, the other terms are risk proxies.

var GM
var DM
var Planner
var rng := RandomNumberGenerator.new()
var _don := false
var _record := false
var _decisions := 0
var _cuts := 0
var _max_nodes_seen := 0
var _last_value := 0.0

# Normal game rounds per batch (Notion page 1): [live, blank, items].
const BATCHES := [
	{"hp": 2, "rounds": [[1, 2, 0], [3, 2, 0], [3, 2, 0], [3, 3, 0], [5, 2, 0]]},
	{"hp": 4, "rounds": [[1, 1, 2], [2, 2, 2], [3, 2, 2], [3, 3, 2], [5, 2, 2]]},
	{"hp": 6, "rounds": [[1, 2, 4], [4, 4, 4], [3, 2, 4], [4, 2, 4], [5, 3, 4]]},
]
# Normal game item maxima (amount_main); other items never drop.
const ITEM_MAX := {"handsaw": 8, "magnifying glass": 8, "beer": 8, "cigarettes": 2, "handcuffs": 8}
# Double or Nothing item maxima (amount_don).
const ITEM_MAX_DON := {"handsaw": 3, "magnifying glass": 3, "beer": 2, "cigarettes": 1, "handcuffs": 1,
	"expired medicine": 1, "burner phone": 1, "adrenaline": 2, "inverter": 8}
const MAX_ROUNDS := 30   # safety stop for one batch attempt

# Parameters the tuner may change: [planner field, key or "" for a weight].
const TUNABLE := [
	["weights", "hp_player"], ["weights", "hp_dealer"], ["weights", "one_hp"],
	["weights", "dealer_items"], ["weights", "item_decay"], ["weights", "next_handout"],
	["item_values", "handsaw"], ["item_values", "handcuffs"], ["item_values", "beer"],
	["item_values", "cigarettes"],
]


func _init() -> void:
	var root: String = get_script().resource_path.get_base_dir().get_base_dir()
	GM = load(root.path_join("shared/game_model.gd"))
	DM = load(root.path_join("shared/dealer_model.gd"))
	Planner = load(root.path_join("shared/planner.gd"))
	var args := OS.get_cmdline_user_args()
	var mode: String = args[0] if args.size() > 0 else "compare"
	var attempts := int(args[1]) if args.size() > 1 and args[1].is_valid_int() else 200
	var seed := int(args[2]) if args.size() > 2 else 1
	if mode == "tune":
		_tune(attempts, seed, int(args[3]) if args.size() > 3 else 1)
	elif mode == "don":
		_don = true
		_don_compare(attempts, seed, JSON.parse_string(args[3]) if args.size() > 3 else {})
	elif mode == "deaths":
		_don = true
		_record = true
		_deaths(attempts, seed, JSON.parse_string(args[3]) if args.size() > 3 else {})
	elif mode == "lookahead":
		_don = true
		_lookahead(args[1], int(args[2]), int(args[3]), int(args[4]), int(args[5]), int(args[6]) if args.size() > 6 else 1)
	elif mode == "check":
		_check_overrides(attempts, seed, JSON.parse_string(args[3]) if args.size() > 3 else {})
	else:
		_compare(attempts, seed)
	quit(0)


# --- compare ------------------------------------------------------------------

func _compare(attempts: int, seed: int) -> void:
	print("== compare: %d attempts per batch, seed %d" % [attempts, seed])
	for policy in ["simple", "planner"]:
		var t0 := Time.get_ticks_msec()
		var m := _run(policy, {}, [0, 1, 2], attempts, seed)
		print("  %-8s | %s | %d ms | budget cuts %d / %d decisions, max nodes %d" % [policy, _format(m), Time.get_ticks_msec() - t0, _cuts, _decisions, _max_nodes_seen])


func _format(m: Dictionary) -> String:
	var parts := PackedStringArray()
	for b in m["batches"]:
		var bm: Dictionary = m["per_batch"][b]
		parts.append("batch %d: %5.1f %% win, dmg %.2f, 1HP %.2f, lost %.2f, %.0f s" % [b + 1, bm["win"] * 100.0, bm["damage"], bm["one_hp"], bm["lost"], bm["seconds"]])
	return "%s | all without dying %5.1f %% | SCORE %.2f" % [" | ".join(parts), m["all_win"] * 100.0, m["score"]]


## Plays `attempts` attempts of every batch in `batches` with one policy and
## weight overrides; returns averaged metrics.
func _run(policy: String, overrides: Dictionary, batches: Array, attempts: int, seed: int) -> Dictionary:
	var per_batch := {}
	var all_win := 1.0
	var score := 0.0
	for b in batches:
		var sums := {"win": 0.0, "damage": 0.0, "one_hp": 0.0, "lost": 0.0, "seconds": 0.0}
		for i in range(attempts):
			rng.seed = seed * 100003 + b * 1009 + i
			var res := _play_batch(b, policy, overrides)
			sums["win"] += 1.0 if res["won"] else 0.0
			sums["damage"] += res["damage"]
			sums["one_hp"] += res["one_hp"]
			sums["lost"] += res["lost"]
			sums["seconds"] += res["seconds"]
		for k in sums:
			sums[k] /= attempts
		per_batch[b] = sums
		all_win *= sums["win"]
		score += 50.0 * (1.0 - sums["win"]) + sums["damage"] + 5.0 * sums["one_hp"] + 2.0 * sums["lost"]
	return {"per_batch": per_batch, "batches": batches, "all_win": all_win, "score": score}


# --- Double or Nothing ------------------------------------------------------------

## RoundManager.GenerateRandomBatches for one batch: per round HP 2-4 (only
## round 0 counts), 2-8 shells with live = max(1, total / 2), 2-5 items.
func _don_batch() -> Dictionary:
	var rounds: Array = []
	var hp := 0
	for i in range(5):
		var h := rng.randi_range(2, 4)
		var total := rng.randi_range(2, 8)
		var live := maxi(1, total / 2)
		var items := rng.randi_range(2, 5)
		if i == 0:
			hp = h
		rounds.append([live, total - live, items])
	return {"hp": hp, "rounds": rounds}


func _don_compare(attempts: int, seed: int, overrides: Dictionary) -> void:
	print("== Double or Nothing: %d cycles (3 batches each), seed %d, planner overrides %s" % [attempts, seed, JSON.stringify(overrides)])
	for policy in ["simple", "planner"]:
		var t0 := Time.get_ticks_msec()
		var m := _run_don(policy, overrides if policy == "planner" else {}, attempts, seed)
		var surv := PackedStringArray()
		for n in [1, 2, 3, 5, 10]:
			surv.append("%d: %.1f %%" % [n, pow(m["cycle_win"], n) * 100.0])
		print("  %-8s | cycle won %5.1f %% | batch win %5.1f %% | dmg/batch %.2f | item uses/cycle %.1f | lost/cycle %.2f | game time/won cycle %.0f s | survive N cycles %s | SCORE %.2f | %d ms | budget cuts %d / %d decisions, max nodes %d" % [
			policy, m["cycle_win"] * 100.0, m["batch_win"] * 100.0, m["damage"], m["item_uses"], m["lost"], m["seconds"], ", ".join(surv), m["score"], Time.get_ticks_msec() - t0, _cuts, _decisions, _max_nodes_seen])


## Plays `attempts` DoN cycles. All 3 batch configs of a cycle are drawn first,
## so every policy plays the same batches (common random numbers).
func _run_don(policy: String, overrides: Dictionary, attempts: int, seed: int) -> Dictionary:
	var cycles_won := 0
	var batches_won := 0
	var batches_played := 0
	var damage := 0.0
	var item_uses := 0.0
	var seconds := 0.0
	var won_seconds := 0.0
	var lost := 0.0
	var one_hp := 0.0
	for i in range(attempts):
		rng.seed = seed * 100003 + i
		var cfgs: Array = [_don_batch(), _don_batch(), _don_batch()]
		var won_all := true
		var cycle_seconds := 0.0
		for b in range(3):
			var res := _play_batch(b, policy, overrides, cfgs[b])
			batches_played += 1
			damage += res["damage"]
			item_uses += res["item_uses"]
			cycle_seconds += res["seconds"]
			lost += res["lost"]
			one_hp += res["one_hp"]
			if not res["won"]:
				won_all = false
				break
			batches_won += 1
		seconds += cycle_seconds
		if won_all:
			cycles_won += 1
			won_seconds += cycle_seconds
	var deaths: float = attempts - cycles_won
	return {
		"cycle_win": float(cycles_won) / attempts,
		"batch_win": float(batches_won) / batches_played,
		"damage": damage / batches_played,
		"item_uses": item_uses / attempts,
		"seconds": won_seconds / maxi(1, cycles_won),
		"lost": lost / attempts,
		"score": (50.0 * deaths + damage + 5.0 * one_hp + 2.0 * lost) / attempts,
	}


# --- death analysis -------------------------------------------------------------

func _deaths(attempts: int, seed: int, overrides: Dictionary) -> void:
	print("== death analysis: %d DoN cycles, seed %d, overrides %s" % [attempts, seed, JSON.stringify(overrides)])
	var deaths: Array = []
	for i in range(attempts):
		rng.seed = seed * 100003 + i
		var cfgs: Array = [_don_batch(), _don_batch(), _don_batch()]
		for b in range(3):
			var res := _play_batch(b, "planner", overrides, cfgs[b])
			if not res["won"]:
				res["cycle"] = i
				res["batch"] = b
				deaths.append(res)
				break
	print("  %d deaths in %d cycles" % [deaths.size(), attempts])
	var sp = Planner.new()
	sp.objective = "survival"
	var avoidable := 0
	var luck_only := 0
	for d in deaths:
		var cfg: Dictionary = d["cfg"]
		print("-- death: cycle %d, batch %d, round %d, batch HP %d, rounds %s" % [d["cycle"], d["batch"] + 1, d["round"], cfg["hp"], str(cfg["rounds"])])
		var worst_gap := 0.0
		var round_start_smax := -1.0
		for e in d["trace"]:
			if e["kind"] == "player":
				var st: Dictionary = e["state"]
				var r: Dictionary = sp.best_action(st)
				var s_max: float = r["value"]
				var s_chosen := -1.0
				for alt in r["alternatives"]:
					if alt["action"] == e["action"]:
						s_chosen = alt["value"]
				if s_chosen < 0.0:
					# discard (not part of the search): best survival after it
					var after: Dictionary = GM.apply_player_action(st, e["action"])[0]["state"]
					s_chosen = sp.best_action(after)["value"] if after["result"] == "" else sp.terminal(after)
				if round_start_smax < 0.0:
					round_start_smax = s_max
				worst_gap = maxf(worst_gap, s_max - s_chosen)
				print("   P  HP %d v %d [%s] P:%s D:%s | %s | EV %.1f | survive: chosen %.3f, best %.3f (%s)%s" % [
					st["hp_player"], st["hp_dealer"], _seq(st["shells"]), _short(st["items_player"]), _short(st["items_dealer"]),
					_act(e["action"]), e["value"], s_chosen, s_max, _act(r["action"]), "  <-- riskier than needed" if s_max - s_chosen > 0.01 else ""])
			else:
				print("   %s p=%.2f %s" % ["D" if e["kind"] == "dealer" else "~", e["p"], " > ".join(PackedStringArray(e["log"]))])
		if worst_gap > 0.01:
			avoidable += 1
		else:
			luck_only += 1
		print("   => survival chance at the first decision of the fatal round: %.3f; largest gap chosen vs best: %.3f" % [round_start_smax, worst_gap])
		var sens := _sensitivity(d)
		var parts := PackedStringArray()
		for k in sens:
			parts.append("%s %.3f" % [k, sens[k]])
		print("   => fatal round start, survival if: " + ", ".join(parts))
		var rec := {"cycle": d["cycle"], "batch": d["batch"], "round": d["round"], "cfg": d["cfg"], "rounds": d["rounds"],
			"smax_start": round_start_smax, "worst_gap": worst_gap, "sensitivity": sens}
		print("DEATHJSON " + JSON.stringify(rec))
	print("== summary: %d deaths, %d with a riskier-than-needed decision, %d where every decision was the safest" % [deaths.size(), avoidable, luck_only])


## Survival chance (best play) of the fatal round's start state and of small
## changes of it: one HP more, the dealer one HP less, each item type the player
## used in the round before kept (if a slot is free).
func _sensitivity(d: Dictionary) -> Dictionary:
	var rounds: Array = d["rounds"]
	var last: Dictionary = rounds[rounds.size() - 1]
	var base: Dictionary = last["start"]
	var sp = Planner.new()
	sp.objective = "survival"
	sp.next_round_items = last["next_items"]
	var out := {"as played": sp.best_action(base)["value"]}
	if base["hp_player"] < base["max_hp"]:
		var v: Dictionary = GM.copy(base)
		v["hp_player"] += 1
		out["1 HP more"] = sp.best_action(v)["value"]
	if base["hp_dealer"] > 1:
		var v: Dictionary = GM.copy(base)
		v["hp_dealer"] -= 1
		out["dealer 1 HP less"] = sp.best_action(v)["value"]
	if rounds.size() >= 2:
		var used := {}
		for e in rounds[rounds.size() - 2]["trace"]:
			if e["kind"] == "player" and e["action"]["type"] in ["item", "steal"]:
				used[e["action"]["name"]] = true
		for name in used:
			if base["items_player"].size() < 8:
				var v: Dictionary = GM.copy(base)
				v["items_player"].append(name)
				out["kept " + name] = sp.best_action(v)["value"]
	return out


# --- lookahead (counterfactual rollouts) ------------------------------------------

func _lookahead(path: String, death_i: int, round_pos: int, decision_i: int, samples: int, seed: int) -> void:
	var deaths: Array = []
	var f := FileAccess.open(path, FileAccess.READ)
	while f != null and not f.eof_reached():
		var line := f.get_line().strip_edges()
		var at := line.find("DEATHJSON ")
		if at >= 0:
			deaths.append(JSON.parse_string(line.substr(at + 10)))
	var d: Dictionary = deaths[death_i]
	var rounds: Array = d["rounds"]
	var rr: Dictionary = rounds[round_pos if round_pos >= 0 else rounds.size() + round_pos]
	var decisions: Array = []
	for e in rr["trace"]:
		if e["kind"] == "player":
			decisions.append(e)
	var dec: Dictionary = decisions[decision_i]
	var st: Dictionary = _fix_types(dec["state"])
	var batch: Dictionary = d["cfg"]
	var b: int = int(d["batch"])
	var round_i: int = int(rr["round"])
	var planner = Planner.new()
	planner.next_round_items = int(rr["next_items"])
	var r: Dictionary = planner.best_action(st)
	print("== lookahead: death %d (cycle %d, batch %d), round %d, decision %d of %d, %d samples, seed %d" % [death_i, int(d["cycle"]), b + 1, round_i, decision_i, decisions.size(), samples, seed])
	print("   state: HP %d v %d [%s] P:%s D:%s | played: %s" % [st["hp_player"], st["hp_dealer"], _seq(st["shells"]), _short(st["items_player"]), _short(st["items_dealer"]), _act(dec["action"])])
	for alt in r["alternatives"]:
		var a: Dictionary = alt["action"]
		var survived := 0
		for k in range(samples):
			rng.seed = seed * 1000003 + k
			if _rollout(st, a, b, batch, round_i, int(rr["next_items"])):
				survived += 1
		var pr := float(survived) / samples
		var ci := 1.96 * sqrt(pr * (1.0 - pr) / samples)
		print("   LA %-28s planner value %8.2f | batch survived %5.1f %% +- %4.1f%s" % [_act(a), alt["value"], pr * 100.0, ci * 100.0, "   (played)" if _act(a) == _act(dec["action"]) else ""])


## One sample: the given move, then the planner to the end of the batch.
## True if the player is alive when the batch ends (dealer dead).
func _rollout(st: Dictionary, a: Dictionary, b: int, batch: Dictionary, round_i: int, next_items: int) -> bool:
	var s: Dictionary = _sample_o(GM.apply_player_action(GM.copy(st), a))["state"]
	var played := _play_round(s, "planner", next_items, {})
	s = played["state"]
	if s["result"] == "player_dead":
		return false
	if s["result"] == "dealer_dead":
		return true
	var res := _play_rounds(b, "planner", {}, batch, round_i + 1, s["hp_player"], s["hp_dealer"],
		s["items_player"], s["items_dealer"], s["wire_player"], s["wire_dealer"])
	return res["won"]


## JSON gives floats for ints; the model compares HP etc. as ints.
func _fix_types(st: Dictionary) -> Dictionary:
	var s: Dictionary = st.duplicate(true)
	for k in ["hp_player", "hp_dealer", "max_hp"]:
		s[k] = int(s[k])
	return s


func _seq(shells: Array) -> String:
	var t := ""
	for x in shells:
		t += "L" if x == "live" else "B"
	return t


func _short(items: Array) -> String:
	var parts := PackedStringArray()
	for n in items:
		parts.append(String(n).substr(0, 6))
	return ",".join(parts)


func _act(a: Dictionary) -> String:
	return "%s %s" % [a["type"], a.get("target", a.get("name", ""))]


# --- check ----------------------------------------------------------------------

func _check_overrides(attempts: int, seed: int, overrides: Dictionary) -> void:
	print("== check: %d attempts on batches 2+3, seed %d, overrides %s" % [attempts, seed, JSON.stringify(overrides)])
	for label in ["defaults", "overrides"]:
		var m := _run("planner", {} if label == "defaults" else overrides, [1, 2], attempts, seed)
		print("  %-9s | %s" % [label, _format(m)])


# --- tune ---------------------------------------------------------------------

## Coordinate search: every tunable value is tried at x0.5 and x1.5 (decay and
## next_handout stay in sensible ranges); a change is kept if SCORE improves.
func _tune(attempts: int, seed: int, sweeps: int) -> void:
	print("== tune: %d attempts on batches 2+3, seed %d, %d sweep(s)" % [attempts, seed, sweeps])
	var best := {}
	var t0 := Time.get_ticks_msec()
	var best_m := _run("planner", best, [1, 2], attempts, seed)
	print("  start            | %s" % _format(best_m))
	for sweep in range(sweeps):
		for param in TUNABLE:
			var base: float = _current(param, best)
			for factor in [0.5, 1.5]:
				var value := _clamp_param(param, base * factor)
				var cand: Dictionary = best.duplicate(true)
				cand[_key(param)] = value
				var m := _run("planner", cand, [1, 2], attempts, seed)
				var mark := ""
				if m["score"] < best_m["score"] - 0.01:
					best = cand
					best_m = m
					mark = "  <- better"
				print("  %-26s %8.3f | SCORE %.2f (best %.2f)%s" % [_key(param), value, m["score"], best_m["score"], mark])
				if mark != "":
					break
	print("== best overrides: %s" % JSON.stringify(best))
	print("  best             | %s" % _format(best_m))
	print("  %d s" % ((Time.get_ticks_msec() - t0) / 1000))


func _key(param: Array) -> String:
	return "%s.%s" % [param[0], param[1]]


func _current(param: Array, overrides: Dictionary) -> float:
	if overrides.has(_key(param)):
		return overrides[_key(param)]
	var p = Planner.new()
	return p.get(param[0])[param[1]]


func _clamp_param(param: Array, value: float) -> float:
	match param[1]:
		"item_decay":
			return clampf(value, 0.2, 1.0)
		"next_handout":
			return clampf(value, 0.0, 2.0)
	return value


func _apply(planner, overrides: Dictionary) -> void:
	for k in overrides:
		var parts: PackedStringArray = String(k).split(".")
		planner.get(parts[0])[parts[1]] = overrides[k]


# --- one batch ----------------------------------------------------------------

func _play_batch(b: int, policy: String, overrides: Dictionary, cfg := {}) -> Dictionary:
	var batch: Dictionary = cfg if not cfg.is_empty() else BATCHES[b]
	return _play_rounds(b, policy, overrides, batch, 0, batch["hp"], batch["hp"], [], [], false, false)


## Plays the batch from round round_i on (start of that round: handout, shells).
func _play_rounds(b: int, policy: String, overrides: Dictionary, batch: Dictionary, round_i: int,
		hp_p: int, hp_d: int, items_p: Array, items_d: Array, wire_p: bool, wire_d: bool) -> Dictionary:
	var res := {"won": false, "damage": 0, "one_hp": 0, "lost": 0, "item_uses": 0, "seconds": 0.0, "rounds": []}
	for n in range(MAX_ROUNDS):
		var rcfg: Array = batch["rounds"][mini(round_i, 4)]
		var no_saw: bool = round_i == 0 and batch["hp"] == 2
		res["lost"] += _hand_out(items_p, rcfg[2], no_saw)
		_hand_out(items_d, rcfg[2], no_saw)
		var shells: Array = []
		for i in range(rcfg[0]):
			shells.append("live")
		for i in range(rcfg[1]):
			shells.append("blank")
		_shuffle(shells)
		var known: Array = []
		for i in range(shells.size()):
			known.append(false)
		var s := {
			"shells": shells, "hp_player": hp_p, "hp_dealer": hp_d, "max_hp": batch["hp"],
			"items_player": items_p.duplicate(), "items_dealer": items_d.duplicate(),
			"player_cuffed": false, "player_breaks_next": false,
			"dealer_cuffed": false, "dealer_breaks_next": false,
			"sawed": false, "final_showdown": b == 2 and not _don,
			"wire_player": wire_p, "wire_dealer": wire_d,
			"endless": _don, "dealer_known": known, "turn": "player", "result": "",
		}
		var next_items: int = batch["rounds"][mini(round_i + 1, 4)][2]
		var start: Dictionary = GM.copy(s) if _record else {}
		var played := _play_round(s, policy, next_items, overrides)
		s = played["state"]
		if _record:
			res["trace"] = played["trace"]
			res["cfg"] = batch
			res["round"] = round_i
			res["rounds"].append({"round": round_i, "next_items": next_items, "start": start, "trace": played["trace"], "end": GM.copy(s)})
		res["damage"] += played["damage"]
		res["item_uses"] += played["item_uses"]
		res["seconds"] += played["seconds"]
		if s["result"] == "dealer_dead":
			res["won"] = true
			return res
		if s["result"] == "player_dead":
			return res
		if s["hp_player"] == 1:
			res["one_hp"] += 1
		hp_p = s["hp_player"]
		hp_d = s["hp_dealer"]
		items_p = s["items_player"]
		items_d = s["items_dealer"]
		wire_p = s["wire_player"]
		wire_d = s["wire_dealer"]
		round_i += 1
	return res


func _play_round(s: Dictionary, policy: String, next_items: int, overrides: Dictionary) -> Dictionary:
	var planner = Planner.new()
	_apply(planner, overrides)
	planner.next_round_items = next_items
	var damage := 0
	var item_uses := 0
	var seconds := 0.0
	var trace: Array = []
	for step in range(200):
		if s["result"] != "":
			break
		var before: int = s["hp_player"]
		if s["turn"] == "dealer":
			var o: Dictionary = _sample_o(DM.resolve(s))
			seconds += Planner.dealer_seconds(o["log"])
			if _record:
				trace.append({"kind": "dealer", "p": o["p"], "log": o["log"]})
			s = o["state"]
		else:
			var action: Dictionary = _simple(s) if policy == "simple" else _planned(planner, s)
			if action["type"] != "shoot":
				item_uses += 1
			seconds += Planner.action_seconds(action)
			if _record:
				trace.append({"kind": "player", "state": GM.copy(s), "action": action, "value": _last_value})
			var po: Dictionary = _sample_o(GM.apply_player_action(s, action))
			if _record and po["p"] < 0.999:
				trace.append({"kind": "chance", "p": po["p"], "log": po["log"]})
			s = po["state"]
		damage += maxi(0, before - s["hp_player"])
	return {"state": s, "damage": damage, "item_uses": item_uses, "seconds": seconds, "trace": trace}


func _planned(planner, s: Dictionary) -> Dictionary:
	var r: Dictionary = planner.best_action(s)
	_last_value = r["value"]
	_decisions += 1
	if r["approximate"]:
		_cuts += 1
	_max_nodes_seen = maxi(_max_nodes_seen, int(r["nodes"]))
	return r["action"]


## Same rules as mods/BuckshotAutoPlay-InputTest/simple_policy.gd, on model states.
func _simple(s: Dictionary) -> Dictionary:
	var items: Array = s["items_player"]
	if s["hp_player"] < s["max_hp"] and not s["wire_player"] and "cigarettes" in items:
		return {"type": "item", "name": "cigarettes"}
	if s["shells"][0] == "live":
		if not s["sawed"] and "handsaw" in items:
			return {"type": "item", "name": "handsaw"}
		if not s["dealer_cuffed"] and s["shells"].size() > 1 and "handcuffs" in items:
			return {"type": "item", "name": "handcuffs"}
		return {"type": "shoot", "target": "dealer"}
	return {"type": "shoot", "target": "self"}


## ItemManager.GrabItem / GrabItems_Enemy: uniform over types below their
## maximum. Returns how many items did not fit (lost to full slots).
func _hand_out(items: Array, count: int, no_saw: bool) -> int:
	for i in range(count):
		if items.size() >= 8:
			return count - i
		var pool: Array = []
		var maxima: Dictionary = ITEM_MAX_DON if _don else ITEM_MAX
		for name in maxima:
			if items.count(name) < maxima[name] and not (no_saw and name == "handsaw"):
				pool.append(name)
		items.append(pool[rng.randi_range(0, pool.size() - 1)])
	return 0


func _shuffle(a: Array) -> void:
	for i in range(a.size() - 1, 0, -1):
		var j := rng.randi_range(0, i)
		var t = a[i]
		a[i] = a[j]
		a[j] = t


func _sample_o(outcomes: Array) -> Dictionary:
	var r := rng.randf()
	var acc := 0.0
	for o in outcomes:
		acc += o["p"]
		if r <= acc:
			return o
	return outcomes[outcomes.size() - 1]


func _sample(outcomes: Array) -> Dictionary:
	var r := rng.randf()
	var acc := 0.0
	for o in outcomes:
		acc += o["p"]
		if r <= acc:
			return o["state"]
	return outcomes[outcomes.size() - 1]["state"]
