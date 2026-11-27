# Game model: the rules as the bot sees them

This page describes how the repository models Buckshot Roulette: the structure of a game, how turns pass, what each item does, how the dealer decides, and the state Dictionary all of this works on. Read it before you change a rule, add an item or touch the dealer model, or when a replay test fails. The search that uses the model is in [planner](planner.md), the place of the model among the mods and tools in [architecture](architecture.md).

## Why there is a model

The planner searches the player's moves and every way the dealer can answer them, so it needs the rules as pure functions: a state Dictionary goes in, every possible outcome comes out with its probability, and no game object is touched. [shared/game_model.gd](../shared/game_model.gd) covers the player's moves and the shot, [shared/dealer_model.gd](../shared/dealer_model.gd) the dealer's turns. As they touch no game object, the same functions drive the simulator ([tests/simulate.gd](../tests/simulate.gd)) and the tests ([tests/run_tests.gd](../tests/run_tests.gd)), which run headless with the game exe ([README: Tests and simulation](../README.md#tests-and-simulation)); the replay tests check the model against recorded games. Both files are independent implementations of the game's observable rules, written for this project; the repository contains no game code (see the note at the top of [README.md](../README.md)).

```mermaid
flowchart TD
  Snap["state_reader.gd snapshot()<br/>of the running game"] -->|logged| Rec["recorded action logs<br/>testdata/playtests"]
  Snap -->|AutoPlay| From["game_model.gd from_snapshot()"]
  Rec -->|replay tests| From
  From --> St["model state"]
  Sim["simulate.gd<br/>builds each round itself"] --> St
  St --> Act["apply_player_action()"]
  Act --> Res["dealer_model.gd resolve()"]
  Res --> Outs["outcomes with p, state and log"]
  Outs -->|search| Plan["planner.gd"]
  Outs -->|draw one| Sim
  Outs -->|compare| Cmp["comparable() against<br/>the next recorded decision"]
  Rec -->|next decision| Cmp
```

## A game as modelled

The model covers one round. The game reports the current round config in the snapshot (`round_cfg`) and the size of the next handout (`next_round_items`); for whole batches of the normal game and for Double or Nothing cycles the simulator rebuilds the structure with `BATCHES`, `_don_batch()` and `_hand_out()` in [tests/simulate.gd](../tests/simulate.gd). Batch and round numbers in the snapshot are 0-based, so batch 3 is `batch` 2.

**Batches and rounds.** `BATCHES` holds the three batches of the normal game. Every round loads a fixed number of lives and blanks; after round 4 its config repeats.

| Batch | HP | Shells in rounds 0 to 4, live / blank | Items per round and side |
|---|---|---|---|
| 1 | 2 | 1/2, 3/2, 3/2, 3/3, 5/2 | 0 |
| 2 | 4 | 1/1, 2/2, 3/2, 3/3, 5/2 | 2 |
| 3, the final showdown | 6 | 1/2, 4/4, 3/2, 4/2, 5/3 | 4 |

