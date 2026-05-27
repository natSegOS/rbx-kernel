# FSM

## Purpose

FSM is a hierarchical state machine. It manages a tree of named modes, executes transitions between them, and scopes async work (Rules, Tasks, Providers, OnUpdate) to the active mode's lifetime. Rule uses FSM to structure mode-local reactive behavior.

## Import

```luau
local FSM = require(path.to.FSM)
```

## Types

### `FSM<ContextValue>`
```luau
export type FSM<ContextValue> = {
    Context: ..., Mode: ..., HasMode: ..., GetMode: ...,
    Start: ..., Switch: ..., CanSwitch: ...,
    Current: ..., IsActive: ..., InMode: ..., Path: ...,
    History: ..., SwitchToHistory: ..., ClearHistory: ...,
    Snapshot: ..., Restore: ...,
    OnTransition: ..., WaitForTransition: ...,
    Policy: ..., IsStarted: ..., IsDestroyed: ..., Destroy: ...,
    IsActiveStore: ...,
    ActiveStore: Store.ReadableStore<string>,
    TransitionSignal: Signal.Signal<TransitionEvent>,
}
```
An opaque FSM handle. `ActiveStore` and `TransitionSignal` are readable fields (not methods).

### `Mode<ContextValue>`
```luau
export type Mode<ContextValue> = {
    Name: ..., Parent: ...,
    OnEnter: ..., OnExit: ..., OnUpdate: ...,
    Add: ..., Provide: ..., Guard: ...,
    TaskGroup: ..., Tag: ...,
    IsActive: ..., IsDestroyed: ..., Destroy: ...,
}
```
An opaque mode handle. Configuration methods (`OnEnter`, `OnExit`, `OnUpdate`, `Add`, `Provide`, `Guard`, `Tag`) are chainable.

### `Policy`
```luau
export type Policy = {
    SingleSwitchPerFrame: boolean,   -- default true
    CancelTasksOnExit: boolean,      -- default true
    ExitOrdering: ExitOrdering,      -- default "LeafFirst"
    Deferral: Deferral,              -- default "Queue"
    ErrorPolicy: ErrorHandler.Policy?, -- default nil
    Trace: boolean,                  -- default false
    Tag: string?,                    -- default nil
}
```

### `PartialPolicy`
Same fields as `Policy` but all optional. `fsm:Policy(partial)` and `FSM.New(ctx, partial)` merge `partial` on top of defaults.

### `ExitOrdering`
```luau
export type ExitOrdering = "LeafFirst" | "ParentFirst"
```
Order in which modes are exited during a transition: leaf-to-root (`"LeafFirst"`, default) or root-to-leaf (`"ParentFirst"`).

### `Deferral`
```luau
export type Deferral = "Queue" | "Drop"
```
Behavior when `Switch` is called while a transition is in progress: queue the request (`"Queue"`, default) or drop it (`"Drop"`).

### `TransitionEvent`
```luau
export type TransitionEvent = {
    From: string,
    To: string,
    Reason: string?,
    Data: unknown?,
}
```
Fired on `TransitionSignal` after every transition completes.

### `TransitionFrame`
```luau
export type TransitionFrame = {
    From: string,
    To: string,
    Reason: string?,
    Data: unknown?,
    StartedAt: number,
    Immediate: boolean,
}
```
Passed to `OnEnter` and `OnExit` callbacks.

### `UpdateFrame`
```luau
export type UpdateFrame = {
    Mode: string,
    StartedAt: number,
}
```
Passed to `OnUpdate` callbacks on every step.

### `SwitchOptions`
```luau
export type SwitchOptions = {
    Immediate: boolean?,
    Reason: string?,
    Data: unknown?,
}
```

### `GuardOptions`
```luau
export type GuardOptions = {
    Priority: number?,
    Reason: string?,
    Defer: boolean?,
    Data: unknown?,
}
```

### `Snapshot`
```luau
export type Snapshot = {
    ActivePath: { string },
    History: { [string]: string },
}
```

### `SnapshotOptions`
```luau
export type SnapshotOptions = {
    IncludeHistory: boolean?,
}
```
Reserved for future use; currently has no effect on `Snapshot` behavior.

### `FSMTraceEvent`
```luau
export type FSMTraceEvent = {
    Event: string,
    Tag: string?,
    From: string?,
    To: string?,
}
```

## Public API — Enum Tables

