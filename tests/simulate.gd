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
##   deaths <attempts> <seed> [json] [normal]
##                                    DoN cycles with the planner (with "normal": the
##                                    3 batches of the normal game, same seeds as
##                                    compare); every death is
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
##   calib <attempts> <seed> <don|normal> [continuations] [lower] [json]
##                                    round end calibration: at every round end of
##                                    the planner's games that does not win the batch
##                                    for sure, plays the rest of the batch
##                                    <continuations> times (own random numbers) and
##                                    prints one line "CALIB {...}" (item score, HP,
##                                    state, batches won, per continuation its game
##                                    seconds "secs" and rounds started "nrs");
##                                    lower = 1 adds the same round end with less
##                                    player HP (the low HP round ends that decisions
##                                    compare, rare in play); at the end the logistic
##                                    fits of P(batch won) in the form of
##                                    planner.ROUND_END_FIT (printed as its
##                                    entries: the linear curve, see _calib_x, and
##                                    for the normal game the curve of batch 2 and
##                                    the final showdown with item values by type,
##                                    see _type_fit), their calibration by item
##                                    score, HP, dealer HP and beers, and (normal
##                                    game) the rest of the batch per batch and
##                                    dealer HP (printed as planner.REST_B2 /
##                                    REST_FS, see _rest_summary)
##   cvar <attempts> <seed> [continuations] [variants]
##                                    causal round end variants (normal game,
##                                    batches 2 and 3): at every round end of the
##                                    planner's games that does not win the batch
##                                    for sure, the same end with the player on 1 HP
##                                    (final showdown: wire cut) and on 2 HP (batch
##                                    2) / 3 HP (final showdown), each below the end's
##                                    own HP and each also with one player or dealer
##                                    item less ("less") and with the dealer 1 HP
##                                    lower / higher ("hd"), and the end as played
##                                    (base "nat") with the dealer 1 HP lower /
##                                    higher; variants (comma list, default
##                                    less,hd) may add "more": one player or dealer
##                                    item more of every type that still fits; every one
##                                    plays the rest of the batch <continuations>
##                                    times (default 12) with the same random numbers,
##                                    so the differences between them are the effect
##                                    of the change itself. Prints CALIB lines (with
##                                    "var", "base", the wins per continuation in
##                                    "bits" and their times in "secs" / "nrs"), so
##                                    calibfit pools them with calib runs
##   calibfit <dir> [<dir2>]          the same fits and rest times per mode over the
##                                    CALIB lines of all *.txt files in <dir> (pooled
##                                    runs; the planner's ROUND_END_FIT, REST_B2 and
##                                    REST_FS come from this); with <dir2> (games of
##                                    the current version) its rows get an intercept
##                                    of their own in the linear curve and give the
##                                    per-type curve its levels, both printed on
##                                    their level, with the calibration and rest
##                                    times over their rows
##   check <attempts> <seed> <json>   planner defaults vs the given overrides
##                                    (e.g. {"weights.next_handout":1.0}) on batches 2+3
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
var _calib := false
var _calib_k := 8
var _calib_lower := false
var _calib_depth := 0
var _calib_tag: Array = []
var _calib_rows: Array = []
var _calib_level := false   # calibfit with a second dir: level term for its rows
var _cvar := false
## cvar variant groups (see _cvar_point); the default is the one of the first runs.
const CVAR_GROUPS := "less,hd"
var _cvar_groups: PackedStringArray = CVAR_GROUPS.split(",")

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
## Round change in game seconds per batch of the normal game (the simulator plays
## none, its "seconds" are the actions only): from the last shell of a round to
## the first decision of the next one, minus the 2 s after a shot that the shot's
## SHOT_SECONDS already hold; medians of the 73 round changes in
## testdata/playtests (no handout 13 s, 2 items 23.5 s, 4 items 29 s). Used for
## the rest of the batch (calibfit, planner REST_B2 / REST_FS).
const ROUND_CHANGE_SECONDS := [13.0, 23.5, 29.0]

# Parameters the tuner may change: [planner field, key or "" for a weight].
const TUNABLE := [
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
	var seed := int(args[2]) if args.size() > 2 and args[2].is_valid_int() else 1
	if mode == "tune":
		_tune(attempts, seed, int(args[3]) if args.size() > 3 else 1)
	elif mode == "don":
		_don = true
		_don_compare(attempts, seed, JSON.parse_string(args[3]) if args.size() > 3 else {})
	elif mode == "deaths":
		_don = not (args.size() > 4 and args[4] == "normal")
		_record = true
		_deaths(attempts, seed, JSON.parse_string(args[3]) if args.size() > 3 else {})
	elif mode == "lookahead":
		_don = true
		_lookahead(args[1], int(args[2]), int(args[3]), int(args[4]), int(args[5]), int(args[6]) if args.size() > 6 else 1)
	elif mode == "calib":
		_don = args.size() > 3 and args[3] == "don"
		_calib_k = int(args[4]) if args.size() > 4 else 8
		_calib_lower = args.size() > 5 and args[5] == "1"
		_calib_run(attempts, seed, JSON.parse_string(args[6]) if args.size() > 6 else {})
	elif mode == "cvar":
		_cvar_run(attempts, seed, int(args[3]) if args.size() > 3 else 12, args[4] if args.size() > 4 else CVAR_GROUPS)
	elif mode == "calibfit":
		_calib_fit_dir(args[1], args[2] if args.size() > 2 else "")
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
		print("  %-8s | cycle won %5.1f %% (%d deaths) | batch win %5.1f %% | dmg/batch %.2f | item uses/cycle %.1f | lost/cycle %.2f | game time/won cycle %.0f s | survive N cycles %s | SCORE %.2f | %d ms | budget cuts %d / %d decisions, max nodes %d" % [
			policy, m["cycle_win"] * 100.0, m["deaths"], m["batch_win"] * 100.0, m["damage"], m["item_uses"], m["lost"], m["seconds"], ", ".join(surv), m["score"], Time.get_ticks_msec() - t0, _cuts, _decisions, _max_nodes_seen])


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
		"deaths": attempts - cycles_won,
		"batch_win": float(batches_won) / batches_played,
		"damage": damage / batches_played,
		"item_uses": item_uses / attempts,
		"seconds": won_seconds / maxi(1, cycles_won),
		"lost": lost / attempts,
		"score": (50.0 * deaths + damage + 5.0 * one_hp + 2.0 * lost) / attempts,
	}


