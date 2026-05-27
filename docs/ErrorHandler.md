# ErrorHandler

## Purpose

ErrorHandler is the centralized routing point for runtime callback failures in the kernel. It is not for invalid API usage — those raise errors directly at the call site via `RaiseUsageError`. It controls how errors that occur inside callbacks (signal listeners, store subscribers, cleanup callbacks, scheduler callbacks, guard callbacks, rule effects, FSM enter/exit/update callbacks, etc.) are surfaced: thrown, warned, swallowed, or collected.

## Import

```luau
local ErrorHandler = require(path.to.ErrorHandler)
```

## Design goals

- Single policy, globally active: one call to `SetPolicy` changes behavior across all kernel modules.
- Structured error identity: every reported error carries `Module`, `Phase`, `Name`, and `Error` fields so reporters can route, filter, and aggregate by origin.
- Recursion safety: if the reporter itself throws, a single `warn` is emitted and the reporter is not re-entered for that call.
- Test ergonomics: `Policy.Collect` + `TakeCollected` lets tests assert on errors without needing a reporter.

## Relationship to other modules

ErrorHandler is the bottom of the dependency stack — it has no kernel imports. Every other kernel module depends on it for runtime callback failure routing and for raising usage errors attributed to caller stack frames.

## Types

### `Policy`
```luau
export type Policy = "Throw" | "Warn" | "Swallow" | "Collect"
```
The active policy controls how `Report` surfaces errors. Access via `ErrorHandler.Policy.*` to preserve literal type inference.

### `PolicySet`
```luau
export type PolicySet = {
    Throw: "Throw",
    Warn: "Warn",
    Swallow: "Swallow",
    Collect: "Collect",
}
```
Literal-typed frozen enum table. Use `ErrorHandler.Policy.Throw` etc. rather than raw strings.

### `ErrorInfo`
```luau
export type ErrorInfo = {
    Module: string,
    Phase: string,
    Name: string?,
    Message: string?,
    Error: ReportedError,
}
```
Describes a runtime error event. `Module` and `Phase` identify where in the kernel the error originated. `Name` is an optional sub-identifier (e.g., a rule name or store name). `Message` is an optional human-readable override; if absent, `Error` is converted via `tostring`. `Error` must never be `nil` — use `ErrorHandler.NoError` when no error object exists.

### `Reporter`
```luau
export type Reporter = (errorInfo: ErrorInfo) -> ()
```
A callback invoked synchronously before every `Report` call's policy logic. Receives a snapshot copy of `ErrorInfo`; mutating it does not affect the kernel's internal state.

### `UsageErrorOptions`
```luau
export type UsageErrorOptions = {
    StartingStackOffset: number?,
    IgnoredSourcePrefixes: { string }?,
}
```
Fine-tunes the stack level surfaced by `RaiseUsageError`. `StartingStackOffset` adds an additional offset to the default caller level. `IgnoredSourcePrefixes` extends the kernel-prefix-skip list with additional source prefixes to skip over.

### `NoErrorSentinel`
```luau
export type NoErrorSentinel = typeof(ErrorHandler.NoError)
```
The type of the `NoError` sentinel value. Use this type when you need to carry explicit-absence semantics in a typed field.

### `ReportedError`
```luau
export type ReportedError = unknown
```
The type of the `Error` field in `ErrorInfo`. Any non-nil value is accepted, including `ErrorHandler.NoError`.

## Public API — Constants

### `ErrorHandler.Policy: PolicySet`

**Description** — The frozen enum table of policy literal singletons. Always use this table rather than raw string literals to preserve Luau's literal type inference and avoid accidental typos.

**Example**
```luau
-- Set the global policy to collect errors instead of throwing
ErrorHandler.SetPolicy(ErrorHandler.Policy.Collect)

-- Use in Report directly
ErrorHandler.Report({
    Module = "MyModule",
    Phase = "Effect",
    Error = someError,
}, ErrorHandler.Policy.Warn)  -- overrides the global policy for this call
```

---

### `ErrorHandler.NoError: NoErrorSentinel`

