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

# Normal game rounds per batch (Notion page 1): [live, blank, items].
const BATCHES := [
	{"hp": 2, "rounds": [[1, 2, 0], [3, 2, 0], [3, 2, 0], [3, 3, 0], [5, 2, 0]]},
	{"hp": 4, "rounds": [[1, 1, 2], [2, 2, 2], [3, 2, 2], [3, 3, 2], [5, 2, 2]]},
	{"hp": 6, "rounds": [[1, 2, 4], [4, 4, 4], [3, 2, 4], [4, 2, 4], [5, 3, 4]]},
]
# Normal game item maxima (amount_main); other items never drop.
const ITEM_MAX := {"handsaw": 8, "magnifying glass": 8, "beer": 8, "cigarettes": 2, "handcuffs": 8}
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
	var attempts := int(args[1]) if args.size() > 1 else 200
	var seed := int(args[2]) if args.size() > 2 else 1
	if mode == "tune":
		_tune(attempts, seed, int(args[3]) if args.size() > 3 else 1)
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
		print("  %-8s | %s | %d ms" % [policy, _format(m), Time.get_ticks_msec() - t0])


func _format(m: Dictionary) -> String:
	var parts := PackedStringArray()
	for b in m["batches"]:
		var bm: Dictionary = m["per_batch"][b]
		parts.append("batch %d: %5.1f %% win, dmg %.2f, 1HP %.2f, lost %.2f" % [b + 1, bm["win"] * 100.0, bm["damage"], bm["one_hp"], bm["lost"]])
	return "%s | all without dying %5.1f %% | SCORE %.2f" % [" | ".join(parts), m["all_win"] * 100.0, m["score"]]


## Plays `attempts` attempts of every batch in `batches` with one policy and
## weight overrides; returns averaged metrics.
func _run(policy: String, overrides: Dictionary, batches: Array, attempts: int, seed: int) -> Dictionary:
	var per_batch := {}
	var all_win := 1.0
	var score := 0.0
	for b in batches:
		var sums := {"win": 0.0, "damage": 0.0, "one_hp": 0.0, "lost": 0.0}
		for i in range(attempts):
			rng.seed = seed * 100003 + b * 1009 + i
			var res := _play_batch(b, policy, overrides)
			sums["win"] += 1.0 if res["won"] else 0.0
			sums["damage"] += res["damage"]
			sums["one_hp"] += res["one_hp"]
			sums["lost"] += res["lost"]
		for k in sums:
			sums[k] /= attempts
		per_batch[b] = sums
		all_win *= sums["win"]
		score += 50.0 * (1.0 - sums["win"]) + sums["damage"] + 5.0 * sums["one_hp"] + 2.0 * sums["lost"]
	return {"per_batch": per_batch, "batches": batches, "all_win": all_win, "score": score}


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

func _play_batch(b: int, policy: String, overrides: Dictionary) -> Dictionary:
	var batch: Dictionary = BATCHES[b]
	var hp_p: int = batch["hp"]
	var hp_d: int = batch["hp"]
	var items_p: Array = []
	var items_d: Array = []
	var wire_p := false
	var wire_d := false
	var round_i := 0
	var res := {"won": false, "damage": 0, "one_hp": 0, "lost": 0}
	for n in range(MAX_ROUNDS):
		var cfg: Array = batch["rounds"][mini(round_i, 4)]
		var no_saw: bool = round_i == 0 and batch["hp"] == 2
		res["lost"] += _hand_out(items_p, cfg[2], no_saw)
		_hand_out(items_d, cfg[2], no_saw)
		var shells: Array = []
		for i in range(cfg[0]):
			shells.append("live")
		for i in range(cfg[1]):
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
			"sawed": false, "final_showdown": b == 2,
			"wire_player": wire_p, "wire_dealer": wire_d,
			"endless": false, "dealer_known": known, "turn": "player", "result": "",
		}
		var next_items: int = batch["rounds"][mini(round_i + 1, 4)][2]
		var played := _play_round(s, policy, next_items, overrides)
		s = played["state"]
		res["damage"] += played["damage"]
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
	for step in range(200):
		if s["result"] != "":
			break
		var before: int = s["hp_player"]
		if s["turn"] == "dealer":
			s = _sample(DM.resolve(s))
		else:
			var action: Dictionary = _simple(s) if policy == "simple" else _planned(planner, s)
			s = _sample(GM.apply_player_action(s, action))
		damage += maxi(0, before - s["hp_player"])
	return {"state": s, "damage": damage}


func _planned(planner, s: Dictionary) -> Dictionary:
	var discard: Dictionary = planner.discard_for_slots(s)
	if not discard.is_empty():
		return discard
	return planner.best_action(s)["action"]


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
		for name in ITEM_MAX:
			if items.count(name) < ITEM_MAX[name] and not (no_saw and name == "handsaw"):
				pool.append(name)
		items.append(pool[rng.randi_range(0, pool.size() - 1)])
	return 0


func _shuffle(a: Array) -> void:
	for i in range(a.size() - 1, 0, -1):
		var j := rng.randi_range(0, i)
		var t = a[i]
		a[i] = a[j]
		a[j] = t


func _sample(outcomes: Array) -> Dictionary:
	var r := rng.randf()
	var acc := 0.0
	for o in outcomes:
		acc += o["p"]
		if r <= acc:
			return o["state"]
	return outcomes[outcomes.size() - 1]["state"]