# --- death analysis -------------------------------------------------------------

func _deaths(attempts: int, seed: int, overrides: Dictionary) -> void:
	print("== death analysis: %d %s, seed %d, overrides %s" % [attempts, "DoN cycles" if _don else "normal-game attempts per batch", seed, JSON.stringify(overrides)])
	var deaths: Array = []
	for i in range(attempts):
		if _don:
			rng.seed = seed * 100003 + i
			var cfgs: Array = [_don_batch(), _don_batch(), _don_batch()]
			for b in range(3):
				var res := _play_batch(b, "planner", overrides, cfgs[b])
				if not res["won"]:
					res["cycle"] = i
					res["batch"] = b
					deaths.append(res)
					break
		else:
			for b in range(3):
				rng.seed = seed * 100003 + b * 1009 + i   # as in _run (compare)
				var res := _play_batch(b, "planner", overrides)
				if not res["won"]:
					res["cycle"] = i
					res["batch"] = b
					deaths.append(res)
	print("  %d deaths in %d %s" % [deaths.size(), attempts, "cycles" if _don else "attempts per batch"])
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
		var rec := {"m": "don" if _don else "normal", "cycle": d["cycle"], "batch": d["batch"], "round": d["round"], "cfg": d["cfg"], "rounds": d["rounds"],
			"smax_start": round_start_smax, "worst_gap": worst_gap, "sensitivity": sens}
		_print_long("DEATHJSON " + JSON.stringify(rec))
	print("== summary: %d deaths, %d with a riskier-than-needed decision, %d where every decision was the safest" % [deaths.size(), avoidable, luck_only])


## print() cuts a line after 16383 characters and drops its newline (long
## batches of the normal game); long records go out in pieces instead.
func _print_long(line: String) -> void:
	var i := 0
	while i < line.length():
		printraw(line.substr(i, 4000))
		i += 4000
	print("")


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
	_don = d.get("m", "don") == "don"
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


# --- round end calibration ------------------------------------------------------

func _calib_run(attempts: int, seed: int, overrides: Dictionary) -> void:
	_calib = true
	print("== calib: %s, %d %s, seed %d, %d continuations per round end%s, overrides %s" % [
		"Double or Nothing" if _don else "normal game", attempts, "cycles" if _don else "attempts per batch", seed, _calib_k,
		" (also with less player HP)" if _calib_lower else "", JSON.stringify(overrides)])
	var t0 := Time.get_ticks_msec()
	for i in range(attempts):
		if _don:
			rng.seed = seed * 100003 + i
			var cfgs: Array = [_don_batch(), _don_batch(), _don_batch()]
			for b in range(3):
				_calib_tag = [seed, i, b]
				if not _play_batch(b, "planner", overrides, cfgs[b])["won"]:
					break
		else:
			for b in range(3):
				rng.seed = seed * 100003 + b * 1009 + i
				_calib_tag = [seed, i, b]
				_play_batch(b, "planner", overrides)
	_calib_summary()
	print("  %d s" % ((Time.get_ticks_msec() - t0) / 1000))


## One round end that does not win the batch for sure (and with _calib_lower
## the same end with less player HP: 1 .. HP-1; in the final showdown 3 .. HP-1
## and 1 with the wire cut): plays the rest of the batch _calib_k times from it
## (own random numbers; the main game's stream is restored afterwards, so the
## recorded games stay the same).
func _calib_point(b: int, policy: String, overrides: Dictionary, batch: Dictionary, round_i: int, next_items: int, s: Dictionary) -> void:
	if Planner.certain_next_round_win(s):
		return
	_calib_one(b, policy, overrides, batch, round_i, next_items, s, false)
	if not _calib_lower or s["wire_player"]:
		return
	for hp in range(1, s["hp_player"]):
		var v: Dictionary = GM.copy(s)
		v["hp_player"] = hp
		if s["final_showdown"] and hp <= 2:
			if hp == 2:
				continue
			v["wire_player"] = true
		_calib_one(b, policy, overrides, batch, round_i, next_items, v, true)