**Round start.** Both sides get the same number of items. Each item is drawn uniformly from the item types that side holds fewer of than their maximum (see [Items](#items)); a side has 8 slots, and what does not fit is lost. In round 0 of a batch with 2 HP the simulator leaves the saw out of the pool. Then the shells are shuffled; nobody is cuffed, the barrel is not sawed and the dealer knows no shell. The player begins every round: the simulator sets `turn` to "player" at each round start, and the planner's round end scoring builds on it ([planner](planner.md)). In the simulator HP, items and cut wires carry over from round to round, and a batch starts with both sides on its HP, without items and with intact wires.

**The final showdown wire.** `final_showdown` is true in batch 3 of the normal game. After every live hit, `_wire_check()` cuts the wire of a side that is now on 1 or 2 HP and sets its HP to 1; from then on `heal()` gives that side nothing. A hit that takes a side straight to 0 HP kills it.

**End of a round and of a batch.** When the last shell leaves the shotgun, by a shot or a beer, and both sides are still alive, `end_round()` sets `result` to "round_over" and takes off all cuffs; a shot that takes a side to 0 HP ends the batch instead, also on the last shell. A batch ends when a side reaches 0 HP: `result` becomes "dealer_dead" or "player_dead" (the player can also die of expired medicine). In the normal game a death restarts the same batch at round 0 with full HP, which is what the replay tests expect; in the final showdown the way back leads through heaven, where the bot presses Retry ([README: What the bots handle on their own](../README.md#what-the-bots-handle-on-their-own)). The simulator counts a death as a lost batch.

**Double or Nothing.** `endless` is true, and a cycle has three random batches. `_don_batch()` follows `RoundManager.GenerateRandomBatches`: per round 2 to 8 shells with `live = max(1, total / 2)` and 2 to 5 items, and an HP of 2 to 4 (drawn per round, only round 0's value counts). There is no final showdown and no wire. Four more item types drop and the maxima are lower, the dealer deduces shells and flips by majority (see [The dealer model](#the-dealer-model)), and a death loses everything. After a won cycle the bot doubles or takes the money ([shared/don_rule.gd](../shared/don_rule.gd)).

```mermaid
flowchart TD
  BS["Batch starts<br/>both sides on the batch HP"] --> RC["Round config<br/>rounds 0 to 4, then round 4 again"]
  RC --> HO["Handout to both sides<br/>uniform over types below their maximum, 8 slots"]
  HO --> SH["Shells shuffled<br/>no cuffs, barrel not sawed, dealer knows no shell"]
  SH --> TL["Turn loop, the player begins"]
  TL -->|last shell gone| RO["Round over<br/>HP, items and wires carry over"]
  RO --> RC
  TL -->|dealer on 0 HP| WON["Batch won"]
  TL -->|player on 0 HP| LOST["Batch lost"]
  WON --> NX["Next batch<br/>after three, the ending or the DoN question"]
  NX --> BS
  LOST -->|normal game| BS
```

## The turn loop

`shoot()` in [shared/game_model.gd](../shared/game_model.gd) fires the chamber shell and then decides who plays next.

- A live takes 1 HP from its target, 2 with the saw (`damage()`), never below 0; then the wire check runs. A blank does nothing. After every shot, by either side, `sawed` is false again.
- A blank at yourself keeps the turn. Every other shot passes it.
- The player's items keep the turn; a beer ejects the chamber shell without firing it. The dealer uses his items inside his turn, before his one shot.
- Handcuffs: when the turn would pass to a cuffed side, the first check skips that side and sets its `player_breaks_next` or `dealer_breaks_next` flag, so the shooter plays again; the second check takes the cuffs off and the side plays. A cuffed side misses exactly one turn, and a blank at yourself is no check. One quirk is kept: after the dealer breaks free, `dealer_breaks_next` stays true until the player's next handcuffs or the round end reset it.
- The last shell: once the shotgun is empty, after a shot or a beer, the round is over, whoever would play next. The bot knows every shell from the snapshot; the dealer always knows the last one.

```mermaid
flowchart TD
  PT["Player's turn"] -->|item| PT
  PT -->|beer on last shell| RO["Round over<br/>all cuffs off"]
  PT -->|shot| PS["Player's shot"]
  PS -->|someone on 0 HP| BO["Batch over"]
  PT -->|medicine at 1 HP| BO
  PS -->|last shell, both alive| RO
  PS -->|blank at himself| PT
  PS -->|other shot| DC{"Dealer cuffed?"}
  DC -->|no| DT["Dealer's turn<br/>items, then one shot"]
  DC -->|first check| DS["Dealer skips this turn"]
  DS --> PT
  DC -->|second check| DF["Dealer breaks free"]
  DF --> DT
  DT -->|someone on 0 HP| BO
  DT -->|last shell, both alive| RO
  DT -->|blank at himself| DT
  DT -->|other shot| PC{"Player cuffed?"}
  PC -->|no| PT
  PC -->|first check| PK["Player skips this turn"]
  PK --> DT
  PC -->|second check| PF["Player breaks free"]
  PF --> PT
```

## Items

The names are the item constants of [shared/game_model.gd](../shared/game_model.gd), `ITEM_HANDSAW` to `ITEM_INVERTER`. The maxima per side are `ITEM_MAX_NORMAL` and `ITEM_MAX_DON` in [shared/planner.gd](../shared/planner.gd) ([tests/simulate.gd](../tests/simulate.gd) holds the same values in `ITEM_MAX` and `ITEM_MAX_DON`; change both together); in the normal game only the first five types drop.

| Item | Max, normal / DoN | Effect as modelled |
|---|---|---|
| handsaw | 8 / 3 | `sawed`: the next shot does 2 damage. Not usable while `sawed`. |
| magnifying glass | 8 / 3 | No change for the player, who knows every shell. The dealer learns the chamber. |
| beer | 8 / 2 | Ejects the chamber shell; an empty shotgun ends the round. |
| cigarettes | 2 / 1 | +1 HP up to `max_hp`, nothing once the wire is cut. |
| handcuffs | 8 / 1 | The other side misses one turn. The player cannot use them while the dealer is cuffed. |
| expired medicine | DoN only, 1 | 50 %: +2 HP up to `max_hp`. 50 %: -1 HP; the player dies at 0. The dealer never takes it on 1 HP. |
| burner phone | DoN only, 1 | No change for the player. The dealer learns one of the later shells. |
| adrenaline | DoN only, 2 | Take one item of the other side and use it at once. The player can take any dealer item but adrenaline, if it is usable now. |
| inverter | DoN only, 8 | Swaps the chamber shell between live and blank. |

`player_actions()` offers both shots, each usable item type once and, with adrenaline, one steal per dealer item type it can take. The player's magnifying glass and burner phone change nothing; the planner uses them only to free a slot or to change what the dealer steals ([planner](planner.md)).

## The dealer model

[shared/dealer_model.gd](../shared/dealer_model.gd) turns the dealer's turn into branches: every random point (a coin flip, the medicine, the shell his phone shows) becomes a branch with its probability. `resolve()` plays dealer turns until it is the player's turn again or the round or batch is over, including the extra turns after a blank at himself or while the player is cuffed, and merges outcomes that end in the same state (`_merge()`).

**What he knows.** Every turn starts with an empty context in `dealer_turn()`: no known chamber, no target. He learns the chamber with a magnifying glass, always when only one shell is left, and in Double or Nothing when `figure_out_shell()` can deduce it: his phone showed him the chamber, or the shells he has not seen are all live or all blank. A known chamber sets his target: the player for a live, himself for a blank. What the phone showed him is kept in the state (`dealer_known`, one flag per shell) and moves with the shells, since `eject()` drops the first flag with the first shell.

**Which item he takes.** He goes through his items in table order, the order of `items_dealer` (which [shared/state_reader.gd](../shared/state_reader.gd) keeps as the order he checks them), and takes the first one whose condition holds. After each item he starts over with what he knows now; when nothing fits, he shoots.

The rows below are not a ranking: for each item, in the order of `items_dealer` (then the player's items with adrenaline), only that item's own condition is checked.

| Item | He takes it when |
|---|---|
| magnifying glass | he does not know the chamber and more than one shell is left |
| cigarettes | his HP is below `max_hp`, also with his wire cut, when they heal nothing |
| expired medicine | his HP is below `max_hp` and not 1, he holds no cigarettes and has taken no medicine this turn |
| beer | he does not know a live in the chamber and more than one shell is left |
| handcuffs | the player is not cuffed and more than one shell is left |
| handsaw | the barrel is not sawed and he knows a live in the chamber |
| burner phone | more than two shells are left; each later shell is shown with the same chance |
| inverter | he knows a blank in the chamber; it becomes a live and he targets the player |

**Coin flips.** `coin_flip()` is 50/50 in the normal game. In Double or Nothing the majority of the remaining shells decides (more lives: the player, more blanks: himself); a tie is 50/50. He flips for the target when he shoots without one. When no item fits while he holds a saw (or can steal one), has not sawed yet and does not know the chamber, one flip decides between saw and shoot the player, or no saw and shoot himself.

**Stealing with adrenaline.** While he holds adrenaline, the player's items join the candidates after his own, in the player's table order, so when none of his own items fits he steals the first player item that does. A steal uses up his adrenaline and the player's item and works like his own item. Adrenaline itself has no condition, so he never takes it.

**Stale knowledge after a beer.** In the normal game a beer does not reset what he knows. Since he drinks only when he does not know a live in the chamber, what he still knows is a blank: he uses no further magnifier and keeps himself as the target, unless only one shell is left. The `beer bug:` unit checks rebuild such a turn from a manual game (the "dealer bug" row in [testdata/README.md](../testdata/README.md)). In Double or Nothing a beer clears the turn context's `known` and `known_shell` (set up in `dealer_turn()`); the target he picked before stays set.

```mermaid
flowchart TD
  T0["Dealer's turn starts<br/>no known chamber, no target"] --> E{"Shotgun empty?"}
  E -->|yes| RO["Round over"]
  E -->|no| K["Learns the chamber if it is the last shell<br/>or, in DoN, if figure_out_shell()"]
  K --> F{"First item in table order<br/>whose condition holds?"}
  F -->|found| U["Uses it, or steals it<br/>with adrenaline"]
  U -->|again| E
  F -->|none| S{"Saw at hand, not sawed yet,<br/>chamber unknown?"}
  S -->|yes| CF1["coin_flip()"]
  CF1 -->|saw| SW["Saw on, target the player"]
  SW --> U
  CF1 -->|no saw| ME["Target himself"]
  S -->|no| TK{"Target set?"}
  TK -->|no| CF2["coin_flip()<br/>himself or the player"]
  TK -->|yes| SHOT["One shot at the target"]
  ME --> SHOT
  CF2 --> SHOT
```

## The state

A model state is a plain Dictionary. `from_snapshot()` builds it from `snapshot()` in [shared/state_reader.gd](../shared/state_reader.gd) at the start of a player turn; the simulator and the tests build it directly.

| Key | From the snapshot | Meaning |
|---|---|---|
| `shells` | `shells` | "live" or "blank", index 0 is the chamber |
| `hp_player`, `hp_dealer`, `max_hp` | `hp.player`, `hp.dealer`, `hp.max` | HP now, and the batch's starting HP |
| `items_player`, `items_dealer` | the names in `items.player`, `items.dealer` | item names in table order |
| `player_cuffed`, `player_breaks_next` | `cuffs.player`, `cuffs.player_breaks_free_next` | cuffed, and free at the next check |
| `dealer_cuffed`, `dealer_breaks_next` | `cuffs.dealer`, `cuffs.dealer_breaks_free_next` | the same for the dealer |
| `sawed` | `sawed` | the next shot does 2 damage |
| `final_showdown` | `batch` is 2 and not `endless` | the wire rule applies |
| `wire_player`, `wire_dealer` | `wire_cut.player`, `wire_cut.dealer` | wire cut, no more healing |
| `endless` | `endless` | Double or Nothing |
| `dealer_known` | `dealer_known_shells` | per shell: the dealer's phone showed it |
| `turn` | always "player" | "player" or "dealer" |
| `result` | always "" | "", "round_over", "dealer_dead" or "player_dead" |

- `next_round_items` from the snapshot goes to the planner, not into the state. The planner adds its own `seq_start` flag to the states it searches.
- An outcome is `{"p", "state", "log"}`. `apply_player_action()` returns one, or two for expired medicine; a state with `turn` "dealer" goes on through `resolve()`. `apply_player_action()` and `dealer_turn()` work on copies (`copy()` is deep), while `shoot()`, `heal()`, `eject()` and `end_round()` change the state they get.
- The `log` texts are read in two places: `dealer_seconds()` in the planner counts the dealer's shots (lines with "shoots") and items (lines starting with "dealer uses" or "dealer steals"), and [tools/explain/events.gd](../tools/explain/events.gd) replays every text, such as "player shoots dealer" or "dealer coin flip: saw", as events; change them together.
- `comparable()` lists what the replay tests compare: shells, both HP, both item lists (the player's sorted), both cuffs, `sawed` and both wires. Break flags, `dealer_known`, `turn` and `result` are not part of it.

## Where the rules are tested

The unit and edge-case tests in [tests/run_tests.gd](../tests/run_tests.gd) are named after the rule they check:

| Rule | Checks |
|---|---|
| Who plays after a shot | `blank on self keeps the turn`, `live on dealer: -1 and dealer's turn` |
| Handcuffs | `cuffed dealer: first check skips him`, `cuffed dealer: second check frees him`, `edge: cuffed player skips one turn, then plays free` |
| Saw | `saw: 2 damage, then reset`, `edge: dealer saws before a known live` |
| Wire | `wire: 3 -> 2 -> cut, HP 1`, `wire: no healing`, `edge: player wire cut at <= 2 HP, HP set to 1` |
| Round end | `edge: round end clears all cuffs`, `edge: beer on the last shell ends the round` |
| Medicine | `medicine: two branches 50/50`, `medicine at 1 HP: one branch is death` |
| Dealer's table order, stale knowledge | the `cuffs-beer-cigs:` and `beer bug:` checks |
| Last shell, coin flip, steal | `last live: dealer shoots the player`, `edge: dealer coin-flips himself dead half the time`, `edge: dealer steals the player's saw` |

The replay tests take every player decision of the recorded action logs in `testdata/playtests` through `apply_player_action()` and `resolve()`. One outcome must match the next recorded decision in `comparable()`, at the player's turn; if that decision is in a new round, one outcome must have the result that explains it. See [README: Tests and simulation](../README.md#tests-and-simulation) for how to run them, [testdata/README.md](../testdata/README.md) for the recordings and [tools](tools.md) for the scripts.
