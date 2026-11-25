extends RefCounted
## Explains the planner decisions of a bot log (user://autoplay/
## autoplay_actions_*.jsonl, or a recording in testdata/playtests): every
## decision is searched again with the trace recorder, checked against what the
## log says and exported for the page (tree_export.gd), together with what
## really happened next. tools/explain/explain.gd runs it from the command line;
## tests/run_tests.gd ("trace") tests it.

var GM
var DM
var Planner
var Recorder
var Events
var _root := ""
var _export
var _version := ""


func _init(root: String) -> void:
	_root = root
	GM = load(root.path_join("shared/game_model.gd"))
	DM = load(root.path_join("shared/dealer_model.gd"))
	Planner = load(root.path_join("shared/planner.gd"))
	Recorder = load(root.path_join("tools/explain/trace_recorder.gd"))
	Events = load(root.path_join("tools/explain/events.gd"))
	_export = load(root.path_join("tools/explain/tree_export.gd")).new(Planner, GM, DM, Events.new(GM, DM))
	var m = JSON.parse_string(FileAccess.get_file_as_string(root.path_join("mods/BuckshotAutoPlay-AutoPlay/manifest.json")))
	if typeof(m) == TYPE_DICTIONARY and m.has("version_number"):
		_version = "v" + str(m["version_number"])


## The action of a logged move text ("shoot dealer", "use handsaw", "steal
## beer", as autoplay_policy.gd writes them); {} for anything else.
static func action_from_text(text: String) -> Dictionary:
	if text == "shoot self" or text == "shoot dealer":
		return {"type": "shoot", "target": text.substr(6)}
	if text.begins_with("use ") and text.length() > 4:
		return {"type": "item", "name": text.substr(4)}
	if text.begins_with("steal ") and text.length() > 6:
		return {"type": "steal", "name": text.substr(6)}
	return {}


static func action_text(a: Dictionary) -> String:
	match a.get("type", ""):
		"shoot":
			return "shoot " + a["target"]
		"item":
			return "use " + a["name"]
		"steal":
			return "steal " + a["name"]
	return str(a)


## The bot version a recording names ("..._autoplay-v0.6.3_..." -> "v0.6.3").
static func version_from_name(file_name: String) -> String:
	var re := RegEx.new()
	re.compile("autoplay-(v\\d+(?:\\.\\d+)*)")
	var m := re.search(file_name)
	return m.get_string(1) if m != null else ""


## One decision (a player_turn line with state and details) in the format of
## tree_export.gd, plus where it stands in the game, the table, the logged
## choice, the match against it and what happened next (next_entry: the next
## player_turn line, {} if none). ctx: {"i": index, "cycle": DoN cycle, "next":
## what came before next_entry (see explain_finish)}.
func explain_entry(entry: Dictionary, next_entry: Dictionary, ctx: Dictionary) -> Dictionary:
	var core := explain_core(entry, ctx)
	explain_finish(core, next_entry, ctx.get("next", {}))
	return core["d"]


## What happened after a decision, once the next player_turn line is known
## (live mode: one decision later). between: {"cycle": the DoN cycle of
## next_entry, "left": a scene change came in between (death, heaven, menu),
## "ending": the ending came in between}. Sets d.realized and d.luck.
func explain_finish(core: Dictionary, next_entry: Dictionary, between: Dictionary = {}) -> void:
	var rz: Array = _realized(core["rec"], core["extra_rec"], core["played"], core["d"], core["snap"], next_entry, between)
	core["d"]["realized"] = rz[0]
	core["d"]["luck"] = rz[1]


## Notes what a log line between two player_turn lines tells (for
## explain_finish): a scene change, the ending.
static func note_between(between: Dictionary, phase: String) -> void:
	if phase == "scene" or phase == "heaven":
		between["left"] = true
	elif phase.begins_with("ending_"):
		between["ending"] = true