func _calib_one(b: int, policy: String, overrides: Dictionary, batch: Dictionary, round_i: int, next_items: int, s: Dictionary, variant: bool) -> void:
	var ev = Planner.new()
	_apply(ev, overrides)
	ev.next_round_items = next_items
	var item_s: float = ev.item_score(s)
	var saved: int = rng.state
	var wins := 0
	var secs: Array = []
	var nrs: Array = []
	_calib_depth += 1
	for k in range(_calib_k):
		rng.seed = hash([_calib_tag, round_i, k])
		var r := _play_rounds(b, policy, overrides, batch, round_i + 1, s["hp_player"], s["hp_dealer"],
			s["items_player"].duplicate(), s["items_dealer"].duplicate(), s["wire_player"], s["wire_dealer"])
		if r["won"]:
			wins += 1
		secs.append(snappedf(r["seconds"], 0.1))
		nrs.append(r["nr"])
	_calib_depth -= 1
	rng.state = saved
	var row := {"m": "don" if _don else "normal", "v": variant, "b": b, "r": round_i, "mx": batch["hp"], "hp": s["hp_player"], "hd": s["hp_dealer"],
		"is": item_s, "ip": s["items_player"].duplicate(), "id": s["items_dealer"].duplicate(), "wp": s["wire_player"], "wd": s["wire_dealer"],
		"nx": batch["rounds"][mini(round_i + 1, 4)], "w": wins, "k": _calib_k, "secs": secs, "nrs": nrs}
	_calib_rows.append(row)
	print("CALIB " + JSON.stringify(row))


## Reads the CALIB lines of every *.txt in dir and prints the fit per mode. The
## rows of level_dir (the games of the current version) get an intercept of
## their own: the other rows help with the slopes, the level is the current one.
func _calib_fit_dir(dir: String, level_dir := "") -> void:
	print("== calibfit: %s%s" % [dir, (", level of " + level_dir) if level_dir != "" else ""])
	for d in [dir, level_dir]:
		if d == "":
			continue
		for f in DirAccess.get_files_at(d):
			if not f.ends_with(".txt"):
				continue
			var text := FileAccess.get_file_as_string(d.path_join(f))
			var nat := 0
			for line in text.split("\n"):
				if line.begins_with("CALIB "):
					var row = JSON.parse_string(line.substr(6))
					if row is Dictionary:
						row["lv"] = 1.0 if d == level_dir else 0.0
						# the round end a row belongs to: cvar rows by their tag, calib
						# rows by the round end as played that comes before its variants
						if not row.get("v", false):
							nat += 1
						row["grp"] = "%s|%s" % [d.path_join(f), JSON.stringify(row["tag"]) if row.has("tag") else str(nat)]
						_calib_rows.append(row)
	_calib_summary()


func _calib_summary() -> void:
	var pool: Array = _calib_rows
	# calib runs (not read from files): a round end as played, then its variants
	var nat := 0
	for row in pool:
		if not row.has("grp"):
			if not row.get("v", false):
				nat += 1
			row["grp"] = "run|%d" % nat
	for mode in ["don", "normal"]:
		var rows: Array = pool.filter(func(row): return row["m"] == mode)
		if rows.is_empty():
			continue
		# a level term only if the mode has rows from both dirs
		_calib_level = rows.any(func(row): return row.get("lv", 0.0) > 0.0) and rows.any(func(row): return row.get("lv", 0.0) == 0.0)
		var ws: Array = []
		var ns: Array = []
		var lost := 0.0
		for row in rows:
			ws.append(float(row["w"]))
			ns.append(float(row["k"]))
			lost += row["k"] - row["w"]
		# "lin": the curve of Double or Nothing and (normal game) of batch 1;
		# "type" (normal game): the curve of batch 2 and the final showdown with
		# item values by type (_type_fit).
		var fits := {}
		var xs: Array = []
		for row in rows:
			xs.append(_calib_x(row, "lin"))
		var fit := _fit_logistic(xs, ws, ns)
		if not fit.is_empty():
			fits["lin"] = fit
		var typed := {}
		if mode == "normal":
			typed = _type_fit(rows.filter(func(row): return int(row["b"]) >= 1), _calib_level)
		if fits.is_empty() or (mode == "normal" and typed.is_empty()):
			print("  %s: %d round ends, %d batches lost: no fit (too few losses)" % [mode, rows.size(), lost])
			continue
		var lin: Array = fits["lin"]
		print("  %s: %d round ends, %d batches lost of %d%s, fit (ROUND_END_FIT):" % [
			mode, rows.size(), lost, ns.reduce(func(acc, n): return acc + n, 0.0),
			(" (level of the second dir, %+.4f over the first)" % lin[lin.size() - 1]) if _calib_level else ""])
		print("    \"%s\": %s,%s" % [mode, _calib_fit_text("lin", lin), "   (all batches; the planner's batch 1 curve)" if mode == "normal" else ""])
		if mode == "normal":
			print(_type_fit_text(typed))
		# the planner's curve for a row: the per-type curve in batch 2 and the final showdown
		var pred := func(row: Dictionary) -> float:
			if mode == "normal" and int(row["b"]) >= 1:
				return _type_p(typed, row)
			return _calib_p(fits["lin"], _calib_x(row, "lin"))
		# With a level term the table checks the printed curve: the rows of the
		# second dir only (the first dir's rows sit on their own level).
		var table: Array = rows.filter(func(row): return row.get("lv", 0.0) > 0.0) if _calib_level else rows
		if _calib_level:
			print("    calibration over the %d round ends of the second dir:" % table.size())
		var bins := [-1e9, 0.0, 20.0, 40.0, 60.0, 1e9]
		for j in range(bins.size() - 1):
			_calib_line(table, "items %4.0f..%-4.0f  " % [maxf(bins[j], -99.0), minf(bins[j + 1], 999.0)], pred, func(row): return row["is"] >= bins[j] and row["is"] < bins[j + 1])
		for hp in range(1, 7):
			_calib_line(table, "player HP %d       " % hp, pred, func(row): return row["hp"] == hp)
		for fs in ([false, true] if mode == "normal" else [false]):
			for hd in range(3 if fs else 2, 7 if fs else 5):
				var label: String = ("final 1 HP v %d    " if fs else ("batch 2 1 HP v %d  " if mode == "normal" else "player 1 HP v %d   ")) % hd
				_calib_line(table, label, pred,
					func(row): return row["hp"] == 1 and row["hd"] == hd and (mode == "don" or (int(row["b"]) == 2) == fs))
		for nb in range(3):
			_calib_line(table, "%-18s" % ("1 HP, " + ["0 beers", "1 beer", "2+ beers"][nb]), pred,
				func(row): return row["hp"] == 1 and mini(row["ip"].count(GM.ITEM_BEER), 2) == nb)
		if mode == "normal":
			_rest_summary(table)


