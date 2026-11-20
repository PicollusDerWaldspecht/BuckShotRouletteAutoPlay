# Buckshot Roulette AutoPlay

[Godot Mod Loader](https://github.com/GodotModding/godot-mod-loader) 7.0.1 mods for Buckshot Roulette (Godot 4.1.1). The goal is an AutoPlay mod that plays the game on its own, using information a normal player does not have (shell order, dealer logic, dealer items).

## Mods

| Mod | Status | What it does |
|---|---|---|
| `BuckshotAutoPlay-StateLogger` | v0.1.0 | Optional debugging tool: read-only logger for the game state. Changes nothing in the game and does not need the AutoPlay mod. Install it only when you want to record games, e.g. manual games to check the documented dealer logic. |
| `BuckshotAutoPlay-AutoPlay` | planned | The bot itself. Will log its own decisions (state, chosen action, reason) and does not depend on the StateLogger. |

### StateLogger

- Every state change in `main.tscn` (HP, shell order, items on both sides, cuffs, saw, wire cut, which input the game is waiting for) is written as one JSON line to
  `%APPDATA%\Godot\app_userdata\Buckshot Roulette\autoplay\state_log.jsonl`
- A one-line summary per change goes to `%APPDATA%\Godot\app_userdata\Buckshot Roulette\logs\modloader.log`
- Press **F8** in game to write the full current state to the ModLoader log.

## Layout

```
mods/<Namespace>-<Name>/   one folder per mod (manifest.json, mod_main.gd, ...)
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