## explain_entry() without what happened next: {"d": the decision (realized
## null), and what explain_finish() needs}.
func explain_core(entry: Dictionary, ctx: Dictionary) -> Dictionary:
	var snap: Dictionary = entry["state"]
	var state: Dictionary = GM.from_snapshot(snap)
	var next := int(snap.get("next_round_items", 0))
	var pl = Planner.new()
	pl.next_round_items = next
	var rec = Recorder.new(pl)
	pl.trace = rec
	var t0 := Time.get_ticks_msec()
	var result: Dictionary = pl.best_action(state)
	var ms := Time.get_ticks_msec() - t0
	pl.trace = null
	var det: Dictionary = entry.get("details", {})
	var logged: Array = det.get("alternatives", [])
	var logged_text: String = str(logged[0]["action"]) if not logged.is_empty() else ""
	var played := action_from_text(logged_text)
	if played.is_empty():
		played = result["action"]
	# A played move the search skips (an older bot's magnifier, say): valued on
	# a fresh planner after its own search, as a root move would be.
	var extra_rec = rec
	var p2 = null
	if _root_record(rec, played).is_empty():
		p2 = Planner.new()
		p2.next_round_items = next
		extra_rec = Recorder.new(p2)
		p2.trace = extra_rec
		p2._search(state, false)
		var rs: Dictionary = GM.copy(state)
		rs["seq_start"] = true
		p2._limit = p2.nodes + p2.max_nodes
		p2._action_value(rs, played, false, true)
		p2.trace = null
	var d: Dictionary = _export.export_decision(rec, result, played, {"extra_rec": extra_rec})
	var same: bool = action_text(result["action"]) == logged_text
	var lv := float(det.get("value", 0.0))
	var exact: bool = same and absf(snappedf(result["value"], 0.1) - lv) < 0.051 and int(det.get("nodes", -1)) == int(result["nodes"]) \
		and bool(det.get("approximate", false)) == bool(result["approximate"])
	d["match"] = "exact" if exact else ("action" if same else "diff")
	if d["match"] == "diff":
		d["badges"].append("mismatch")
	var batch := int(snap.get("batch", 0))
	d["i"] = ctx.get("i", 0)
	d["t"] = int(entry.get("t_ms", 0))
	d["b"] = batch
	d["r"] = int(snap.get("round", 0))
	d["cycle"] = ctx.get("cycle", 1)
	d["don"] = state["endless"]
	d["stage"] = "don" if state["endless"] else ["b1", "b2", "fs"][clampi(batch, 0, 2)]
	d["table"] = {"shells": state["shells"].duplicate(), "hp": [state["hp_player"], state["hp_dealer"], state["max_hp"]],
		"items": [state["items_player"].duplicate(), state["items_dealer"].duplicate()], "cuffs": [state["player_cuffed"], state["dealer_cuffed"]],
		"sawed": state["sawed"], "wire": [state["wire_player"], state["wire_dealer"]], "known": state["dealer_known"].duplicate(), "next": next}
	d["logged"] = {"a": logged_text, "v": lv, "n": int(det.get("nodes", -1)), "x": bool(det.get("approximate", false))}
	d["ms"] = ms
	d["nodes"] = result["nodes"]
	d["approx"] = result["approximate"]
	d["realized"] = null
	d["luck"] = ""
	return {"d": d, "rec": rec, "extra_rec": extra_rec, "result": result, "played": played, "snap": snap}


## The action record of a root move in any search of `rec`: {"sr", "act"}.
func _root_record(rec, action: Dictionary) -> Dictionary:
	for sr in rec.searches:
		for id in sr["roots"]:
			if sr["actions"][id]["action"] == action:
				return {"sr": sr, "act": sr["actions"][id]}
	return {}