## Rest of the batch from the round ends whose continuations carry their times
## ("secs" / "nrs", normal game): per batch and dealer HP the mean game seconds
## of the continuations, the actions plus ROUND_CHANGE_SECONDS per round
## started. The table is taken at the player's natural HP - the round ends as
## played and the cvar "nat" variants (the dealer 1 HP lower / higher) -, where
## time decides between lines; below the lowest dealer HP measured the lowest
## entry repeats. For comparison also per player HP. The planner uses the final
## showdown's and batch 2's (REST_FS / REST_B2); batch 1 keeps REST_SECONDS.
func _rest_summary(rows: Array) -> void:
	var nat := {}
	var by_hp := {}
	for row in rows:
		if not row.has("secs") or row["secs"].is_empty():
			continue
		var b := int(row["b"])
		var t := 0.0
		for j in range(row["secs"].size()):
			t += float(row["secs"][j]) + ROUND_CHANGE_SECONDS[b] * float(row["nrs"][j])
		var n: int = row["secs"].size()
		var kh := [b, int(row["hd"]), int(row["hp"])]
		var ch: Array = by_hp.get(kh, [0.0, 0])
		by_hp[kh] = [ch[0] + t, ch[1] + n]
		if not row.get("v", false) or row.get("base", "") == "nat":
			var k := [b, int(row["hd"])]
			var c: Array = nat.get(k, [0.0, 0])
			nat[k] = [c[0] + t, c[1] + n]
	if nat.is_empty():
		return
	print("    rest of the batch in game s (round changes %s s), at the natural HP [by player HP 1..max]:" % str(ROUND_CHANGE_SECONDS))
	var parts := PackedStringArray()
	for b in range(3):
		var mx: int = BATCHES[b]["hp"]
		var table: Array = []
		for hd in range(mx + 1):
			var c: Array = nat.get([b, hd], [0.0, 0])
			table.append(c[0] / c[1] if c[1] > 0 else -1.0)
			if c[1] > 0:
				var hps := PackedStringArray()
				for hp in range(1, mx + 1):
					var ch: Array = by_hp.get([b, hd, hp], [0.0, 0])
					hps.append("%.0f" % (ch[0] / ch[1]) if ch[1] >= 24 else "-")
				print("      batch %d, dealer %d HP: %6.1f s (%d runs) [%s]" % [b + 1, hd, table[hd], c[1], " ".join(hps)])
		var first := -1.0
		for hd in range(mx + 1):
			if table[hd] >= 0.0:
				first = table[hd]
				break
		if first < 0.0:
			continue
		var cells := PackedStringArray()
		var prev := first
		for hd in range(mx + 1):
			if table[hd] < 0.0:
				table[hd] = prev   # below the lowest measured: the lowest; gaps and above: the one before
			prev = table[hd]
			cells.append("%.1f" % table[hd])
		parts.append(("REST_FS: [%s]" if b == 2 else ("REST_B2: [%s]" if b == 1 else "batch 1: [%s]")) % ", ".join(cells))
	print("    " + " | ".join(parts))


func _calib_line(rows: Array, label: String, p_of: Callable, pick: Callable) -> void:
	var n := 0.0
	var w := 0.0
	var pred := 0.0
	for row in rows:
		if pick.call(row):
			n += row["k"]
			w += row["w"]
			pred += row["k"] * p_of.call(row)
	if n > 0:
		print("    %s | %6d runs | won %.4f | fit %.4f" % [label, n, w / n, pred / n])


## Features of a round end for the batch win curve of Double or Nothing and of
## batch 1 (planner.batch_win_chance): [1, item score, player HP, dealer HP,
## player beers]; calibfit with a second dir: and 1 for its rows (the level term).
func _calib_x(row: Dictionary, _form: String) -> Array:
	var beers := float(row["ip"].count(GM.ITEM_BEER))
	var x: Array = [1.0, float(row["is"]), float(row["hp"]), float(row["hd"]), beers]
	if _calib_level:
		x.append(float(row.get("lv", 0.0)))
	return x


