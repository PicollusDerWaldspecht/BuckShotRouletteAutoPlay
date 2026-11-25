extends RefCounted
## Builds the explanation data of one decision from a trace recorder
## (trace_recorder.gd): the batch win chance and the game time at every node,
## the line each root move would play, cut to what matters, the comparison move,
## the differences between the played move and every other one, and the badges.
## tools/explain/viewer.js renders it; tests/run_tests.gd ("trace") checks it.
##
## Every value lies on the planner's scale: V = D + (WIN - D) * P - w * T, with
## P the chance to win the batch and T the game seconds to its end as the planner
## counts them. Exported is q = 1 - P (precise for tiny risks) and t = T.
##
## export_decision() returns
##   {"alts": [{"a": action, "v", "q", "t", "est": a budget cut below, "searched":
##     false for a played move the search skipped, "line": its action node,
##     "out": {"dealer_dead", "certain", "round_end", "dead", "estimate"}: how the
##     round ends, "main": the most likely path (node ids), "end": its leaf,
##     "curve_end": the most likely leaf scored by the curve (-1: none)}],
##    "played", "best", "cmp" (indexes into alts), "badges": ["safe_faster",
##    "near_equal", "estimated"], "diff": {"<alt index>": [difference code]},
##    "fallback": "" | "search" | "keep" | "discard", "n": {id: node},
##    "goal": {"d", "win", "w"}}
## nodes:
##   {"k": "act", "who": "bot", "a", "v", "q", "t", "out": [{"p", "ev": [event],
##     "paths": [{"p", "ev"}] (the dealer's ways into this outcome when there are
##     several), "c": child id, "same": index of an earlier outcome that goes on
##     the same way, else -1, "k": the recorded outcome's index} | {"p", "rare":
##     true, "v", "q", "t", "ks": [recorded outcome indexes]}]}
##   {"k": "dec", "v", "q", "t", "best": action node, "others": [{"a", "v", "q",
##     "t", "est"}], "cut": valued by shots only past the budget, "est"}
##   {"k": "end", "kind": "dealer_dead" | "dead" | "certain" | "round_end" |
##     "estimate", "v", "q", "t", "st": {"hp": [bot, dealer], "items": [[bot],
##     [dealer]], "wire": [bot, dealer]}, "terms": round_end_terms() (round_end
##     and estimate only)}
## difference codes (played move "a" against move "b"): {"c": "death", "a", "b"},
##   {"c": "dealer_dead", "a", "b"}, {"c": "certain", "a", "b"} (a certain win in
##   the next round), {"c": "end", "a": [hp, hp], "b": [hp, hp],
##   "ka", "kb", "pa", "pb"}, event codes {"c", "line": "a" | "b", ...event
##   fields} (dealer_heals, dealer_saw, dealer_cuffs, dealer_steals, bot_cuffs,
##   bot_saw, beer, inverter, coin, discard, medicine), {"c": "time", "dt"}.

const THETA_P := 0.05        # an outcome reached this often is shown
const THETA_V := 0.5         # ... or one that moves the value this much (points)
const NODE_CAP := 300        # nodes per decision; above, THETA_P doubles
const NEAR_EQUAL := 0.5      # points: "fast gleich gut"
const SAFE_POINTS := 0.1     # points from P: below, only the time decides
const DIFF_P := 0.01         # outcome probabilities that count as different
const TIME_DIFF := 3.0       # seconds that count as different

var Planner
var GM
var DM
var events

var _raw := false
var _theta_p := THETA_P
var _vpt := {}    # memo: "<kind><ctx>_<id>" -> [V, Q, T, dist, est]
var _ids := {}    # internal key -> exported id
var _n := {}      # exported id -> node
var _sigs := {}   # exported id -> signature of what follows


func _init(planner_script, gm, dm, ev) -> void:
	Planner = planner_script
	GM = gm
	DM = dm
	events = ev


