# Documentation

These pages explain how the code works, with diagrams, for anyone who wants to understand or change it. How to install and use the mods is in the [README](../README.md); the recorded games are described in [testdata/README.md](../testdata/README.md).

| Page | Read it to learn |
|---|---|
| [Architecture](architecture.md) | how the three mods are built from `mods/` and `shared/`, how a bot follows the game's scenes and input phases, and what one decision looks like from reading the state to the log line |
| [Planner](planner.md) | how the bot picks a move: the Expectimax search over the current round, how a round end is scored, what time costs, the node budget and the fallback searches, and the current fit in numbers |
| [Game model](game-model.md) | the rules as the bot models them: batches and rounds, the turn loop with handcuffs, the items, the dealer's decisions and the state Dictionary |
| [Tools](tools.md) | the headless tests, the recorded games and how they are replayed, the simulator's modes, the explainer, and how to check a change to the planner |

## Overview

Each box is one page; the arrows are the main data paths.

```mermaid
flowchart LR
  G["the running game"]
  subgraph ARCH["architecture.md"]
    SR["state_reader.gd"]
    BD["bot_driver.gd"]
  end
  subgraph PLAN["planner.md"]
    PO["autoplay_policy.gd"]
    PL["planner.gd"]
  end
  subgraph MODEL["game-model.md"]
    GM["game_model.gd"]
    DM["dealer_model.gd"]
  end
  subgraph TOOLS["tools.md"]
    LOG["action logs<br/>recorded in testdata/playtests"]
    T["tests/run_tests.gd"]
    S["tests/simulate.gd"]
    E["tools/explain"]
  end
  G -->|reads| SR
  SR --> BD
  BD -->|asks| PO
  PO --> PL
  PL --> GM
  PL --> DM
  BD -->|acts| G
  BD -->|writes| LOG
  LOG -->|replay| T
  LOG --> E
  GM --> S
  DM --> S
  PL --> S
  PL --> E
```

The bot reads the game state through `state_reader.gd` and acts through the game's own functions in `bot_driver.gd`; everything below the policy works on plain Dictionaries, so the tests, the simulator and the explainer run the same code headless, without a game scene.

## Keeping the docs current

The pages name files, functions and constants instead of line numbers, and they leave out numbers that change with every version, except where a section lists them on purpose: [The current fit in numbers](planner.md#the-current-fit-in-numbers) holds the fitted values of the current version and has to follow every refit. When a change makes a statement or a diagram wrong, fix the page in the same change.