## A fit as the planner's ROUND_END_FIT entry (with a level term: on the level
## of the second dir).
func _calib_fit_text(_form: String, fit: Array) -> String:
	var lv: float = fit[fit.size() - 1] if _calib_level else 0.0
	return "[%.4f, %.5f, %.4f, %.4f, %.4f]" % [fit[0] + lv, fit[1], fit[2], fit[3], fit[4]]


# --- per-type curve (planner ROUND_END_FIT "batch2" / "final_showdown") ----------

## The item columns of one side's items (planner.item_logit()): beers,
## cigarettes that can still heal HP that is missing / that cannot (none with
## the wire cut), handcuffs and saws in copies of the first one
## (planner._copies), magnifiers.
func _type_cols(items: Array, hp: int, wire: bool, mx: int) -> Dictionary:
	var cig: int = items.count(GM.ITEM_CIGARETTES)
	var heal := 0
	var rest := 0
	if not wire:
		heal = mini(mx - hp, cig)
		rest = cig - heal
	return {"beer": float(items.count(GM.ITEM_BEER)), "cigh": float(heal), "cigr": float(rest),
		"cuff": Planner._copies(items.count(GM.ITEM_HANDCUFFS)), "saw": Planner._copies(items.count(GM.ITEM_HANDSAW)),
		"mag": float(items.count(GM.ITEM_MAGNIFIER))}


## One side's item columns with the next handout folded in (planner.item_logit()):
## every handout item that will fit is drawn uniformly from the types below their
## maximum, so each type comes k times with binomial chance and adds what k more
## copies change in the columns; every one that will not fit counts in "short".
func _type_side(row: Dictionary, side: String) -> Dictionary:
	var items: Array = row["ip"] if side == "p" else row["id"]
	var hp := int(row["hp"] if side == "p" else row["hd"])
	var wire: bool = row["wp"] if side == "p" else row["wd"]
	var mx := int(row["mx"])
	var nri := int(row["nx"][2])
	var base := _type_cols(items, hp, wire, mx)
	var out: Dictionary = base.duplicate()
	var fits: int = mini(nri, 8 - items.size())
	if nri - fits > 0:
		out["short"] = float(nri - fits)
	if fits > 0:
		var drawable: Array = []
		for t in ITEM_MAX:
			if items.count(t) < ITEM_MAX[t]:
				drawable.append(t)
		var p := 1.0 / drawable.size()
		for t in drawable:
			var space: int = ITEM_MAX[t] - items.count(t)
			for kk in range(1, fits + 1):
				var extra: Array = []
				for j in range(mini(kk, space)):
					extra.append(t)
				var plus := _type_cols(items + extra, hp, wire, mx)
				var pk: float = Planner._binomial(fits, kk, p)
				for k in plus:
					out[k] += pk * (plus[k] - base[k])
	return out


## Features of a round end for the per-type curve, {name: value}: stage "B2"
## (batch 2) or "FS" (final showdown) - its intercept, the player's HP, the
## dealer's HP as a table (batch 2: 3 and 4 HP against 2; final showdown: 4, 5
## and 6 HP against 3), in the final showdown the player's cut wire, and the item
## columns of both sides ("p." / "d."; the dealer's under "FW" when the player's
## wire is cut: no healing, any live kills him, so the dealer's saw no longer
## matters and his magnifier more). The player's magnifier has no value of its
## own (the search never uses it but to free a slot: its slot counts through the
## handout), and batch 2 has no "short" (its slots are practically never short).
func _type_x(row: Dictionary) -> Dictionary:
	var fs: bool = int(row["b"]) == 2
	var st := "FS" if fs else "B2"
	var hd := int(row["hd"])
	var wp: bool = row["wp"]
	var x := {st + ":a": 1.0, st + ":hp": float(row["hp"])}
	if fs:
		if wp:
			x["FS:wire"] = 1.0
		if hd >= 4:
			x["FS:hd%d" % mini(hd, 6)] = 1.0
	elif hd >= 3:
		x["B2:hd%d" % mini(hd, 4)] = 1.0
	for side in ["p", "d"]:
		var sub: String = "FW" if fs and wp and side == "d" else st
		var cols := _type_side(row, side)
		for k in cols:
			if (side == "p" and k == "mag") or (not fs and k == "short") or cols[k] == 0.0:
				continue
			x[sub + ":" + side + "." + k] = cols[k]
	return x


