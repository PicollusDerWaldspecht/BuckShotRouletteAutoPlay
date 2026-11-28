# Buckshot Roulette AutoPlay

[Godot Mod Loader](https://github.com/GodotModding/godot-mod-loader) 7.0.1 mods for Buckshot Roulette (Godot 4.1.1). The AutoPlay mod plays the whole game on its own, both the normal game and Double or Nothing. It picks every move with an Expectimax search over the current round against a model of the dealer, using information a normal player does not have (shell order, dealer logic, dealer items). An [explainer page](#explainer) shows why it plays each move.

> **Unofficial fan project.** Not affiliated with or endorsed by the developer or publisher of Buckshot Roulette.
> This repository contains **no game code and no game assets**: no decompiled scripts, scenes, textures, audio or game executables. The mods only read and call the game at runtime, and `shared/game_model.gd` / `shared/dealer_model.gd` are independent implementations of the game's observable rules, written for this project.
> You need your own copy of the game. The Mod Loader is not included either; set it up yourself from its official release.

**Contents:** [Mods](#mods) · [Quick start](#quick-start) · [Running the bots](#running-the-bots) · [How the bot decides](#how-the-bot-decides) · [Explainer](#explainer) · [Tests and simulation](#tests-and-simulation) · [Repository layout](#repository-layout) · [Documentation](#documentation) · [License](#license)

## Mods

| Mod | Version | What it does |
|---|---|---|
| `BuckshotAutoPlay-AutoPlay` | v0.6.7 | The bot. Reads the full game state and plays the normal game, or Double or Nothing with `--autoplay-don` / `--autoplay-don-cycles=N` / `--autoplay-don-target=N`; see [How the bot decides](#how-the-bot-decides). |
| `BuckshotAutoPlay-InputTest` | v0.5.2 | Debug mod: plays with a simple rule set, to check that the game can be controlled from a mod. Not the real strategy. |
| `BuckshotAutoPlay-StateLogger` | v0.2.2 | Optional debugging tool: read-only logger for the game state. Changes nothing in the game. Useful to record manual games, e.g. to check the documented dealer logic. |

AutoPlay and InputTest are both bots. They use the same driver, `shared/bot_driver.gd`; only the decision rule differs. **Install only one of them at a time**: the build script refuses to install both. The StateLogger can run next to either.

Shared code lives in `shared/` and is copied into every mod zip by the build script (`mods-unpacked/<id>/shared/...`), so the mods do not depend on each other at runtime.

## Quick start

1. **Get the game and the Mod Loader.** You need your own copy of the game (the mods' manifests name game version 2.2.0 as compatible) and the Godot Mod Loader 7.0.1, set up in the game folder once with the Mod Loader's self-setup from its [official release](https://github.com/GodotModding/godot-mod-loader).
2. **Build and install the mods** with `tools\build_mod.ps1`, see [Build and install](#build-and-install).
3. **Close Steam**, see [Close Steam before playing](#close-steam-before-playing).
4. **Start a game from the menu.** Press Start in the menu yourself, or launch the game with `-- --autoplay-start` and the bot presses it once; either way Start clears the save. From the bathroom on, the bot plays.
   ```
   "Buckshot Roulette.exe" -- --autoplay-start
   ```
   Do not launch `res://scenes/main.tscn` directly: only the menu sets the game language, so formatted texts (shell count, "NAME WINS!") break.

### Build and install

```powershell
powershell -ExecutionPolicy Bypass -File tools\build_mod.ps1 -Mod BuckshotAutoPlay-AutoPlay,BuckshotAutoPlay-StateLogger -Install -Clean
```

- `-Mod` picks the mods (without it every mod is built). `-Install` copies the zips into the game's `mods` folder; it needs `-Mod`, since it stops with an error when both bots are selected. The script looks for the game in its Steam folder; `-GameDir` sets another game folder.
- `-Clean`, together with `-Install`, removes every other `BuckshotAutoPlay-*.zip` from the game's mods folder, so switching between AutoPlay and InputTest never leaves two bots installed.
- A mod's folder name must match `namespace-name` from its `manifest.json`; the build script checks this.
- Mod code must stay compatible with Godot 4.1 GDScript.

### Close Steam before playing

> [!WARNING]
> **Play bot runs without Steam.** Taking the money in Double or Nothing uploads the score to the public Steam leaderboard (`EndingManager`) when Steam is running. Start the game exe directly while Steam is closed (the log then shows `Steam not running`), so bot scores stay off the leaderboard.

## Running the bots

### Options and keys

Options go after `--` on the game's command line, for example `"Buckshot Roulette.exe" -- --autoplay-start --autoplay-speed=3`. The shared bot driver reads them; the StateLogger reads none.

| Option or key | Effect |
|---|---|
| `--autoplay-start` | The bot presses Start in the menu once (this clears the save, like a click). |
| `--autoplay-speed=N` | Plays at N times the normal speed, 1 to 8. |
| `--autoplay-don` | Double or Nothing: one cycle, then the bot takes the money, see [Double or Nothing](#double-or-nothing). Without it the bot skips the pills and plays the normal game. |
| `--autoplay-don-cycles=N` | Implies `--autoplay-don`; the bot doubles until N cycles are done. |
| `--autoplay-don-target=N` | Implies `--autoplay-don`; the bot doubles until the score reaches N. Wins over `--autoplay-don-cycles`. |
| `--autoplay-test=die-once,die-final` | Edge-case test runs: the bot shoots itself until it dies, once in batch 1 (`die-once`: death + revival) and/or once in batch 3 (`die-final`: true death -> heaven -> retry); it plays normally otherwise. |
| `F8` | StateLogger: writes the full current state to the ModLoader log. |
| `F9` | Pauses / resumes the bot. |
| `F10` | Toggles between normal speed and the chosen speed (3 if none was given). |

### What the bots handle on their own

- From the bathroom on: doors, waiver (signs `BOT`), item briefcase and slots, items, shotgun, ending briefcase and "press any key" back to the menu.
- Death and true death: after a death the bot plays the revival (bathroom, doors) again; in heaven (true death in the final showdown) it opens the door and presses Retry.
- A watchdog logs a warning if the game accepts no input for 2 minutes (scaled by the speed).

How long a game takes: about 10 minutes at normal speed and about 3.5 minutes at 3x (the v0.2 recording). At 4x the recent recordings took 2.2 to 2.8 minutes for a normal game (v0.6.3 to v0.6.7), 3.6 to 4.4 minutes for two Double or Nothing cycles (v0.6.0 to v0.6.5) and 11.9 minutes for the six cycles to 1 million (v0.6.1); see [testdata/README.md](testdata/README.md#recordings).

### Double or Nothing

With `--autoplay-don` the bot takes the pill bottle in the bathroom and answers yes. Double or Nothing must be unlocked, i.e. the normal game won once. A cycle has 3 batches. At the double-or-nothing question the bot takes the money after one cycle, or doubles as `--autoplay-don-cycles=N` or `--autoplay-don-target=N` say.

- The score is set once after the first cycle (70000 minus 40000 per 10 minutes of game time, at least 10) and then doubles with every cycle, but a death loses everything.
- The simulator estimates the risk (see `tools\simulate.ps1 -Mode don`): with about 99 % of the cycles won (simulated with v0.6.0) and roughly 47000 after the first cycle, 1 million takes 6 cycles and is survived about 94 % of the time (`shared/don_rule.gd`).
- In the recordings the first cycle scored 39348 to 47282; the run to 1 million (v0.6.1) won 6 cycles in a row and took the money at 1259136.

### Logs

The logs are in `%APPDATA%\Godot\app_userdata\Buckshot Roulette\`, the game's `user://` folder. Each mod opens a new `.jsonl` file at every game launch.

- `autoplay\<autoplay|inputtest>_actions_<date>T<time>.jsonl`: the bot's actions, one JSON line each. AutoPlay logs every decision with its expected value and the values of the alternatives.
- `autoplay\state_log_<date>T<time>.jsonl`: the StateLogger's states, see [StateLogger](#statelogger).
- `logs\modloader.log`: the bots' actions as text, and the StateLogger's summaries.

### StateLogger

- Every state change in `main.tscn` (HP, shell order, items on both sides, cuffs, saw, wire cut, which input the game is waiting for) is written as one JSON line to `autoplay\state_log_<date>T<time>.jsonl` in the log folder (see [Logs](#logs)), and a one-line summary per change goes to `logs\modloader.log`.
- Press **F8** in game to write the full current state to the ModLoader log.
- The line format is in [testdata/README.md](testdata/README.md#format).

## How the bot decides

At every player decision AutoPlay (`autoplay_policy.gd` with `shared/planner.gd`) runs an Expectimax search over the current round. Player moves are maximised; chance comes from the player's expired medicine and from the dealer model (coin flips, medicine, phone), each outcome with its probability. The search stops at the round end, and a round end is scored as the batch outcome it leads to, on one scale with a won batch (the dealer dead) and a death, so the bot maximises its chance to win the batch.

```mermaid
flowchart TD
    G["game state at a player decision"] --> M["model state from GM.from_snapshot()"]
    M --> A["each player move"]
    A --> D["the move's outcomes and the dealer turns that follow<br/>each outcome with its probability"]
    D -->|player to move| A
    D -->|batch over| B["dealer dead: WIN<br/>player dead: the death value D"]
    D -->|round over| R["round end: certain win, or<br/>D + (WIN - D) x P - w x rest"]
    B --> V["value of the move: outcomes weighted<br/>by probability, minus the game time"]
    R --> V
    V --> PM["play the move with the highest value"]
```

- **Certain win:** a round end with the dealer on 1 HP (2 HP if the player holds a saw) is a won batch: the player opens every round and knows every shell, so he fires the blanks at himself and the first live at the dealer before the dealer ever acts.
- **Any other round end** is worth `D + (WIN - D) * P - w * rest`: WIN = 1000, D = -1000 for a death (-3000 in Double or Nothing), P the chance to win the batch from a logistic curve fitted to simulated batch outcomes (the simulator's `calib` and `cvar`), rest the game time the rest of the batch takes, and w = 0.02 points per second.
- **Time:** every action costs its game time, so among equally good lines the fastest one wins (e.g. the saw before a live shot) and no-op items are left alone. One percent of batch win chance is worth 1000 s of game time in the normal game and 2000 s in Double or Nothing, so time only decides between lines that are about equally safe.
- **Node budget:** 20000 states per search, with a fair share for every root move. A state past the budget is valued by the rest of the round played with shots only, a lower bound, since that line is always possible; such values are approximate.
- **Magnifier and burner phone:** they tell the bot nothing new, so the search uses them only to free a slot for the next handout or when the dealer can steal.
- **Fallback search:** if the budget is hit while only the slots make magnifier and phone relevant, smaller searches without them follow, and the best result is played.

**InputTest** (`simple_policy.gd`) uses fixed rules instead: cigarettes below max HP; chamber live → handsaw, handcuffs, shoot the dealer; chamber blank → shoot yourself.

The details: [docs/planner.md](docs/planner.md), with the fitted values in [The current fit in numbers](docs/planner.md#the-current-fit-in-numbers).

## Explainer

`tools\explain.ps1` shows why the bot plays each move, on a web page made for viewers without a technical background (the page is in German). For every decision it shows:

- the table: the shells in their order (the bot knows them, a human does not), lives, items;
- the move and its risk of losing the batch ("1 von 2.800"), next to every other move;
- how the round goes on after the move and after the move it is compared with;
- how the bot scores the round ends it compares;
- all possibilities as a tree.

Badges mark close calls ("fast gleich gut"), wins that are safe either way so that time decides ("Sieg sicher, nur schneller"), decisions past the node budget ("geschätzt": a lower bound) and recorded moves that today's planner would not play ("anders als im Spiel").

```powershell
powershell -ExecutionPolicy Bypass -File tools\explain.ps1 -All
powershell -ExecutionPolicy Bypass -File tools\explain.ps1 -Log testdata\playtests\2026-11-24_autoplay-v0.6.7_normal_x4_actions.jsonl
powershell -ExecutionPolicy Bypass -File tools\explain.ps1 -Live
```

- `-Log` (several: `-Log a.jsonl,b.jsonl`) and `-All` (every `*autoplay*actions*.jsonl` in `testdata/playtests`) write one self-contained page per log to `build\explain\<log>.html` (`-Out` for another folder). Open it with a double click in Firefox, Edge or Chrome (no server, no internet) or pass it on.
- Every decision is searched again with today's planner and checked against the log: the report counts the decisions with the same move, value, node count and budget cut (`exact`), with the same move only, and with a different move. The recordings of v0.6.7 and v0.6.5 (Double or Nothing) are exact throughout.
- `-Live` follows the newest bot log in `%APPDATA%\Godot\app_userdata\Buckshot Roulette\autoplay\` while a game runs. Open `build\explain\live\index.html` once: it loads every new decision by itself (no server). Ctrl+C stops it.
- The game itself still runs with Steam closed ([see above](#close-steam-before-playing)); the explainer runs headless with the game exe, like the tests, and starts no bot.

What the page shows in detail and how it is built: [docs/tools.md](docs/tools.md#explainer).

## Tests and simulation

Both run headless with the game exe (`--headless --script`), no Godot editor needed:

```powershell
powershell -ExecutionPolicy Bypass -File tools\run_tests.ps1
powershell -ExecutionPolicy Bypass -File tools\simulate.ps1 -Attempts 500 -Seed 7
powershell -ExecutionPolicy Bypass -File tools\simulate.ps1 -Mode tune -Attempts 150 -Seed 3
```

Like the build script, the scripts look for the game exe in the game's Steam folder; `-GameDir` sets another one. `tools\run_tests.ps1` exits with 0 when every check passed. The test sections:

| Section | What it checks |
|---|---|
| compile check | every script in `shared/`, in the mod folders and in `tools/explain/` compiles, except `mod_main.gd` and `bot_driver.gd`, which need the mod zip or the ModLoader API and are checked in game |
| unit tests | rules and dealer scenarios taken from recorded games (e.g. the dealer's stale knowledge after beer), and the Double or Nothing stop rule |
| replay tests | every player decision in `testdata/playtests/*actions*.jsonl` is replayed in the model (player action + dealer turns) and must reach the state the real game showed at the next decision |
| planner tests | scenarios with a known right answer and a worst-case speed check (8 shells, full slots on both sides) |
| edge cases | handcuffs on the player and at a round end, beer on the last shell, the dealer's coin flip at 1 HP, the player's wire, the dealer's saw, inverter, adrenaline on both sides, and the planner at 1 HP with the wire cut and a live chamber |
| prognosis | the dealer's next handout in the item score |
| trace | the planner decides exactly the same with and without the explainer's trace hooks (decisions, values, alternatives, node counts, budget cuts, fallback searches; 595 logged, heavy and random states), and the explainer's data are the planner's (see [Explainer](#explainer)) |

The simulator plays whole batches against the dealer model; all policies and weight sets see the same random seeds. The first five modes are `-Mode` values of `tools\simulate.ps1` (default `compare`); `lookahead`, `calib`, `cvar` and `calibfit` run with the exe directly (`"Buckshot Roulette.exe" --headless --script <repo>/tests/simulate.gd -- <mode> <args>`):

| Mode | What it does |
|---|---|
| `compare` | the normal game, simple rules against the planner: win rate, damage, 1-HP round ends, lost items and game time per batch, and a combined SCORE (lower is better) |
| `check` | the planner's defaults against overrides of its weights or item values (`-Overrides`), on batches 2 and 3 |
| `tune` | coordinate search over the planner's item weights and item values on batches 2 and 3 |
| `don` | Double or Nothing cycles of 3 random batches, simple rules against the planner: deaths and the chance to survive N cycles |
| `deaths` | every death of the planner in Double or Nothing cycles, with the survival chance of the chosen and of the best move at each decision |
| `lookahead` | counterfactuals for a recorded death: every root move at one decision, then the planner to the end of the batch |
| `calib` | plays the rest of the batch on from round ends and fits the round end curve and the rest times |
| `cvar` | paired variants of round ends (less HP, an item less or more, the dealer 1 HP lower or higher) on the same random numbers |
| `calibfit` | pools the `CALIB` lines of calib and cvar runs; the planner's curves and rest times come from it |

Arguments, outputs, the SCORE formula and how the planner's fits are made: [docs/tools.md: Mode details](docs/tools.md#mode-details).

## Repository layout

```
mods/<Namespace>-<Name>/   one folder per mod (manifest.json, mod_main.gd, ...)
shared/                    code used by several mods, copied into each zip:
                             state_reader.gd  read the game state
                             bot_driver.gd    bot loop: phases, actions, logging
                             game_model.gd    round state + rules as pure functions
                             dealer_model.gd  dealer decisions, outcomes with probabilities
                             planner.gd       Expectimax search + round-end scoring
                             don_rule.gd      when to stop doubling in Double or Nothing
tests/run_tests.gd         headless tests (compile check, unit, replay, planner, edge cases, prognosis, trace)
tests/simulate.gd          offline comparison of bot policies over whole batches
tools/run_tests.ps1        runs the tests with the game exe, exit code 0 = passed
tools/simulate.ps1         runs the offline comparison
tools/explain.ps1          explains the bot's decisions as a web page (see Explainer)
tools/explain/             the explainer: trace recorder, events, export, page (viewer.*)
tools/build_mod.ps1        packs the mods into build/<Namespace>-<Name>.zip, -Install copies them into the game
testdata/playtests/        recorded games (see testdata/README.md)
docs/                      how the code works, with diagrams (start at docs/README.md)
build/                     build output (ignored)
```

## Documentation

How the code works, with diagrams, for anyone who wants to understand or change it:

- [docs/README.md](docs/README.md): the overview of the pages, with a diagram of the main data paths.

- [Architecture](docs/architecture.md): how the three mods are built from `mods/` and `shared/`, how a bot follows the game's scenes and input phases, and what one decision looks like from reading the state to the log line.

- [Planner](docs/planner.md): how the bot picks a move: the search, how a round end is scored, what time costs, the node budget, the fallback searches and the current fit in numbers.

- [Game model](docs/game-model.md): the rules as the bot models them: batches and rounds, the turn loop with handcuffs, the items, the dealer's decisions and the state Dictionary.

- [Tools](docs/tools.md): the headless tests, the recorded games and how they are replayed, the simulator's modes, the explainer, and how to check a change to the planner.

- [testdata/README.md](testdata/README.md): the state format and every recorded game.

## License

The code and documentation in this repository are MIT licensed (see `LICENSE`). Buckshot Roulette itself and all of its code and assets belong to their respective owners.
