# Scheduler

## Purpose

Scheduler is the only kernel module permitted to call Roblox scheduling primitives directly (`task.defer`, `task.delay`, `task.cancel`, `time`, `RunService.Heartbeat`). All other kernel modules that need to defer work, measure time, or hook into the frame step must go through Scheduler. This isolation allows the scheduler's behavior to be replaced wholesale for testing, simulation, and non-Roblox environments.

## Import

```luau
local Scheduler = require(path.to.Scheduler)
```

## Design goals

- Single choke point for all scheduling: no kernel module calls `task.*` or `time()` directly.
- Driver injection: any field of the scheduler driver can be overridden via `SetDriver` for tests or simulation environments.
- Captured-at-load primitives: `task.defer`, `task.delay`, `task.cancel`, and `time` are captured once at module load, preventing post-load monkey-patching from affecting kernel behavior.
- Error isolation: scheduled callbacks are wrapped with `ErrorHandler.Protect` before delivery to the driver, so callback failures never surface from inside the driver.

## Relationship to other modules

Scheduler imports Connection (to wrap `OnStep` connections) and ErrorHandler (for callback failure routing and usage errors). It is one level above ErrorHandler and Connection in the dependency hierarchy. All higher-level modules — Signal, Store, Task, Rule, FSM — use Scheduler for timing and deferral.

## Types

### `Driver`
```luau
export type Driver = {
    Defer: ((callback: ScheduledCallback) -> ScheduledHandle?)?,
    Delay: ((delaySeconds: number, callback: ScheduledCallback) -> ScheduledHandle?)?,
    Cancel: ((scheduledHandle: ScheduledHandle?) -> ())?,
    Now: (() -> number)?,
    OnStep: (((deltaTimeSeconds: number) -> ()) -> Connection.Connection)?,
}
```
A partial driver override. Any field left `nil` keeps the default Roblox implementation. Only the fields you provide are replaced; the rest fall back to defaults.

### `ScheduledCallback`
```luau
export type ScheduledCallback = () -> ()
```
A zero-argument callback passed to `Defer` or `Delay`.

### `StepCallback`
```luau
export type StepCallback = (deltaTimeSeconds: number) -> ()
```
A callback invoked every frame with the delta time in seconds.

### `ScheduledHandle`
```luau
export type ScheduledHandle = unknown
```
An opaque value returned by `Defer` and `Delay` that can be passed to `Cancel`. Its concrete shape is determined by the active driver; do not inspect or store assumptions about it.

## Public API

### `Scheduler.Defer(callback: ScheduledCallback): ScheduledHandle?`

**Description** — Schedules `callback` to run asynchronously at the next opportunity (equivalent to `task.defer` in the default driver). The callback is wrapped with `ErrorHandler.Protect` before delivery, so failures inside it are routed through ErrorHandler rather than propagating from the driver. The driver itself is also called through `ErrorHandler.Protect`; if it throws, `nil` is returned.

**Arguments**
| Name | Type | Default | Constraints |
|---|---|---|---|
| `callback` | `ScheduledCallback` | — | Must be a function. |

**Returns** — A `ScheduledHandle?` that can be passed to `Scheduler.Cancel`, or `nil` if the driver failed.

**Errors**
- Raises `"Scheduler.Defer: callback must be a function"` if `callback` is not a function.

**Example**
```luau
-- Schedule work for the next frame
local handle = Scheduler.Defer(function()
    print("runs next frame")
end)

-- Optionally cancel before it fires
Scheduler.Cancel(handle)
```

---

### `Scheduler.Delay(delaySeconds: number, callback: ScheduledCallback): ScheduledHandle?`

**Description** — Schedules `callback` to run after at least `delaySeconds` seconds. `Delay(0, fn)` is still asynchronous — it never runs synchronously. The callback is wrapped with `ErrorHandler.Protect`. If the driver throws, `nil` is returned.

**Arguments**
| Name | Type | Default | Constraints |
|---|---|---|---|
| `delaySeconds` | `number` | — | Must be a non-negative number (`>= 0`). |
| `callback` | `ScheduledCallback` | — | Must be a function. |

**Returns** — A `ScheduledHandle?` that can be cancelled, or `nil` if the driver failed.

