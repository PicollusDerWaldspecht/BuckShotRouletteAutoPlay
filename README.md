# Buckshot Roulette AutoPlay

[Godot Mod Loader](https://github.com/GodotModding/godot-mod-loader) 7.0.1 mods for Buckshot Roulette (Godot 4.1.1). The goal is an AutoPlay mod that plays the game on its own, using information a normal player does not have (shell order, dealer logic, dealer items).

## Mods

| Mod | Status | What it does |
|---|---|---|
| `BuckshotAutoPlay-StateLogger` | v0.2.1 | Optional debugging tool: read-only logger for the game state. Changes nothing in the game and does not need the AutoPlay mod. Install it only when you want to record games, e.g. manual games to check the documented dealer logic. |
| `BuckshotAutoPlay-InputTest` | v0.3.0 | Debug mod: checks that the game can be controlled from a mod. Plays a normal game with a simple rule set by calling the game's own functions. Not the real strategy. |
| `BuckshotAutoPlay-AutoPlay` | planned | The bot itself. Will log its own decisions (state, chosen action, reason) and does not depend on the debug mods. |

Shared code lives in `shared/` and is copied into every mod zip by the build script (`mods-unpacked/<id>/shared/...`), so the mods do not depend on each other at runtime.

### InputTest

- Start a game from the menu yourself (Start clears the save). From the bathroom on the bot plays: doors, waiver (signs `BOT`), item briefcase and slots, items, shotgun, ending briefcase and "press any key" back to the menu. Double or Nothing (pill bottle in the bathroom) is skipped.
- Rules (see `simple_policy.gd`): cigarettes below max HP; chamber live → handsaw, handcuffs, shoot the dealer; chamber blank → shoot yourself. Beer, magnifier and the Double or Nothing items are ignored.
- Unattended test run: launch the game with `-- --autoplay-start` and the bot presses Start in the menu once (this clears the save, like a click):
  ```
  "Buckshot Roulette.exe" -- --autoplay-start
  ```
- Do not launch `res://scenes/main.tscn` directly: only the menu sets the game language, so formatted texts (shell count, "NAME WINS!") break.
- **F9** pauses / resumes the bot.
- Actions go to `modloader.log` (tag `BuckshotAutoPlay-InputTest`) and `%APPDATA%\Godot\app_userdata\Buckshot Roulette\autoplay\inputtest_actions.jsonl`.

### StateLogger

- Every state change in `main.tscn` (HP, shell order, items on both sides, cuffs, saw, wire cut, which input the game is waiting for) is written as one JSON line to
  `%APPDATA%\Godot\app_userdata\Buckshot Roulette\autoplay\state_log.jsonl`
- A one-line summary per change goes to `%APPDATA%\Godot\app_userdata\Buckshot Roulette\logs\modloader.log`
- Press **F8** in game to write the full current state to the ModLoader log.

## Layout

```
mods/<Namespace>-<Name>/   one folder per mod (manifest.json, mod_main.gd, ...)
shared/                    code used by several mods (state_reader.gd), copied into each zip
tools/build_mod.ps1        packs every mod into build/<Namespace>-<Name>.zip, -Install copies them into the game
testdata/playtests/        recorded StateLogger games for testing the dealer model (see testdata/README.md)
build/                     build output (ignored)
```

The folder name must match `namespace-name` from the mod's `manifest.json`; the build script checks this.

## Build and install

Requires the Mod Loader to be set up in the game folder once (Mod Loader self-setup, see the project notes).

```powershell
powershell -ExecutionPolicy Bypass -File tools\build_mod.ps1 -Install
```

Build a single mod with `-Mod BuckshotAutoPlay-StateLogger`. Then start the game normally. Mod code must stay compatible with Godot 4.1 GDScript.
