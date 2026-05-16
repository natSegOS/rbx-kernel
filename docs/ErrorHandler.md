# ErrorHandler API Reference

`ErrorHandler` is the Kernel module responsible for centralized runtime failure routing and stack-aware usage errors.

Place this module at:

```text
ReplicatedStorage/Shared/Kernel/ErrorHandler
```

Use `ErrorHandler` whenever Kernel code executes user-provided callbacks, observer callbacks, lifecycle callbacks, tracer callbacks, cleanup functions, or other runtime behavior that can fail independently of the caller's usage correctness.

Usage errors are different. Invalid arguments, invalid handles, invalid state transitions, and illegal API calls should raise immediately through `ErrorHandler.RaiseUsageError` so the stack location points at the caller's code instead of a deeply nested helper.

---

## Design Goals

`ErrorHandler` exists to make failure semantics consistent across every Kernel module.

It centralizes four responsibilities:

1. **Structured runtime reports** through `ErrorInfo`.
2. **Runtime failure policy** through `Policy`.
3. **External observability** through a reporter callback.
4. **Stack-aware usage errors** through `RaiseUsageError`.

The module intentionally separates runtime failures from usage errors.

Runtime callback failures should flow through:

```luau
ErrorHandler.Report(errorInfo)
ErrorHandler.Report(errorInfo, localPolicy)
ErrorHandler.Protect(callback, moduleName, phaseName, errorName, ...)
```

Usage errors should flow through:

```luau
ErrorHandler.RaiseUsageError(message)
```

Do not use `Report` for invalid API usage. Do not use `RaiseUsageError` for ordinary callback failures.

---

## Exported Types

### `Policy`

```luau
type Policy = "Throw" | "Warn" | "Swallow" | "Collect"
```

Determines what happens after a runtime error report is validated and observed by the reporter.

| Policy | Behavior |
|---|---|
| `Throw` | Raises a formatted error. Best for development. |
| `Warn` | Emits a formatted warning. Best for production systems that should continue. |
| `Swallow` | Does nothing after reporting. Use sparingly. |
| `Collect` | Stores a snapshot for `TakeCollected`. Best for tests. |

Use the frozen enum table instead of raw strings when possible:

```luau
ErrorHandler.SetPolicy(ErrorHandler.Policy.Warn)
```

---

### `PolicySet`

```luau
type PolicySet = {
    Throw: "Throw",
    Warn: "Warn",
    Swallow: "Swallow",
    Collect: "Collect",
}
```

The type of `ErrorHandler.Policy`.

---

### `NoErrorSentinel`

```luau
type NoErrorSentinel = typeof(ErrorHandler.NoError)
```

A unique frozen sentinel used when a report intentionally has no captured error value.

Use:

```luau
Error = ErrorHandler.NoError
```

not:

```luau
Error = nil
```

Luau tables cannot store `nil` fields. `Error = nil` removes the key, which is treated as an invalid report.

---

### `ReportedError`

```luau
type ReportedError = unknown
```

The raw reported error value.

This is `unknown` because Luau errors and protected-call failures are not guaranteed to be strings. Reporters should inspect or stringify intentionally:

```luau
local readableError = tostring(errorInfo.Error)
```

---

### `ErrorInfo`

```luau
type ErrorInfo = {
    Module: string,
    Phase: string,
    Name: string?,
    Message: string?,
    Error: ReportedError,
}
```

A structured runtime failure report.

| Field | Required | Purpose |
|---|---:|---|
| `Module` | Yes | Broad subsystem that owns the failing operation. |
| `Phase` | Yes | Operation, lifecycle phase, or callback category. |
| `Name` | No | Specific rule, signal, store, state, task, listener, or label. |
| `Message` | No | Human-facing explanation used instead of `tostring(Error)` in formatted output. |
| `Error` | Yes | Raw captured error value, or `ErrorHandler.NoError`. |

Together, `Module`, `Phase`, and `Name` produce readable locations such as:

```text
Signal.Listener[PlayerJoined]
Store.Subscriber[Inventory]
Rule.Effect[GrantDailyReward]
FSM.Enter[Combat]
```

`Module` should be stable and broad. `Name` should carry specific labels.

---

### `Reporter`

```luau
type Reporter = (errorInfo: ErrorInfo) -> ()
```

A callback that observes every runtime error report before policy is applied.

Reporters receive a snapshot. If a reporter throws, `ErrorHandler` warns directly and does not recursively call the reporter for its own failure.

---

### `UsageErrorOptions`

```luau
type UsageErrorOptions = {
    StartingStackOffset: number?,
    IgnoredSourcePrefixes: { string }?,
}
```

Options for `RaiseUsageError`.

`StartingStackOffset` is relative to the direct caller of `ErrorHandler.RaiseUsageError`.

- `nil` or `0` starts inspection at the direct caller of `RaiseUsageError`.
- `1` starts one frame above that caller.
- `2` starts two frames above that caller.

This is intentionally not an absolute stack level. The option is caller-relative so helper modules can add one or two layers without each call site needing to know the internal stack depth of `ErrorHandler` itself.