**Description** — The canonical sentinel for "this report has no associated error object." Use this instead of `nil` when a callback phase must be reported but there is no captured Lua error value. `ErrorHandler.Report` rejects a `nil` `Error` field and raises immediately — always use `NoError` when there is nothing to capture.

**Example**
```luau
-- Reporting a phase event that has no associated error
ErrorHandler.Report({
    Module = "FSM",
    Phase = "ExitTaskIgnored",
    Error = ErrorHandler.NoError,
})
```

---

## Public API — Configuration

### `ErrorHandler.SetPolicy(policy: Policy): ()`

**Description** — Sets the active policy used by all subsequent `Report` calls where no per-call policy override is given. The default policy at module load is `"Throw"`.

**Arguments**
| Name | Type | Default | Constraints |
|---|---|---|---|
| `policy` | `Policy` | — | Must be one of the four `Policy` literal values. |

**Returns** — Nothing.

**Errors**
- Raises immediately if `policy` is not one of the four valid literals.

**Example**
```luau
-- Switch to warn-on-error during development
ErrorHandler.SetPolicy(ErrorHandler.Policy.Warn)

-- Switch to collect for test assertion
ErrorHandler.SetPolicy(ErrorHandler.Policy.Collect)

-- Restore default
ErrorHandler.SetPolicy(ErrorHandler.Policy.Throw)
```

---

### `ErrorHandler.GetPolicy(): Policy`

**Description** — Returns the currently active global policy. Useful for temporarily overriding and restoring it.

**Returns** — The active `Policy` literal string.

**Errors** — None.

**Example**
```luau
local previous = ErrorHandler.GetPolicy()
ErrorHandler.SetPolicy(ErrorHandler.Policy.Swallow)
-- ... do work that might report errors ...
ErrorHandler.SetPolicy(previous)
```

---

### `ErrorHandler.SetReporter(reporter: Reporter?): ()`

**Description** — Registers an optional reporter callback invoked synchronously before every `Report` call's policy logic. The reporter receives a snapshot copy of `ErrorInfo`. Pass `nil` to remove the current reporter. If the reporter itself throws, a single `warn` is emitted and the reporter is skipped for the remainder of that `Report` invocation; it is re-enabled on the next call.

**Arguments**
| Name | Type | Default | Constraints |
|---|---|---|---|
| `reporter` | `Reporter?` | `nil` | Must be a function or `nil`. |

**Returns** — Nothing.

**Errors**
- Raises if `reporter` is a non-nil non-function value.

**Example**
```luau
-- Log every kernel error to an analytics service
ErrorHandler.SetReporter(function(errorInfo: ErrorHandler.ErrorInfo)
    Analytics.track("kernel_error", {
        module = errorInfo.Module,
        phase = errorInfo.Phase,
        error = tostring(errorInfo.Error),
    })
end)

-- Remove the reporter
ErrorHandler.SetReporter(nil)
```

---

### `ErrorHandler.GetReporter(): Reporter?`

**Description** — Returns the currently active reporter function, or `nil` if none has been set.

**Returns** — `Reporter?`

**Errors** — None.

**Example**
```luau
local existing = ErrorHandler.GetReporter()
if existing ~= nil then
    print("a reporter is registered")
end
```

---

## Public API — Reporting

### `ErrorHandler.Report(errorInfo: ErrorInfo, policy: Policy?): ()`

**Description** — Reports a runtime error through the active policy pipeline. Fields are validated strictly before anything else. Invocation order:

1. Validate all `errorInfo` fields (raises immediately for any invalid field).
2. Call the active reporter, if any, guarded against recursion and its own failures.
3. Apply the policy: `Throw` re-raises the error with the best available caller source; `Warn` calls `warn`; `Collect` appends a snapshot to the collection; `Swallow` discards silently.

When `policy` is provided it overrides the global policy for this single call only.

The formatted error string (used by `Throw` and `Warn`) is: `"<Module>.<Phase>[<Name>]: <Message or tostring(Error)>"`. The `[<Name>]` segment is omitted when `Name` is `nil`.