**Errors**
- Raises `"Scheduler.Delay: delaySeconds must be non-negative"` if `delaySeconds` is negative.
- Raises `"Scheduler.Delay: callback must be a function"` if `callback` is not a function.

**Example**
```luau
-- Fire after 3 seconds
local handle = Scheduler.Delay(3, function()
    print("3 seconds later")
end)

-- Cancel before it fires
Scheduler.Cancel(handle)

-- Delay(0, fn) is still async
Scheduler.Delay(0, function()
    print("deferred, not immediate")
end)
print("this prints first")
```

---

### `Scheduler.Cancel(scheduledHandle: ScheduledHandle?): ()`

**Description** — Cancels a previously scheduled callback. `Cancel(nil)` is a no-op. Cancelling an already-fired or already-cancelled handle is safe — the default `task.cancel` is idempotent. The driver's cancel implementation is called through `ErrorHandler.Protect`.

**Arguments**
| Name | Type | Default | Constraints |
|---|---|---|---|
| `scheduledHandle` | `ScheduledHandle?` | — | May be `nil` (no-op). |

**Returns** — Nothing.

**Errors** — None (usage-error-free path; driver errors route through ErrorHandler).

**Example**
```luau
local handle = Scheduler.Delay(10, function()
    print("never runs")
end)

Scheduler.Cancel(handle)  -- cancels the scheduled callback
Scheduler.Cancel(handle)  -- safe to cancel again; no-op
Scheduler.Cancel(nil)     -- also a no-op
```

---

### `Scheduler.Now(): number`

**Description** — Returns the current time in seconds as reported by the active driver (equivalent to `time()` in the default driver). This is the mandatory time source for all kernel modules that need a timestamp — signal replay windows, rule cooldown/debounce/throttle, FSM transition frames, task retry diagnostics. Do not call `time()` directly outside of Scheduler.

**Returns** — The current time in seconds as a `number`.

**Errors**
- Raises `"Scheduler.Now: driver returned non-number"` if the active driver's `Now` returns a non-number value.

**Example**
```luau
local startTime = Scheduler.Now()

-- ... do work ...

local elapsed = Scheduler.Now() - startTime
print("elapsed:", elapsed)
```

---

### `Scheduler.OnStep(callback: StepCallback): Connection.Connection`

**Description** — Registers `callback` to run each frame with the frame delta time in seconds (backed by `RunService.Heartbeat` in the default driver). Returns a Connection; disconnecting it removes the registration. The callback is wrapped with `ErrorHandler.Protect`. Raises if no step driver is available (e.g., in a headless test environment without a custom driver that provides `OnStep`).

**Arguments**
| Name | Type | Default | Constraints |
|---|---|---|---|
| `callback` | `StepCallback` | — | Must be a function that accepts a `number` (delta time). |

**Returns** — A `Connection.Connection`. Disconnect it to stop receiving frame callbacks.

**Errors**
- Raises `"Scheduler.OnStep: callback must be a function"` if `callback` is not a function.
- Raises `"Scheduler.OnStep: no step driver available"` if the active driver has no `OnStep` field.
- Raises `"Scheduler.OnStep: step driver failed before returning a Connection"` if the driver throws.
- Raises `"Scheduler.OnStep: driver must return Connection"` if the driver returns a non-Connection value.

**Example**
```luau
local Connection = require(path.to.Connection)
local Scheduler = require(path.to.Scheduler)

local stepConn = Scheduler.OnStep(function(dt: number)
    -- Called every frame
    updatePhysics(dt)
end)

-- Stop the update loop
stepConn:Disconnect()
```

---

### `Scheduler.SetDriver(driver: Driver): ()`

**Description** — Replaces the active driver with a partial override. Only fields that are non-nil in `driver` replace their counterparts; omitted fields keep the current default implementation. Pre-existing scheduled callbacks are not migrated or cancelled — they remain scheduled under the driver that was active when they were created. Primarily used in tests and simulation environments where real-time scheduling is undesirable.

**Arguments**
| Name | Type | Default | Constraints |
|---|---|---|---|
| `driver` | `Driver` | — | Must be a table. Each present field must be a function. |

**Returns** — Nothing.

**Errors**
- Raises `"Scheduler.SetDriver: driver must be a table"` if `driver` is not a table.
- Raises `"Scheduler.SetDriver: <field> must be a function or nil"` for any field that is non-nil and not a function.

