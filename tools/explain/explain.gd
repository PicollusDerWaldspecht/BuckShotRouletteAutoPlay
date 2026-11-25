extends SceneTree
## Command line of the explainer, run with the game exe by tools/explain.ps1
## (`--headless --script tools/explain/explain.gd -- <mode> ...`):
##   file <out_dir> <log> [<log> ...]   one page per log: <out_dir>/<name>.html
##   live <out_dir>                     follow the bot's newest log (<out_dir>/live)
## Prints EXPLAIN lines (the report of each log) and LIVE lines, to stderr:
## stdout reaches a pipe (tools/explain.ps1) only when the exe ends.

func _init() -> void:
	var root: String = get_script().resource_path.get_base_dir().get_base_dir().get_base_dir()
	var args := OS.get_cmdline_user_args()
	var Explainer = load(root.path_join("tools/explain/explainer.gd"))
	if Explainer == null or args.size() < 2 or not args[0] in ["file", "live"]:
		printerr("EXPLAIN usage: -- file <out_dir> <log> [<log> ...] | -- live <out_dir>")
		quit(2)
		return
	var ex = Explainer.new(root)
	if args[0] == "file":
		quit(_files(ex, Explainer, args[1], args.slice(2)))
		return
	ex.live_start(args[1], OS.get_user_data_dir().path_join("autoplay"))
	printerr("LIVE open %s in the browser; Ctrl+C stops" % args[1].path_join("live/index.html"))
	call_deferred("_live_loop", ex)


## Live mode: look at the bot logs twice a second.
func _live_loop(ex) -> void:
	while true:
		ex.live_poll(Time.get_ticks_msec())
		await create_timer(0.5).timeout


func _files(ex, Explainer, out_dir: String, logs) -> int:
	var code := 0
	for path in logs:
		if not FileAccess.file_exists(path):
			printerr("EXPLAIN missing file: " + path)
			code = 1
			continue
		var t0 := Time.get_ticks_msec()
		var r: Dictionary = ex.explain_log(path)
		var out: String = out_dir.path_join(path.get_file().get_basename().trim_suffix("_actions") + ".html")
		ex.write_html(r["game"], out)
		printerr(Explainer.report_line(path.get_file(), r["report"]))
		printerr("EXPLAIN   wrote %s (%d KB, %.1f s)" % [out, FileAccess.get_file_as_bytes(out).size() / 1024, (Time.get_ticks_msec() - t0) / 1000.0])
	return code
