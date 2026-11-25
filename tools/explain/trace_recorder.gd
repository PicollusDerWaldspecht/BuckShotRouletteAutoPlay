extends RefCounted
## Records what the planner's search does, through the trace hooks of
## shared/planner.gd (set `planner.trace = Recorder.new(planner)`): every search,
## every action with its outcomes and every state node with its value and
## whether the node budget cut it. tools/explain builds the explanation of a
## decision from it. The hooks only observe; the search runs the same.
##
## searches: one record per _search() call (best_action() runs one, or two or
## three with its fallback searches):
##   {"core": bool, "state": root state, "roots": [action ids in search order],
##    "extra": [action ids evaluated after the search], "result": what _search
##    returned, "nodes": [node], "actions": [action], "by_key": {[shot, key]: id}}
## node:   {"id", "shot": bool (shots-only value of _shot_value), "key": the
##          planner's state_key, "state", "actions": [action ids], "value",
##          "cut": bool (normal node: past the budget, valued by its shots-only
##          node; shots-only node: past its cap, valued as a round end),
##          "shot_ref": id of the shots-only node of a cut normal node, else -1}
## action: {"id", "action", "state": the state it is taken in, "shots_only",
##          "root", "outcomes": [{"p", "o_log", "r_log", "state", "v", "child"}],
##          "total"}; v is the outcome's value after the dealer's time, child
##          the outcome's node (-1: the round or batch is over).

var searches: Array = []
var _planner: WeakRef   # weak: the planner holds the recorder as its trace
var _stack: Array = []  # open frames {"t": "search" | "action" | "node", "id"}


func _init(planner) -> void:
	_planner = weakref(planner)


## The planner this recorder traces (null once it is freed).
func get_planner():
	return _planner.get_ref()


func search_begin(state: Dictionary, core: bool) -> void:
	searches.append({"core": core, "state": state, "roots": [], "extra": [], "result": {}, "nodes": [], "actions": [], "by_key": {}})
	_stack.append({"t": "search", "id": searches.size() - 1})


func search_end(result: Dictionary) -> void:
	searches[-1]["result"] = result
	_stack.pop_back()


## An action outside any open search (the explainer valuing a move the search
## skipped, after the search) goes to the last search's "extra".
func action_begin(state: Dictionary, action: Dictionary, shots_only: bool, root: bool) -> void:
	var sr: Dictionary = searches[-1]
	var id: int = sr["actions"].size()
	sr["actions"].append({"id": id, "action": action, "state": state, "shots_only": shots_only, "root": root, "outcomes": [], "total": 0.0})
	if _stack.is_empty():
		sr["extra"].append(id)
	elif _stack[-1]["t"] == "search":
		sr["roots"].append(id)
	elif _stack[-1]["t"] == "node":
		sr["nodes"][_stack[-1]["id"]]["actions"].append(id)
	_stack.append({"t": "action", "id": id})


## The child is found by its key, so a cached state links to its first visit.
func outcome(o: Dictionary, r: Dictionary, v: float) -> void:
	var sr: Dictionary = searches[-1]
	var act: Dictionary = sr["actions"][_stack[-1]["id"]]
	var st: Dictionary = r["state"]
	var child := -1
	if st["result"] == "":
		var key = _planner.get_ref().state_key(st)
		child = sr["by_key"].get([act["shots_only"], key], -1)
	act["outcomes"].append({"p": o["p"] * r["p"], "o_log": o["log"], "r_log": r["log"], "state": st, "v": v, "child": child})


func action_end(total: float) -> void:
	searches[-1]["actions"][_stack[-1]["id"]]["total"] = total
	_stack.pop_back()


func node_begin(s: Dictionary, key: Array, shot: bool) -> void:
	var sr: Dictionary = searches[-1]
	var id: int = sr["nodes"].size()
	sr["nodes"].append({"id": id, "shot": shot, "key": key, "state": s, "actions": [], "value": null, "cut": false, "shot_ref": -1})
	sr["by_key"][[shot, key]] = id
	_stack.append({"t": "node", "id": id})


func node_end(value: float, cut: bool) -> void:
	var sr: Dictionary = searches[-1]
	var node: Dictionary = sr["nodes"][_stack[-1]["id"]]
	node["value"] = value
	node["cut"] = cut
	if cut and not node["shot"]:
		node["shot_ref"] = sr["by_key"].get([true, node["key"]], -1)
	_stack.pop_back()