## Fit of the per-type curve: the slopes from the variation within each round end
## (a round end as played with its calib variants of less player HP, or all cvar
## variants of one round end - they share the random numbers): every round end
## gets an intercept of its own (fixed effects, profiled out), so only the paired
## differences count - what the search compares. Then each stage's intercept and
## HP slope, the other terms as fitted (the level of the round ends the play
## reaches): over all rows, or with own_level over the rows of the second dir only
## (the games of the current version: the curve on the level of its own play).
## Returns {"names", "w", "index"} or {} (too few losses).
func _type_fit(rows: Array, own_level := false) -> Dictionary:
	var index := {}
	var names: Array = []
	var xi: Array = []
	var xv: Array = []
	var ws := PackedFloat64Array()
	var ks := PackedFloat64Array()
	for row in rows:
		var x := _type_x(row)
		var keys: Array = x.keys()
		keys.sort()
		var ii := PackedInt32Array()
		var vv := PackedFloat64Array()
		for key in keys:
			if not index.has(key):
				index[key] = names.size()
				names.append(key)
			ii.append(index[key])
			vv.append(x[key])
		xi.append(ii)
		xv.append(vv)
		ws.append(float(row["w"]))
		ks.append(float(row["k"]))
	var n := names.size()
	var by := {}
	for j in range(rows.size()):
		var key: String = rows[j]["grp"]
		if not by.has(key):
			by[key] = PackedInt32Array()
		by[key].append(j)
	var groups: Array = []
	for key in by:
		var idx: PackedInt32Array = by[key]
		var wsum := 0.0
		var ksum := 0.0
		for j in idx:
			wsum += ws[j]
			ksum += ks[j]
		if idx.size() > 1 and wsum > 0.0 and wsum < ksum:
			groups.append(idx)
	var beta := PackedFloat64Array()
	beta.resize(n)
	var alpha := PackedFloat64Array()
	alpha.resize(groups.size())
	for it in range(30):
		var g := PackedFloat64Array()
		g.resize(n)
		var h := PackedFloat64Array()
		h.resize(n * n)
		for gi in range(groups.size()):
			var idx: PackedInt32Array = groups[gi]
			var zb := PackedFloat64Array()
			zb.resize(idx.size())
			for m in range(idx.size()):
				var ii: PackedInt32Array = xi[idx[m]]
				var vv: PackedFloat64Array = xv[idx[m]]
				var z := 0.0
				for q in range(ii.size()):
					z += beta[ii[q]] * vv[q]
				zb[m] = z
			var a: float = alpha[gi]
			for _r in range(30):
				var s := 0.0
				var hh := 0.0
				for m in range(idx.size()):
					var p := 1.0 / (1.0 + exp(-(a + zb[m])))
					s += ws[idx[m]] - ks[idx[m]] * p
					hh += ks[idx[m]] * p * (1.0 - p)
				if hh <= 0.0:
					break
				var step := clampf(s / hh, -5.0, 5.0)
				a += step
				if absf(step) < 1e-10:
					break
			alpha[gi] = a
			var hs := 0.0
			var hx := {}
			for m in range(idx.size()):
				var j: int = idx[m]
				var p := 1.0 / (1.0 + exp(-(a + zb[m])))
				var res: float = ws[j] - ks[j] * p
				var hw: float = ks[j] * p * (1.0 - p)
				hs += hw
				var ii: PackedInt32Array = xi[j]
				var vv: PackedFloat64Array = xv[j]
				for q in range(ii.size()):
					var i: int = ii[q]
					g[i] += res * vv[q]
					hx[i] = hx.get(i, 0.0) + hw * vv[q]
					for q2 in range(ii.size()):
						h[i * n + ii[q2]] += hw * vv[q] * vv[q2]
			if hs > 0.0:
				for i in hx:
					for i2 in hx:
						h[i * n + i2] -= hx[i] * hx[i2] / hs
		var live: Array = []
		for i in range(n):
			if h[i * n + i] > 1e-6:
				live.append(i)
		var ma: Array = []
		var mb: Array = []
		for i in live:
			var r: Array = []
			for i2 in live:
				r.append(h[i * n + i2])
			ma.append(r)
			mb.append(g[i])
		var d := _solve(ma, mb)
		if d.is_empty():
			return {}
		var biggest := 0.0
		for q in range(live.size()):
			beta[live[q]] += d[q]
			biggest = maxf(biggest, absf(d[q]))
		if biggest > 50.0:
			return {}
		if biggest < 1e-8:
			break
	# levels: each stage's intercept and HP slope (over the second dir's rows only with own_level)
	var lv: Array = []
	for i in range(n):
		if names[i].ends_with(":a") or names[i].ends_with(":hp"):
			lv.append(i)
	var pos := {}
	for q in range(lv.size()):
		pos[lv[q]] = q
		beta[lv[q]] = 0.0
	var offs := PackedFloat64Array()
	offs.resize(rows.size())
	for j in range(rows.size()):
		var ii: PackedInt32Array = xi[j]
		var vv: PackedFloat64Array = xv[j]
		for q in range(ii.size()):
			if not pos.has(ii[q]):
				offs[j] += beta[ii[q]] * vv[q]
	for it in range(30):
		var m := lv.size()
		var g: Array = []
		var h: Array = []
		for q in range(m):
			g.append(0.0)
			var r: Array = []
			r.resize(m)
			r.fill(0.0)
			h.append(r)
		for j in range(rows.size()):
			if own_level and rows[j].get("lv", 0.0) == 0.0:
				continue
			var ii: PackedInt32Array = xi[j]
			var vv: PackedFloat64Array = xv[j]
			var z: float = offs[j]
			for q in range(ii.size()):
				if pos.has(ii[q]):
					z += beta[ii[q]] * vv[q]
			var p := 1.0 / (1.0 + exp(-z))
			var res: float = ws[j] - ks[j] * p
			var hw: float = ks[j] * p * (1.0 - p)
			for q in range(ii.size()):
				if pos.has(ii[q]):
					var a: int = pos[ii[q]]
					g[a] += res * vv[q]
					for q2 in range(ii.size()):
						if pos.has(ii[q2]):
							h[a][pos[ii[q2]]] += hw * vv[q] * vv[q2]
		var d := _solve(h, g)
		if d.is_empty():
			return {}
		var biggest := 0.0
		for q in range(m):
			beta[lv[q]] += d[q]
			biggest = maxf(biggest, absf(d[q]))
		if biggest < 1e-10:
			break
	return {"names": names, "w": beta, "index": index}


