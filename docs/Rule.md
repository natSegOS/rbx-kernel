# Rule API Reference

`Rule` is the Kernel module for declarative effect orchestration.

Place this module at:

```text
ReplicatedStorage/Shared/Kernel/Rule
```

A rule connects a readable signal to an effect and controls when that effect is admitted, scheduled, retried, cancelled, queued, or skipped.

Use `Rule` when callback execution needs policy instead of ad-hoc event handling.

---

## Design Goals

`Rule` exists to make side-effect execution explicit.

It centralizes:

- signal admission;
- guard evaluation;
- concurrency policy;
- queue overflow behavior;
- cooldown, debounce, and throttle windows;
- retry behavior;
- task cancellation;
- cleanup disposers;
- metrics;
- tracing;
- local runtime error policy.

Runtime effect failures route through `ErrorHandler.Report(errorInfo, policy?)`.

Usage errors raise immediately through `ErrorHandler.RaiseUsageError`.

---

## Exported Types

## `Concurrency`

```luau
type Concurrency = "Exhaust" | "Merge" | "Concat" | "Switch"
```

| Value | Meaning |
|---|---|
| `Exhaust` | Ignore new payloads while an effect is in flight. |
| `Merge` | Run multiple effects concurrently up to `Capacity`. |
| `Concat` | Queue payloads and process them sequentially. |
| `Switch` | Cancel in-flight tasks before admitting the new payload. |

Use values from:

```luau
Rule.Concurrency.Exhaust
Rule.Concurrency.Merge
Rule.Concurrency.Concat
Rule.Concurrency.Switch
```

---

## `Overflow`

```luau
type Overflow = "Drop" | "Latest" | "Fifo"
```

Controls what happens when `Concat` capacity is full.

| Value | Meaning |
|---|---|
| `Drop` | Skip the incoming payload. |
| `Latest` | Replace the newest queued payload. |
| `Fifo` | Remove the oldest queued payload and enqueue the new one. |

---

## `Schedule`

```luau
type Schedule = "Immediate" | "Deferred"
```

Controls whether admitted effects run immediately or through `Scheduler.Defer`.

---

## `RuleFrame`

```luau
type RuleFrame = {
    RuleName: string,
    Now: () -> number,
    Token: Task.Token?,
}
```

Per-run context passed to guard and effect callbacks.

---

## `Guard<ContextValue, Payload>`

```luau
type Guard<ContextValue, Payload> =
    Store.ReadableStore<boolean>
    | ((context: ContextValue, payload: Payload, frame: RuleFrame) -> boolean)
```

A guard decides whether a payload is allowed to run.

A store guard is read through `Store:Get`.

A function guard receives the resolved context, payload, and frame.

Guard callback failures route through `ErrorHandler.Protect` and cause that admission attempt to be skipped.

---

## `Effect<ContextValue, Payload>`

```luau
type EffectResult = nil | (() -> ()) | Task.Task<unknown>

type Effect<ContextValue, Payload> =
    (context: ContextValue, payload: Payload, frame: RuleFrame) -> EffectResult
```

An effect performs the side effect.

Return behavior:

| Return value | Meaning |
|---|---|
| `nil` | Successful synchronous completion. |
| function | Cleanup disposer. Replaces the previous disposer. |
| `Task.Task` | Asynchronous work tracked by the rule. |

Thrown effect failures route through `ErrorHandler.Report` using the rule's local `ErrorPolicy` when provided.

---

## `Policy`

```luau
type Policy = {
    Concurrency: Concurrency,
    Capacity: number,
    Overflow: Overflow,
    Cooldown: number?,
    Debounce: number?,
    Throttle: number?,
    Leading: boolean,
    Trailing: boolean,
    Schedule: Schedule,
    RecheckGuardBeforeRun: boolean,
    CancelTasksWhenGuardFalse: boolean,
    Once: boolean,
    ErrorPolicy: ErrorHandler.Policy?,
    Retry: Task.RetryOptions?,
    Trace: boolean,
    Tag: string?,
}
```

`PartialPolicy` is the same shape with optional fields.

Use `Rule.DefaultPolicy()` to inspect defaults.

Use `Rule.ValidatePolicy(policy)` before accepting untrusted policy data.

---

## Constructors and Module Functions

## `Rule.New`

```luau
Rule.New<ContextValue, Payload>(name: string): Rule.Rule<ContextValue, Payload>
```

Creates a disabled, configurable rule.

### Usage Errors

```text
Rule.New: name must be a non-empty string
```

---

## `Rule.IsRule`

```luau
Rule.IsRule(value: unknown): boolean
```

Returns whether a value is a rule handle created by this module.

---

## `Rule.DefaultPolicy`

```luau
Rule.DefaultPolicy(): Rule.Policy
```

Returns a fresh copy of the default policy.

---

## `Rule.ValidatePolicy`

```luau
Rule.ValidatePolicy(policy: Rule.PartialPolicy): (boolean, string?)
```

Validates policy data without mutating a rule.

Returns `true, nil` when valid or `false, message` when invalid.

---