`IgnoredSourcePrefixes` extends the default ignored source prefixes. The Kernel root prefix is always ignored by default so Kernel validation helpers can point errors at user code when possible.

Example:

```luau
ErrorHandler.RaiseUsageError("MyLibrary.Widget: invalid widget", {
    StartingStackOffset = 1,
    IgnoredSourcePrefixes = {
        "ReplicatedStorage.Shared.MyLibrary.",
    },
})
```

---

### `ProtectedCallback<Result>`

```luau
type ProtectedCallback<Result> = ((...any) -> Result) | ((...any) -> ())
```

The callback shape accepted by `Protect`.

The `() -> ()` branch exists because void-style callbacks should not be forced to explicitly return `nil` just to satisfy result inference.

---

## Public Constants

### `ErrorHandler.Policy`

```luau
ErrorHandler.Policy.Throw
ErrorHandler.Policy.Warn
ErrorHandler.Policy.Swallow
ErrorHandler.Policy.Collect
```

Frozen enum-like table of valid policy values.

---

### `ErrorHandler.NoError`

```luau
ErrorHandler.NoError: ErrorHandler.NoErrorSentinel
```

Explicit sentinel for reports without a captured error value.

---

## Public Functions

## `SetPolicy`

```luau
ErrorHandler.SetPolicy(policy: ErrorHandler.Policy): ()
```

Sets the global runtime error policy.

### Parameters

| Parameter | Type | Required | Description |
|---|---:|---:|---|
| `policy` | `Policy` | Yes | One of `ErrorHandler.Policy.Throw`, `Warn`, `Swallow`, or `Collect`. |

### Usage Errors

```text
ErrorHandler.SetPolicy: invalid policy '<value>'
```

### Example

```luau
ErrorHandler.SetPolicy(ErrorHandler.Policy.Warn)
```

---

## `GetPolicy`

```luau
ErrorHandler.GetPolicy(): ErrorHandler.Policy
```

Returns the active global runtime error policy.

---

## `SetReporter`

```luau
ErrorHandler.SetReporter(reporter: ErrorHandler.Reporter?): ()
```

Installs or removes the global reporter.

Pass `nil` to remove the reporter.

### Usage Errors

```text
ErrorHandler.SetReporter: reporter must be a function or nil
```

### Example

```luau
ErrorHandler.SetReporter(function(errorInfo)
    print(`{errorInfo.Module}.{errorInfo.Phase}: {tostring(errorInfo.Error)}`)
end)
```

---

## `GetReporter`

```luau
ErrorHandler.GetReporter(): ErrorHandler.Reporter?
```

Returns the active reporter function, or `nil` if none is installed.

---

## `Report`

```luau
ErrorHandler.Report(errorInfo: ErrorHandler.ErrorInfo, policy: ErrorHandler.Policy?): ()
```

Routes a structured runtime failure through the reporter and then applies a policy.

If `policy` is omitted, the active global policy is used.

If `policy` is provided, it applies only to this report. This is how modules such as `Rule` and `FSM` support local error policies without changing the global policy.

There is no separate `ReportWithPolicy` API. The per-call policy belongs directly on `Report`.

### Parameters

| Parameter | Type | Required | Description |
|---|---:|---:|---|
| `errorInfo` | `ErrorInfo` | Yes | Structured failure description. |
| `policy` | `Policy?` | No | Optional policy override for this report only. |

### Behavior

`Report` performs this sequence:

1. Validates and normalizes `errorInfo`.
2. Calls the active reporter with a snapshot, if one exists.
3. Applies the provided policy, or the active global policy when no override is provided.

### Policy Behavior

| Applied Policy | Result |
|---|---|
| `Throw` | Raises a formatted error. |
| `Warn` | Calls `warn` with a formatted message. |
| `Swallow` | Does nothing after reporter observation. |
| `Collect` | Stores a snapshot retrievable by `TakeCollected`. |

### Usage Errors

```text
ErrorHandler.Report: errorInfo must be a table
ErrorHandler.Report: Module must be a string
ErrorHandler.Report: Phase must be a string
ErrorHandler.Report: Name must be a string or nil
ErrorHandler.Report: Message must be a string or nil
ErrorHandler.Report: Error must be a captured error value or ErrorHandler.NoError
ErrorHandler.Report: invalid policy '<value>'
```

Usage errors are raised immediately and are not routed through the reporter.

### Examples

```luau
ErrorHandler.Report({
    Module = "Signal",
    Phase = "Listener",
    Name = "PlayerJoined",
    Error = caughtError,
})
```

```luau
ErrorHandler.Report({
    Module = "Rule",
    Phase = "Effect",
    Name = ruleName,
    Error = caughtError,
}, ErrorHandler.Policy.Collect)
```

```luau
ErrorHandler.Report({
    Module = "Bootstrap",
    Phase = "Validation",
    Message = "Optional configuration section was not provided",
    Error = ErrorHandler.NoError,
})
```

---

## `Protect`

```luau
ErrorHandler.Protect<Result>(
    callback: ErrorHandler.ProtectedCallback<Result>,
    moduleName: string,
    phaseName: string,
    errorName: string?,
    ...: any
): (boolean, Result?, ErrorHandler.ReportedError?)
```

