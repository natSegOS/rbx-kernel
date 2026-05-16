# FSM API Reference

`FSM` is the Kernel module for hierarchical finite-state-machine lifecycle and transitions.

Place this module at:

```text
ReplicatedStorage/Shared/Kernel/FSM
```

An FSM models active state as a mode path. Modes own enter callbacks, exit callbacks, update callbacks, scoped context values, guard transitions, task groups, rules, cleanup resources, and nested child modes.

Use `FSM` when state transitions need lifecycle, ownership, hierarchy, history, reactive observability, and deterministic cleanup.

---

## Design Goals

`FSM` exists to make state transitions declarative infrastructure.

It centralizes:

- hierarchical mode registration;
- active path transitions;
- enter and exit ordering;
- scoped `Context` ownership;
- mode-local `Task` ownership;
- mode-local `Rule` enablement;
- transition guards;
- transition history;
- transition signals;
- active-state stores;
- update loops;
- snapshots;
- tracing;
- local runtime error policy.

Runtime lifecycle failures route through `ErrorHandler.Report(errorInfo, policy?)` or `ErrorHandler.Protect` according to the failure boundary.

Usage errors raise immediately through `ErrorHandler.RaiseUsageError`.

---

## Exported Types

## `FSM<ContextValue>`

The primary machine handle.

```luau
type FSM<ContextValue> = {
    Context: (self: FSM<ContextValue>) -> Context.Context<ContextValue>,
    Mode: (self: FSM<ContextValue>, name: string, builder: ((mode: Mode<ContextValue>) -> ())?) -> Mode<ContextValue>,
    Start: (self: FSM<ContextValue>, name: string) -> (),
    Switch: (self: FSM<ContextValue>, name: string, opts: SwitchOptions?) -> (),
    Current: (self: FSM<ContextValue>) -> string,
    Path: (self: FSM<ContextValue>) -> { string },
    Destroy: (self: FSM<ContextValue>) -> (),
}
```

The full exported type includes inspection, history, snapshot, transition, policy, and store APIs.

---

## `Mode<ContextValue>`

A registered state node.

```luau
type Mode<ContextValue> = {
    Name: (self: Mode<ContextValue>) -> string,
    OnEnter: (self: Mode<ContextValue>, fn: (ctx: Context.Context<ContextValue>, frame: TransitionFrame) -> any) -> Mode<ContextValue>,
    OnExit: (self: Mode<ContextValue>, fn: (ctx: Context.Context<ContextValue>, frame: TransitionFrame) -> any) -> Mode<ContextValue>,
    OnUpdate: (self: Mode<ContextValue>, fn: (ctx: Context.Context<ContextValue>, dt: number, frame: UpdateFrame) -> ()) -> Mode<ContextValue>,
    Add: (self: Mode<ContextValue>, resource: any) -> Mode<ContextValue>,
    Provide: (self: Mode<ContextValue>, providerOrValues: any) -> Mode<ContextValue>,
    Guard: (self: Mode<ContextValue>, to: string, guard: any, opts: GuardOptions?) -> Mode<ContextValue>,
}
```

Modes are configured before start. Active mode resources are owned until the mode exits or the FSM is destroyed.

---

## `Policy`

```luau
type Policy = {
    SingleSwitchPerFrame: boolean,
    CancelTasksOnExit: boolean,
    ExitOrdering: ExitOrdering,
    Deferral: Deferral,
    ErrorPolicy: ErrorHandler.Policy?,
    Trace: boolean,
    Tag: string?,
}
```

`PartialPolicy` is the same shape with optional fields.

Use `FSM.DefaultPolicy()` to inspect defaults.

Use `FSM.ValidatePolicy(policy)` before accepting untrusted policy data.

---

## `ExitOrdering`

```luau
type ExitOrdering = "LeafFirst" | "ParentFirst"
```

| Value | Meaning |
|---|---|
| `LeafFirst` | Exit deepest active child before its parent. |
| `ParentFirst` | Exit parent before its active children. |

Use values from:

```luau
FSM.ExitOrdering.LeafFirst
FSM.ExitOrdering.ParentFirst
```

---

## `Deferral`

```luau
type Deferral = "Queue" | "Drop"
```

Controls what happens when a transition is requested while another transition is already executing.

| Value | Meaning |
|---|---|
| `Queue` | Queue the conflicting request. |
| `Drop` | Ignore the conflicting request. |

Use values from:

