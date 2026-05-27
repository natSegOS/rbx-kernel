# rbx-coreapi

A composable reactive kernel for Roblox. Nine `--!strict` Luau modules covering the core patterns of structured game development: typed events, reactive state, async tasks, effect runners, hierarchical state machines, and scoped dependency injection.

Each module can be used independently, or together as a cohesive system.

---

## Modules

| Module | Purpose |
|---|---|
| **Signal** | Typed event streams with operators — `Map`, `Filter`, `Scan`, `Debounce`, `MergeMap`, `SwitchMap`, combinators, replay |
| **Store** | Reactive state — derived stores, batching, history (undo/redo), `Combine`, `Match`, `Snapshot`/`Restore` |
| **Task** | Single-value async primitive — cancellation tokens, `Retry` with backoff, `All`, `Race`, `Any`, `Timeout`, `AllSettled` |
| **Rule** | Reactive effect runner — signal → guard → debounce/throttle/cooldown → concurrency policy → async effect |
| **FSM** | Hierarchical state machine — mode-scoped Rules, Tasks, Context, history, `Snapshot`/`Restore` |
| **Context** | Scoped dependency injection — typed keys, lazy providers, child layers, read-only views |
| **Scheduler** | Centralized timing — `Defer`, `Delay`, `OnStep`, driver injection for testing and simulation |
| **ErrorHandler** | Global callback error routing — `Throw`, `Warn`, `Swallow`, `Collect`; structured `ErrorInfo`; `Protect` wraps pcall |
| **Connection** | Opaque single-use cleanup handle returned by every subscription API |

---

## Getting it

### Option A — Copy the source

Clone or download this repo and copy the `src/` folder into your project. Then require any module using its full path:

```luau
local Signal  = require(path.to.rbx_coreapi.Signal)
local Store   = require(path.to.rbx_coreapi.Store)
local Task    = require(path.to.rbx_coreapi.Task)
local FSM     = require(path.to.rbx_coreapi.FSM)
```

### Option B — Roblox model

Download `rbx-coreapi.rbxm` from the Releases tab on GitHub and drag it into `ReplicatedStorage` (or wherever you keep shared modules) in Studio.

### Option C — Rojo (if you use it)

A `default.project.json` is included. Run `rojo build --output rbx-coreapi.rbxm` to build the model yourself from source.

---

## Quick example

```luau
local Signal = require(path.Signal)
local Store  = require(path.Store)
local Task   = require(path.Task)
local FSM    = require(path.FSM)
local Rule   = require(path.Rule)

-- Reactive state
local health = Store.Value(100)
local stamina = Store.Value(100)

-- Event streams
local jumped   = Signal.New()
local attacked = Signal.New()

-- State machine
local fsm = FSM.New({ health = health, stamina = stamina })

fsm:Mode("alive")
    :Guard("dead", health:Map(function(h) return h <= 0 end))

fsm:Mode("alive.idle")
    :Add(Rule.New("JumpListener")
        :On(jumped)
        :When(stamina:Map(function(s) return s >= 20 end))
        :Run(function(ctx, _, frame)
            stamina:Update(function(s) return s - 20 end)
            return Task.Start(function(token)
                Task.Sleep(0.5, token)
                fsm:Switch("alive.idle")
            end)
        end)
        :Policy({ Concurrency = Rule.Concurrency.Exhaust })
    )

fsm:Mode("dead")
    :OnEnter(function(ctx, frame)
        print("Game over. Previous state:", frame.From)
    end)

fsm:Start("alive.idle")
```

---

## Documentation

Full API reference with examples and gotchas for every method: [`docs/`](docs/)

---

## Contributing

This is an early open-source release. Feedback, bug reports, and pull requests are welcome.

See [`practices/`](practices/) for the architectural constitution and coding conventions that govern the kernel.

**What's most useful right now:**
- Using the library in a real project and reporting friction points or edge cases
- Writing examples for common Roblox patterns (inventory systems, combat, UI managers)
- Feedback on API naming and ergonomics
- Ideas for additional operators, combinators, or modules

Open an issue or post on the [DevForum thread](https://devforum.roblox.com) with questions or suggestions.