## `Rule.SetTracer`

```luau
Rule.SetTracer(tracer: ((Rule.TraceEvent) -> ())?): ()
```

Installs or removes the global rule tracer.

Tracer failures route through `ErrorHandler.Protect`.

---

## Instance Configuration

Configuration methods must be called before the rule is enabled.

## `rule:On`

```luau
rule:On(signal: Signal.BaseReadableSignal<Payload>): Rule.Rule<ContextValue, Payload>
```

Sets the source signal.

The signal must be live. Readable signals are accepted; the rule does not require a writable source.

---

## `rule:When`

```luau
rule:When(guard: Rule.Guard<ContextValue, Payload>): Rule.Rule<ContextValue, Payload>
```

Sets the optional admission guard.

---

## `rule:Run`

```luau
rule:Run(effect: Rule.Effect<ContextValue, Payload>): Rule.Rule<ContextValue, Payload>
```

Sets the effect callback.

---

## `rule:Policy`

```luau
rule:Policy(policy: Rule.PartialPolicy): Rule.Rule<ContextValue, Payload>
```

Applies a validated partial policy over defaults.

This replaces the current policy snapshot instead of mutating selected fields in place.

---

## `rule:WithContext`

```luau
rule:WithContext(context: Context.Context<ContextValue>): Rule.Rule<ContextValue, Payload>
```

Sets the context used when the rule is enabled without an explicit context.

---

## Lifecycle

## `rule:Enable`

```luau
rule:Enable(context: Context.Context<ContextValue>?): Rule.Rule<ContextValue, Payload>
```

Enables the rule. Enable calls are reference-counted. Calling `Enable` multiple times increments an internal count; the rule only fully activates on the first enable and only fully deactivates when the count returns to zero via matching `Disable` calls.

The rule must have a signal and effect configured first.

If `context` is provided, it overrides the configured context while enabled.

> **Gotcha — reference counting:** `Enable` and `Disable` are paired by count. Two `Enable` calls require two `Disable` calls to fully disable the rule. This is used by FSM modes which may share rules across nested modes. If you call `Enable` twice and `Disable` once, the rule remains active.

---

## `rule:Disable`

```luau
rule:Disable(): ()
```

Disables the rule. Decrements the enable reference count. When the count reaches zero, fully disables the rule: disconnects the source signal listener, disconnects guard watchers, cancels in-flight tasks with `Task.Reason.ModeExit`, runs the active disposer, cancels debounce/throttle timers, and clears concat queue state.

---

## `rule:Destroy`

```luau
rule:Destroy(): ()
```

Disables the rule if needed, marks it destroyed, and clears configured handles.

Destruction is idempotent.

---

## Inspection

## `rule:IsEnabled`

```luau
rule:IsEnabled(): boolean
```

Returns `true` when the enable reference count is greater than zero. A rule is enabled as long as at least one `Enable` call has not been matched by a `Disable` call.

---

## `rule:IsDestroyed`

```luau
rule:IsDestroyed(): boolean
```

Returns whether the rule has been destroyed.

---

## `rule:Name`

```luau
rule:Name(): string
```

Returns `Policy.Tag` when present, otherwise the original rule name.

---

## `rule:Metrics`

```luau
rule:Metrics(): Rule.Metrics
```

Returns a snapshot of run, skip, error, average-time, and collected-error metrics.

---

## `rule:ResetMetrics`

```luau
rule:ResetMetrics(): ()
```

Clears metrics on the rule.

---

## FSM Integration

Rules should be attached to FSM modes through `mode:Add(rule)`.

There is no separate `rule:Attach` API in the public contract. Mode ownership is clearer because the mode owns when the rule is enabled and disabled.

```luau
local combatRule = Rule.New("CombatRule")
    :On(inputSignal)
    :Run(function(context, payload, frame)
        print(frame.RuleName, payload)
    end)

combatMode:Add(combatRule)
```

---

## Gotchas

### Configure before enabling

Most configuration methods raise if called while enabled.

### Effects are runtime failures, not usage errors

Thrown effects route through `ErrorHandler.Report` and obey the rule's local `ErrorPolicy` when configured.

### `Switch` only cancels task results

`Switch` can cancel tracked `Task` results. It cannot preempt arbitrary synchronous Lua work that has already started.

### `Concat` capacity matters

When the concat queue is full, `Overflow` decides whether to drop, replace latest, or evict oldest.

### Store guards can cancel tasks

When `CancelTasksWhenGuardFalse` is true and the guard is a `Store`, in-flight tasks are cancelled when the guard becomes false.

---

## Example

```luau
local rule: Rule.Rule<{ Player: Player }, number> = Rule.New("DamageRule")
    :On(damageSignal)
    :When(canTakeDamageStore)
    :Policy({
        Concurrency = Rule.Concurrency.Switch,
        ErrorPolicy = ErrorHandler.Policy.Warn,
    })
    :WithContext(context)
    :Run(function(contextValue, amount, frame)
        contextValue.Player:SetAttribute("LastDamage", amount)
    end)

rule:Enable()
```