## `played`: the move played in the game. It is looked for among the
## alternatives, then among the roots of the other searches, then in the "extra"
## actions of opts.extra_rec (default: rec). opts.raw: no rounding.
func export_decision(rec, result: Dictionary, played: Dictionary, opts: Dictionary = {}) -> Dictionary:
	_raw = opts.get("raw", false)
	_vpt = {}
	var extra_rec = opts.get("extra_rec", rec)
	var fb: String = result.get("fallback", "")
	var root_state: Dictionary = rec.searches[0]["state"]
	var pl = rec.get_planner()
	var d: float = pl.weights["death_don"] if root_state["endless"] else Planner.LOSS
	# Over the node cap, the moves outside the focus (played, best, shots) get
	# coarser first; only then the focus moves.
	var theta_focus := THETA_P
	var theta_rest := THETA_P
	var alts: Array = []
	while true:
		_ids = {}
		_n = {}
		_sigs = {}
		alts = _alts(rec, extra_rec, result, played, theta_focus, theta_rest)
		if _n.size() <= NODE_CAP:
			break
		if theta_rest < 1.0:
			theta_rest *= 2.0
		elif theta_focus < 1.0:
			theta_focus *= 2.0
		else:
			break
	var best := -1
	var played_i := -1
	for i in range(alts.size()):
		if best < 0 and alts[i]["a"] == result["action"]:
			best = i
		if played_i < 0 and alts[i]["a"] == played:
			played_i = i
	var out := {"alts": alts, "played": played_i, "best": best, "cmp": -1, "badges": [], "diff": {}, "fallback": fb, "n": _n,
		"goal": {"d": d, "win": Planner.WIN, "w": pl.weights["time"]}}
	if played_i < 0:
		return out
	out["cmp"] = _cmp(alts, played_i, best)
	for j in range(alts.size()):
		if j != played_i:
			out["diff"][str(j)] = _diff(alts[played_i], alts[j])
	out["badges"] = _badges(alts, played_i, out["cmp"], d)
	return out


## The alternatives in the planner's order, plus the played move when it is
## not one of them. The focus moves (played, best, every shot: the comparison
## move is one of them) are exported first with theta_focus, so their lines
## keep their detail; the others with theta_rest.
func _alts(rec, extra_rec, result: Dictionary, played: Dictionary, theta_focus: float, theta_rest: float) -> Array:
	var fb: String = result.get("fallback", "")
	var si: int = 1 if fb in ["keep", "discard"] else 0
	var jobs: Array = []
	for i in range(result["alternatives"].size()):
		var alt: Dictionary = result["alternatives"][i]
		if fb == "discard" and i == 0:
			jobs.append({"kind": "discard", "alt": alt, "action": alt["action"]})
			continue
		var c := _ctx(rec, si)
		var id := _root_id(c, alt["action"])
		if id >= 0:
			jobs.append({"kind": "root", "c": c, "id": id, "action": alt["action"], "searched": true})
	var found := false
	for job in jobs:
		found = found or job["action"] == played
	if not found:
		for s in range(rec.searches.size()):
			var c := _ctx(rec, s)
			var id := _root_id(c, played) if s != si else -1
			if id >= 0:
				jobs.append({"kind": "root", "c": c, "id": id, "action": played, "searched": true})
				found = true
				break
	if not found and extra_rec != null and not extra_rec.searches.is_empty():
		var c := _ctx(extra_rec, extra_rec.searches.size() - 1)
		for id in c["sr"]["extra"]:
			if c["sr"]["actions"][id]["action"] == played:
				jobs.append({"kind": "root", "c": c, "id": id, "action": played, "searched": false})
				break
	var entries: Array = []
	entries.resize(jobs.size())
	for focus_pass in [true, false]:
		_theta_p = theta_focus if focus_pass else theta_rest
		for j in range(jobs.size()):
			var job: Dictionary = jobs[j]
			var focus: bool = job["action"] == played or job["action"] == result["action"] or job["action"]["type"] == "shoot"
			if focus != focus_pass:
				continue
			entries[j] = _discard_alt(rec, job["alt"]) if job["kind"] == "discard" else _alt_entry(job["c"], job["id"], job["searched"])
	var alts: Array = []
	for e in entries:
		if e != null and not e.is_empty():
			alts.append(e)
	return alts