## What happened after the played move: [{"o": exported outcome index (-1: not
## known), "kind": "same_round" | "round_over" | "dealer_dead" | "player_dead"}
## or null, luck "good" | "bad" | ""]. The next decision tells it, with what
## came in between (see explain_finish). The player begins every round
## (ShellLoader.LoadShells), so nothing else happens before it:
##   the ending, a later batch or DoN cycle: the dealer died;
##   a scene change without the ending: the bot died (the game restarts the
##     batch, heaven the final showdown; DoN starts a new run);
##   the same round: the outcome reaches the next decision's state (as in the
##     replay test);
##   a later round of the batch: the round ran out of shells with the HP the
##     next one starts with, and every item still there (new ones come on top).
## Several fitting outcomes that the page shows apart: o = -1, and luck only
## when they leave the bot the same chance. Nothing fits: nothing is claimed.
func _realized(rec, extra_rec, played: Dictionary, d: Dictionary, snap: Dictionary, next_entry: Dictionary, between: Dictionary) -> Array:
	if next_entry.is_empty() or not next_entry.has("state") or d["played"] < 0:
		return [null, ""]
	var found := _root_record(rec, played)
	if found.is_empty() and extra_rec != null and not extra_rec.searches.is_empty():
		var sr: Dictionary = extra_rec.searches[-1]
		for id in sr["extra"]:
			if sr["actions"][id]["action"] == played:
				found = {"sr": sr, "act": sr["actions"][id]}
	if found.is_empty():
		return [null, ""]
	var outcomes: Array = found["act"]["outcomes"]
	var ns: Dictionary = next_entry["state"]
	var cycle := int(d["cycle"])
	var next_cycle := int(between.get("cycle", cycle))
	var sb := int(snap.get("batch", -1))
	var nb := int(ns.get("batch", -1))
	var kind := ""
	if between.get("ending", false) or next_cycle > cycle or (next_cycle == cycle and nb > sb):
		kind = "dealer_dead"
	elif between.get("left", false):
		kind = "player_dead"
	elif next_cycle == cycle and nb == sb:
		var sr := int(snap.get("round", -1))
		var nr := int(ns.get("round", -1))
		if nr == sr:
			kind = "same_round"
		elif nr > sr:
			kind = "round_over"
	if kind == "":
		return [null, ""]
	var want: Dictionary = GM.from_snapshot(ns)
	var fits: Array = []
	for j in range(outcomes.size()):
		var s: Dictionary = outcomes[j]["state"]
		var ok := false
		match kind:
			"same_round":
				ok = s["result"] == "" and s["turn"] == "player" and GM.comparable(s) == GM.comparable(want)
			"round_over":
				ok = s["result"] == "round_over" and s["hp_player"] == want["hp_player"] and s["hp_dealer"] == want["hp_dealer"] \
					and _kept(s["items_player"], want["items_player"]) and _kept(s["items_dealer"], want["items_dealer"])
			_:
				ok = s["result"] == kind
		if ok:
			fits.append(j)
	# Outcomes alike but for what the dealer's phone showed him: his knowledge
	# in the next decision (when the log has it) tells them apart.
	if kind == "same_round" and fits.size() > 1:
		var known: Array = []
		for j in fits:
			if outcomes[j]["state"]["dealer_known"] == want["dealer_known"]:
				known.append(j)
		if not known.is_empty():
			fits = known
	if fits.is_empty():
		# The round went on, but not as the model has it: nothing to mark.
		return [{"o": -1, "kind": kind} if kind == "same_round" else null, ""]
	var alt: Dictionary = d["alts"][d["played"]]
	var out: Array = d["n"][alt["line"]]["out"]
	var marked: Array = []
	for i in range(out.size()):
		for j in fits:
			if (out[i].get("k", -2) == j or j in out[i].get("ks", [])) and not i in marked:
				marked.append(i)
	var qs: Array = []
	for i in marked:
		qs.append(out[i]["q"] if out[i].get("rare", false) else d["n"][out[i]["c"]]["q"])
	var luck := ""
	if not qs.is_empty() and qs.max() - qs.min() < 1e-9:
		var gain: float = alt["q"] - qs[0]
		luck = "good" if gain >= 0.01 else ("bad" if gain <= -0.01 else "")
	return [{"o": marked[0] if marked.size() == 1 else -1, "kind": kind}, luck]