### `FSM.ExitOrdering`
```luau
FSM.ExitOrdering = { LeafFirst = "LeafFirst", ParentFirst = "ParentFirst" }
```

### `FSM.Deferral`
```luau
FSM.Deferral = { Queue = "Queue", Drop = "Drop" }
```

## Public API — Constructors

### `FSM.New<ContextValue>(ctx: Context.Context<ContextValue> | { [any]: any }, opts: PartialPolicy?): FSM<ContextValue>`

Creates a new FSM with the given context and optional partial policy. If `ctx` is a plain table it is wrapped in `Context.Root(ctx)`.

**Usage errors:** `ctx` must be a table or Context. `opts` must pass `ValidatePolicy` if provided.

### `FSM.IsFSM(value: unknown): boolean`

Returns `true` if `value` is a live FSM handle created by this module.

### `FSM.IsMode(value: unknown): boolean`

Returns `true` if `value` is a live Mode handle created by this module.

### `FSM.DefaultPolicy(): Policy`

Returns a copy of the default policy table.

### `FSM.ValidatePolicy(policy: PartialPolicy): (boolean, string?)`

Validates a partial policy table. Returns `(true, nil)` on success or `(false, errorMessage)` on failure. Does not raise.

### `FSM.SetTracer(fn: ((FSMTraceEvent) -> ())?): ()`

Registers a global tracer for FSM lifecycle events (`FSM.Start`, `FSM.Transition`, `FSM.Destroy`). Pass `nil` to remove. Only one tracer is active at a time. Tracer errors route through `ErrorHandler.Protect({ Module = "FSM", Phase = "Trace" })`.

**Usage errors:** `fn` must be a function or nil.

## FSM Instance API

### `fsm:Context(): Context.Context<ContextValue>`

Returns the root context handle passed to `FSM.New`.

**Usage errors:** FSM must not be destroyed.

### `fsm:Mode(name: string, builder: ((mode: Mode<ContextValue>) -> ())?): Mode<ContextValue>`

Returns the named mode handle, creating it if it does not exist. If `builder` is provided, calls `builder(mode)` immediately after creation or retrieval. Chainable via the returned handle.

**Usage errors:** FSM must not be destroyed. `name` must be a non-empty string. `builder` must be a function or nil.

### `fsm:HasMode(name: string): boolean`

Returns `true` if a mode with `name` has been registered.

**Usage errors:** `name` must be a non-empty string.

### `fsm:GetMode(name: string): Mode<ContextValue>?`

Returns the named mode handle, or `nil` if not registered.

**Usage errors:** `name` must be a non-empty string.

### `fsm:Start(name: string): ()`

Validates all guard targets, then enters the initial mode path (all ancestors from root down to `name`), fires `TransitionSignal`, and emits a trace event. Must be called exactly once before any `Switch`.

**Usage errors:** FSM must not be destroyed. FSM must not already be started. `name` must identify a registered mode. All guard `to` targets must be registered modes.

### `fsm:Switch(name: string, opts: SwitchOptions?): ()`

Requests a transition to `name`. By default deferred via `Scheduler.Defer`. If `opts.Immediate = true`, executes the transition synchronously.

- If `Policy.SingleSwitchPerFrame = true` (default): deferred switches collapse — only the last request per frame fires.
- If `Policy.SingleSwitchPerFrame = false`: each deferred request fires independently.

**Gotcha (`SingleSwitchPerFrame`):** When `SingleSwitchPerFrame = true` (the default), calling `Switch` multiple times in the same frame results in **only the last target mode being entered** — all earlier requests are silently discarded. This is intentional for UI and input-driven FSMs where rapid changes should settle to the final state, but it means intermediate states are never entered. If every intermediate state must execute, set `SingleSwitchPerFrame = false` or use immediate switches.
- If called while transitioning: queued per `Policy.Deferral` (`"Queue"` or `"Drop"`).
- No-ops if `name` is already the current leaf mode.

**Usage errors:** FSM must not be destroyed. FSM must be started. `name` must be a registered mode. `opts` must be a table or nil.

### `fsm:CanSwitch(name: string): boolean`

Returns `true` if a switch to `name` is possible — the FSM is started, not destroyed, `name` is registered, and `name` is not the current leaf mode.

### `fsm:Current(): string`

Returns the name of the current leaf mode, or `""` if not started.

### `fsm:IsActive(name: string): boolean`

Returns `true` if `name` is anywhere in the current active path (leaf or any ancestor).