func _ctx(rec, si: int) -> Dictionary:
	return {"rec": rec, "pl": rec.get_planner(), "sr": rec.searches[si], "tag": "%d_%d" % [rec.get_instance_id(), si]}


func _root_id(c: Dictionary, action: Dictionary) -> int:
	for id in c["sr"]["roots"]:
		if c["sr"]["actions"][id]["action"] == action:
			return id
	return -1


func _alt_entry(c: Dictionary, act_id: int, searched: bool) -> Dictionary:
	var vpt := _act_vpt(c, act_id)
	var line := _export_act(c, act_id, 1.0)
	return _summary(c["sr"]["actions"][act_id]["action"], vpt, line, searched)


func _summary(action: Dictionary, vpt: Array, line: int, searched: bool) -> Dictionary:
	var main := _main_path(line)
	var dist := {}
	for k in vpt[3]:
		dist[k] = _rp(vpt[3][k])
	return {"a": action, "v": _rv(vpt[0]), "q": _rq(vpt[1]), "t": _rt(vpt[2]), "est": vpt[4], "searched": searched, "line": line,
		"out": dist, "main": main, "end": main[-1], "curve_end": _curve_end(line)}


## The composite move of a "discard" fallback: use up the magnifiers / phones
## that make the next handout fit, then play the discard search's best move.
func _discard_alt(rec, alt: Dictionary) -> Dictionary:
	if rec.searches.size() < 3:
		return {}
	var c := _ctx(rec, 2)
	var sr: Dictionary = c["sr"]
	var names: Array = rec.searches[0]["state"]["items_player"].duplicate()
	for name in sr["state"]["items_player"]:
		names.erase(name)
	var t_disc := 0.0
	var ev: Array = []
	for name in names:
		t_disc += Planner.ITEM_SECONDS.get(name, Planner.DEALER_ITEM_SECONDS)
		ev.append({"who": "bot", "kind": "item", "item": name})
	var best_act := -1
	for id in sr["roots"]:
		if sr["actions"][id]["action"] == sr["result"]["action"]:
			best_act = id
	if best_act < 0:
		return {}
	var bv := _act_vpt(c, best_act)
	# The discard search's root as a decision node.
	var dec_id := _new_id("root" + str(c["tag"]))
	var others: Array = []
	for id in sr["roots"]:
		if id != best_act:
			var av := _act_vpt(c, id)
			others.append({"a": sr["actions"][id]["action"], "v": _rv(av[0]), "q": _rq(av[1]), "t": _rt(av[2]), "est": av[4]})
	var best_line := _export_act(c, best_act, 1.0)
	_n[dec_id] = {"k": "dec", "v": _rv(bv[0]), "q": _rq(bv[1]), "t": _rt(bv[2]), "best": best_line, "others": others, "cut": false, "est": bv[4]}
	var vpt := [alt["value"], bv[1], bv[2] + t_disc, bv[3], bv[4]]
	var act_id := _new_id("discard" + str(c["tag"]))
	_n[act_id] = {"k": "act", "who": "bot", "a": alt["action"], "v": _rv(vpt[0]), "q": _rq(vpt[1]), "t": _rt(vpt[2]),
		"out": [{"p": 1.0, "ev": ev, "paths": [], "c": dec_id, "same": -1, "k": -1}]}
	return _summary(alt["action"], vpt, act_id, true)


# --- values ---------------------------------------------------------------------

func _dist1(kind: String) -> Dictionary:
	var dist := {"dealer_dead": 0.0, "certain": 0.0, "round_end": 0.0, "dead": 0.0, "estimate": 0.0}
	dist[kind] = 1.0
	return dist


func _leaf_kind(s: Dictionary) -> String:
	match s["result"]:
		"dealer_dead":
			return "dealer_dead"
		"player_dead":
			return "dead"
	return "certain" if Planner.certain_next_round_win(s) else "round_end"


