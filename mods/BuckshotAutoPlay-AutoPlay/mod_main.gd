extends "shared/bot_driver.gd"
## BuckshotAutoPlay-AutoPlay v0.6.0
## Plays the game on its own: the shared bot driver (shared/bot_driver.gd:
## phases, actions, F9, --autoplay-start, logging) with autoplay_policy.gd,
## which picks every move with the Expectimax search in shared/planner.gd.
## Double or Nothing with `-- --autoplay-don` (one cycle) or `--autoplay-don-cycles=N`.


func _init() -> void:
	setup("BuckshotAutoPlay-AutoPlay", "0.6.0", "autoplay_actions", "Expectimax bot")


func _make_policy(mod_dir: String):
	return load(mod_dir.path_join("autoplay_policy.gd")).new(mod_dir)
