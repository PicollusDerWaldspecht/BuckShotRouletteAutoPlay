extends SceneTree
## Offline comparison of bot policies over whole batches of the normal game,
## played against the dealer model (no game needed). Run tools/simulate.ps1.
##
## Each batch attempt: HP from the batch table, rounds 0..4 (then round 4
## repeats), items handed out per round with the game's draw rule (uniform
## over item types below their maximum, 8 slots per side), shells shuffled.
## Every random point (shell order, item draws, coin flips, medicine) is
## sampled with a seeded RandomNumberGenerator; both policies see the same
## seeds. Usage: --script tests/simulate.gd -- <attempts per batch> <seed>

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


func _init() -> void:
	var root: String = get_script().resource_path.get_base_dir().get_base_dir()
	GM = load(root.path_join("shared/game_model.gd"))
	DM = load(root.path_join("shared/dealer_model.gd"))
	Planner = load(root.path_join("shared/planner.gd"))
	var args := OS.get_cmdline_user_args()
	var attempts := int(args[0]) if args.size() > 0 else 200
	var seed := int(args[1]) if args.size() > 1 else 1
	print("== simulate: %d attempts per batch, seed %d" % [attempts, seed])
	for policy in ["simple", "planner"]:
		var t0 := Time.get_ticks_msec()
		var line: String = "  %-8s" % policy
		var all_win := 1.0
		for b in range(BATCHES.size()):
			var wins := 0
			var hp_left := 0
			for i in range(attempts):
				rng.seed = seed * 100003 + b * 1009 + i
				var res := _play_batch(b, policy)
				if res["won"]:
					wins += 1
					hp_left += res["hp"]
			var rate := float(wins) / attempts
			all_win *= rate
			line += " | batch %d: %5.1f %% win, avg HP left %.2f" % [b + 1, rate * 100.0, float(hp_left) / maxi(wins, 1)]
		line += " | all 3 without dying: %5.1f %% | %d ms" % [all_win * 100.0, Time.get_ticks_msec() - t0]
		print(line)
	quit(0)


func _play_batch(b: int, policy: String) -> Dictionary:
	var batch: Dictionary = BATCHES[b]
	var hp_p: int = batch["hp"]
	var hp_d: int = batch["hp"]
	var items_p: Array = []
	var items_d: Array = []
	var wire_p := false
	var wire_d := false
	var round_i := 0
	for n in range(MAX_ROUNDS):
		var cfg: Array = batch["rounds"][mini(round_i, 4)]
		_hand_out(items_p, cfg[2], b == 0 or (round_i == 0 and batch["hp"] == 2))
		_hand_out(items_d, cfg[2], b == 0 or (round_i == 0 and batch["hp"] == 2))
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
		s = _play_round(s, policy, next_items)
		if s["result"] == "dealer_dead":
			return {"won": true, "hp": s["hp_player"]}
		if s["result"] == "player_dead":
			return {"won": false, "hp": 0}
		hp_p = s["hp_player"]
		hp_d = s["hp_dealer"]
		items_p = s["items_player"]
		items_d = s["items_dealer"]
		wire_p = s["wire_player"]
		wire_d = s["wire_dealer"]
		round_i += 1
	return {"won": false, "hp": 0}


func _play_round(s: Dictionary, policy: String, next_items: int) -> Dictionary:
	var planner = Planner.new()
	planner.next_round_items = next_items
	for step in range(200):
		if s["result"] != "":
			return s
		if s["turn"] == "dealer":
			s = _sample(DM.resolve(s))
			continue
		var action: Dictionary = _simple(s) if policy == "simple" else _planned(planner, s)
		s = _sample(GM.apply_player_action(s, action))
	return s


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


## ItemManager.GrabItem / GrabItems_Enemy: uniform over types below their maximum.
func _hand_out(items: Array, count: int, no_saw: bool) -> void:
	for i in range(count):
		if items.size() >= 8:
			return
		var pool: Array = []
		for name in ITEM_MAX:
			if items.count(name) < ITEM_MAX[name] and not (no_saw and name == "handsaw"):
				pool.append(name)
		items.append(pool[rng.randi_range(0, pool.size() - 1)])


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