func _leaf_vpt(c: Dictionary, s: Dictionary) -> Array:
	var pl = c["pl"]
	var w: float = pl.weights["time"]
	match _leaf_kind(s):
		"dealer_dead":
			return [Planner.WIN, 0.0, 0.0, _dist1("dealer_dead"), false]
		"dead":
			return [pl.weights["death_don"] if s["endless"] else Planner.LOSS, 1.0, 0.0, _dist1("dead"), false]
		"certain":
			return [Planner.WIN - w * Planner.NEXT_ROUND_WIN_SECONDS, 0.0, Planner.NEXT_ROUND_WIN_SECONDS, _dist1("certain"), false]
	return [pl.round_end_value(s), 1.0 - pl.batch_win_chance(s), Planner.rest_seconds(s), _dist1("round_end"), false]


## A running state valued as a round end (past the shots-only cap).
func _estimate_vpt(c: Dictionary, node: Dictionary) -> Array:
	var s: Dictionary = node["state"]
	return [node["value"], 1.0 - c["pl"].batch_win_chance(s), Planner.rest_seconds(s), _dist1("estimate"), true]


## The move the search keeps at a node: the highest total (the planner's max),
## ties as at the root (_tie_rank, then the search order).
func _best_action(c: Dictionary, node: Dictionary) -> int:
	var acts: Array = c["sr"]["actions"]
	var best := -1
	var bv := -INF
	for a in node["actions"]:
		var v: float = acts[a]["total"]
		if best < 0 or v > bv or (v == bv and Planner._tie_rank(node["state"], acts[a]["action"]) < Planner._tie_rank(node["state"], acts[best]["action"])):
			best = a
			bv = v
	return best


func _node_vpt(c: Dictionary, id: int) -> Array:
	var key := "n%s_%d" % [c["tag"], id]
	if _vpt.has(key):
		return _vpt[key]
	var node: Dictionary = c["sr"]["nodes"][id]
	var r: Array
	if node["shot"] and node["cut"]:
		r = _estimate_vpt(c, node)
	elif node["cut"]:
		r = _node_vpt(c, node["shot_ref"]).duplicate()
		r[4] = true
	else:
		r = _act_vpt(c, _best_action(c, node)).duplicate()
		for a in node["actions"]:
			if _act_vpt(c, a)[4]:
				r[4] = true
	_vpt[key] = r
	return r


func _act_vpt(c: Dictionary, id: int) -> Array:
	var key := "a%s_%d" % [c["tag"], id]
	if _vpt.has(key):
		return _vpt[key]
	var act: Dictionary = c["sr"]["actions"][id]
	var q := 0.0
	var t: float = Planner.action_seconds(act["action"])
	var dist := {"dealer_dead": 0.0, "certain": 0.0, "round_end": 0.0, "dead": 0.0, "estimate": 0.0}
	var est := false
	for o in act["outcomes"]:
		var cv := _child_vpt(c, o)
		q += o["p"] * cv[1]
		t += o["p"] * (cv[2] + Planner.dealer_seconds(o["r_log"]))
		for k in dist:
			dist[k] += o["p"] * cv[3][k]
		est = est or cv[4]
	var r := [act["total"], q, t, dist, est]
	_vpt[key] = r
	return r


func _child_vpt(c: Dictionary, o: Dictionary) -> Array:
	if o["child"] < 0:
		return _leaf_vpt(c, o["state"])
	return _node_vpt(c, o["child"])


# --- export ---------------------------------------------------------------------

func _new_id(key: String) -> int:
	var id := _ids.size()
	_ids[key] = id
	return id