### `fsm:InMode(name: string): boolean`

Returns `true` if `name` is the current leaf mode exactly.

### `fsm:Path(): { string }`

Returns a copy of the current active path, from root to leaf.

### `fsm:History(parentName: string): string?`

Returns the last-exited child of `parentName`, or `nil` if no history entry exists.

### `fsm:SwitchToHistory(parentName: string, opts: SwitchOptions?): ()`

Calls `Switch` with the history target of `parentName`. No-op if no history entry exists.

**Usage errors:** FSM must not be destroyed. FSM must be started.

### `fsm:ClearHistory(parentName: string?): ()`

Clears the history entry for `parentName`. If `parentName` is nil, clears all history entries. Safe on non-destroyed FSMs only.

### `fsm:Snapshot(opts: SnapshotOptions?): Snapshot`

Returns a snapshot of the current active path and history map. The snapshot is a value copy — mutations do not affect FSM state.

### `fsm:Restore(snapshot: Snapshot, opts: SwitchOptions?): ()`

Restores history from `snapshot.History`, then switches to `snapshot.ActivePath`'s leaf via `Switch`. Uses `Reason = "Restore"` and `Data = snapshot` in the transition. No-op if the snapshot leaf is nil or not a registered mode.

**Usage errors:** FSM must not be destroyed. FSM must be started.

### `fsm:OnTransition(fn: (event: TransitionEvent) -> ()): Connection.Connection`

Connects `fn` to `TransitionSignal`. Returns a disconnectable `Connection`. Equivalent to `fsm.TransitionSignal:Connect(fn)`.

**Usage errors:** FSM handle must be valid.

### `fsm:WaitForTransition(): TransitionEvent`

Yields until the next transition fires on `TransitionSignal`. Must be called from a yieldable coroutine.

**Usage errors:** FSM must not be destroyed.

### `fsm:Policy(opts: PartialPolicy): FSM<ContextValue>`

Merges `opts` on top of the current policy. Returns `self` for chaining.

**Gotcha:** Policy changes are only valid before `Start`. Calling `fsm:Policy(...)` after `Start` raises immediately. Set all policy options during FSM setup before calling `fsm:Start`.

**Usage errors:** FSM must not be destroyed. Must not be called after `Start`. `opts` must pass `ValidatePolicy`.

### `fsm:IsStarted(): boolean`

Returns `true` if `Start` has been called.

### `fsm:IsDestroyed(): boolean`

Returns `true` if `Destroy` has been called.

### `fsm:IsActiveStore(name: string): Store.ReadableStore<boolean>`

Returns a readable store that is `true` whenever `name` is in the active path. The store is lazily created on first call. Its value tracks transitions automatically.

**Usage errors:** FSM handle must be valid. `name` must be a non-empty string.

### `fsm:Destroy(): ()`

Marks the FSM as disposing, exits all active modes leaf-to-root, marks all mode records as destroyed, cancels all mode task groups with `Task.Reason.Shutdown`, destroys the `TransitionSignal`, destroys all `IsActiveStore` stores, then marks the FSM as destroyed. Safe to call multiple times (idempotent).

### `fsm.ActiveStore: Store.ReadableStore<string>`

A readable store whose value is the current leaf mode name, or `""` when not started or after destroy.

### `fsm.TransitionSignal: Signal.Signal<TransitionEvent>`

A signal that fires once after each completed transition (including `Start`).

## Mode Instance API

### `mode:Name(): string`

Returns the mode's registry name.

**Usage errors:** Mode handle must be valid.

### `mode:Parent(): Mode<ContextValue>?`

Returns the parent mode handle, or `nil` if this is a root mode.

### `mode:OnEnter(fn: (ctx: Context.Context<ContextValue>, frame: TransitionFrame) -> any): Mode<ContextValue>`

Registers a callback to run when the mode is entered. The callback may return:
- `nil` — no cleanup.
- `() -> ()` — a disposer called on exit.
- `Task<unknown>` — an async task adopted into the mode's task group.

Returns `self` for chaining.

**Usage errors:** Mode must not be destroyed. `fn` must be a function.

### `mode:OnExit(fn: (ctx: Context.Context<ContextValue>, frame: TransitionFrame) -> any): Mode<ContextValue>`

Registers a callback to run synchronously when the mode is exited. Async exit is not supported — if `fn` returns a Task, it is ignored and `ErrorHandler.Report({ Module = "FSM", Phase = "ExitTaskIgnored" })` is called. Returns `self`.