## Every item of `held` is still in `now` (a new round adds items, takes none).
static func _kept(held: Array, now: Array) -> bool:
	var rest: Array = now.duplicate()
	for it in held:
		var i := rest.find(it)
		if i < 0:
			return false
		rest.remove_at(i)
	return true


## Every decision of a log: {"game": {"meta": {"file", "played_by",
## "explained_by", "mode"}, "decisions": [...]}, "report": {"n", "exact",
## "action", "diff", "skipped", "first_diff"}}.
func explain_log(path: String) -> Dictionary:
	var turns: Array = []   # [line, cycle, what came in between since the turn before]
	var cycle := 1
	var between := {"left": false, "ending": false}
	var f := FileAccess.open(path, FileAccess.READ)
	while f != null and not f.eof_reached():
		var line := f.get_line().strip_edges()
		if line == "":
			continue
		var e = JSON.parse_string(line)
		if typeof(e) != TYPE_DICTIONARY:
			continue
		var phase: String = str(e.get("phase", ""))
		if phase == "double_or_nothing":
			cycle += 1
		elif phase == "player_turn" and e.has("state"):
			turns.append([e, cycle, between])
			between = {"left": false, "ending": false}
		else:
			note_between(between, phase)
	var decisions: Array = []
	var report := {"n": 0, "exact": 0, "action": 0, "diff": 0, "skipped": 0, "first_diff": ""}
	var mode := "normal"
	for j in range(turns.size()):
		var e: Dictionary = turns[j][0]
		if not e.has("details"):
			report["skipped"] += 1
			continue
		var nxt: Dictionary = turns[j + 1][0] if j + 1 < turns.size() else {}
		var then: Dictionary = {}
		if j + 1 < turns.size():
			then = turns[j + 1][2].duplicate()
			then["cycle"] = turns[j + 1][1]
		var dd := explain_entry(e, nxt, {"i": decisions.size(), "cycle": turns[j][1], "next": then})
		decisions.append(dd)
		report["n"] += 1
		report[dd["match"]] += 1
		if dd["don"]:
			mode = "don"
		if dd["match"] != "exact" and report["first_diff"] == "":
			var b: Dictionary = dd["alts"][dd["best"]]
			report["first_diff"] = "t=%d log %s %.1f n%d, now %s %.2f n%d" % [dd["t"], dd["logged"]["a"], dd["logged"]["v"], dd["logged"]["n"],
				action_text(b["a"]), b["v"], dd["nodes"]]
	var meta := {"file": path.get_file(), "played_by": version_from_name(path.get_file()), "explained_by": _version, "mode": mode}
	return {"game": {"meta": meta, "decisions": decisions}, "report": report}


static func report_line(file_name: String, report: Dictionary) -> String:
	var s := "EXPLAIN %s: %d decisions, %d exact, %d same move, %d different" % [file_name, report["n"], report["exact"], report["action"], report["diff"]]
	if report["skipped"] > 0:
		s += ", %d without planner details" % report["skipped"]
	if report["first_diff"] != "":
		s += ", first: " + report["first_diff"]
	return s


## The page with one game's data in it (opens with a double click).
func write_html(game: Dictionary, out_path: String) -> void:
	var html := page(false).replace("/*DATA*/", "EXPLAIN.load(%s);" % JSON.stringify(game).replace("</", "<\\/"))
	DirAccess.make_dir_recursive_absolute(out_path.get_base_dir())
	var f := FileAccess.open(out_path, FileAccess.WRITE)
	f.store_string(html)
	f.close()


## viewer.html with viewer.css and viewer.js in place; live: follows the live
## data files next to it instead of holding the data.
func page(live: bool) -> String:
	var dir := _root.path_join("tools/explain")
	var html := FileAccess.get_file_as_string(dir.path_join("viewer.html"))
	html = html.replace("/*LIVE*/", "window.EXPLAIN_LIVE = %s;" % ("true" if live else "false"))
	html = html.replace("/*CSS*/", FileAccess.get_file_as_string(dir.path_join("viewer.css")))
	return html.replace("/*JS*/", FileAccess.get_file_as_string(dir.path_join("viewer.js")))