func _export_act(c: Dictionary, act_id: int, reach: float) -> int:
	var key := "a%s_%d" % [c["tag"], act_id]
	if _ids.has(key):
		return _ids[key]
	var id := _new_id(key)
	var act: Dictionary = c["sr"]["actions"][act_id]
	var vpt := _act_vpt(c, act_id)
	var outcomes: Array = act["outcomes"]
	var vavg := 0.0
	var top := 0
	for j in range(outcomes.size()):
		vavg += outcomes[j]["p"] * outcomes[j]["v"]
		if outcomes[j]["p"] > outcomes[top]["p"]:
			top = j
	var outs: Array = []
	var sigs: Array = []
	var rare := {"p": 0.0, "v": 0.0, "q": 0.0, "t": 0.0}
	var rare_k: Array = []
	for j in range(outcomes.size()):
		var o: Dictionary = outcomes[j]
		var cv := _child_vpt(c, o)
		var keep: bool = j == top or reach * o["p"] >= _theta_p or reach * o["p"] * absf(o["v"] - vavg) >= THETA_V
		if not keep:
			rare["p"] += o["p"]
			rare["v"] += o["p"] * o["v"]
			rare["q"] += o["p"] * cv[1]
			rare["t"] += o["p"] * (cv[2] + Planner.dealer_seconds(o["r_log"]))
			rare_k.append(j)
			continue
		var rp: Dictionary = events.replay(act["state"], o["o_log"] + o["r_log"])
		var child: int = _export_child(c, o, reach * o["p"])
		var sig: String = _strip(rp["events"]) + "|" + _sig_of(child)
		# k: the recorded outcome (the explainer marks what really happened).
		outs.append({"p": _rp(o["p"]), "ev": rp["events"], "paths": _paths(act, o), "c": child, "same": sigs.find(sig), "k": j})
		sigs.append(sig)
	if rare["p"] > 0.0:
		outs.append({"p": _rp(rare["p"]), "rare": true, "v": _rv(rare["v"] / rare["p"]), "q": _rq(rare["q"] / rare["p"]), "t": _rt(rare["t"] / rare["p"]),
			"ks": rare_k})
	_n[id] = {"k": "act", "who": "bot", "a": act["action"], "v": _rv(vpt[0]), "q": _rq(vpt[1]), "t": _rt(vpt[2]), "out": outs}
	return id


func _export_child(c: Dictionary, o: Dictionary, reach: float) -> int:
	if o["child"] < 0:
		return _export_leaf(c, o["state"], _leaf_kind(o["state"]), _leaf_vpt(c, o["state"]))
	return _export_node(c, o["child"], reach)


func _export_node(c: Dictionary, node_id: int, reach: float) -> int:
	var node: Dictionary = c["sr"]["nodes"][node_id]
	var src: Dictionary = node
	if node["cut"] and not node["shot"]:
		src = c["sr"]["nodes"][node["shot_ref"]]
	if src["shot"] and src["cut"]:
		return _export_leaf(c, src["state"], "estimate", _node_vpt(c, node_id))
	var key := "n%s_%d" % [c["tag"], node_id]
	if _ids.has(key):
		return _ids[key]
	var id := _new_id(key)
	var vpt := _node_vpt(c, node_id)
	var best_act := _best_action(c, src)
	var others: Array = []
	for a in src["actions"]:
		if a != best_act:
			var av := _act_vpt(c, a)
			others.append({"a": c["sr"]["actions"][a]["action"], "v": _rv(av[0]), "q": _rq(av[1]), "t": _rt(av[2]), "est": av[4]})
	var best_line := _export_act(c, best_act, reach)
	_n[id] = {"k": "dec", "v": _rv(vpt[0]), "q": _rq(vpt[1]), "t": _rt(vpt[2]), "best": best_line, "others": others,
		"cut": node["cut"] and not node["shot"], "est": vpt[4]}
	return id