**Gotcha:** Returning a `Task` from `OnExit` does **not** delay the transition or track the task — the transition completes immediately and the task reference is dropped. If you need async cleanup tied to a mode's lifetime, start the cleanup task in `OnEnter` and cancel it via the mode's task group on exit, or use `mode:Add` to register it.

**Usage errors:** Mode must not be destroyed. `fn` must be a function.

### `mode:OnUpdate(fn: (ctx: Context.Context<ContextValue>, dt: number, frame: UpdateFrame) -> ()): Mode<ContextValue>`

Registers a callback connected to `Scheduler.OnStep` while the mode is active. The connection is established on enter and disconnected on exit. Returns `self`.

**Usage errors:** Mode must not be destroyed. `fn` must be a function.

### `mode:Add(resource: any): Mode<ContextValue>`

Registers a resource scoped to this mode's activation:
- **Rule handle**: the rule is enabled (with the mode's context) on enter and disabled on exit. Raises on duplicate.
- **Task handle**: added to the mode's task group.
- **Mode handle**: sets this mode as the parent of the child mode (establishes hierarchy). Raises if the child already has a parent, if a cycle is detected, or if the child belongs to a different FSM.
- **Function**: a factory `(ctx, frame) -> disposer? | Task?` called on enter (and immediately if already active).

**Gotcha:** If you call `mode:Add(factory)` while the mode is already in the active path, the factory fires **immediately and synchronously** — not on the next enter. This means any disposer it returns is registered for the current activation, not a future one. If this is undesirable, set up the factory before calling `fsm:Start`.

Returns `self`.

**Usage errors:** Mode must not be destroyed. Resource must be a Rule, Task, Mode, or function.

### `mode:Provide(providerOrValues: any): Mode<ContextValue>`

Registers a context provider scoped to this mode's activation:
- **Function**: called with `(ctx, frame)` on enter, returns `(values, cleanup?)`. Values are merged into the mode's context layer. Cleanup runs when the mode's context layer is destroyed on exit.
- **Table**: values merged directly into the mode's context layer.

Returns `self`.

**Usage errors:** Mode must not be destroyed. `providerOrValues` must be a function or table.

### `mode:Guard(to: string, guard: Store.ReadableStore<boolean> | (ctx, frame) -> boolean, opts: GuardOptions?): Mode<ContextValue>`

Registers an automatic guard transition while the mode is active:
- **Store guard**: subscribes to the store; triggers `Switch(to)` whenever the store value becomes exactly `true`.
- **Function guard**: evaluated once on enter (sorted by `Priority` desc, insertion order as tiebreaker). If it returns exactly `true`, `Switch(to)` fires immediately (or deferred if `opts.Defer = true`).

`opts.Defer` (boolean): deferred guards use `Scheduler.Defer` instead of `Immediate = true`. `opts.Priority` (number): higher-priority guards are evaluated first (default 0). `opts.Reason` and `opts.Data` are forwarded to the switch.

Returns `self`.

**Usage errors:** Mode must not be destroyed. `to` must be a non-empty string. `guard` must be a Store or function.

### `mode:TaskGroup(): Task.TaskGroup`

Returns the mode's task group, creating it lazily. The group is cancelled with `Task.Reason.ModeExit` on exit (if `Policy.CancelTasksOnExit = true`).

**Usage errors:** Mode handle must be valid.

### `mode:Tag(label: string): Mode<ContextValue>`

Sets a display label for the mode (used by tracers). Returns `self`.

**Usage errors:** Mode must not be destroyed. `label` must be a string.

### `mode:IsActive(): boolean`

Returns `true` if the mode is currently in the FSM's active path.

### `mode:IsDestroyed(): boolean`

Returns `true` if the mode has been destroyed.

### `mode:Destroy(): ()`

Removes the mode from its FSM's registry, destroys all attached rules, destroys the task group, and clears all callbacks and guards. Raises if the mode is currently active (still in the active path). Safe to call on already-destroyed modes (no-op).

**Gotcha:** Calling `mode:Destroy()` while the mode (or any of its ancestors) is in the active path raises immediately. To remove a mode at runtime, first switch the FSM out of that mode, then call `Destroy` from a callback registered after the transition completes (e.g., via `fsm:OnTransition`).

**Usage errors:** Mode must not be active when destroyed.

## Transition Algorithm

A transition from the current leaf to `targetName` follows this sequence:

1. **Mark transitioning** — `Transitioning = true`.
2. **Compute paths** — `fromPath` (current active path), `toPath` (ancestor chain of `targetName`).
3. **Find LCA** — lowest common ancestor index between the two paths.
4. **Build frame** — `TransitionFrame` with `From`, `To`, `Reason`, `Data`, `StartedAt`, `Immediate`.
5. **Exit below LCA** — exit each mode from `fromPath[lcaIdx+1..]` in leaf-first order (or parent-first if `ExitOrdering = "ParentFirst"`).
6. **Update history** — for each exited mode, record it as the last child of its parent in `HistoryMap`.
7. **Set active path** — `ActivePath = toPath`, `ActiveStore` updated.
8. **Update IsActiveStores** — diff from/to paths and update reactive stores.
9. **Enter below LCA** — enter each mode from `toPath[lcaIdx+1..]` in parent-to-leaf order.
10. **Fire TransitionSignal** — emit `TransitionEvent`.
11. **Unmark** — `Transitioning = false`.
12. **Drain queue** — process any queued switch requests (if `Deferral = "Queue"`).

## Mode Enter Sequence

When a mode is entered:
1. Run each registered `Provide` function to collect context values and cleanups.
2. Create a child context layer from the parent FSM context with the collected values.
3. Run `OnEnter` callbacks; collect disposers and adopt Task returns into the task group.
4. Run `Add`ed factory functions; collect disposers and adopt Task returns.
5. Enable all attached Rules with the mode context.
6. Connect `OnUpdate` callbacks to `Scheduler.OnStep`.
7. Subscribe to Store guards.
8. Evaluate function guards by priority (descending); fire the first that returns exactly `true`.

## Mode Exit Sequence

When a mode is exited:
1. Disconnect all `OnUpdate` connections.
2. Disconnect all Store guard subscription connections.
3. Run `OnExit` callbacks synchronously; run any returned disposers.
4. Run `ActiveDisposers` (collected from OnEnter / factory returns) via `ErrorHandler.Protect`.
5. Disable all attached Rules.
6. Cancel mode task group (if `Policy.CancelTasksOnExit = true`).
7. Destroy the mode's context layer.

## Hierarchy

Modes form a tree via `mode:Add(childMode)`. The hierarchy determines which modes are entered/exited during a transition: only modes below the LCA of `fromPath` and `toPath` change. Modes at or above the LCA remain active. Hierarchy can be set explicitly via `mode:Add(child)` or inferred from dot-separated names (`"parent.child"` implies a parent named `"parent"` if it is registered).

## History

On exit, each mode's name is stored under its parent in `HistoryMap`. `SwitchToHistory(parentName)` switches to the last-exited child of `parentName`. History entries persist until cleared with `ClearHistory`.

## Error behavior

- `OnEnter` errors route through `handleFSMError` → `ErrorHandler.Report({ Module = "FSM", Phase = "Enter", ... })` using `Policy.ErrorPolicy`.
- `OnExit` errors route through the same with `Phase = "Exit"`.
- `OnExit` returning a Task is ignored; `Phase = "ExitTaskIgnored"` is reported.
- `OnExit` returning a disposer function: the disposer runs via `ErrorHandler.Protect({ ..., Phase = "ExitDisposer" })`.
- `Provide` function errors: `Phase = "Provide"`.
- `Add`ed factory errors: `Phase = "Factory"`.
- `OnUpdate` setup errors: `Phase = "Update"`. Per-step update errors: `Phase = "Update"`.
- Store guard `Subscribe` errors: `Phase = "Guard"`.
- Function guard evaluation errors: `Phase = "Guard"`.
- Provider cleanup errors: `Phase = "ProvideCleanup"`.
- Tracer errors: `Phase = "Trace"`.
- Configuration method calls on a destroyed FSM or mode raise immediately.
- `Switch` on a non-started FSM raises immediately.

## Scheduler behavior

- Deferred `Switch` (default) uses `Scheduler.Defer`.
- `SingleSwitchPerFrame = true` (default): all deferred switches within the same frame collapse to the last one.
- `Deferred` function guards use `Scheduler.Defer`.
- `OnUpdate` uses `Scheduler.OnStep`.

## Cancellation behavior

- On mode exit, the mode's task group is cancelled with `Task.Reason.ModeExit` if `Policy.CancelTasksOnExit = true` (default).
- On `Destroy`, all mode task groups are cancelled with `Task.Reason.Shutdown`.
- Async `OnExit` is not supported — tasks returned from `OnExit` are ignored (not cancelled, just not tracked).

## Lifecycle behavior

- Call order: `FSM.New(ctx)` → `:Mode(...)` / `:Mode(...):OnEnter(...)` etc. → `:Start(initialMode)` → `:Switch(...)` → `:Destroy()`.
- Policy can only be changed before `Start`.
- Mode hierarchy (via `:Add(child)`) can be set any time before `Start`.
- A mode can be used (`:OnEnter` etc.) after `Start` as long as it is not currently active and not destroyed.
- `Destroy` is idempotent. Calling it while disposing (during another `Destroy`) is a no-op.
- Mode `Destroy` raises if the mode is currently active.

## Parallel Luau

FSM's internal state — the mode registry, active path, history map, transition queue, and `IsActiveStore` table — is stored in module-level tables. **All FSM API calls must be made from the serial (main-thread) phase.**

`fsm:Switch` by default dispatches via `Scheduler.Defer`. `Scheduler.Defer` is permitted from a parallel phase, but the transition itself executes on the main thread. `opts.Immediate = true` makes the transition synchronous — never call it from a parallel phase, as it would execute mode enter/exit callbacks (which touch DataModel state) from within a parallel coroutine.

`OnUpdate` callbacks are connected to `Scheduler.OnStep` (backed by `RunService.Heartbeat`), which fires on the main thread. No `OnUpdate` callback ever runs in a parallel phase.

`FSM.SetTracer` mutates module-level state and must be called from the serial phase only.

**Gotcha — each Actor has its own FSM module instance:** In a Roblox game using Parallel Luau with Actors, each Actor has an isolated require cache. An FSM created in one Actor cannot be shared with or observed from another Actor. All FSM state, transitions, and mode callbacks are local to the creating Actor.

**Gotcha — deferred `Switch` from a parallel phase:** Calling `fsm:Switch(name)` (non-immediate) from a parallel coroutine is technically permitted because `Scheduler.Defer` is safe from parallel, but the resulting transition reads and writes module-level FSM state on the main thread. If another `Switch` fires before the deferred one executes, `SingleSwitchPerFrame` may collapse both into the later request.

## Nil behavior

`Reason` and `Data` in `SwitchOptions`, `GuardOptions`, and frames may be `nil`. Guard functions receiving a `nil` context value are called with the current context. `Snapshot.ActivePath` may be empty; `Restore` with an empty path is a no-op.

## Not implemented / intentionally omitted

- Async `OnExit`: OnExit is always synchronous. Task returns are ignored.
- Per-mode error policy override: all modes share the FSM's `Policy.ErrorPolicy`.
- Parallel regions (multiple simultaneous leaf modes).
- Timed auto-transitions: use a Rule with a `Throttle` or `Task.Delay` inside a factory instead.

## Example

```luau
local FSM = require(path.to.FSM)
local Rule = require(path.to.Rule)
local Signal = require(path.to.Signal)
local Task = require(path.to.Task)

local jumpSignal = Signal.New()

local fsm = FSM.New({ lives = 3 })

local idle = fsm:Mode("idle")
    :OnEnter(function(ctx, frame)
        print("entered idle from", frame.From)
    end)

local jumping = fsm:Mode("jumping")
    :OnEnter(function(ctx, frame)
        return Task.Start(function(token)
            local ok = Task.Sleep(0.6, token)
            if ok then
                fsm:Switch("idle")
            end
        end)
    end)

idle:Guard("jumping", jumpSignal:Filter(function() return true end):Map(function() return true end))

-- Or a Store guard:
local canJump = Store.Value(true)
idle:Guard("jumping", canJump, { Reason = "StoreGuardFired" })

-- Hierarchy: aerial is a parent of jumping and falling
local aerial = fsm:Mode("aerial")
local jump2 = fsm:Mode("aerial.jump")  -- dot-name implies aerial is parent
jump2:Add(aerial)  -- or explicit: aerial:Add(jump2) is equivalent

fsm:Start("idle")

fsm:Switch("jumping", { Reason = "PlayerInput" })

-- Reactive membership
local isJumping = fsm:IsActiveStore("jumping")
-- isJumping:Get() returns true while in jumping

-- Snapshot / restore
local snap = fsm:Snapshot()
-- ...later:
fsm:Restore(snap, { Immediate = true })

-- Cleanup
fsm:Destroy()
```