```luau
FSM.Deferral.Queue
FSM.Deferral.Drop
```

---

## `SwitchOptions`

```luau
type SwitchOptions = {
    Immediate: boolean?,
    Reason: string?,
    Data: unknown?,
}
```

Options passed to `fsm:Switch`, `fsm:SwitchToHistory`, and `fsm:Restore`.

---

## `TransitionFrame`

```luau
type TransitionFrame = {
    From: string,
    To: string,
    Reason: string?,
    Data: unknown?,
    StartedAt: number,
    Immediate: boolean,
}
```

Passed to enter, exit, provider, factory, and guard callbacks.

---

## `TransitionEvent`

```luau
type TransitionEvent = {
    From: string,
    To: string,
    Reason: string?,
    Data: unknown?,
}
```

Payload emitted by `TransitionSignal` and `fsm:OnTransition`.

---

## `GuardOptions`

```luau
type GuardOptions = {
    Priority: number?,
    Reason: string?,
    Defer: boolean?,
    Data: unknown?,
}
```

Controls a mode guard transition.

`Priority` sorts function guards before evaluation. Higher priority runs first. Ties preserve insertion order.

`Defer = true` schedules the guard-triggered switch through `Scheduler.Defer`.

---

## Constructors and Module Functions

## `FSM.New`

```luau
FSM.New<ContextValue>(
    contextOrValues: Context.Context<ContextValue> | { [any]: any },
    policyOverrides: FSM.PartialPolicy?
): FSM.FSM<ContextValue>
```

Creates a new FSM.

If `contextOrValues` is already a `Context`, the FSM uses it directly.

If `contextOrValues` is a table, the FSM creates a root context with `Context.Root(contextOrValues)`.

### Usage Errors

```text
FSM.New: ctx must be a table or Context
FSM.New: <policy validation message>
```

---

## `FSM.IsFSM`

```luau
FSM.IsFSM(value: unknown): boolean
```

Returns whether `value` is an FSM handle created by this module.

This is an identity predicate, not an operational-liveness predicate.

---

## `FSM.IsMode`

```luau
FSM.IsMode(value: unknown): boolean
```

Returns whether `value` is a mode handle created by this module.

---

## `FSM.DefaultPolicy`

```luau
FSM.DefaultPolicy(): FSM.Policy
```

Returns a fresh default policy snapshot.

Current defaults:

```luau
{
    SingleSwitchPerFrame = true,
    CancelTasksOnExit = true,
    ExitOrdering = FSM.ExitOrdering.LeafFirst,
    Deferral = FSM.Deferral.Queue,
    ErrorPolicy = nil,
    Trace = false,
    Tag = nil,
}
```

---

## `FSM.ValidatePolicy`

```luau
FSM.ValidatePolicy(policy: FSM.PartialPolicy): (boolean, string?)
```

Validates policy data without mutating an FSM.

Returns `true, nil` when valid or `false, message` when invalid.

---

## `FSM.SetTracer`

```luau
FSM.SetTracer(tracer: ((FSM.FSMTraceEvent) -> ())?): ()
```

Installs or removes the global FSM tracer.

Tracer failures route through `ErrorHandler.Protect`.

---

## FSM Instance Methods

## `fsm:Context`

```luau
fsm:Context(): Context.Context<ContextValue>
```

Returns the root context owned or used by the FSM.

---

## `fsm:Mode`

```luau
fsm:Mode(name: string, builder: ((mode: FSM.Mode<ContextValue>) -> ())?): FSM.Mode<ContextValue>
```

Creates or retrieves a mode by name.

If `builder` is provided, it is called with the mode immediately.

Mode names may use dot notation. When a parent mode with the corresponding prefix exists, the implementation treats it as a hierarchy path.

```luau
local machine = FSM.New({ Player = player })

machine:Mode("Combat")
machine:Mode("Combat.Attacking")
```

You may also establish parent-child relationships explicitly with `parentMode:Add(childMode)`.

---

## `fsm:Start`

```luau
fsm:Start(name: string): ()
```

Starts the FSM at the given mode.

Starting enters the full path from root to leaf and fires the initial transition event.

### Usage Errors

```text
FSM.Start: FSM is destroyed
FSM.Start: already started
FSM.Start: mode '<name>' not registered
FSM.Start: guard in mode '<mode>' targets unregistered mode '<target>'
```

---

## `fsm:Switch`

```luau
fsm:Switch(name: string, opts: FSM.SwitchOptions?): ()
```