func _export_leaf(c: Dictionary, s: Dictionary, kind: String, vpt: Array) -> int:
	var key := "e%s_%s%s%s" % [c["tag"], kind, JSON.stringify(GM.comparable(s)), s["result"]]
	if _ids.has(key):
		return _ids[key]
	var id := _new_id(key)
	var nd := {"k": "end", "kind": kind, "v": _rv(vpt[0]), "q": _rq(vpt[1]), "t": _rt(vpt[2]),
		"st": {"hp": [s["hp_player"], s["hp_dealer"]], "items": [s["items_player"].duplicate(), s["items_dealer"].duplicate()],
			"wire": [s["wire_player"], s["wire_dealer"]]}}
	if kind in ["round_end", "estimate"]:
		nd["terms"] = _terms(c["pl"].round_end_terms(s))
	_n[id] = nd
	return id


func _terms(r: Dictionary) -> Dictionary:
	if _raw:
		return r
	var terms: Array = []
	for t in r["terms"]:
		terms.append([t[0], snappedf(t[1], 0.001)])
	return {"stage": r["stage"], "terms": terms, "z": snappedf(r["z"], 0.001), "rest": snappedf(r["rest"], 0.1)}


## The dealer's ways into one outcome, when more than one way leads there
## (DealerModel.resolve() keeps only the first one's log).
func _paths(act: Dictionary, o: Dictionary) -> Array:
	if o["r_log"].is_empty():
		return []
	var start := {}
	for po in GM.apply_player_action(act["state"], act["action"]):
		if po["log"] == o["o_log"]:
			start = po["state"]
	if start.is_empty() or start["turn"] != "dealer":
		return []
	var want := _merge_key(o["state"])
	var ways: Array = []
	var total := 0.0
	for path in events.dealer_paths(start):
		if _merge_key(path["state"]) == want:
			ways.append(path)
			total += path["p"]
	if ways.size() < 2:
		return []
	var out: Array = []
	for path in ways:
		out.append({"p": _rp(path["p"] / total), "ev": events.replay(start, path["log"])["events"]})
	return out


## DealerModel._merge()'s key of an outcome state.
func _merge_key(s: Dictionary) -> String:
	return JSON.stringify([GM.comparable(s), s["items_player"], s["turn"], s["result"], s["player_breaks_next"], s["dealer_breaks_next"], s["dealer_known"]])


## Events without what only tells the chance outcome apart (the phone's shell).
func _strip(evs: Array) -> String:
	var out: Array = []
	for e in evs:
		var e2: Dictionary = e.duplicate()
		e2.erase("index")
		out.append(e2)
	return JSON.stringify(out)


## What follows node `id`, for merging outcomes that go on the same way.
func _sig_of(id: int) -> String:
	if _sigs.has(id):
		return _sigs[id]
	if not _n.has(id):
		return "?%d" % id
	var nd: Dictionary = _n[id]
	var sig := ""
	match nd["k"]:
		"end":
			sig = "E%s%s" % [nd["kind"], JSON.stringify(nd["st"])]
		"dec":
			sig = "D" + _sig_of(nd["best"])
		"act":
			var parts: Array = []
			for o in nd["out"]:
				if o.get("rare", false):
					parts.append("R%.6f" % o["p"])
				else:
					parts.append("%.6f%s|%s" % [o["p"], _strip(o["ev"]), _sig_of(o["c"])])
			sig = "A%s[%s]" % [JSON.stringify(nd["a"]), ",".join(PackedStringArray(parts))]
	_sigs[id] = sig
	return sig


## The most likely path from an action node: node ids down to a leaf.
func _main_path(id: int) -> Array:
	var path: Array = [id]
	for i in range(64):
		var nd: Dictionary = _n[id]
		if nd["k"] == "end":
			break
		if nd["k"] == "dec":
			id = nd["best"]
		else:
			var top := -1
			for j in range(nd["out"].size()):
				var o: Dictionary = nd["out"][j]
				if not o.get("rare", false) and (top < 0 or o["p"] > nd["out"][top]["p"]):
					top = j
			id = nd["out"][top]["c"]
		path.append(id)
	return path


## The most likely leaf scored by the curve below an action node, or -1.
func _curve_end(id: int) -> int:
	var reach := {}
	_collect_leaves(id, 1.0, reach)
	var best := -1
	for leaf in reach:
		if _n[leaf]["kind"] in ["round_end", "estimate"] and (best < 0 or reach[leaf] > reach[best]):
			best = leaf
	return best