## The whole lines of a buffer read from a growing file, and the rest after
## the last newline (a line the game is still writing).
static func complete_lines(buffer: String) -> Array:
	var parts := buffer.split("\n")
	var lines: Array = []
	for i in range(parts.size() - 1):
		lines.append(parts[i].trim_suffix("\r"))
	return [lines, parts[parts.size() - 1]]


## The newest bot action log that is not empty: files [{"name", "size"}].
static func newest_log(files: Array) -> String:
	var best := ""
	for f in files:
		var name: String = f["name"]
		if name.begins_with("autoplay_actions_") and name.ends_with(".jsonl") and int(f["size"]) > 0 and name > best:
			best = name
	return best


# --- live mode ------------------------------------------------------------------
# <out>/live/index.html: the page with EXPLAIN_LIVE on and no data.
# <out>/live/index.js:   EXPLAIN.index({"game", "n", "rev", "status", "version", "meta"}),
#   status "running" (the log grew in the last 30 s), "resting" or "waiting".
# <out>/live/<game>/d_<i>.js: EXPLAIN.add(decision); rewritten (rev + 1) when the
#   next decision shows what happened. Files are written to .tmp and renamed.

var _live := {}


func write_live_page(out_dir: String) -> void:
	_write_atomic(out_dir.path_join("live/index.html"), page(true).replace("/*DATA*/", ""))


## Follow the bot logs in log_dir. Logs that have not changed for stale_seconds
## at the start belong to old games: the live page waits for a newer one, or for
## one of them to grow again (a game paused with F9).
func live_start(out_dir: String, log_dir: String, stale_seconds: int = 120) -> void:
	_live = {"out": out_dir.path_join("live"), "dir": log_dir, "file": "", "stale": {}, "status": "waiting"}
	_live_reset("", 0)
	# Game folders of earlier runs would only pile up (only those: the folder
	# may hold other things).
	if DirAccess.dir_exists_absolute(_live["out"]):
		for d in DirAccess.get_directories_at(_live["out"]):
			if d.begins_with("autoplay_actions_"):
				_rm_tree(_live["out"].path_join(d))
	write_live_page(out_dir)
	var now := Time.get_unix_time_from_system()
	for f in _log_files(log_dir):
		if now - FileAccess.get_modified_time(log_dir.path_join(f["name"])) > stale_seconds:
			_live["stale"][f["name"]] = f["size"]
	_live_index()


## One look at the logs: reads what the newest log gained (whole lines only),
## explains its new decisions and writes them. Returns the decisions added.
func live_poll(now_ms: int) -> int:
	var files: Array = []
	for f in _log_files(_live["dir"]):
		if _live["stale"].get(f["name"], -1) != f["size"]:
			files.append(f)
	var newest := newest_log(files)
	if newest == "":
		return 0
	if newest != _live["file"]:
		_live_reset(newest, now_ms)
	var fa := FileAccess.open(_live["dir"].path_join(_live["file"]), FileAccess.READ)
	var added := 0
	if fa != null:
		var length: int = fa.get_length()
		if length > _live["offset"]:
			fa.seek(_live["offset"])
			var bytes: PackedByteArray = _live["rest"] + fa.get_buffer(length - _live["offset"])
			_live["offset"] = length
			_live["grew"] = now_ms
			var cut := bytes.rfind(10)
			_live["rest"] = bytes.slice(cut + 1)
			if cut >= 0:
				for line in complete_lines(bytes.slice(0, cut + 1).get_string_from_utf8())[0]:
					added += _live_line(line)
		fa.close()
	var status := "running" if now_ms - int(_live["grew"]) < 30000 else "resting"
	if status != _live["status"] or added > 0:
		_live["status"] = status
		_live_index()
	return added


func live_state() -> Dictionary:
	return {"game": _live.get("file", "").get_basename(), "n": _live.get("decisions", []).size(), "rev": _live.get("rev", []).duplicate(),
		"status": _live.get("status", "")}