Requests a transition to another registered mode.

If `opts.Immediate` is true, the transition executes immediately unless another transition is already executing.

Otherwise transition timing follows `SingleSwitchPerFrame` and `Deferral` policy.

---

## `fsm:CanSwitch`

```luau
fsm:CanSwitch(name: string): boolean
```

Returns whether the FSM is started, not destroyed, the target mode exists, and the target is not already the current leaf.

---

## `fsm:Current`

```luau
fsm:Current(): string
```

Returns the active leaf mode name, or an empty string when no mode is active.

---

## `fsm:IsActive`

```luau
fsm:IsActive(name: string): boolean
```

Returns whether the named mode appears anywhere in the active path.

---

## `fsm:InMode`

```luau
fsm:InMode(name: string): boolean
```

Returns whether the named mode is the active leaf mode.

---

## `fsm:Path`

```luau
fsm:Path(): { string }
```

Returns a clone of the active path.

---

## `fsm:History`

```luau
fsm:History(parentName: string): string?
```

Returns the last active child recorded for `parentName`.

---

## `fsm:SwitchToHistory`

```luau
fsm:SwitchToHistory(parentName: string, opts: FSM.SwitchOptions?): ()
```

Switches to the remembered child for `parentName`, if one exists.

---

## `fsm:ClearHistory`

```luau
fsm:ClearHistory(parentName: string?): ()
```

Clears one history entry or all history entries.

---

## `fsm:Snapshot`

```luau
fsm:Snapshot(opts: FSM.SnapshotOptions?): FSM.Snapshot
```

Returns a snapshot of active path and history.

The current implementation records history regardless of `SnapshotOptions`.

---

## `fsm:Restore`

```luau
fsm:Restore(snapshot: FSM.Snapshot, opts: FSM.SwitchOptions?): ()
```

Restores history and switches to the snapshot leaf when possible.

---

## `fsm:OnTransition`

```luau
fsm:OnTransition(fn: (event: FSM.TransitionEvent) -> ()): Connection.Connection
```

Connects a transition listener.

---

## `fsm:WaitForTransition`

```luau
fsm:WaitForTransition(): FSM.TransitionEvent
```

Yields until the next transition event.

If the transition signal is destroyed while waiting, this raises:

```text
FSM.WaitForTransition: FSM destroyed
```

---

## `fsm:Policy`

```luau
fsm:Policy(opts: FSM.PartialPolicy): FSM.FSM<ContextValue>
```

Applies policy overrides before start.

Policy cannot be changed after the FSM starts.

---

## `fsm:IsStarted`

```luau
fsm:IsStarted(): boolean
```

Returns whether the FSM has started.

---

## `fsm:IsDestroyed`

```luau
fsm:IsDestroyed(): boolean
```

Returns whether the FSM is destroyed.

---

## `fsm:IsActiveStore`

```luau
fsm:IsActiveStore(name: string): Store.ReadableStore<boolean>
```

Returns a readable store that tracks whether the named mode is currently active anywhere in the active path.

---

## `fsm:Destroy`

```luau
fsm:Destroy(): ()
```

Destroys the FSM.

Destruction exits active modes, destroys active contexts, disables attached rules, cancels mode task groups, destroys transition signal, destroys active-state stores, and marks modes destroyed.

Destruction is idempotent.

---

## Public Properties

## `fsm.ActiveStore`

```luau
fsm.ActiveStore: Store.ReadableStore<string>
```

Readable store containing the current active leaf mode name.

---

## `fsm.TransitionSignal`

```luau
fsm.TransitionSignal: Signal.Signal<FSM.TransitionEvent>
```

Signal fired after transitions.

---

## Mode Methods

## `mode:Name`

```luau
mode:Name(): string
```

Returns the mode registration name.

---

## `mode:Parent`

```luau
mode:Parent(): FSM.Mode<ContextValue>?
```

Returns the explicit parent mode, if one exists.

---

## `mode:OnEnter`

```luau
mode:OnEnter(fn: (ctx: Context.Context<ContextValue>, frame: FSM.TransitionFrame) -> any): FSM.Mode<ContextValue>
```

Registers an enter callback.

Return behavior:

| Return value | Meaning |
|---|---|
| function | Active disposer run when the mode exits. |
| `Task.Task` | Task tracked by the mode task group. |
| anything else | Ignored. |

Thrown callback failures route through FSM local error policy.

---

## `mode:OnExit`