**Example**
```luau
-- Synchronous driver for unit tests
Scheduler.SetDriver({
    Defer = function(callback)
        callback() -- run immediately instead of deferring
        return nil
    end,
    Now = function()
        return 0 -- fixed time source
    end,
})

-- Only override Now (other fields keep defaults)
Scheduler.SetDriver({
    Now = function()
        return simulatedTime
    end,
})
```

---

### `Scheduler.ResetDriver(): ()`

**Description** — Restores the active driver to the default Roblox implementation (`task.defer`, `task.delay`, `task.cancel`, `time`, `RunService.Heartbeat`). Does not cancel or migrate any callbacks that were scheduled under a custom driver.

**Returns** — Nothing.

**Errors** — None.

**Example**
```luau
Scheduler.SetDriver({
    Now = function() return 0 end,
})

-- ... run tests ...

Scheduler.ResetDriver() -- back to normal
```

---

## Default driver

The default driver is created once at module load and captures `task.defer`, `task.delay`, `task.cancel`, and `time` at that exact moment. This prevents monkey-patching of `task.*` or `time` after module load from affecting kernel behavior.

`RunService.Heartbeat` is accessed at load via `game:GetService("RunService")`. If `RunService` is unavailable (e.g., in headless test environments), the `OnStep` field of the default driver is `nil` — calling `Scheduler.OnStep` without a custom driver that provides `OnStep` raises an error.

## Scheduler behavior

All callbacks passed to `Defer` and `Delay` are wrapped with `ErrorHandler.Protect` before being handed to the driver. The driver sees only the wrapped callback; errors inside the user callback are therefore routed through ErrorHandler rather than surfacing from the driver.

The driver itself is also called through `ErrorHandler.Protect`. If the driver's `Defer` or `Delay` throws, `nil` is returned instead of a handle. If `Now` throws, `0` is returned as a fallback.

## Error behavior

- `Defer`/`Delay`/`OnStep` with a non-function callback raise immediately at the call site.
- `Delay` with a negative `delaySeconds` raises immediately.
- `Now` with a driver that returns a non-number raises immediately.
- `OnStep` when no step driver is available raises: `"Scheduler.OnStep: no step driver available"`.
- `OnStep` when the driver fails to return a valid Connection raises an appropriate message.
- `SetDriver` with a non-table or non-function fields raises immediately.

## Parallel Luau

`task.defer` and `task.delay` are permitted from parallel-phase coroutines by Roblox. However, Scheduler's internal state (the active-driver reference, set via `SetDriver`) is module-level and **not parallel-safe**. The practical rules are:

- `Scheduler.Defer` and `Scheduler.Delay` may be called from a parallel phase because they only invoke `task.defer`/`task.delay` under the hood. The **callback itself always runs on the main thread** (serial phase), regardless of where `Defer`/`Delay` was called.
- `Scheduler.Cancel` from a parallel phase can race with the timer already having fired. Cancel only from the serial phase to avoid races.
- `Scheduler.Now` reads `time()` which is safe to call from parallel.
- `Scheduler.OnStep`, `Scheduler.SetDriver`, and `Scheduler.ResetDriver` mutate module-level state and must be called from the serial phase only.

**Gotcha — `OnStep` in headless environments:** If `RunService` is not available when the Scheduler module first loads (e.g., a standalone test runner without Roblox services), `defaultDriver.OnStep` is `nil`. Any call to `Scheduler.OnStep` without first providing a custom driver with an `OnStep` field raises `"Scheduler.OnStep: no step driver available"`. Provide a custom step driver in test setups.

**Gotcha — driver switchover does not migrate existing handles:** Handles returned by `Defer`/`Delay` under one driver are opaque values meaningful only to that driver's `Cancel`. After `SetDriver` or `ResetDriver`, any previously returned handles should be considered stale — do not pass them to the new driver's `Cancel`. Outstanding callbacks scheduled under the old driver will still fire under that driver's runtime.

## Not implemented / intentionally omitted

- `RunService.RenderStepped` / `RunService.Stepped`: only `Heartbeat` is exposed. Other step events can be surfaced through a custom `OnStep` driver.
- Priority queues or scheduling order guarantees beyond what the driver provides.
- Migration of pre-existing scheduled callbacks when `SetDriver` is called.
- Cancellation of callbacks scheduled before `SetDriver` was called.