**Arguments**
| Name | Type | Default | Constraints |
|---|---|---|---|
| `errorInfo` | `ErrorInfo` | — | `Module` and `Phase` must be strings. `Name` and `Message` must be strings or `nil`. `Error` must be non-nil (use `ErrorHandler.NoError`). |
| `policy` | `Policy?` | active global policy | Must be a valid `Policy` literal if provided. |

**Returns** — Nothing (unless `policy` is `"Throw"`, in which case the call never returns).

**Errors**
- Raises immediately if any `errorInfo` field is invalid (these bypass the policy entirely).
- Raises the formatted error message when `policy` is `"Throw"`.

**Example**
```luau
-- Basic report (uses global policy)
ErrorHandler.Report({
    Module = "Rule",
    Phase = "Effect",
    Name = "fetchUser",
    Error = caughtError,
})

-- Override policy for one call only
ErrorHandler.Report({
    Module = "Signal",
    Phase = "Listener",
    Error = caughtError,
}, ErrorHandler.Policy.Warn)
```

---

### `ErrorHandler.Protect<Result>(callback, moduleName, phaseName, errorName?, ...): (boolean, Result?, ReportedError?)`

**Description** — Calls `callback(...)` inside a `pcall`, then routes any failure through `Report` using the active global policy. Returns `(true, result, nil)` on success or `(false, nil, error)` on failure. This is the canonical mechanism for wrapping all runtime callbacks in the kernel — it is the only approved use of `pcall` in high-level modules (constitution §4.3).

**Arguments**
| Name | Type | Default | Constraints |
|---|---|---|---|
| `callback` | `(...any) -> Result` | — | The function to call. |
| `moduleName` | `string` | — | Passed as `ErrorInfo.Module`. |
| `phaseName` | `string` | — | Passed as `ErrorInfo.Phase`. |
| `errorName` | `string?` | `nil` | Passed as `ErrorInfo.Name`. |
| `...` | `any` | — | Arguments forwarded to `callback`. |

**Returns** — `(boolean, Result?, ReportedError?)`: `true + result + nil` on success; `false + nil + error` on failure.

**Errors** — Validation errors inside `Report` itself (invalid `moduleName` or `phaseName`) propagate normally — they are API misuse, not callback failures.

**Example**
```luau
-- Wrap a signal listener
local succeeded, result = ErrorHandler.Protect(
    listenerFn,
    "Signal",
    "Listener",
    nil,         -- no name for this listener
    payload      -- forwarded as the argument to listenerFn
)

if not succeeded then
    -- error was already routed through Report; nothing else to do
end

-- Wrap a store subscriber
ErrorHandler.Protect(subscriberFn, "Store", "Subscribe", storeName, newValue, oldValue)
```

---

### `ErrorHandler.RaiseUsageError(message: string, options: UsageErrorOptions?): never`

**Description** — Raises a Lua error attributed to the nearest call site outside kernel source prefixes. This is how all kernel modules implement the "usage errors raise immediately at the caller" rule (constitution §4.1). The stack level is computed by walking frames until a frame whose source does not begin with the kernel root prefix (or any `IgnoredSourcePrefixes`) is found.

**Arguments**
| Name | Type | Default | Constraints |
|---|---|---|---|
| `message` | `string` | — | The exact error message string. |
| `options` | `UsageErrorOptions?` | `nil` | Optional stack-level fine-tuning. |

**Returns** — Never returns (`never`).

**Errors**
- Raises `message` attributed to the first non-kernel caller on the stack.
- Raises if `StartingStackOffset` is not a non-negative integer.
- Raises if `IgnoredSourcePrefixes` contains a non-string element.

**Example**
```luau
-- Inside a kernel module's argument validation
function Signal.Connect(self: Signal<unknown>, listener: unknown): Connection
    if typeof(listener) ~= "function" then
        ErrorHandler.RaiseUsageError("Signal.Connect: listener must be a function")
        -- error is attributed to whoever called Signal.Connect, not to this line
    end
    -- ...
end
```

---

## Public API — Collection

### `ErrorHandler.TakeCollected(): { ErrorInfo }`

**Description** — Returns all `ErrorInfo` snapshots accumulated under the `"Collect"` policy and atomically clears the internal list. Returns an empty array if nothing has been collected. Errors appear in insertion order. This is the primary assertion mechanism for test suites that want to verify what the kernel reports without having errors thrown.

