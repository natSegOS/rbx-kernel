# rbx-coreapi

A composable reactive kernel for Roblox — nine typed modules for signals, state, async tasks, effect runners, hierarchical state machines, and dependency injection.

---

## Modules

### Foundation

- [**ErrorHandler**](ErrorHandler.md) — Global error routing policy (`Throw` / `Warn` / `Swallow` / `Collect`). Bottom of the dependency stack; all other modules route callback failures through it.
- [**Connection**](Connection.md) — Opaque single-use cleanup handle. Every subscription API returns one.
- [**Scheduler**](Scheduler.md) — Centralized timing (`Defer`, `Delay`, `Cancel`, `Now`, `OnStep`) with driver injection for testing.

### Reactive primitives

- [**Signal**](Signal.md) — Typed event streams. Operators: `Map`, `Filter`, `Scan`, `Debounce`, `Throttle`, `MergeMap`, `SwitchMap`, `Take`, `Skip`, `BufferCount`, and more. Combinators: `Merge`, `Zip`, `Race`, `Sequence`.
- [**Store**](Store.md) — Reactive state. Value stores, derived stores, const stores, batching, undo/redo history, `Combine`, `Match`, `Snapshot`/`Restore`, `Transaction`.

### Async

- [**Task**](Task.md) — Single-value async primitive with cancellation tokens. Combinators: `All`, `Race`, `Any`, `AllSettled`, `Timeout`. Utilities: `Retry` (fixed or exponential backoff), `Sleep`, `FromRoblox`, `Group`.

### Structure

- [**Context**](Context.md) — Scoped dependency injection. Typed keys, child layers, lazy providers, read-only views. Used by Rule and FSM to pass capabilities to callbacks.
- [**Rule**](Rule.md) — Reactive effect runner. Binds a signal to an effect through an admission pipeline: guard → debounce → throttle → cooldown → concurrency policy. Effect can return a disposer or a Task.
- [**FSM**](FSM.md) — Hierarchical state machine. Modes form a parent/child tree. Transitions use LCA to determine which modes enter and exit. Mode-scoped Rules, Tasks, Context layers, history, `Snapshot`/`Restore`.

---

## Getting started

### Install

Download `rbx-coreapi.rbxm` from the [GitHub Releases page](https://github.com/your-username/rbx-coreapi/releases) and place it in `ReplicatedStorage`. Or copy `src/` directly into your project.

### Require

```luau
local Signal  = require(game.ReplicatedStorage.rbx_coreapi.Signal)
local Store   = require(game.ReplicatedStorage.rbx_coreapi.Store)
local Task    = require(game.ReplicatedStorage.rbx_coreapi.Task)
local FSM     = require(game.ReplicatedStorage.rbx_coreapi.FSM)
local Rule    = require(game.ReplicatedStorage.rbx_coreapi.Rule)
local Context = require(game.ReplicatedStorage.rbx_coreapi.Context)
```

---

## Dependency order

The modules form a layered hierarchy. Lower layers have no knowledge of higher ones.

```
FSM
 └─ Rule
     └─ Context, Task, Signal, Store, Scheduler, ErrorHandler, Connection
         └─ ErrorHandler, Connection (bottom)
```

You can use any module without the ones above it. `Signal` and `Store` have no dependency on `Task`, `Rule`, or `FSM`.

---

## Design notes

- **`--!strict` throughout.** Every public API is fully typed. Generic parameters flow through operators and combinators.
- **Single error routing point.** All callback failures go through `ErrorHandler`. Switch from `Throw` to `Collect` globally for tests; set a `Reporter` to send errors to analytics.
- **No implicit globals.** `Scheduler` is the only module that calls `task.*` or `time()`. Swap its driver in tests so nothing touches real timers.
- **Parallel Luau awareness.** Every module documents which calls are safe from a parallel-phase coroutine and which are not.