Runs a callback through `pcall` and reports failures through `Report`.

`Protect` supports variadic callback arguments, so callers do not need wrapper closures just to pass arguments.

### Parameters

| Parameter | Type | Required | Description |
|---|---:|---:|---|
| `callback` | `ProtectedCallback<Result>` | Yes | Function to execute. |
| `moduleName` | `string` | Yes | Becomes `ErrorInfo.Module` on failure. |
| `phaseName` | `string` | Yes | Becomes `ErrorInfo.Phase` on failure. |
| `errorName` | `string?` | No | Becomes `ErrorInfo.Name` on failure. |
| `...` | `any` | No | Arguments forwarded to `callback`. |

### Returns

| Position | Type | Success | Failure when policy does not throw |
|---:|---|---|---|
| 1 | `boolean` | `true` | `false` |
| 2 | `Result?` | Callback result | `nil` |
| 3 | `ReportedError?` | `nil` | Caught error value |

If the applied global policy is `Throw`, a failed callback does not return because `Report` raises.

### Examples

```luau
local succeeded, result, errorValue = ErrorHandler.Protect(
    listener,
    "Signal",
    "Listener",
    "PlayerJoined",
    player
)
```

```luau
local succeeded = ErrorHandler.Protect(
    cleanupCallback,
    "Connection",
    "Disconnect"
)
```

### Type Inference Notes

`Protect` preserves one meaningful return value through the `Result` type parameter.

For multiple results, wrap them in a table:

```luau
local succeeded, result = ErrorHandler.Protect(function()
    return {
        Profile = profile,
        Session = session,
    }
end, "Profiles", "Load")
```

---

## `RaiseUsageError`

```luau
ErrorHandler.RaiseUsageError(message: string, options: ErrorHandler.UsageErrorOptions?): never
```

Raises a developer-facing usage error with stack-aware caller attribution.

Use this for invalid arguments, invalid handles, invalid state, and illegal API usage.

Do not use it for runtime callback failures.

### Stack Attribution

By default, stack inspection starts at the direct caller of `RaiseUsageError`.

That means this helper:

```luau
local function raiseWidgetUsageError(message: string): never
    return ErrorHandler.RaiseUsageError(message)
end
```

will start at `raiseWidgetUsageError`, then skip ignored framework prefixes until it finds user code.

If your helper wants to start one frame above itself, use:

```luau
return ErrorHandler.RaiseUsageError(message, {
    StartingStackOffset = 1,
})
```

The offset is always relative to the direct caller of `RaiseUsageError`, not relative to `error`, not relative to `ErrorHandler` internals, and not an absolute stack level.

### Parameters

| Parameter | Type | Required | Description |
|---|---:|---:|---|
| `message` | `string` | Yes | Usage error message. |
| `options` | `UsageErrorOptions?` | No | Stack attribution options. |

### Usage Errors

```text
ErrorHandler.RaiseUsageError: StartingStackOffset must be a non-negative integer or nil
ErrorHandler.RaiseUsageError: IgnoredSourcePrefixes must be an array of strings or nil
```

These indicate incorrect use of `RaiseUsageError` itself.

### Example

```luau
function getRequiredRecord(handle: unknown): Record
    local record = records[handle]

    if record == nil then
        return ErrorHandler.RaiseUsageError("Widget.DoThing: invalid widget")
    end

    return record
end
```

---

## `TakeCollected`

```luau
ErrorHandler.TakeCollected(): { ErrorHandler.ErrorInfo }
```

Returns collected reports and clears the internal collection list.

Use this in tests after setting policy to `Collect`.

---

## `ClearCollected`

```luau
ErrorHandler.ClearCollected(): ()
```

Clears collected reports without returning them.

---

## Recommended Configuration

### Development

```luau
ErrorHandler.SetPolicy(ErrorHandler.Policy.Throw)
```

### Production

```luau
ErrorHandler.SetPolicy(ErrorHandler.Policy.Warn)
```

### Tests

```luau
ErrorHandler.SetPolicy(ErrorHandler.Policy.Collect)
ErrorHandler.ClearCollected()
```

---

## Gotchas

### `Error = nil` is invalid

Use `ErrorHandler.NoError` when there is no captured error value.

### `Swallow` still calls the reporter

`Swallow` suppresses policy action after reporter observation. It does not skip the reporter.

### `Report(errorInfo, policy)` does not change global policy

The optional policy argument applies only to that one report.

### `RaiseUsageError` is for usage errors only

Runtime callback failures should use `Report` or `Protect` so they respect runtime error policy.

---

## Summary

`ErrorHandler` gives the Kernel one consistent runtime failure path and one consistent usage-error path.

Use:

```luau
ErrorHandler.Protect(...)
ErrorHandler.Report(errorInfo)
ErrorHandler.Report(errorInfo, localPolicy)
ErrorHandler.RaiseUsageError(message)
```

Avoid:

```luau
pcall(callback) -- without routing failure
warn(errorValue) -- ad-hoc runtime policy
error(message, 2) -- fragile stack attribution
ErrorHandler.ReportWithPolicy(...) -- removed alias
```