func _collect_leaves(id: int, p: float, reach: Dictionary) -> void:
	var nd: Dictionary = _n[id]
	match nd["k"]:
		"end":
			reach[id] = reach.get(id, 0.0) + p
		"dec":
			_collect_leaves(nd["best"], p, reach)
		"act":
			for o in nd["out"]:
				if not o.get("rare", false):
					_collect_leaves(o["c"], p * o["p"], reach)


# --- comparison, differences, badges ---------------------------------------------

## The comparison move: today's choice when the played move differs; else the
## best other shot whose round ends differently, else the best other move that
## does, else the runner-up.
func _cmp(alts: Array, played: int, best: int) -> int:
	if best >= 0 and best != played:
		return best
	var order: Array = []
	for j in range(alts.size()):
		if j != played:
			order.append(j)
	order.sort_custom(func(x, y): return alts[x]["v"] > alts[y]["v"])
	if order.is_empty():
		return -1
	for shots_only in [true, false]:
		for j in order:
			if shots_only and alts[j]["a"]["type"] != "shoot":
				continue
			if _ends_differently(alts[played], alts[j]):
				return j
	return order[0]


func _ends_differently(a: Dictionary, b: Dictionary) -> bool:
	if absf(a["out"]["dead"] - b["out"]["dead"]) >= DIFF_P or absf(a["out"]["dealer_dead"] - b["out"]["dealer_dead"]) >= DIFF_P:
		return true
	var ea: Dictionary = _n[a["end"]]
	var eb: Dictionary = _n[b["end"]]
	return ea["kind"] != eb["kind"] or ea["st"]["hp"] != eb["st"]["hp"]


func _diff(a: Dictionary, b: Dictionary) -> Array:
	var out: Array = []
	if a["out"]["dead"] > 0.0 or b["out"]["dead"] > 0.0:
		out.append({"c": "death", "a": a["out"]["dead"], "b": b["out"]["dead"]})
	if absf(a["out"]["dealer_dead"] - b["out"]["dealer_dead"]) >= DIFF_P:
		out.append({"c": "dealer_dead", "a": a["out"]["dealer_dead"], "b": b["out"]["dealer_dead"]})
	if absf(a["out"]["certain"] - b["out"]["certain"]) >= DIFF_P:
		out.append({"c": "certain", "a": a["out"]["certain"], "b": b["out"]["certain"]})
	var ea: Dictionary = _n[a["end"]]
	var eb: Dictionary = _n[b["end"]]
	# Two lines that both end the batch (dealer dead / bot dead) differ in
	# nothing that matters, whatever the HP.
	var both_over: bool = ea["kind"] == eb["kind"] and ea["kind"] in ["dealer_dead", "dead"]
	if not both_over and (ea["kind"] != eb["kind"] or ea["st"]["hp"] != eb["st"]["hp"]):
		out.append({"c": "end", "a": ea["st"]["hp"], "b": eb["st"]["hp"], "ka": ea["kind"], "kb": eb["kind"],
			"pa": _rp(_end_p(a)), "pb": _rp(_end_p(b))})
	var ca := _codes(a["main"])
	var cb := _codes(b["main"])
	for pair in [[ca, cb, "a"], [cb, ca, "b"]]:
		var other: Array = pair[1].duplicate()
		for code in pair[0]:
			var k: int = _code_index(other, code)
			if k >= 0:
				other.remove_at(k)
			else:
				var e: Dictionary = code.duplicate()
				e["line"] = pair[2]
				out.append(e)
	if absf(a["t"] - b["t"]) >= TIME_DIFF:
		out.append({"c": "time", "dt": _rt(a["t"] - b["t"])})
	return out


func _code_index(codes: Array, code: Dictionary) -> int:
	for k in range(codes.size()):
		if codes[k]["c"] == code["c"] and codes[k].get("who", "") == code.get("who", "") and codes[k].get("item", "") == code.get("item", ""):
			return k
	return -1