## P(batch won) of a row under a per-type fit.
func _type_p(fit: Dictionary, row: Dictionary) -> float:
	var x := _type_x(row)
	var z := 0.0
	for key in x:
		if fit["index"].has(key):
			z += fit["w"][fit["index"][key]] * x[key]
	return 1.0 / (1.0 + exp(-z))


## A per-type fit as ROUND_END_FIT entries "batch2" / "final_showdown" (the
## planner uses the first; the per-type final showdown is printed to compare).
func _type_fit_text(fit: Dictionary) -> String:
	var v := func(key: String) -> float:
		return fit["w"][fit["index"][key]] if fit["index"].has(key) else 0.0
	var side := func(pre: String) -> String:
		var t := '{"beer": %.4f, "cigarettes": [%.4f, %.4f], "handcuffs": %.4f, "handsaw": %.4f, "magnifying glass": %.4f' % [
			v.call(pre + "beer"), v.call(pre + "cigh"), v.call(pre + "cigr"), v.call(pre + "cuff"), v.call(pre + "saw"), v.call(pre + "mag")]
		# batch 2 has no "short" (_type_x): a handout item that will not fit adds nothing
		return t + ("}" if pre.begins_with("B2") else ', "short": %.4f}' % v.call(pre + "short"))
	var b2 := '    "batch2": {"a": %.4f, "hp": %.4f, "dealer_hp": [0.0, 0.0, 0.0, %.4f, %.4f],\n        "player": %s,\n        "dealer": %s},' % [
		v.call("B2:a"), v.call("B2:hp"), v.call("B2:hd3"), v.call("B2:hd4"), side.call("B2:p."), side.call("B2:d.")]
	var fs := '    "final_showdown": {"a": %.4f, "hp": %.4f, "wire": %.4f, "dealer_hp": [0.0, 0.0, 0.0, 0.0, %.4f, %.4f, %.4f],\n        "player": %s,\n        "dealer": %s,\n        "dealer_wire": %s},' % [
		v.call("FS:a"), v.call("FS:hp"), v.call("FS:wire"), v.call("FS:hd4"), v.call("FS:hd5"), v.call("FS:hd6"), side.call("FS:p."), side.call("FS:d."), side.call("FW:d.")]
	return b2 + "\n" + fs + "\n    (item values by type, ITEM_COPY_DECAY %.2f; the planner uses \"batch2\", its final showdown keeps v0.6.6's curve)" % Planner.ITEM_COPY_DECAY


func _calib_p(fit: Array, x: Array) -> float:
	var z := 0.0
	for i in range(x.size()):
		z += fit[i] * x[i]
	return 1.0 / (1.0 + exp(-z))


## Causal round end variants (cvar, see the usage): normal game, batches 2 and 3.
func _cvar_run(attempts: int, seed: int, k: int, groups: String) -> void:
	_cvar = true
	_calib_k = k
	_cvar_groups = groups.split(",")
	print("== cvar: normal game, %d attempts of batches 2 and 3, seed %d, %d paired continuations%s" % [attempts, seed, k,
		"" if groups == CVAR_GROUPS else ", variants " + groups])
	var t0 := Time.get_ticks_msec()
	for b in [1, 2]:
		for i in range(attempts):
			rng.seed = seed * 100003 + b * 1009 + i
			_calib_tag = [seed, i, b]
			_play_batch(b, "planner", {})
	print("  %d s" % ((Time.get_ticks_msec() - t0) / 1000))


