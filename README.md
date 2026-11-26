# Buckshot Roulette AutoPlay

[Godot Mod Loader](https://github.com/GodotModding/godot-mod-loader) 7.0.1 mods for Buckshot Roulette (Godot 4.1.1). The goal is an AutoPlay mod that plays the game on its own, using information a normal player does not have (shell order, dealer logic, dealer items).

> **Unofficial fan project.** Not affiliated with or endorsed by the developer or publisher of Buckshot Roulette.
> This repository contains **no game code and no game assets**: no decompiled scripts, scenes, textures, audio or game executables. The mods only read and call the game at runtime, and `shared/game_model.gd` / `shared/dealer_model.gd` are independent implementations of the game's observable rules, written for this project.
> You need your own copy of the game. The Mod Loader is not included either; set it up yourself from its official release.

How the code works, with diagrams: [docs/](docs/README.md) ([architecture](docs/architecture.md), [planner](docs/planner.md), [game model](docs/game-model.md), [tools](docs/tools.md)).

## Mods

| Mod | Status | What it does |
|---|---|---|
| `BuckshotAutoPlay-AutoPlay` | v0.6.7 | The bot. Reads the full game state and picks every move with an Expectimax search against a model of the dealer. Plays the normal game, or Double or Nothing with `--autoplay-don` / `--autoplay-don-cycles=N` / `--autoplay-don-target=N`. |
| `BuckshotAutoPlay-InputTest` | v0.5.2 | Debug mod: plays with a simple rule set, to check that the game can be controlled from a mod. Not the real strategy. |
| `BuckshotAutoPlay-StateLogger` | v0.2.2 | Optional debugging tool: read-only logger for the game state. Changes nothing in the game. Useful to record manual games, e.g. to check the documented dealer logic. |

**AutoPlay and InputTest are both bots: install only one of them at a time** (the build script refuses to install both). The StateLogger can run next to either.

Shared code lives in `shared/` and is copied into every mod zip by the build script (`mods-unpacked/<id>/shared/...`), so the mods do not depend on each other at runtime.

### Bots (AutoPlay, InputTest)

Both use the shared driver `shared/bot_driver.gd`; only the decision rule differs.

- Start a game from the menu yourself (Start clears the save). From the bathroom on the bot plays: doors, waiver (signs `BOT`), item briefcase and slots, items, shotgun, ending briefcase and "press any key" back to the menu.
- Double or Nothing: add `--autoplay-don` and the bot takes the pill bottle in the bathroom and answers yes (DoN must be unlocked, i.e. the normal game won once). It plays one DoN cycle (3 batches) and takes the money at the double-or-nothing question; without the option it skips the pills. With `--autoplay-don-cycles=N` (implies `--autoplay-don`) it doubles until N cycles are done: the score is set once after the first cycle (70000 minus 40000 per 10 minutes of game time) and then doubles with every cycle, but a death loses everything. With `--autoplay-don-target=N` (implies `--autoplay-don`, wins over `--autoplay-don-cycles`) it doubles until the score reaches N. The simulator estimates the risk (see `tools\simulate.ps1 -Mode don`): with about 99 % of the cycles won and roughly 47000 after the first cycle, 1 million takes 6 cycles and is survived about 94 % of the time (`shared/don_rule.gd`).
- **Play bot runs without Steam.** Taking the money in Double or Nothing uploads the score to the public Steam leaderboard (`EndingManager`) when Steam is running. Start the game exe directly while Steam is closed (the log then shows `Steam not running`), so bot scores stay off the leaderboard.
- Unattended run: launch the game with `-- --autoplay-start` and the bot presses Start in the menu once (this clears the save, like a click):
  ```
  "Buckshot Roulette.exe" -- --autoplay-start
  ```
- Do not launch `res://scenes/main.tscn` directly: only the menu sets the game language, so formatted texts (shell count, "NAME WINS!") break.
- Faster: add `--autoplay-speed=3` (1 to 8), e.g. `"Buckshot Roulette.exe" -- --autoplay-start --autoplay-speed=3`, or press **F10** in game to toggle between normal speed and the chosen speed (3 if none was given). A full game takes about 3.5 minutes at 3x instead of about 10.
- Death and true death are handled: after a death the bot plays the revival (bathroom, doors) again; in heaven (true death in the final showdown) it opens the door and presses Retry.
- Edge-case test runs: `--autoplay-test=die-once,die-final` makes the bot shoot itself until it dies, once in batch 1 (death + revival) and/or once in batch 3 (true death -> heaven -> retry); it plays normally otherwise.
- A watchdog logs a warning if the game accepts no input for 2 minutes (scaled by the speed).
- **F9** pauses / resumes the bot.
- Actions go to `modloader.log` and to `%APPDATA%\Godot\app_userdata\Buckshot Roulette\autoplay\<autoplay|inputtest>_actions_<date>T<time>.jsonl` (one file per game launch). AutoPlay logs every decision with its expected value and the values of the alternatives.

AutoPlay (`autoplay_policy.gd` + `shared/planner.gd`): Expectimax over the current round. Player moves are maximised, the dealer's turns come from the dealer model with their probabilities (coin flips, medicine, phone). Round ends are scored as the batch outcome they lead to, on one scale with a won batch (the dealer dead) and a death, so the bot maximises its chance to win the batch. A round end with the dealer on 1 HP (2 HP if the player holds a saw) is a won batch: the player opens every round and knows every shell, so he fires the blanks at himself and the first live at the dealer before the dealer ever acts. Any other round end is worth its chance to win the batch, from a logistic curve fitted to simulated batch outcomes (`calib` and `cvar`, below), minus the game time the rest of the batch takes. In batch 2 the curve counts the player's HP, the dealer's HP as a table (a saw doubles a live) and every item type on both sides with a value of its own, measured as what one item more or less does to the batch outcome (paired variants of the same round end, see `cvar`): the first pair of handcuffs counts most (about 3.5 HP: with the shells known, skipping a dealer turn is strong), a beer about 1.3 HP, a cigarette that can still heal about an HP, a saw about 0.7 HP; a second pair of handcuffs or a second saw counts a tenth of the first, and the player's magnifier nothing (it only takes a slot). The dealer's items count against us by type (his saw most, his handcuffs and magnifier less), his beers slightly for us (he racks shells he does not know). The next handout counts in the same units: every item that will fit is drawn from that side's pool (uniform over item types below their maximum), and its value is what those draws add on average. In the final showdown the curve counts the player's HP, the dealer's HP as a table (there he is beaten at 2 HP, his wire: a dealer on 6 HP is about as hard to beat as one on 5, from 4 to 5 HP is the big step), an item score and the player's beers. The rest of the batch is measured the same way, by the dealer's HP (batch 2 about 70 / 120 / 160 s against 2 / 3 / 4 HP, final showdown about 75 / 105 / 175 / 210 s against 3 / 4 / 5 / 6 HP), so leaving him on more HP costs the time he still takes. Batch 1 (no items) and Double or Nothing keep the curve over HP, the dealer's HP, an item score and the player's beers (the beer term worth about 0.5 HP in Double or Nothing) and a fixed 90 s for the rest of the batch. The item score counts the items on both sides (each further copy counts less, the dealer's against us) and the next handout of both sides: every item that will fit is worth an average draw from that side's pool, and in Double or Nothing holding a type at its maximum keeps it out of the pool. So a death risk inside the round is weighed against the real chance of the safe line (a round end on 2 of 4 HP still wins about 99 % of the batches), and an HP gamble that lowers that chance (expired medicine at 2 of 4 HP: 4 or 1 HP) is left alone. Expired medicine on the last shell (own or stolen with adrenaline) is not searched at all: the next round starts with the player's turn, so the same gamble is still there, with the new shells known. Every action costs its game time (shot 10.5 s, items 5.2-8 s, a steal adrenaline plus the stolen item, dealer item about 6 s; measured in the recordings), so among equally good lines the fastest one wins (e.g. the saw before a live shot), and no-op items are left alone. One percent of batch win chance is worth 2000 s of game time in Double or Nothing and 1000 s in the normal game, so time only decides between lines that are about equally safe. Magnifier and burner phone tell the bot nothing new, so the search leaves them out unless using one can matter: when the next handout would not fit (using one frees a slot; the search weighs that slot against the time it costs, so it does not discard in a round that wins the batch anyway, because the items are gone afterwards) and when the dealer holds adrenaline (he steals the first fitting player item in table order). Inside the search they are offered only at the start of an own turn (within one turn the moment does not matter), after a medicine outcome and right after the root move, so every logged move value stays exact; a test compares this against a search that offers them everywhere. To make room the search may use up its least valuable item when that does not hurt the round; in the normal game that is rarely a beer, since a held beer counts for about an HP or more there, more than a free slot. The search has a node budget (20000 states): every root move gets a fair share of what is left, the moves inside the tree are tried in a promising order (the right shot and tempo items first, magnifier / phone last), and a state past the budget is valued by the rest of the round played with shots only - a lower bound, since that line is always possible. Values past the budget are approximate. If the budget is hit while only the slots make magnifier / phone relevant (heavy tables, e.g. 3 magnifiers and a phone), the search is repeated without them (a much smaller tree), once keeping them and once after the needed discards, and the best of the three results is played.

InputTest (`simple_policy.gd`): cigarettes below max HP; chamber live → handsaw, handcuffs, shoot the dealer; chamber blank → shoot yourself.

### StateLogger

- Every state change in `main.tscn` (HP, shell order, items on both sides, cuffs, saw, wire cut, which input the game is waiting for) is written as one JSON line to `%APPDATA%\Godot\app_userdata\Buckshot Roulette\autoplay\state_log_<date>T<time>.jsonl` (one file per game launch).
- A one-line summary per change goes to `%APPDATA%\Godot\app_userdata\Buckshot Roulette\logs\modloader.log`.
- Press **F8** in game to write the full current state to the ModLoader log.

## Layout

```
mods/<Namespace>-<Name>/   one folder per mod (manifest.json, mod_main.gd, ...)
shared/                    code used by several mods, copied into each zip:
                             state_reader.gd  read the game state
                             bot_driver.gd    bot loop: phases, actions, logging
                             game_model.gd    round state + rules as pure functions
                             dealer_model.gd  dealer decisions, outcomes with probabilities
                             planner.gd       Expectimax search + round-end scoring
tests/run_tests.gd         headless tests (compile check, unit, replay, planner, trace)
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

The folder name must match `namespace-name` from the mod's `manifest.json`; the build script checks this.

## Build and install

Requires the Mod Loader to be set up in the game folder once (Mod Loader self-setup, see the project notes).

```powershell
powershell -ExecutionPolicy Bypass -File tools\build_mod.ps1 -Mod BuckshotAutoPlay-AutoPlay,BuckshotAutoPlay-StateLogger -Install -Clean
```

`-Clean` removes every other `BuckshotAutoPlay-*.zip` from the game's mods folder (so switching between AutoPlay and InputTest never leaves two bots installed). Mod code must stay compatible with Godot 4.1 GDScript.

## Tests and simulation

Both run headless with the game exe (`--headless --script`), no Godot editor needed:

```powershell
powershell -ExecutionPolicy Bypass -File tools\run_tests.ps1
powershell -ExecutionPolicy Bypass -File tools\simulate.ps1 -Attempts 500 -Seed 7
powershell -ExecutionPolicy Bypass -File tools\simulate.ps1 -Mode tune -Attempts 150 -Seed 3
```

- Compile check: every shared and mod script must compile (except the ones that need the ModLoader API, checked in game).
- Unit tests: rules and dealer scenarios taken from recorded games (e.g. the dealer's stale knowledge after beer).
- Replay tests: every player decision in `testdata/playtests/*actions*.jsonl` is replayed in the model (player action + dealer turns) and must reach the state the real game showed at the next decision.
- Planner tests: scenarios with a known right answer and a worst-case speed check (8 shells, full slots on both sides).
- Trace tests: the planner decides exactly the same with and without the explainer's trace hooks (decisions, values, alternatives, node counts, budget cuts, fallback searches; 595 logged, heavy and random states), and the explainer's data are the planner's (see Explainer).
- Simulation (`compare`): whole batches of the normal game against the dealer model, simple rules vs planner, same random seeds for both. Reports per batch the win rate, damage taken, rounds ending on 1 HP and items lost to full slots, plus a combined SCORE (lower is better: 50 per death + damage + 5 per 1-HP round end + 2 per lost item).
- Double or Nothing (`don`): whole DoN cycles of 3 random batches (like `RoundManager.GenerateRandomBatches`), simple rules vs planner, with the number of deaths and the chance to survive N cycles.
- Death analysis (`deaths`): plays DoN cycles with the planner and prints every death with its fatal round. For each player decision it shows the survival chance of the chosen move next to the best possible one (planner with `objective = "survival"`), so a death is either bad luck (every move was the safest) or a riskier-than-needed decision to fix. It also prints the survival chance of small changes of the fatal round's start state (1 HP more, the dealer 1 HP less, an item of the round before kept) and one `DEATHJSON {...}` line per death with every round of the fatal batch.
- Counterfactuals (`lookahead <file> <death> <round> <decision> <samples> [seed]`, run the exe directly): for a recorded death (a file with its `DEATHJSON` lines), plays every root move at one player decision of one round of the fatal batch and then the planner to the end of the batch, `<samples>` times with the same random numbers per move, and prints how often the batch is survived. This shows whether an earlier decision (an item used in the round before, a risky line) would have saved the batch.
- Round end calibration (`calib <attempts> <seed> <don|normal> [continuations] [lower]`, run the exe directly): at every round end of the planner's games that does not win the batch for sure, plays the rest of the batch `<continuations>` times (default 8) and prints the item score, the HP, the number of batches won and, per continuation, its game seconds and the rounds it started (`CALIB {...}` lines); `lower = 1` adds the same round end with less player HP (low-HP round ends are rare in play but are what risky decisions compare). At the end: the logistic fits of P(batch won) in the form of the planner's `ROUND_END_FIT` (printed as its entries: the linear curve of Double or Nothing and batch 1, and for the normal game the curve of batch 2 and the final showdown with item values by type), with their calibration by item score, HP, dealer HP and beers, and for the normal game the rest of the batch per batch and dealer HP at the player's natural HP (the actions plus a round change for every round started: 13 / 23.5 / 29 s in batch 1 / 2 / 3, measured in the playtests; printed as the planner's `REST_B2` / `REST_FS`). The per-type curve takes its slopes from the variation within each round end (every round end gets an intercept of its own: the round end as played with its lower-HP variants, or all cvar variants of one round end, share the random numbers), so only the paired differences count, and then each stage's level (intercept and HP slope) over all rows. `calibfit <dir> [<dir2>]` pools the `CALIB` lines of all `*.txt` files in a directory and prints the same per mode; with `<dir2>` (the games of the current version) the linear curve gives its rows an intercept of their own and the per-type curve takes its levels from its rows only, both printed on their level, with the calibration and rest times over the rows of `<dir2>`, so older runs only help with the slopes. The planner's `ROUND_END_FIT`, `REST_B2` and `REST_FS` come from such pooled runs (v0.6.7: batch 2 from calib and cvar runs of v0.6.4 to v0.6.6, its level and rest times from the games of the curve's first version; the final showdown unchanged since v0.6.6 - calibfit prints a per-type final showdown too, which is not used: it misjudges 1-HP round ends with few useful items -, Double or Nothing and batch 1 since v0.6.5; refit after changing the item weights or the play).
- Causal round end variants (`cvar <attempts> <seed> [continuations] [variants]`, normal game, run the exe directly): at every round end of the planner's games that does not win the batch for sure, the same end with the player on 1 HP (final showdown: wire cut) and on 2 HP (batch 2) / 3 HP (final showdown), each also with one player or dealer item less (`less`) and with the dealer 1 HP lower / higher (`hd`), and the end as played with the dealer 1 HP lower / higher (base `nat`), all played on `<continuations>` times (default 12) with the same random numbers; `variants` (comma list, default `less,hd`) can add `more`: one player or dealer item more of every type that still fits (below its maximum, a free slot), which measures items the play rarely holds (in v0.6.5's batch 2 round ends a saw was rare). Their differences are the effect of the change itself, which is what the search compares; calib rows mix it with how the games got there. It prints `CALIB` lines (with the variant, the wins and the times per continuation), so `calibfit` pools them with calib runs.
- Tuning (`tune`): coordinate search over the planner's item weights and item values on batches 2 and 3 (each value tried at x0.5 and x1.5, kept if SCORE improves), all candidates on the same seeds. Check the result on fresh seeds with `compare` before adopting it.

## Explainer

`tools\explain.ps1` shows why the bot plays each move, on a web page made for viewers without a technical background (the page is in German). For every decision:

- the table: the shells in their order (the bot knows them, a human does not), lives, items;
- the move and its risk of losing the batch ("1 von 2.800"), and every other move with its risk, win chance and the game time to the end of the batch;
- why: how the round goes on after the move and after the move to compare with (the best shot whose round ends differently, or today's choice for an older recording), with the dealer's coin flips, medicine and phone as forks, the differences in up to three sentences, and what really happened, as far as the next decision shows it (the player begins every round; when several outcomes fit, the page names only how the round ended);
- how the bot scores the round ends it compares (the terms of the round end curve, as points);
- all possibilities as a tree to fold and unfold, and the planner's own numbers for those who want them.

Badges mark close calls ("fast gleich gut"), wins that are safe either way so that time decides ("Sieg sicher, nur schneller"), decisions past the node budget ("geschätzt": a lower bound) and recorded moves that today's planner would not play ("anders als im Spiel").

```powershell
powershell -ExecutionPolicy Bypass -File tools\explain.ps1 -All
powershell -ExecutionPolicy Bypass -File tools\explain.ps1 -Log testdata\playtests\2026-11-24_autoplay-v0.6.7_normal_x4_actions.jsonl
powershell -ExecutionPolicy Bypass -File tools\explain.ps1 -Live
```

- `-Log` (several: `-Log a.jsonl,b.jsonl`) and `-All` (every `*autoplay*actions*.jsonl` in `testdata/playtests`) write one self-contained page per log to `build\explain\<log>.html` (`-Out` for another folder). Open it with a double click in Firefox, Edge or Chrome (no server, no internet) or pass it on. Every decision is searched again with today's planner and checked against the log; the report counts the decisions with the same move, value, node count and budget cut (`exact`), with the same move only, and with a different move. The recordings of v0.6.7 and v0.6.5 (Double or Nothing) are exact throughout.
- `-Live` follows the newest bot log in `%APPDATA%\Godot\app_userdata\Buckshot Roulette\autoplay\` while a game runs. Open `build\explain\live\index.html` once: it loads every new decision by itself (no server) and shows the newest one unless you step back to an older one. Logs unchanged for two minutes at the start belong to old games and wait until they grow again. Ctrl+C stops it. The game itself still runs with Steam closed (see above); the explainer runs headless with the game exe, like the tests, and starts no bot.

How it works: `shared/planner.gd` has trace hooks (`trace`, null in the game: one null check per call) that report every search, action, outcome and state node to `tools/explain/trace_recorder.gd`. `tree_export.gd` turns a recorded search into the page's data: the batch win chance P and the game time T at every node (every value is exactly D + (1000 - D) * P - 0.02 * T), the line each root move would play, cut to what matters (outcomes reached at least 5 % of the time or moving the value by 0.5 points; about 300 nodes per decision, the played move, the best move and the shots keep their detail first), the comparison move, the differences and the badges. `round_end_terms()` in the planner splits the round end curve into its terms. `events.gd` replays the outcome logs into events, `explainer.gd` reads the logs, checks the decisions and writes the pages, `viewer.html` / `viewer.css` / `viewer.js` are the page (`#selftest` runs its format checks).

## License

The code and documentation in this repository are MIT licensed (see `LICENSE`). Buckshot Roulette itself and all of its code and assets belong to their respective owners.
