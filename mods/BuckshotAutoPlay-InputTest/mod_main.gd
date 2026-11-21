extends "shared/bot_driver.gd"
## BuckshotAutoPlay-InputTest v0.4.0 - debug mod.
## Checks that the game can be controlled from a mod: the shared bot driver
## (shared/bot_driver.gd: phases, actions, F9, --autoplay-start, logging) with
## the simple rules in simple_policy.gd. Not the real strategy; that is
## BuckshotAutoPlay-AutoPlay.


func _init() -> void:
	setup("BuckshotAutoPlay-InputTest", "0.4.0", "inputtest_actions", "debug bot, simple rules")


func _make_policy(mod_dir: String):
	return load(mod_dir.path_join("simple_policy.gd"))