## The variants of one round end (base copies at 1 HP and 2 / 3 HP below the
## natural HP; groups in _cvar_groups: "less" each with one item type less on
## either side, "more" each with one item more of every type that still fits
## (below its maximum, a free slot; not where that makes a certain win), "hd" the
## dealer 1 HP lower unless that is a certain win or his wire, 1 HP higher up to
## his maximum, also for the end as played), each played _calib_k times with the
## continuation seeds of calib (hash of the round end and k), so all of them see
## the same random numbers; per continuation its win, game seconds and rounds
## started.
func _cvar_point(b: int, batch: Dictionary, round_i: int, next_items: int, s: Dictionary) -> void:
	if Planner.certain_next_round_win(s):
		return
	# [name, state, with item variants]; "nat" is the round end as played (only
	# the dealer HP variants: they give the time a dealer HP costs at full HP).
	var bases: Array = []
	if s["hp_player"] > 1:
		var v1: Dictionary = GM.copy(s)
		v1["hp_player"] = 1
		if s["final_showdown"]:
			v1["wire_player"] = true
		bases.append(["hp1", v1, true])
	var mid: int = 3 if s["final_showdown"] else 2
	if s["hp_player"] > mid and not s["wire_player"]:
		var v2: Dictionary = GM.copy(s)
		v2["hp_player"] = mid
		bases.append(["hpmid", v2, true])
	if "hd" in _cvar_groups:
		bases.append(["nat", GM.copy(s), false])
	var ev = Planner.new()
	ev.next_round_items = next_items
	for bb in bases:
		var base: Dictionary = bb[1]
		var variants: Array = [["base", base]]
		for side in (["player", "dealer"] if bb[2] and "less" in _cvar_groups else []):
			var seen := {}
			for name in base["items_" + side]:
				if seen.has(name):
					continue
				seen[name] = true
				var v: Dictionary = GM.copy(base)
				v["items_" + side].erase(name)
				variants.append([("p-" if side == "player" else "d-") + name, v])
		for side in (["player", "dealer"] if bb[2] and "more" in _cvar_groups else []):
			for name in ITEM_MAX:
				var items: Array = base["items_" + side]
				if items.size() >= 8 or items.count(name) >= ITEM_MAX[name]:
					continue
				var v: Dictionary = GM.copy(base)
				v["items_" + side].append(name)
				if Planner.certain_next_round_win(v):
					continue
				variants.append([("p+" if side == "player" else "d+") + name, v])
		if "hd" in _cvar_groups:
			var lo: Dictionary = GM.copy(base)
			lo["hp_dealer"] -= 1
			if lo["hp_dealer"] >= (3 if s["final_showdown"] else 1) and not Planner.certain_next_round_win(lo):
				variants.append(["hd-1", lo])
			var hi: Dictionary = GM.copy(base)
			hi["hp_dealer"] += 1
			if hi["hp_dealer"] <= s["max_hp"]:
				variants.append(["hd+1", hi])
		var saved: int = rng.state
		_calib_depth += 1
		var results: Array = []
		for vv in variants:
			var st: Dictionary = vv[1]
			var bits := ""
			var secs: Array = []
			var nrs: Array = []
			for kk in range(_calib_k):
				rng.seed = hash([_calib_tag, round_i, kk])
				var r := _play_rounds(b, "planner", {}, batch, round_i + 1, st["hp_player"], st["hp_dealer"],
					st["items_player"].duplicate(), st["items_dealer"].duplicate(), st["wire_player"], st["wire_dealer"])
				bits += "1" if r["won"] else "0"
				secs.append(snappedf(r["seconds"], 0.1))
				nrs.append(r["nr"])
			results.append([bits, secs, nrs])
		_calib_depth -= 1
		rng.state = saved
		for j in range(variants.size()):
			var st: Dictionary = variants[j][1]
			var bits: String = results[j][0]
			# "v": a variant of the round end, not the round end as played (only the
			# base of "nat" is the natural one).
			var row := {"m": "normal", "v": not (bb[0] == "nat" and j == 0), "b": b, "r": round_i, "mx": batch["hp"], "hp": st["hp_player"], "hp_nat": s["hp_player"],
				"hd": st["hp_dealer"], "base": bb[0], "var": variants[j][0], "ip": st["items_player"].duplicate(), "id": st["items_dealer"].duplicate(),
				"wp": st["wire_player"], "wd": st["wire_dealer"], "nx": batch["rounds"][mini(round_i + 1, 4)], "is": ev.item_score(st),
				"w": bits.count("1"), "k": _calib_k, "bits": bits, "secs": results[j][1], "nrs": results[j][2], "tag": [_calib_tag, round_i]}
			print("CALIB " + JSON.stringify(row))


## Logistic regression on binomial data (wins of n at features x), Newton's
## method; empty if the system is singular (e.g. no batch lost at all).
func _fit_logistic(xs: Array, ws: Array, ns: Array) -> Array:
	var k: int = xs[0].size()
	var w: Array = []
	for i in range(k):
		w.append(0.0)
	for it in range(100):
		var g: Array = []
		var h: Array = []
		for i in range(k):
			g.append(0.0)
			var hr: Array = []
			for m in range(k):
				hr.append(0.0)
			h.append(hr)
		for j in range(xs.size()):
			var x: Array = xs[j]
			var z := 0.0
			for i in range(k):
				z += w[i] * x[i]
			var p := 1.0 / (1.0 + exp(-z))
			var r: float = ws[j] - ns[j] * p
			var hh: float = ns[j] * p * (1.0 - p)
			for i in range(k):
				g[i] += r * x[i]
				for m in range(k):
					h[i][m] += hh * x[i] * x[m]
		var d := _solve(h, g)
		if d.is_empty():
			return []
		var step := 0.0
		for i in range(k):
			w[i] += d[i]
			step = maxf(step, absf(d[i]))
		if step > 50.0:
			return []   # diverges: (almost) no batch lost
		if step < 1e-10:
			break
	return w


## Gaussian elimination with partial pivoting; empty if singular.
static func _solve(a: Array, b: Array) -> Array:
	var n := b.size()
	var m: Array = []
	for i in range(n):
		var row: Array = a[i].duplicate()
		row.append(b[i])
		m.append(row)
	for c in range(n):
		var piv := c
		for i in range(c + 1, n):
			if absf(m[i][c]) > absf(m[piv][c]):
				piv = i
		if absf(m[piv][c]) < 1e-9:
			return []
		var t: Array = m[c]
		m[c] = m[piv]
		m[piv] = t
		for i in range(n):
			if i != c:
				var f: float = m[i][c] / m[c][c]
				for j in range(c, n + 1):
					m[i][j] -= f * m[c][j]
	var x: Array = []
	for i in range(n):
		x.append(m[i][n] / m[i][i])
	return x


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
	var res := {"won": false, "damage": 0, "one_hp": 0, "lost": 0, "item_uses": 0, "seconds": 0.0, "rounds": [], "nr": 0}
	for n in range(MAX_ROUNDS):
		res["nr"] += 1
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
		if _calib and _calib_depth == 0:
			_calib_point(b, policy, overrides, batch, round_i, next_items, s)
		if _cvar and _calib_depth == 0:
			_cvar_point(b, batch, round_i, next_items, s)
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