**Returns** — `{ ErrorInfo }`: a shallow-copied list of error snapshots. Mutating the returned array does not affect the module's internal state.

**Errors** — None.

**Example**
```luau
ErrorHandler.SetPolicy(ErrorHandler.Policy.Collect)

-- Run code under test that produces errors...
local conn = Signal.New()
conn:Connect(function() error("oops") end)
conn:Fire(nil)

local errors = ErrorHandler.TakeCollected()
print(#errors)           -- 1
print(errors[1].Module)  -- "Signal"
print(errors[1].Phase)   -- "Listener"

-- Collection is now empty
print(#ErrorHandler.TakeCollected()) -- 0
```

---

### `ErrorHandler.ClearCollected(): ()`

**Description** — Discards the current collected-error list without returning it. Useful when you want to start a clean collection window without consuming the previous entries.

**Returns** — Nothing.

**Errors** — None.

**Example**
```luau
ErrorHandler.SetPolicy(ErrorHandler.Policy.Collect)
-- ... run some code that reports errors ...
ErrorHandler.ClearCollected() -- discard without reading
-- collection is now empty
```

---

## Parallel Luau

ErrorHandler's three module-level values — active policy, active reporter, and collected-error list — are **shared global state**. They are not isolated per Actor or per thread. All ErrorHandler API calls must be made from the serial (main-thread) phase:

- `SetPolicy` / `SetReporter` mutate module-level variables and must never be called from a parallel coroutine.
- `Report` and `Protect` may be called from kernel internals that in turn run from the main thread, which is safe. Calling them directly from a parallel phase races with other threads modifying policy state.
- `TakeCollected` / `ClearCollected` mutate the collected list and are not parallel-safe.

**Gotcha — `Policy.Collect` grows unboundedly:** Under `Policy.Collect`, every `Report` call appends a snapshot to the internal list. If your code never calls `TakeCollected()` or `ClearCollected()`, this list grows for the entire lifetime of the module. In production, prefer `"Warn"` or `"Swallow"` over `"Collect"` unless you have an active consumer draining the list.

**Gotcha — `Policy.Throw` re-raises at the caller's location, not at the `Report` site:** The stack level for `Throw` is computed by walking frames until a frame outside kernel source prefixes is found. If you call `Report` from application code that is at the same source prefix as the kernel, the error location may appear one level above where you expect.

## Lifecycle behavior

ErrorHandler has no lifecycle. It is stateless except for three module-level values:

- Active policy (default `"Throw"`)
- Active reporter (default `nil`)
- Collected-error list (default `{}`)

These reset on each require cycle (normal Luau module caching).

## Error behavior

`Report` validates its arguments strictly and raises immediately for any violation, bypassing the ErrorHandler policy entirely. This prevents a broken `Report` call from entering an infinite self-reporting loop.

A reporter that throws is not treated as a regular runtime error — it is silently warn-only and does not recurse through `Report`.

## Nil behavior

`ErrorInfo.Error` must be non-nil. Use `ErrorHandler.NoError` when there is no associated error value.

`ErrorInfo.Name` and `ErrorInfo.Message` may be `nil`.

`SetReporter(nil)` is valid and clears the reporter.

## Recursion protection

If the active reporter throws, a single `warn` is emitted. The `reporterIsCurrentlyHandlingAnError` flag prevents the reporter from being called again during its own error handling, avoiding infinite recursion. The flag is cleared after the call completes so subsequent unrelated `Report` calls invoke the reporter normally.

## Not implemented / intentionally omitted

- Per-module policies: there is one global policy. Modules that need per-call behavior pass an explicit `policy` argument to `Report`.
- Structured error types: `Error` is `unknown`. The kernel does not impose a shape on the caught error value.
- Automatic stack capture: `Error` is whatever Lua's runtime surfaces from the `pcall`. No additional stack trace is captured.
- Async reporter: the reporter is called synchronously inside `Report`. Non-blocking delivery must be handled by the reporter itself (e.g., buffer and flush on heartbeat).