func _live_reset(file: String, now_ms: int) -> void:
	var old: String = _live.get("file", "")
	if old != "":
		_rm_tree(_live["out"].path_join(old.get_basename()))
	_live.merge({"file": file, "offset": 0, "rest": PackedByteArray(), "cycle": 1, "decisions": [], "rev": [], "prev": {}, "grew": now_ms,
		"mode": "normal", "status": "running" if file != "" else "waiting", "between": {"left": false, "ending": false}}, true)


func _live_line(line: String) -> int:
	line = line.strip_edges()
	if line == "":
		return 0
	var e = JSON.parse_string(line)
	if typeof(e) != TYPE_DICTIONARY:
		return 0
	var phase: String = str(e.get("phase", ""))
	if phase == "double_or_nothing":
		_live["cycle"] += 1
		return 0
	if phase != "player_turn" or not e.has("state"):
		note_between(_live["between"], phase)
		return 0
	if not _live["prev"].is_empty():
		var then: Dictionary = _live["between"].duplicate()
		then["cycle"] = _live["cycle"]
		explain_finish(_live["prev"], e, then)
		var j: int = _live["prev"]["d"]["i"]
		_live["rev"][j] += 1
		_live_write(j)
		_live["prev"] = {}
	_live["between"] = {"left": false, "ending": false}
	if not e.has("details"):
		return 0
	var core := explain_core(e, {"i": _live["decisions"].size(), "cycle": _live["cycle"]})
	var d: Dictionary = core["d"]
	_live["decisions"].append(d)
	_live["rev"].append(1)
	if d["don"]:
		_live["mode"] = "don"
	_live_write(d["i"])
	_live["prev"] = core
	_live_index()
	# printerr: stdout reaches a pipe (tools/explain.ps1) only when the exe ends.
	var b: Dictionary = d["alts"][d["best"]]
	printerr("LIVE %s: decision %d %s (%s)" % [_live["file"], d["i"] + 1, action_text(b["a"]), d["match"]])
	if d["match"] == "diff":
		printerr("LIVE WARNING: decision %d: the game played %s, %s plays %s" % [d["i"] + 1, d["logged"]["a"], _version, action_text(b["a"])])
	return 1


func _live_write(i: int) -> void:
	var path: String = _live["out"].path_join(_live["file"].get_basename()).path_join("d_%d.js" % i)
	_write_atomic(path, "EXPLAIN.add(%s);" % JSON.stringify(_live["decisions"][i]))


func _live_index() -> void:
	var meta := {"file": _live["file"], "played_by": "", "explained_by": _version, "mode": _live.get("mode", "normal")}
	var info := {"game": _live["file"].get_basename(), "n": _live["decisions"].size(), "rev": _live["rev"], "status": _live["status"],
		"version": _version, "meta": meta}
	_write_atomic(_live["out"].path_join("index.js"), "EXPLAIN.index(%s);" % JSON.stringify(info))


func _log_files(dir: String) -> Array:
	var out: Array = []
	for name in DirAccess.get_files_at(dir):
		if name.begins_with("autoplay_actions_") and name.ends_with(".jsonl"):
			var f := FileAccess.open(dir.path_join(name), FileAccess.READ)
			out.append({"name": name, "size": f.get_length() if f != null else 0})
	return out


func _write_atomic(path: String, text: String) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var tmp := path + ".tmp"
	var f := FileAccess.open(tmp, FileAccess.WRITE)
	f.store_string(text)
	f.close()
	if FileAccess.file_exists(path):
		DirAccess.remove_absolute(path)
	DirAccess.rename_absolute(tmp, path)


static func _rm_tree(path: String) -> void:
	if not DirAccess.dir_exists_absolute(path):
		return
	for d in DirAccess.get_directories_at(path):
		_rm_tree(path.path_join(d))
	for f in DirAccess.get_files_at(path):
		DirAccess.remove_absolute(path.path_join(f))
	DirAccess.remove_absolute(path)