```luau
mode:OnExit(fn: (ctx: Context.Context<ContextValue>, frame: FSM.TransitionFrame) -> any): FSM.Mode<ContextValue>
```

Registers an exit callback.

Exit callbacks may return disposer functions. Returned tasks are not awaited; async exit is intentionally unsupported and reported.

---

## `mode:OnUpdate`

```luau
mode:OnUpdate(fn: (ctx: Context.Context<ContextValue>, dt: number, frame: FSM.UpdateFrame) -> ()): FSM.Mode<ContextValue>
```

Registers a per-step update callback active only while the mode is active.

Updates are connected through `Scheduler.OnStep`.

---

## `mode:Add`

```luau
mode:Add(resource: any): FSM.Mode<ContextValue>
```

Adds a resource to the mode.

Accepted resources:

| Resource | Behavior |
|---|---|
| `Rule.Rule` | Enabled with the mode context on enter; disabled on exit. |
| `Task.Task` | Added to the mode task group. |
| `FSM.Mode` | Added as an explicit child mode. |
| function | Stored as a factory; called with active mode context and transition frame on enter. |

---

## `mode:Provide`

```luau
mode:Provide(providerOrValues: any): FSM.Mode<ContextValue>
```

Provides mode-scoped context values.

If passed a table, the table is layered into the active mode context.

If passed a function, the function receives the root context and transition frame and may return values plus an optional cleanup callback.

---

## `mode:Guard`

```luau
mode:Guard(to: string, guard: Store.ReadableStore<boolean> | ((ctx: Context.Context<ContextValue>, frame: FSM.TransitionFrame) -> boolean), opts: FSM.GuardOptions?): FSM.Mode<ContextValue>
```

Adds a transition guard from this mode to another mode.

Store guards subscribe while the mode is active.

Function guards are evaluated when the mode enters.

`opts.Priority`, `opts.Reason`, `opts.Defer`, and `opts.Data` are validated when the guard is registered.

---

## `mode:TaskGroup`

```luau
mode:TaskGroup(): Task.TaskGroup
```

Returns the mode task group, creating it if needed.

---

## `mode:Tag`

```luau
mode:Tag(label: string): FSM.Mode<ContextValue>
```

Sets a human-readable label.

---

## `mode:IsActive`

```luau
mode:IsActive(): boolean
```

Returns whether the mode appears in the active path.

---

## `mode:IsDestroyed`

```luau
mode:IsDestroyed(): boolean
```

Returns whether the mode is destroyed.

---

## `mode:Destroy`

```luau
mode:Destroy(): ()
```

Destroys an inactive mode.

Active modes cannot be destroyed directly.

---

## Complex Behavior

### Transition path calculation

FSM computes the path to the target mode, finds the lowest common ancestor, exits modes outside the shared path, then enters modes along the new path.

### History

When exiting a child mode, FSM records it as the last active child of its parent. `SwitchToHistory` uses that record.

### Rules belong to modes

Rules are attached through `mode:Add(rule)`. The mode owns rule enablement and disablement.

### Tasks belong to modes

Tasks added to a mode are owned by the mode task group. When `CancelTasksOnExit` is true, exiting the mode cancels owned tasks.

### Context is scoped per active mode

Mode providers create layered contexts while the mode is active. Exiting the mode destroys the active mode context.

---

## Gotchas

### Start only once

An FSM cannot be started twice.

### Policy must be configured before start

`fsm:Policy` raises after start.

### `Switch` to current leaf is ignored

Switching to the already-current leaf mode is a no-op.

### Function guards only evaluate on enter

Store guards can trigger later while active. Function guards are evaluated when entering the mode.

### Async exit is not supported

`OnExit` returning a task is reported as ignored. Use cleanup functions for exit teardown.

---

## Example

```luau
local machine = FSM.New({
    Player = player,
})

local idle = machine:Mode("Idle")
local combat = machine:Mode("Combat")
local attacking = machine:Mode("Combat.Attacking")

combat:Add(attacking)

idle:OnEnter(function(context, frame)
    print("entered idle")
end)

combat:Provide({
    IsInCombat = true,
})

combat:OnEnter(function(context, frame)
    print("entered combat")

    return function()
        print("leaving combat")
    end
end)

combat:Guard("Idle", shouldLeaveCombatStore, {
    Reason = "CombatEnded",
})

machine:Start("Idle")
machine:Switch("Combat.Attacking", {
    Reason = "AttackStarted",
})
```