## How likely a move's line ends like its most likely path (same kind of end,
## same HP), over every shown way there (two phone outcomes that go on the same
## way both count).
func _end_p(alt: Dictionary) -> float:
	var reach := {}
	_collect_leaves(alt["line"], 1.0, reach)
	var e: Dictionary = _n[alt["end"]]
	var p := 0.0
	for leaf in reach:
		if _n[leaf]["kind"] == e["kind"] and _n[leaf]["st"]["hp"] == e["st"]["hp"]:
			p += reach[leaf]
	return p


## Difference codes of the events along a path.
func _codes(main: Array) -> Array:
	var codes: Array = []
	for i in range(main.size() - 1):
		var nd: Dictionary = _n[main[i]]
		if nd["k"] != "act":
			continue
		for o in nd["out"]:
			if o.get("rare", false) or o["c"] != main[i + 1]:
				continue
			for e in o["ev"]:
				var code := _code(e)
				if not code.is_empty():
					codes.append(code)
			break
	return codes


func _code(e: Dictionary) -> Dictionary:
	var who: String = e.get("who", "")
	match e["kind"]:
		"coin":
			return {"c": "coin", "who": who, "what": e["what"], "result": e["result"]}
		"item", "steal":
			var item: String = e["item"]
			var base := {"who": who, "item": item}
			for k in ["hp", "delta", "shell", "flip"]:
				if e.has(k):
					base[k] = e[k]
			if who == "dealer" and e["kind"] == "steal":
				base["c"] = "dealer_steals"
				return base
			match item:
				GM.ITEM_CIGARETTES:
					if who == "dealer":
						base["c"] = "dealer_heals"
				GM.ITEM_MEDICINE:
					base["c"] = "dealer_heals" if who == "dealer" and e.get("delta", 0) > 0 else "medicine"
				GM.ITEM_HANDSAW:
					base["c"] = "dealer_saw" if who == "dealer" else "bot_saw"
				GM.ITEM_HANDCUFFS:
					base["c"] = "dealer_cuffs" if who == "dealer" else "bot_cuffs"
				GM.ITEM_BEER:
					base["c"] = "beer"
				GM.ITEM_INVERTER:
					base["c"] = "inverter"
				GM.ITEM_MAGNIFIER, GM.ITEM_PHONE:
					# The bot's own one is only used up; one taken from the dealer
					# with adrenaline is gone from his side.
					if who == "bot":
						base["c"] = "bot_steals" if e["kind"] == "steal" else "discard"
			return base if base.has("c") else {}
	return {}


## near_equal compares with the comparison move, not the runner-up: that is
## often the same plan with a no-op first (a magnifier, a cigarette at full HP).
## safe_faster: both moves lose practically never (their risk is worth less
## than SAFE_POINTS), and this one is a second or more faster.
func _badges(alts: Array, played: int, cmp: int, d: float) -> Array:
	var out: Array = []
	var a: Dictionary = alts[played]
	if cmp >= 0:
		var b: Dictionary = alts[cmp]
		if absf(a["v"] - b["v"]) < NEAR_EQUAL:
			out.append("near_equal")
		if maxf(a["q"], b["q"]) * (Planner.WIN - d) < SAFE_POINTS and a["t"] <= b["t"] - 1.0:
			out.append("safe_faster")
	if a["est"]:
		out.append("estimated")
	return out


# --- rounding ---------------------------------------------------------------------

func _rv(x: float) -> float:
	return x if _raw else snappedf(x, 0.01)


func _rt(x: float) -> float:
	return x if _raw else snappedf(x, 0.1)


func _rp(x: float) -> float:
	return x if _raw else snappedf(x, 0.000001)


## q = 1 - P, never below 0; rounded to 3 significant digits.
func _rq(x: float) -> float:
	x = maxf(0.0, x)
	if _raw or x == 0.0:
		return x
	return snappedf(x, pow(10.0, floor(log(x) / log(10.0)) - 2.0))
